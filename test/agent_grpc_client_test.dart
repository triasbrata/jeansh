import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' as grpc;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_grpc_client.dart';
import 'package:sshbox/src/agent/agent_search.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/grpc_transport.dart';
import 'package:sshbox/src/agent/proto/wren_agent.pbgrpc.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/ai/ade_databases.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/terminal_session.dart' show CommandChannel;

/// Recorded [AttachHello] received by [_MockDaemonService].
class _RecordedHello {
  _RecordedHello(this.hello);

  final AttachHello hello;
}

/// Full-featured in-process Dart gRPC daemon service for testing
/// [GrpcAgentClient] multiplexing, unary RPCs, reconnect, and deduplication.
class _MockDaemonService extends AgentDaemonServiceBase {
  _MockDaemonService({
    this.versionString = '2.1.0',
    this.features = const ['history', 'tail', 'backends', 'outbox'],
    this.replayOverlapByTab = const {},
    this.postHelloEventsByTab = const {},
    this.failNotFoundOnSearch = false,
    this.conflictOnPut = false,
    this.busyOnStop = false,
    this.workspacesJson,
    this.dbBridgeEnabled = false,
  });

  final String versionString;
  final List<String> features;

  /// Optional overlapping/replayed sequenced events emitted right after
  /// [AttachHello] for a given `"ws/tab"` key (used to test client-side
  /// deduplication of `seq <= lastSeenSeq`).
  final Map<String, List<AttachServerMessage>> replayOverlapByTab;

  /// Optional fresh sequenced events emitted after [replayOverlapByTab] for a
  /// given `"ws/tab"` key.
  final Map<String, List<AttachServerMessage>> postHelloEventsByTab;

  final bool failNotFoundOnSearch;
  final bool conflictOnPut;
  final bool busyOnStop;
  final List<WorkspaceDocument>? workspacesJson;
  final bool dbBridgeEnabled;

  final List<_RecordedHello> receivedHellos = <_RecordedHello>[];
  final Map<String, List<String>> receivedRawJsonByTab =
      <String, List<String>>{};
  final List<DbBridgeFrame> receivedDbFrames = <DbBridgeFrame>[];
  final Map<String, Int64> _seqByTab = <String, Int64>{};

  @override
  Future<VersionResponse> version(
    grpc.ServiceCall call,
    VersionRequest request,
  ) async {
    return VersionResponse(
      protocol: 1,
      version: versionString,
      features: features,
    );
  }

  @override
  Future<ListBackendsResponse> listBackends(
    grpc.ServiceCall call,
    ListBackendsRequest request,
  ) async {
    return ListBackendsResponse(
      backends: [
        BackendAvailability(id: 'claude', name: 'Claude', available: true),
      ],
    );
  }

  @override
  Future<WorkspacesPayload> getWorkspaces(
    grpc.ServiceCall call,
    GetWorkspacesRequest request,
  ) async {
    if (workspacesJson != null) {
      return WorkspacesPayload(workspaces: workspacesJson!);
    }
    return WorkspacesPayload(
      workspaces: [
        WorkspaceDocument(
          id: request.workspaceId.isEmpty ? 'ws-1' : request.workspaceId,
          updated: '2027-01-02T00:00:00Z',
          jsonPayload: utf8.encode('{"name":"Alpha"}'),
        ),
      ],
    );
  }

  @override
  Future<PutWorkspacesResponse> putWorkspaces(
    grpc.ServiceCall call,
    WorkspacesPayload request,
  ) async {
    if (conflictOnPut) {
      return PutWorkspacesResponse(
        conflict: true,
        conflictUpdated: '2027-01-02T01:00:00Z',
        error: 'conflict',
      );
    }
    return PutWorkspacesResponse(workspaces: request.workspaces);
  }

  @override
  Future<ListTabsResponse> listTabs(
    grpc.ServiceCall call,
    ListTabsRequest request,
  ) async {
    return ListTabsResponse(
      tabs: [
        TabInfo(
          ws: request.ws.isEmpty ? 'ws-1' : request.ws,
          tab: 'tab-1',
          backend: 'claude',
          alive: true,
          state: 'running',
        ),
      ],
    );
  }

  @override
  Future<StartTabResponse> startTab(
    grpc.ServiceCall call,
    StartTabRequest request,
  ) async {
    return StartTabResponse(
      agent: '${request.ws}/${request.tab}',
      session: 'sess-1',
      backend: request.backend.isEmpty ? 'claude' : request.backend,
      pid: 4242,
      state: 'running',
    );
  }

  @override
  Future<StopTabResponse> stopTab(
    grpc.ServiceCall call,
    StopTabRequest request,
  ) async {
    if (busyOnStop) {
      return StopTabResponse(
        stopped: false,
        wasAlive: true,
        busy: true,
        error: 'Agent is working.',
      );
    }
    return StopTabResponse(stopped: true, wasAlive: true);
  }

  @override
  Future<SwitchBackendResponse> switchBackend(
    grpc.ServiceCall call,
    SwitchBackendRequest request,
  ) async {
    return SwitchBackendResponse(
      switched: true,
      fromBackend: 'claude',
      toBackend: request.targetBackend,
    );
  }

  @override
  Future<GetHistoryResponse> getHistory(
    grpc.ServiceCall call,
    GetHistoryRequest request,
  ) async {
    if (request.verb == 'prompts') {
      return GetHistoryResponse(
        session: request.session.isEmpty ? 'sess-1' : request.session,
        entriesJson: [utf8.encode('{"uuid":"u1","text":"hello history"}')],
      );
    }
    if (request.verb == 'changes') {
      return GetHistoryResponse(
        session: request.session.isEmpty ? 'sess-1' : request.session,
        entriesJson: [utf8.encode('{"type":"change","file":"a.dart"}')],
      );
    }
    return GetHistoryResponse(
      session: request.session.isEmpty ? 'sess-1' : request.session,
      generation: Int64(1),
      metaJson: utf8.encode('{"at":0,"total":1,"generation":"g1"}'),
      entriesJson: [utf8.encode('{"id":"m1"}')],
    );
  }

  @override
  Future<SearchResponse> search(
    grpc.ServiceCall call,
    SearchRequest request,
  ) async {
    if (failNotFoundOnSearch) {
      throw const grpc.GrpcError.notFound('workspace not found');
    }
    return SearchResponse(
      hits: [SearchHit(ws: request.ws, tab: 'tab-1', snippet: request.query)],
      scanned: 1,
      indexed: 1,
    );
  }

  @override
  Future<ListPromptsResponse> listPrompts(
    grpc.ServiceCall call,
    ListPromptsRequest request,
  ) async {
    return ListPromptsResponse(prompts: const ['first prompt', 'second']);
  }

  @override
  Future<OutboxListResponse> outboxList(
    grpc.ServiceCall call,
    OutboxListRequest request,
  ) async {
    return OutboxListResponse(
      items: [
        OutboxItem(
          id: 'ob-1',
          ws: request.ws,
          tab: request.tab,
          text: 'queued',
        ),
      ],
    );
  }

  @override
  Future<OutboxAddResponse> outboxAdd(
    grpc.ServiceCall call,
    OutboxAddRequest request,
  ) async {
    return OutboxAddResponse(
      item: OutboxItem(
        id: 'ob-2',
        ws: request.ws,
        tab: request.tab,
        text: request.text,
      ),
    );
  }

  @override
  Future<OutboxEditResponse> outboxEdit(
    grpc.ServiceCall call,
    OutboxEditRequest request,
  ) async {
    return OutboxEditResponse(
      item: OutboxItem(
        id: request.id,
        ws: request.ws,
        tab: request.tab,
        text: request.text,
      ),
    );
  }

