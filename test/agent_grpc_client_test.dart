import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' as grpc;
import 'package:sshbox/src/agent/agent_grpc_client.dart';
import 'package:sshbox/src/agent/grpc_transport.dart';
import 'package:sshbox/src/agent/proto/wren_agent.pbgrpc.dart';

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
    this.replayOverlapByTab = const {},
    this.postHelloEventsByTab = const {},
    this.failNotFoundOnSearch = false,
  });

  final String versionString;

  /// Optional overlapping/replayed sequenced events emitted right after
  /// [AttachHello] for a given `"ws/tab"` key (used to test client-side
  /// deduplication of `seq <= lastSeenSeq`).
  final Map<String, List<AttachServerMessage>> replayOverlapByTab;

  /// Optional fresh sequenced events emitted after [replayOverlapByTab] for a
  /// given `"ws/tab"` key.
  final Map<String, List<AttachServerMessage>> postHelloEventsByTab;

  final bool failNotFoundOnSearch;

  final List<_RecordedHello> receivedHellos = <_RecordedHello>[];
  final Map<String, List<String>> receivedRawJsonByTab =
      <String, List<String>>{};
  final Map<String, Int64> _seqByTab = <String, Int64>{};

  @override
  Future<VersionResponse> version(
    grpc.ServiceCall call,
    VersionRequest request,
  ) async {
    return VersionResponse(
      protocol: 1,
      version: versionString,
      features: const ['history', 'tail', 'backends', 'outbox'],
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
    return GetHistoryResponse(
      session: request.session.isEmpty ? 'sess-1' : request.session,
      generation: Int64(1),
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
  ) => throw const grpc.GrpcError.unimplemented();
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
      await server1.shutdown();

      await _waitUntil(
        () => client.connectionState == GrpcConnectionState.reconnecting,
        reason: 'Expected client to transition to reconnecting after drop',
      );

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
              tab.attachCount == 2,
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
}