  @override
  Future<OutboxRemoveResponse> outboxRemove(
    grpc.ServiceCall call,
    OutboxRemoveRequest request,
  ) async {
    return OutboxRemoveResponse(removed: true);
  }

  @override
  Stream<AttachServerMessage> attach(
    grpc.ServiceCall call,
    Stream<AttachClientMessage> request,
  ) async* {
    var tabKey = '';
    await for (final msg in request) {
      final nowMs = Int64(DateTime.now().millisecondsSinceEpoch);
      switch (msg.whichPayload()) {
        case AttachClientMessage_Payload.hello:
          final hello = msg.hello;
          tabKey = '${hello.ws}/${hello.tab}';
          receivedHellos.add(_RecordedHello(hello.deepCopy()));
          final currentSeq = _seqByTab[tabKey] ?? Int64.ZERO;
          if (hello.fromSeq > currentSeq) {
            _seqByTab[tabKey] = hello.fromSeq;
          }
          yield AttachServerMessage(
            seq: Int64.ZERO,
            timestampMs: nowMs,
            relayEvent: RelayEvent(relayType: 'ready', reason: tabKey),
          );
          final overlap = replayOverlapByTab[tabKey];
          if (overlap != null) {
            for (final item in overlap) {
              yield item;
              if (item.seq > (_seqByTab[tabKey] ?? Int64.ZERO)) {
                _seqByTab[tabKey] = item.seq;
              }
            }
          }
          final fresh = postHelloEventsByTab[tabKey];
          if (fresh != null) {
            for (final item in fresh) {
              yield item;
              if (item.seq > (_seqByTab[tabKey] ?? Int64.ZERO)) {
                _seqByTab[tabKey] = item.seq;
              }
            }
          }
        case AttachClientMessage_Payload.rawJson:
          final decoded = utf8.decode(msg.rawJson);
          receivedRawJsonByTab
              .putIfAbsent(tabKey, () => <String>[])
              .add(decoded);
          final nextSeq = (_seqByTab[tabKey] ?? Int64.ZERO) + Int64.ONE;
          _seqByTab[tabKey] = nextSeq;
          yield AttachServerMessage(
            seq: nextSeq,
            timestampMs: nowMs,
            rawJson: msg.rawJson,
          );
        case AttachClientMessage_Payload.control:
          yield AttachServerMessage(
            seq: Int64.ZERO,
            timestampMs: nowMs,
            relayEvent: RelayEvent(
              relayType: 'control_ack',
              requestId: msg.control.requestId,
              reason: msg.control.subtype,
            ),
          );
        case AttachClientMessage_Payload.permissionResponse:
          yield AttachServerMessage(
            seq: Int64.ZERO,
            timestampMs: nowMs,
            relayEvent: RelayEvent(
              relayType: 'permission_ack',
              requestId: msg.permissionResponse.requestId,
            ),
          );
        case AttachClientMessage_Payload.ping:
          yield AttachServerMessage(
            seq: Int64.ZERO,
            timestampMs: nowMs,
            pong: AttachPong(timestampMs: msg.ping.timestampMs),
          );
        case AttachClientMessage_Payload.notSet:
          break;
      }
    }
  }

  @override
  Stream<DbBridgeFrame> dbBridge(
    grpc.ServiceCall call,
    Stream<DbBridgeFrame> request,
  ) async* {
    if (!dbBridgeEnabled) {
      throw const grpc.GrpcError.unimplemented();
    }
    await for (final frame in request) {
      receivedDbFrames.add(frame.deepCopy());
      if (frame.type == 'hello') {
        yield DbBridgeFrame(
          type: 'welcome',
          jsonPayload: utf8.encode('{"t":"welcome","v":1}'),
          timestampMs: Int64(DateTime.now().millisecondsSinceEpoch),
        );
      }
    }
  }
}

GrpcHostTransport _loopbackTransport(int port) {
  final channel = grpc.ClientChannel(
    InternetAddress.loopbackIPv4,
    port: port,
    options: const grpc.ChannelOptions(
      credentials: grpc.ChannelCredentials.insecure(),
    ),
  );
  return GrpcHostTransport.fromChannel(channel);
}

/// Creates a [GrpcHostTransport] over a controllable loopback TCP [Socket] and
/// records each opened socket in [openedSockets] so tests can simulate a
/// forced socket drop / daemon SIGKILL via `socket.destroy()`.
GrpcHostTransport _droppableLoopbackTransport(
  int port,
  List<Socket> openedSockets,
) {
  final connector = StreamClientTransportConnector(() async {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    openedSockets.add(socket);
    return GrpcByteStream(
      incoming: socket,
      outgoing: socket,
      done: socket.done,
      close: () async {
        socket.destroy();
      },
    );
  });
  final channel = grpc.ClientTransportConnectorChannel(
    connector,
    options: const grpc.ChannelOptions(
      credentials: grpc.ChannelCredentials.insecure(),
    ),
  );
  return GrpcHostTransport.fromChannel(channel);
}

class _FakeSshOpener implements SshGrpcChannelOpener {
  _FakeSshOpener(this.port);

  final int port;
  int directCalls = 0;

  @override
  Future<GrpcByteStream> openDirectStreamLocal(String remoteSocketPath) async {
    directCalls += 1;
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    return GrpcByteStream(
      incoming: socket,
      outgoing: socket,
      done: socket.done,
      close: () async {
        socket.destroy();
      },
    );
  }

  @override
  Future<GrpcByteStream> openExecBridge(String command) =>
      throw StateError('exec bridge should not be called');
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason ?? 'Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  test(
    'GrpcReconnectPolicy computes bounded exponential backoff with jitter',
    () {
      const deterministic = GrpcReconnectPolicy(
        initialDelay: Duration(milliseconds: 10),
        maxDelay: Duration(milliseconds: 50),
        multiplier: 2.0,
        jitterRatio: 0.0,
      );
      expect(
        deterministic.delayForAttempt(0),
        const Duration(milliseconds: 10),
      );
      expect(
        deterministic.delayForAttempt(1),
        const Duration(milliseconds: 20),
      );
      expect(
        deterministic.delayForAttempt(2),
        const Duration(milliseconds: 40),
      );
      expect(
        deterministic.delayForAttempt(3),
        const Duration(milliseconds: 50),
      );
      expect(
        deterministic.delayForAttempt(10),
        const Duration(milliseconds: 50),
      );

      const jittered = GrpcReconnectPolicy(
        initialDelay: Duration(milliseconds: 100),
        maxDelay: Duration(milliseconds: 200),
        multiplier: 2.0,
        jitterRatio: 0.25,
      );
      final rng = math.Random(42);
      for (var i = 0; i < 20; i++) {
        final d = jittered.delayForAttempt(0, random: rng);
        expect(d.inMilliseconds, inInclusiveRange(75, 125));
      }
    },
  );

  test('multiplexes all unary RPCs and multiple concurrent Attach streams over one shared channel', () async {
    final service = _MockDaemonService();
    final server = grpc.Server.create(services: [service]);
    await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
    final port = server.port!;

    var factoryCalls = 0;
    final client = GrpcAgentClient(
      transportFactory: () {
        factoryCalls += 1;
        return _loopbackTransport(port);
      },
    );
    final observedStates = <GrpcConnectionState>[];
    final stateSub = client.connectionStateStream.listen(observedStates.add);

    try {
      expect(client.connectionState, GrpcConnectionState.disconnected);

      // Concurrent initial unary RPCs should still invoke transportFactory once.
      final initialResults = await Future.wait<Object>([
        client.version(),
        client.listBackends(),
        client.getWorkspaces(GetWorkspacesRequest(workspaceId: 'ws-1')),
        client.putWorkspaces(
          WorkspacesPayload(
            workspaces: [WorkspaceDocument(id: 'ws-1', updated: 't1')],
          ),
        ),
        client.listTabs(ListTabsRequest(ws: 'ws-1')),
        client.startTab(StartTabRequest(ws: 'ws-1', tab: 'tab-1')),
        client.stopTab(StopTabRequest(ws: 'ws-1', tab: 'tab-1')),
        client.switchBackend(
          SwitchBackendRequest(ws: 'ws-1', tab: 'tab-1', targetBackend: 'agy'),
        ),
        client.getHistory(GetHistoryRequest(ws: 'ws-1', tab: 'tab-1')),
        client.search(SearchRequest(ws: 'ws-1', query: 'hello')),
        client.listPrompts(ListPromptsRequest(ws: 'ws-1', tab: 'tab-1')),
        client.outboxList(OutboxListRequest(ws: 'ws-1', tab: 'tab-1')),
        client.outboxAdd(
          OutboxAddRequest(ws: 'ws-1', tab: 'tab-1', text: 'queued-msg'),
        ),
        client.outboxEdit(
          OutboxEditRequest(
            ws: 'ws-1',
            tab: 'tab-1',
            id: 'ob-2',
            text: 'edited-msg',
          ),
        ),
        client.outboxRemove(
          OutboxRemoveRequest(ws: 'ws-1', tab: 'tab-1', id: 'ob-2'),
        ),
      ]);

      expect((initialResults[0] as VersionResponse).version, '2.1.0');
      expect(
        (initialResults[1] as ListBackendsResponse).backends,
        hasLength(1),
      );
      expect(
        (initialResults[2] as WorkspacesPayload).workspaces.single.id,
        'ws-1',
      );
      expect(
        (initialResults[3] as PutWorkspacesResponse).workspaces,
        hasLength(1),
      );
      expect((initialResults[4] as ListTabsResponse).tabs.single.tab, 'tab-1');
      expect((initialResults[5] as StartTabResponse).pid, 4242);
      expect((initialResults[6] as StopTabResponse).stopped, isTrue);
      expect((initialResults[7] as SwitchBackendResponse).toBackend, 'agy');
      expect(
        (initialResults[8] as GetHistoryResponse).entriesJson,
        hasLength(1),
      );
      expect(
        (initialResults[9] as SearchResponse).hits.single.snippet,
        'hello',
      );
      expect((initialResults[10] as ListPromptsResponse).prompts, hasLength(2));
      expect(
        (initialResults[11] as OutboxListResponse).items.single.id,
        'ob-1',
      );
      expect((initialResults[12] as OutboxAddResponse).item.text, 'queued-msg');
      expect(
        (initialResults[13] as OutboxEditResponse).item.text,
        'edited-msg',
      );
      expect((initialResults[14] as OutboxRemoveResponse).removed, isTrue);

      // Open 3 concurrent bidirectional Attach streams over the same channel.
      final tabA = client.attachTab(
        ws: 'ws-1',
        tab: 'tab-a',
        deviceLabel: 'mac',
      );
      final tabB = client.attachTab(
        ws: 'ws-1',
        tab: 'tab-b',
        deviceLabel: 'mac',
      );
      final tabC = client.attachTab(
        ws: 'ws-2',
        tab: 'tab-c',
        deviceLabel: 'mac',
      );
      expect(client.openTabCount, 3);

      final eventsA = <AttachServerMessage>[];
      final eventsB = <AttachServerMessage>[];
      final eventsC = <AttachServerMessage>[];
      final subA = tabA.events.listen(eventsA.add);
      final subB = tabB.events.listen(eventsB.add);
      final subC = tabC.events.listen(eventsC.add);

      tabA.sendUser('hello A');
      tabA.sendControl(AttachControl(requestId: 'req-a', subtype: 'interrupt'));
      tabB.sendRawJson(utf8.encode('{"type":"user","text":"hello B"}'));
      tabB.sendPing(Int64(12345));
      tabC.sendUser('hello C1');
      tabC.sendUser('hello C2');
      tabC.sendPermissionResponse(
        AttachPermissionResponse(requestId: 'perm-c', allow: true),
      );

      await _waitUntil(
        () => eventsA.length == 3 && eventsB.length == 3 && eventsC.length == 4,
        reason: 'Expected all multiplexed tab stream messages to arrive',
      );

      expect(eventsA[0].relayEvent.relayType, 'ready');
      expect(eventsA[0].relayEvent.reason, 'ws-1/tab-a');
      expect(eventsA[1].seq, Int64(1));
      expect(jsonDecode(utf8.decode(eventsA[1].rawJson)), <String, Object?>{
        'type': 'user',
        'message': <String, Object?>{'role': 'user', 'content': 'hello A'},
      });
      expect(eventsA[2].relayEvent.relayType, 'control_ack');
      expect(tabA.lastSeenSeq, Int64(1));

      expect(eventsB[0].relayEvent.reason, 'ws-1/tab-b');
      expect(eventsB[1].seq, Int64(1));
      expect(eventsB[2].pong.timestampMs, Int64(12345));
      expect(tabB.lastSeenSeq, Int64(1));

      expect(eventsC[0].relayEvent.reason, 'ws-2/tab-c');
      expect(eventsC[1].seq, Int64(1));
      expect(eventsC[2].seq, Int64(2));
      expect(eventsC[3].relayEvent.relayType, 'permission_ack');
      expect(tabC.lastSeenSeq, Int64(2));

      // Single shared channel guarantee.
      expect(factoryCalls, 1);
      expect(observedStates, [
        GrpcConnectionState.connecting,
        GrpcConnectionState.connected,
      ]);

      await subA.cancel();
      await subB.cancel();
      await subC.cancel();
      await tabA.close();
      await tabB.close();
      await tabC.close();
      expect(client.openTabCount, 0);
    } finally {
      await stateSub.cancel();
      await client.close();
      await server.shutdown();
    }
  });

  test('auto-reconnects after forced server restart, re-attaches from lastSeenSeq, and deduplicates overlapping replay', () async {
    final service1 = _MockDaemonService(versionString: '2.1.0-gen1');
    final server1 = grpc.Server.create(services: [service1]);
    await server1.serve(address: InternetAddress.loopbackIPv4, port: 0);
    final port1 = server1.port!;

    // Server #2 simulates a daemon restart that replays overlapping seqs
    // (seq 2, 3 on tab-1; seq 1, 2 on tab-2) before sending new events.
    final service2 = _MockDaemonService(
      versionString: '2.1.0-gen2',
      replayOverlapByTab: {
        'ws-r/tab-1': [
          AttachServerMessage(
            seq: Int64(2),
            rawJson: utf8.encode('{"msg":"dup-2"}'),
          ),
          AttachServerMessage(
            seq: Int64(3),
            rawJson: utf8.encode('{"msg":"dup-3"}'),
          ),
        ],
        'ws-r/tab-2': [
          AttachServerMessage(
            seq: Int64(1),
            rawJson: utf8.encode('{"msg":"dup-t2-1"}'),
          ),
          AttachServerMessage(
            seq: Int64(2),
            rawJson: utf8.encode('{"msg":"dup-t2-2"}'),
          ),
        ],
      },
      postHelloEventsByTab: {
        'ws-r/tab-1': [
          AttachServerMessage(
            seq: Int64(4),
            rawJson: utf8.encode('{"msg":"post-restart-4"}'),
          ),
          AttachServerMessage(
            seq: Int64(5),
            rawJson: utf8.encode('{"msg":"post-restart-5"}'),
          ),
        ],
        'ws-r/tab-2': [
          AttachServerMessage(
            seq: Int64(3),
            rawJson: utf8.encode('{"msg":"post-restart-t2-3"}'),
          ),
        ],
      },
    );
    grpc.Server? server2;
    int? activePort = port1;
    var factoryCalls = 0;
    var transientFailuresRemaining = 0;
    final openedSockets = <Socket>[];

    final client = GrpcAgentClient(
      transportFactory: () {
        factoryCalls += 1;
        if (transientFailuresRemaining > 0) {
          transientFailuresRemaining -= 1;
          throw const SocketException('daemon restarting');
        }
        final targetPort = activePort;
        if (targetPort == null) {
          throw const SocketException('daemon offline');
        }
        return _droppableLoopbackTransport(targetPort, openedSockets);
      },
      reconnectPolicy: const GrpcReconnectPolicy(
        initialDelay: Duration(milliseconds: 10),
        maxDelay: Duration(milliseconds: 30),
        jitterRatio: 0.0,
      ),
    );

    final states = <GrpcConnectionState>[];
    final listenableStates = <GrpcConnectionState>[];
    void onNotifier() => listenableStates.add(client.connectionState);
    client.connectionStateListenable.addListener(onNotifier);
    final stateSub = client.connectionStateStream.listen(states.add);

    try {
      await client.connect();
      expect(client.connectionState, GrpcConnectionState.connected);
      expect(factoryCalls, 1);

      final tab1 = client.attachTab(ws: 'ws-r', tab: 'tab-1');
      final tab2 = client.attachTab(ws: 'ws-r', tab: 'tab-2');
      final seqEvents1 = <AttachServerMessage>[];
      final seqEvents2 = <AttachServerMessage>[];
      final sub1 = tab1.events.listen((m) {
        if (m.seq > Int64.ZERO) seqEvents1.add(m);
      });
      final sub2 = tab2.events.listen((m) {
        if (m.seq > Int64.ZERO) seqEvents2.add(m);
      });

      // Produce seq 1, 2, 3 on tab-1 and seq 1, 2 on tab-2 before drop.
      tab1.sendRawJson(utf8.encode('{"msg":"pre-1"}'));
      tab1.sendRawJson(utf8.encode('{"msg":"pre-2"}'));
      tab1.sendRawJson(utf8.encode('{"msg":"pre-3"}'));
      tab2.sendRawJson(utf8.encode('{"msg":"pre-t2-1"}'));
      tab2.sendRawJson(utf8.encode('{"msg":"pre-t2-2"}'));

      await _waitUntil(
        () => seqEvents1.length == 3 && seqEvents2.length == 2,
        reason: 'Expected pre-restart sequenced events',
      );
      expect(tab1.lastSeenSeq, Int64(3));
      expect(tab2.lastSeenSeq, Int64(2));

      // Force-drop the live socket (simulating daemon SIGKILL / network drop)
      // and simulate 2 failed reconnect attempts before server #2 comes up.
      activePort = null;
      transientFailuresRemaining = 2;
      for (final socket in List<Socket>.of(openedSockets)) {
        socket.destroy();
      }

      await _waitUntil(
        () => client.connectionState == GrpcConnectionState.reconnecting,
        reason: 'Expected client to transition to reconnecting after drop',
      );
      unawaited(server1.shutdown());

      // Queue a message while reconnecting to verify it flushes on reconnect.
      tab2.sendRawJson(utf8.encode('{"msg":"queued-during-reconnect"}'));

      // Bring up restarted server #2.
      server2 = grpc.Server.create(services: [service2]);
      await server2.serve(address: InternetAddress.loopbackIPv4, port: 0);
      activePort = server2.port!;

      await _waitUntil(
        () =>
            client.connectionState == GrpcConnectionState.connected &&
            seqEvents1.length == 5 &&
            seqEvents2.length == 4,
        reason: 'Expected auto-reconnect and post-restart events',
      );

      // Verify state transition sequence: connecting -> connected -> reconnecting -> connected.
      expect(states, [
        GrpcConnectionState.connecting,
        GrpcConnectionState.connected,
        GrpcConnectionState.reconnecting,
        GrpcConnectionState.connected,
      ]);
      expect(listenableStates, states);

      // Verify server #2 received AttachHello with exact lastSeenSeq for both tabs.
      final helloByTab = {
        for (final rec in service2.receivedHellos)
          '${rec.hello.ws}/${rec.hello.tab}': rec.hello,
      };
      expect(helloByTab['ws-r/tab-1']?.fromSeq, Int64(3));
      expect(helloByTab['ws-r/tab-2']?.fromSeq, Int64(2));
      expect(tab1.attachCount, 2);
      expect(tab2.attachCount, 2);

      // Verify strictly increasing seqs with zero duplicates.
      expect(seqEvents1.map((e) => e.seq.toInt()).toList(), [1, 2, 3, 4, 5]);
      expect(seqEvents1.map((e) => utf8.decode(e.rawJson)).toList(), [
        '{"msg":"pre-1"}',
        '{"msg":"pre-2"}',
        '{"msg":"pre-3"}',
        '{"msg":"post-restart-4"}',
        '{"msg":"post-restart-5"}',
      ]);
      expect(tab1.lastSeenSeq, Int64(5));

      expect(seqEvents2.map((e) => e.seq.toInt()).toList(), [1, 2, 3, 4]);
      expect(seqEvents2.map((e) => utf8.decode(e.rawJson)).toList(), [
        '{"msg":"pre-t2-1"}',
        '{"msg":"pre-t2-2"}',
        '{"msg":"post-restart-t2-3"}',
        '{"msg":"queued-during-reconnect"}',
      ]);
      expect(tab2.lastSeenSeq, Int64(4));

      // Verify unary RPCs now hit server #2 on the rebuilt shared channel.
      final ver = await client.version();
      expect(ver.version, '2.1.0-gen2');
      expect(factoryCalls, greaterThanOrEqualTo(4));

      await sub1.cancel();
      await sub2.cancel();
    } finally {
      client.connectionStateListenable.removeListener(onNotifier);
      await stateSub.cancel();
      await client.close();
      await server2?.shutdown();
    }
  });

  test(
    'application-level gRPC errors do not tear down the shared channel',
    () async {
      final service = _MockDaemonService(failNotFoundOnSearch: true);
      final server = grpc.Server.create(services: [service]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
      final port = server.port!;

      var factoryCalls = 0;
      final client = GrpcAgentClient(
        transportFactory: () {
          factoryCalls += 1;
          return _loopbackTransport(port);
        },
      );
      try {
        await expectLater(
          client.search(SearchRequest(ws: 'missing', query: 'x')),
          throwsA(
            isA<grpc.GrpcError>().having(
              (e) => e.code,
              'code',
              grpc.StatusCode.notFound,
            ),
          ),
        );
        expect(client.connectionState, GrpcConnectionState.connected);
        expect(factoryCalls, 1);

        final ver = await client.version();
        expect(ver.version, '2.1.0');
        expect(factoryCalls, 1);
      } finally {
        await client.close();
        await server.shutdown();
      }
    },
  );

  test(
    'GrpcAgentClient.ssh multiplexes unary and Attach over SshGrpcTransport',
    () async {
      final service = _MockDaemonService();
      final server = grpc.Server.create(services: [service]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
      final opener = _FakeSshOpener(server.port!);

      final client = GrpcAgentClient.ssh(
        opener: opener,
        remoteSocketPath: '/remote/state/daemon.sock',
      );
      try {
        final ver = await client.version();
        expect(ver.version, '2.1.0');

        final tab = client.attachTab(ws: 'ws-ssh', tab: 'tab-1');
        final received = <AttachServerMessage>[];
        final sub = tab.events.listen(received.add);
        tab.sendUser('ping over ssh');

        await _waitUntil(() => received.length == 2);
        expect(received[0].relayEvent.reason, 'ws-ssh/tab-1');
        expect(received[1].seq, Int64(1));
        expect(opener.directCalls, 1);

        await sub.cancel();
        await tab.close();
      } finally {
        await client.close();
        await server.shutdown();
      }
    },
  );

  test(
    'GrpcAgentClient.unix connects over unix:// socket and triggerReconnect re-attaches tabs',
    () async {
      final tmpDir = Directory.systemTemp.createTempSync('wren_client_unix_');
      final sockPath = '${tmpDir.path}/daemon.sock';
      final service = _MockDaemonService();
      final server = grpc.Server.create(services: [service]);
      await server.serve(
        address: InternetAddress(sockPath, type: InternetAddressType.unix),
        port: 0,
      );

      final client = GrpcAgentClient.unix(
        socketPath: sockPath,
        reconnectPolicy: const GrpcReconnectPolicy(
          initialDelay: Duration(milliseconds: 10),
          maxDelay: Duration(milliseconds: 20),
          jitterRatio: 0.0,
        ),
      );
      try {
        final tab = client.attachTab(ws: 'ws-u', tab: 'tab-u');
        final events = <AttachServerMessage>[];
        final sub = tab.events.listen(events.add);

        tab.sendUser('before wake');
        await _waitUntil(() => tab.lastSeenSeq == Int64(1));

        // Simulate Mac wake-from-sleep / forced reconnect.
        client.triggerReconnect();
        await _waitUntil(
          () =>
              client.connectionState == GrpcConnectionState.connected &&
              tab.attachCount == 2 &&
              service.receivedHellos.length == 2 &&
              events.where((e) => e.relayEvent.relayType == 'ready').length ==
                  2,
          reason: 'Expected unix client to reconnect, re-send AttachHello, and receive ready banner',
        );

        expect(service.receivedHellos, hasLength(2));
        expect(service.receivedHellos[1].hello.fromSeq, Int64(1));

        tab.sendUser('after wake');
        await _waitUntil(() => tab.lastSeenSeq == Int64(2));

        await sub.cancel();
        await tab.close();
      } finally {
        await client.close();
        await server.shutdown();
        tmpDir.deleteSync(recursive: true);
      }
    },
    skip: Platform.isWindows
        ? 'Dart InternetAddressType.unix is not supported on Windows'
        : null,
  );

  test(
    'dispose cancels active reconnect timer and closes all streams cleanly',
    () async {
      final client = GrpcAgentClient(
        transportFactory: () => throw const SocketException('unreachable'),
        reconnectPolicy: const GrpcReconnectPolicy(
          initialDelay: Duration(seconds: 30),
          maxDelay: Duration(seconds: 60),
          jitterRatio: 0.0,
        ),
      );

      final tab = client.attachTab(ws: 'ws-d', tab: 'tab-d');
      final done = Completer<void>();
      tab.events.listen(
        (_) {},
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
      );

      await _waitUntil(
        () => client.connectionState == GrpcConnectionState.reconnecting,
      );

      await client.dispose();
      await done.future.timeout(const Duration(seconds: 2));

      expect(client.isClosed, isTrue);
      expect(client.connectionState, GrpcConnectionState.closed);
      expect(client.openTabCount, 0);
      expect(tab.isClosed, isTrue);
      expect(
        () => client.attachTab(ws: 'ws-d', tab: 'tab-2'),
        throwsStateError,
      );
      await expectLater(client.version(), throwsStateError);
    },
  );

  // ---- #1418: Migration & Legacy Fallback Tests ----

  group('Issue #1418: gRPC migration with transparent legacy fallback', () {
    test('AgentCli and AgentWorkspaces route through GrpcAgentClient when daemon_grpc is advertised (zero CLI spawns)', () async {
      final wsDoc = const Workspace(
        id: 'ws-1',
        name: 'Alpha',
        updated: '2027-01-02T00:00:00Z',
        projects: [
          AgentProject(
            id: 'proj-1',
            name: 'App',
            path: '/code/app',
            tabs: [AgentTab(id: 'tab-1', name: 'main')],
          ),
        ],
      );
      final service = _MockDaemonService(
        features: const [
          'history',
          'tail',
          'bring',
          'backends',
          'switch_backend',
          'outbox',
          'daemon_grpc',
        ],
        workspacesJson: [
          WorkspaceDocument(
            id: wsDoc.id,
            updated: wsDoc.updated,
            jsonPayload: utf8.encode(wsDoc.encode()),
          ),
        ],
      );
      final server = grpc.Server.create(services: [service]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
      final port = server.port!;

      final cliCommands = <String>[];
      final grpcClient = GrpcAgentClient(
        transportFactory: () => _loopbackTransport(port),
      );
      final cli = AgentCli(
        (cmd) async {
          cliCommands.add(cmd);
          throw StateError('CLI should not be invoked when gRPC is active');
        },
        device: 'mac-pro',
        grpc: grpcClient,
      );
      final workspaces = AgentWorkspaces(cli);

      try {
        expect(await cli.supportsDaemonGrpc(), isTrue);
        expect(cli.usingGrpc, isTrue);
        expect(workspaces.usingGrpc, isTrue);
        expect(await cli.canBring(), isTrue);
        expect(await cli.supportsBackends(), isTrue);
        expect(await cli.supportsSwitchBackend(), isTrue);

        // AgentWorkspaces load + refreshBackends + ensureStarted + removeTab
        await workspaces.load();
        expect(workspaces.workspaces, hasLength(1));
        expect(workspaces.workspaces.single.name, 'Alpha');
        expect(workspaces.stateOf('ws-1', 'tab-1'), 'running');

        final backends = await workspaces.refreshBackends();
        expect(backends.single.id, 'claude');

        final session = await workspaces.ensureStarted('ws-1', 'tab-1');
        expect(session, 'sess-1');

        // Direct AgentCli RPCs: switchBackend, prompts, search, history, outbox
        final sw = await cli.switchBackend(
          ws: 'ws-1',
          tab: 'tab-1',
          targetBackend: 'agy',
        );
        expect(sw.switched, isTrue);
        expect(sw.toBackend, 'agy');

        expect(await cli.prompts('ws-1', 'tab-1'), ['first prompt', 'second']);

        final searchRes = await cli.search('hello', ws: 'ws-1');
        expect(searchRes.hits.single.snippet, 'hello');

        // AgentSearch routes over gRPC without calling open()
        var searchOpenCalls = 0;
        final agentSearch = AgentSearch(
          (_) async {
            searchOpenCalls += 1;
            throw StateError('Legacy search open should not be called');
          },
          cli: cli,
          debounce: Duration.zero,
        );
        agentSearch.query('hello');
        await _waitUntil(() => !agentSearch.state.searching);
        expect(agentSearch.state.hits.single.snippet, 'hello');
        expect(searchOpenCalls, 0);
        agentSearch.dispose();

        expect(await cli.pages.supported(), isTrue);
        final histPage = await cli.pages.open('sess-1');
        expect(histPage.lines, ['{"id":"m1"}']);
        final histPrompts = await cli.pages.prompts('sess-1');
        expect(histPrompts.single.text, 'hello history');
        final histChanges = await cli.pages.changes('sess-1');
        expect(histChanges, ['{"type":"change","file":"a.dart"}']);

        final listed = await cli.outboxList('ws-1', 'tab-1');
        expect(listed.single.id, 'ob-1');
        final added = await cli.outboxAdd('ws-1', 'tab-1', 'queued msg');
        expect(added?.text, 'queued msg');
        final edited = await cli.outboxEdit(
          'ws-1',
          'tab-1',
          'ob-2',
          'updated msg',
        );
        expect(edited?.text, 'updated msg');
        expect(await cli.outboxRemove('ws-1', 'tab-1', 'ob-2'), isTrue);

        await cli.stop('ws-1', 'tab-1');

        // Zero CLI exec processes were spawned across all operations!
        expect(cliCommands, isEmpty);
      } finally {
        workspaces.dispose();
        await grpcClient.close();
        await server.shutdown();
      }
    });

    test('AgentCli translates WorkspaceConflict and AgentCliException.busy over gRPC', () async {
      final service = _MockDaemonService(
        features: const ['daemon_grpc'],
        conflictOnPut: true,
        busyOnStop: true,
      );
      final server = grpc.Server.create(services: [service]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
      final grpcClient = GrpcAgentClient(
        transportFactory: () => _loopbackTransport(server.port!),
      );
      final cli = AgentCli(
        (_) async => throw StateError('CLI should not be called'),
        grpc: grpcClient,
      );
      try {
        await expectLater(
          cli.put(
            const Workspace(id: 'ws-1', name: 'Alpha'),
            ifUpdated: 'old',
          ),
          throwsA(
            isA<WorkspaceConflict>().having(
              (e) => e.updated,
              'updated',
              '2027-01-02T01:00:00Z',
            ),
          ),
        );
        await expectLater(
          cli.stop('ws-1', 'tab-1', ifIdle: true),
          throwsA(
            isA<AgentCliException>().having(
              (e) => e.code,
              'code',
              AgentCliException.busy,
            ),
          ),
        );
      } finally {
        await grpcClient.close();
        await server.shutdown();
      }
    });

    test('AgentCli and AgentWorkspaces fall back seamlessly to legacy CLI when daemon_grpc is absent or dial fails', () async {
      // Case 1: Daemon is reachable but does NOT advertise "daemon_grpc".
      final oldService = _MockDaemonService(
        features: const ['history', 'tail', 'backends'],
      );
      final server = grpc.Server.create(services: [oldService]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);

      final legacyCmds = <String>[];
      Future<String> fakeCliRun(String cmd) async {
        legacyCmds.add(cmd);
        if (cmd.contains('ws list')) {
          return jsonEncode({
            'workspaces': [
              const Workspace(
                id: 'ws-legacy',
                name: 'Legacy',
                updated: 't1',
                projects: [
                  AgentProject(
                    id: 'p1',
                    name: 'P',
                    path: '/p',
                    tabs: [AgentTab(id: 't1', name: 'main')],
                  ),
                ],
              ).toJson(),
            ],
            'prefs': const <String, Object?>{},
          });
        }
        if (cmd.contains(' list')) {
          return jsonEncode({
            'agents': [
              {'ws': 'ws-legacy', 'tab': 't1', 'state': 'sleeping'},
            ],
          });
        }
        if (cmd.contains(' version')) {
          return jsonEncode({
            'features': ['history', 'tail'],
          });
        }
        return '{}';
      }

      final oldClient = GrpcAgentClient(
        transportFactory: () => _loopbackTransport(server.port!),
      );
      final cliOld = AgentCli(fakeCliRun, grpc: oldClient);
      final wsOld = AgentWorkspaces(cliOld);

      try {
        expect(await cliOld.supportsDaemonGrpc(), isFalse);
        expect(cliOld.usingGrpc, isFalse);
        await wsOld.load();
        expect(wsOld.workspaces.single.id, 'ws-legacy');
        expect(wsOld.stateOf('ws-legacy', 't1'), 'sleeping');
        expect(legacyCmds, isNotEmpty);
      } finally {
        wsOld.dispose();
        await oldClient.close();
        await server.shutdown();
      }

      // Case 2: gRPC dial fails completely (e.g., daemon.sock not running).
      legacyCmds.clear();
      final unreachableClient = GrpcAgentClient(
        transportFactory: () => throw const SocketException('no daemon.sock'),
      );
      final cliUnreachable = AgentCli(fakeCliRun, grpc: unreachableClient);
      final wsUnreachable = AgentWorkspaces(cliUnreachable);
      try {
        await wsUnreachable.load();
        expect(cliUnreachable.usingGrpc, isFalse);
        expect(wsUnreachable.workspaces.single.id, 'ws-legacy');
        expect(legacyCmds.any((c) => c.contains('ws list')), isTrue);
        expect(legacyCmds.any((c) => c.contains(' list')), isTrue);
      } finally {
        wsUnreachable.dispose();
        await unreachableClient.close();
      }
    });

    test('AgentChat attaches via GrpcAgentClient when daemon_grpc is advertised: streaming, permissions, backend switch, outbox, and seq dedup', () async {
      final service = _MockDaemonService(
        features: const [
          'history',
          'tail',
          'backends',
          'switch_backend',
          'outbox',
          'daemon_grpc',
        ],
        replayOverlapByTab: {
          'ws-c/tab-c': [
            // Seq 0 banners: attached + backend_info + outbox
            AttachServerMessage(
              seq: Int64.ZERO,
              relayEvent: RelayEvent(
                relayType: 'attached',
                detailJson: utf8.encode(
                  jsonEncode({
                    'relay': 'attached',
                    'switch_backend': true,
                    'outbox': true,
                  }),
                ),
              ),
            ),
            AttachServerMessage(
              seq: Int64.ZERO,
              relayEvent: RelayEvent(
                relayType: 'backend_info',
                backend: 'claude',
                detailJson: utf8.encode(
                  jsonEncode({
                    'relay': 'backend_info',
                    'backend': 'claude',
                    'modes': ['default', 'acceptEdits', 'plan'],
                    'supports_bypass': true,
                    'supports_ultracode': true,
                    'supports_effort': true,
                  }),
                ),
              ),
            ),
            AttachServerMessage(
              seq: Int64.ZERO,
              relayEvent: RelayEvent(
                relayType: 'outbox',
                detailJson: utf8.encode(
                  jsonEncode({
                    'relay': 'outbox',
                    'items': [
                      {
                        'id': 'ob-1',
                        'text': 'queued prompt',
                        'created_at': 1700000000000,
                        'by': 'mac',
                      },
                    ],
                  }),
                ),
              ),
            ),
            // Duplicate seq 1 (should be deduplicated since lastSeq == 1)
            AttachServerMessage(
              seq: Int64(1),
              rawJson: utf8.encode(
                jsonEncode({
                  'type': 'assistant',
                  'message': {
                    'id': 'dup-msg',
                    'role': 'assistant',
                    'content': [
                      {'type': 'text', 'text': 'DUPLICATE SHOULD BE DROPPED'},
                    ],
                  },
                }),
              ),
            ),
          ],
        },
        postHelloEventsByTab: {
          'ws-c/tab-c': [
            // Fresh seq 2: assistant message
            AttachServerMessage(
              seq: Int64(2),
              rawJson: utf8.encode(
                jsonEncode({
                  'type': 'assistant',
                  'message': {
                    'id': 'msg-2',
                    'role': 'assistant',
                    'content': [
                      {'type': 'text', 'text': 'Hello over gRPC!'},
                    ],
                  },
                }),
              ),
            ),
            // Fresh seq 3: permission request
            AttachServerMessage(
              seq: Int64(3),
              rawJson: utf8.encode(
                jsonEncode({
                  'type': 'control_request',
                  'request_id': 'perm-1',
                  'request': {
                    'subtype': 'can_use_tool',
                    'tool_name': 'Bash',
                    'input': {'command': 'ls'},
                  },
                }),
              ),
            ),
            // Live banner
            AttachServerMessage(
              seq: Int64.ZERO,
              relayEvent: RelayEvent(
                relayType: 'live',
                detailJson: utf8.encode('{"relay":"live"}'),
              ),
            ),
          ],
        },
      );
      final server = grpc.Server.create(services: [service]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);

      final grpcClient = GrpcAgentClient(
        transportFactory: () => _loopbackTransport(server.port!),
      );
      final cli = AgentCli(
        (_) async => throw StateError('CLI should not be called'),
        grpc: grpcClient,
      );
      var legacyOpenCalls = 0;
      final chat = AgentChat(
        open: (_) async {
          legacyOpenCalls += 1;
          throw StateError('Legacy attach open should not be called');
        },
        ws: 'ws-c',
        tab: 'tab-c',
        device: 'mac',
        cli: cli,
        lastSeq: 1,
      );

      try {
        await chat.connect();
        await _waitUntil(
          () => chat.link == AgentLink.live && chat.caughtUp,
          reason: 'Expected gRPC AgentChat to reach live state',
        );

        expect(chat.usingGrpc, isTrue);
        expect(legacyOpenCalls, 0);
        expect(chat.lastSeq, 3);
        expect(chat.supportsSwitchBackend, isTrue);
        expect(chat.supportsOutbox, isTrue);
        expect(chat.outbox.single.text, 'queued prompt');

        // Duplicate seq 1 was dropped; seq 2 assistant text arrived.
        final saidTexts = chat.entries
            .whereType<ChatSaid>()
            .map((e) => e.text)
            .toList();
        expect(saidTexts, contains('Hello over gRPC!'));
        expect(saidTexts, isNot(contains('DUPLICATE SHOULD BE DROPPED')));

        // Permission prompt arrived and can be answered over gRPC.
        final perm = chat.entries.whereType<ChatPermissionRequest>().single;
        expect(perm.requestId, 'perm-1');
        expect(chat.allow(perm), isTrue);

        // Outbox mutation + backend switch over gRPC.
        expect(chat.addOutbox('another queued item'), isTrue);
        await chat.switchBackend('agy');
        expect(chat.switchingBackend, isTrue);

        await _waitUntil(
          () => (service.receivedRawJsonByTab['ws-c/tab-c']?.length ?? 0) >= 3,
          reason: 'Expected permission, outbox, and switch frames on server',
        );
        final sent = service.receivedRawJsonByTab['ws-c/tab-c']!
            .map((s) => jsonDecode(s) as Map<String, dynamic>)
            .toList();
        expect(sent.any((m) => m['type'] == 'control_response'), isTrue);
        expect(sent.any((m) => m['type'] == 'jeansh_outbox_add'), isTrue);
        expect(
          sent.any(
            (m) =>
                m['type'] == 'jeansh_switch_backend' && m['backend'] == 'agy',
          ),
          isTrue,
        );
      } finally {
        chat.dispose();
        await grpcClient.close();
        await server.shutdown();
      }
    });

    test('AgentChat falls back seamlessly to legacy attach when daemon_grpc is absent or dial fails', () async {
      final unreachable = GrpcAgentClient(
        transportFactory: () => throw const SocketException('daemon offline'),
      );
      final out = StreamController<Uint8List>();
      final openedCommands = <String>[];
      final CommandChannel legacyChannel = (
        output: out.stream,
        write: (_) {},
        close: () {},
      );
      final chat = AgentChat(
        open: (cmd) async {
          openedCommands.add(cmd);
          return legacyChannel;
        },
        ws: 'ws-leg',
        tab: 'tab-leg',
        device: 'mac',
        grpc: unreachable,
      );

      try {
        await chat.connect();
        expect(chat.usingGrpc, isFalse);
        expect(openedCommands, hasLength(1));
        expect(openedCommands.single, contains('attach'));

        out.add(
          utf8.encode(
            '{"seq":0,"ev":{"relay":"attached"}}\n'
            '{"seq":0,"ev":{"relay":"live"}}\n',
          ),
        );
        await _waitUntil(() => chat.link == AgentLink.live && chat.caughtUp);
        expect(chat.link, AgentLink.live);
      } finally {
        chat.dispose();
        await out.close();
        await unreachable.close();
      }
    });

    test('AdeDatabases / DbBridge routes over gRPC DbBridge stream and falls back cleanly when unimplemented or unavailable', () async {
      SharedPreferences.setMockInitialValues({});
      const host = HostProfile(
        id: 'h1',
        label: 'dev',
        host: '127.0.0.1',
        username: 'me',
      );

      // Case 1: Daemon advertises daemon_grpc and implements DbBridge.
      final service = _MockDaemonService(
        features: const ['daemon_grpc'],
        dbBridgeEnabled: true,
      );
      final server = grpc.Server.create(services: [service]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
      final grpcClient = GrpcAgentClient(
        transportFactory: () => _loopbackTransport(server.port!),
      );
      final cli = AgentCli(
        (_) async => throw StateError('CLI should not be called'),
        grpc: grpcClient,
      );
      var legacyOpenCalls = 0;
      final dbs = AdeDatabases(
        host: host,
        open: (_) async {
          legacyOpenCalls += 1;
          throw StateError('Legacy db-bridge open should not be called');
        },
        cli: cli,
        secrets: InMemorySecretStore(),
        label: 'mac',
        connected: () => true,
        dial: (_) => throw UnimplementedError(),
        confirm: (_, _) async => true,
      );

      try {
        await dbs.start();
        await _waitUntil(
          () => dbs.bridge?.welcomed == true,
          reason: 'Expected DbBridge welcome over gRPC',
        );
        expect(dbs.usingGrpc, isTrue);
        expect(legacyOpenCalls, 0);
        expect(service.receivedDbFrames.any((f) => f.type == 'hello'), isTrue);
      } finally {
        dbs.dispose();
        await grpcClient.close();
        await server.shutdown();
      }

      // Case 2: Daemon advertises daemon_grpc, but DbBridge returns UNIMPLEMENTED -> fallback to legacy channel.
      final noBridgeService = _MockDaemonService(
        features: const ['daemon_grpc'],
        dbBridgeEnabled: false,
      );
      final server2 = grpc.Server.create(services: [noBridgeService]);
      await server2.serve(address: InternetAddress.loopbackIPv4, port: 0);
      final grpcClient2 = GrpcAgentClient(
        transportFactory: () => _loopbackTransport(server2.port!),
      );
      final cli2 = AgentCli((_) async => '{}', grpc: grpcClient2);
      final legacyOut = StreamController<Uint8List>();
      final legacyCommands = <String>[];
      final CommandChannel legacyCh = (
        output: legacyOut.stream,
        write: (bytes) {
          final line = utf8.decode(bytes).trim();
          if (line.contains('"t":"hello"')) {
            legacyOut.add(utf8.encode('{"t":"welcome","v":1}\n'));
          }
        },
        close: () {},
      );
      final dbs2 = AdeDatabases(
        host: host,
        open: (cmd) async {
          legacyCommands.add(cmd);
          return legacyCh;
        },
        cli: cli2,
        secrets: InMemorySecretStore(),
        label: 'mac',
        connected: () => true,
        dial: (_) => throw UnimplementedError(),
        confirm: (_, _) async => true,
      );

      try {
        await dbs2.start();
        await _waitUntil(
          () => dbs2.bridge?.welcomed == true,
          reason: 'Expected fallback to legacy db-bridge on UNIMPLEMENTED',
        );
        expect(dbs2.usingGrpc, isFalse);
        expect(legacyCommands.single, endsWith(" db-bridge --label 'mac'"));
      } finally {
        dbs2.dispose();
        await legacyOut.close();
        await grpcClient2.close();
        await server2.shutdown();
      }
    });
  });

  group(
    'Issue #1422: 15-tab stability and mid-session daemon restart stress',
    () {
      test('15 concurrent tabs survive mid-session daemon restart with zero lost or duplicated turns and bounded memory', () async {
        const tabCount = 15;
        const preRestartTurns = 5;
        const postRestartTurns = 4;

        final tabKeys = List<String>.generate(
          tabCount,
          (i) => 'ws-${i % 3}/tab-$i',
        );

        final service1 = _MockDaemonService(
          versionString: '2.2.0-gen1',
          features: const [
            'history',
            'tail',
            'backends',
            'outbox',
            'daemon_grpc',
          ],
        );
        final server1 = grpc.Server.create(services: [service1]);
        await server1.serve(address: InternetAddress.loopbackIPv4, port: 0);

        // Server #2 replays overlapping seq 4..5 and delivers fresh seq 6 for
        // each of the 15 tabs right on AttachHello.
        final replayOverlap = <String, List<AttachServerMessage>>{
          for (final key in tabKeys)
            key: [
              AttachServerMessage(
                seq: Int64(4),
                rawJson: utf8.encode('{"tab":"$key","turn":4,"dup":true}'),
              ),
              AttachServerMessage(
                seq: Int64(5),
                rawJson: utf8.encode('{"tab":"$key","turn":5,"dup":true}'),
              ),
            ],
        };
        final postHello = <String, List<AttachServerMessage>>{
          for (final key in tabKeys)
            key: [
              AttachServerMessage(
                seq: Int64(6),
                rawJson: utf8.encode('{"tab":"$key","turn":6}'),
              ),
            ],
        };
        final service2 = _MockDaemonService(
          versionString: '2.2.0-gen2',
          features: const [
            'history',
            'tail',
            'backends',
            'outbox',
            'daemon_grpc',
          ],
          replayOverlapByTab: replayOverlap,
          postHelloEventsByTab: postHello,
        );
        grpc.Server? server2;

        int? activePort = server1.port!;
        var factoryCalls = 0;
        final openedSockets = <Socket>[];

        final client = GrpcAgentClient(
          transportFactory: () {
            factoryCalls += 1;
            final targetPort = activePort;
            if (targetPort == null) {
              throw const SocketException('daemon restarting');
            }
            return _droppableLoopbackTransport(targetPort, openedSockets);
          },
          reconnectPolicy: const GrpcReconnectPolicy(
            initialDelay: Duration(milliseconds: 10),
            maxDelay: Duration(milliseconds: 25),
            jitterRatio: 0.0,
          ),
        );

        final tabs = <GrpcTabStream>[];
        final subs = <StreamSubscription<AttachServerMessage>>[];
        final seqEventsByTab = <List<AttachServerMessage>>[];
        final readyCountByTab = List<int>.filled(tabCount, 0);

        try {
          await client.connect();
          expect(client.connectionState, GrpcConnectionState.connected);
          expect(factoryCalls, 1);

          final baselineRss = ProcessInfo.currentRss;

          for (var i = 0; i < tabCount; i++) {
            final ws = 'ws-${i % 3}';
            final tabId = 'tab-$i';
            final tab = client.attachTab(
              ws: ws,
              tab: tabId,
              deviceLabel: 'mac',
            );
            final events = <AttachServerMessage>[];
            final idx = i;
            tabs.add(tab);
            seqEventsByTab.add(events);
            subs.add(
              tab.events.listen((msg) {
                if (msg.relayEvent.relayType == 'ready') {
                  readyCountByTab[idx] += 1;
                }
                if (msg.seq > Int64.ZERO) {
                  events.add(msg);
                }
              }),
            );
          }
          expect(client.openTabCount, tabCount);

          // Wait until all 15 tabs finish initial attach before sending turns.
          await _waitUntil(
            () =>
                service1.receivedHellos.length == tabCount &&
                readyCountByTab.every((c) => c == 1),
            reason: 'Expected all 15 tabs to complete initial Attach',
          );

          // Send 5 turns across all 15 tabs concurrently (75 total turns).
          for (var t = 1; t <= preRestartTurns; t++) {
            for (var i = 0; i < tabCount; i++) {
              tabs[i].sendRawJson(
                utf8.encode('{"tab":"${tabKeys[i]}","turn":$t}'),
              );
            }
          }

          await _waitUntil(
            () => tabs.every((t) => t.lastSeenSeq == Int64(preRestartTurns)),
            reason: 'Expected all 15 tabs to receive pre-restart turns 1..5',
          );
          expect(factoryCalls, 1);

          // Trigger mid-session daemon restart: force-drop sockets & shut down server1.
          activePort = null;
          for (final socket in List<Socket>.of(openedSockets)) {
            socket.destroy();
          }

          await _waitUntil(
            () => client.connectionState == GrpcConnectionState.reconnecting,
            reason: 'Expected client to enter reconnecting state',
          );
          unawaited(server1.shutdown());

          // Queue a turn on every one of the 15 tabs while daemon is down.
          for (var i = 0; i < tabCount; i++) {
            tabs[i].sendRawJson(
              utf8.encode('{"tab":"${tabKeys[i]}","turn":7,"queued":true}'),
            );
          }

          // Start restarted daemon server2.
          server2 = grpc.Server.create(services: [service2]);
          await server2.serve(address: InternetAddress.loopbackIPv4, port: 0);
          activePort = server2.port!;

          // Wait deterministically for all 15 tabs to reconnect, send AttachHello,
          // receive ready + fresh post-hello turn 6 + queued turn 7.
          await _waitUntil(
            () =>
                client.connectionState == GrpcConnectionState.connected &&
                tabs.every((t) => t.attachCount == 2) &&
                service2.receivedHellos.length == tabCount &&
                readyCountByTab.every((c) => c == 2) &&
                tabs.every((t) => t.lastSeenSeq == Int64(7)),
            timeout: const Duration(seconds: 10),
            reason: 'Expected all 15 tabs to recover and flush queued turn',
          );

          // Send remaining post-restart turns (8..10) on all 15 tabs.
          for (var t = 8; t < 8 + postRestartTurns - 1; t++) {
            for (var i = 0; i < tabCount; i++) {
              tabs[i].sendRawJson(
                utf8.encode('{"tab":"${tabKeys[i]}","turn":$t}'),
              );
            }
          }

          const totalExpectedTurns = 10;
          await _waitUntil(
            () => seqEventsByTab.every((e) => e.length == totalExpectedTurns),
            timeout: const Duration(seconds: 10),
            reason: 'Expected all 15 tabs to reach 10 total turns',
          );

          // Verify zero lost/duplicated turns across all 15 tabs.
          final helloByKey = {
            for (final rec in service2.receivedHellos)
              '${rec.hello.ws}/${rec.hello.tab}': rec.hello,
          };
          expect(helloByKey.keys.toSet(), tabKeys.toSet());

          for (var i = 0; i < tabCount; i++) {
            final key = tabKeys[i];
            expect(helloByKey[key]?.fromSeq, Int64(preRestartTurns));

            final events = seqEventsByTab[i];
            expect(
              events.map((e) => e.seq.toInt()).toList(),
              [1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
              reason:
                  'Strict monotonic seq without gaps or duplicates for $key',
            );
            final decoded = [
              for (final e in events)
                jsonDecode(utf8.decode(e.rawJson)) as Map<String, dynamic>,
            ];
            expect(decoded.map((m) => m['turn']).toList(), [
              1,
              2,
              3,
              4,
              5,
              6,
              7,
              8,
              9,
              10,
            ], reason: 'Exact turn sequence for $key');
            expect(
              decoded.any((m) => m['dup'] == true),
              isFalse,
              reason: 'Overlapping replay must be deduplicated for $key',
            );
            expect(decoded[6]['queued'], isTrue);
            expect(tabs[i].lastSeenSeq, Int64(totalExpectedTurns));
          }

          // Verify memory remains bounded across 15 concurrent tabs + restart.
          final rssDeltaBytes = ProcessInfo.currentRss - baselineRss;
          expect(
            rssDeltaBytes,
            lessThan(64 * 1024 * 1024),
            reason:
                'RSS growth across 15-tab attach & restart should stay bounded',
          );

          for (final sub in subs) {
            await sub.cancel();
          }
          for (final tab in tabs) {
            await tab.close();
          }
          expect(client.openTabCount, 0);
        } finally {
          for (final sub in subs) {
            await sub.cancel();
          }
          await client.close();
          await server2?.shutdown();
        }
      });
    },
  );
}
