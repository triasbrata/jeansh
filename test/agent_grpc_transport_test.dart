import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart' show SSHChannelOpenError;
import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' as grpc;
import 'package:sshbox/src/agent/grpc_transport.dart';
import 'package:sshbox/src/agent/proto/wren_agent.pbgrpc.dart';

class _TestDartDaemonService extends AgentDaemonServiceBase {
  @override
  Future<VersionResponse> version(
    grpc.ServiceCall call,
    VersionRequest request,
  ) async {
    return VersionResponse(
      protocol: 1,
      version: '2.0.0',
      pre: 'rc.1',
      features: const ['history', 'tail', 'backends'],
    );
  }

  @override
  Stream<AttachServerMessage> attach(
    grpc.ServiceCall call,
    Stream<AttachClientMessage> request,
  ) async* {
    var seq = Int64.ZERO;
    await for (final msg in request) {
      final nowMs = Int64(DateTime.now().millisecondsSinceEpoch);
      switch (msg.whichPayload()) {
        case AttachClientMessage_Payload.hello:
          yield AttachServerMessage(
            seq: Int64.ZERO,
            timestampMs: nowMs,
            relayEvent: RelayEvent(
              relayType: 'ready',
              reason: '${msg.hello.ws}/${msg.hello.tab}',
            ),
          );
        case AttachClientMessage_Payload.ping:
          yield AttachServerMessage(
            seq: Int64.ZERO,
            timestampMs: nowMs,
            pong: AttachPong(timestampMs: msg.ping.timestampMs),
          );
        case AttachClientMessage_Payload.rawJson:
          seq += 1;
          yield AttachServerMessage(
            seq: seq,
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
        case AttachClientMessage_Payload.notSet:
          break;
      }
    }
  }

  @override
  Future<ListBackendsResponse> listBackends(
    grpc.ServiceCall call,
    ListBackendsRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<WorkspacesPayload> getWorkspaces(
    grpc.ServiceCall call,
    GetWorkspacesRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<PutWorkspacesResponse> putWorkspaces(
    grpc.ServiceCall call,
    WorkspacesPayload request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<ListTabsResponse> listTabs(
    grpc.ServiceCall call,
    ListTabsRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<StartTabResponse> startTab(
    grpc.ServiceCall call,
    StartTabRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<StopTabResponse> stopTab(
    grpc.ServiceCall call,
    StopTabRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<SwitchBackendResponse> switchBackend(
    grpc.ServiceCall call,
    SwitchBackendRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<GetHistoryResponse> getHistory(
    grpc.ServiceCall call,
    GetHistoryRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<SearchResponse> search(grpc.ServiceCall call, SearchRequest request) =>
      throw grpc.GrpcError.unimplemented();

  @override
  Future<ListPromptsResponse> listPrompts(
    grpc.ServiceCall call,
    ListPromptsRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<OutboxListResponse> outboxList(
    grpc.ServiceCall call,
    OutboxListRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<OutboxAddResponse> outboxAdd(
    grpc.ServiceCall call,
    OutboxAddRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<OutboxEditResponse> outboxEdit(
    grpc.ServiceCall call,
    OutboxEditRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Future<OutboxRemoveResponse> outboxRemove(
    grpc.ServiceCall call,
    OutboxRemoveRequest request,
  ) => throw grpc.GrpcError.unimplemented();

  @override
  Stream<DbBridgeFrame> dbBridge(
    grpc.ServiceCall call,
    Stream<DbBridgeFrame> request,
  ) => throw grpc.GrpcError.unimplemented();
}

Future<bool> _hasGoToolchain() async {
  try {
    final result = await Process.run('go', const ['version']);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}

class _FakeSshChannelOpener implements SshGrpcChannelOpener {
  _FakeSshChannelOpener({
    required this.onDirectStreamLocal,
    required this.onExecBridge,
  });

  final Future<GrpcByteStream> Function(String remoteSocketPath)
  onDirectStreamLocal;
  final Future<GrpcByteStream> Function(String command) onExecBridge;

  final List<String> directPaths = <String>[];
  final List<String> execCommands = <String>[];

  @override
  Future<GrpcByteStream> openDirectStreamLocal(String remoteSocketPath) {
    directPaths.add(remoteSocketPath);
    return onDirectStreamLocal(remoteSocketPath);
  }

  @override
  Future<GrpcByteStream> openExecBridge(String command) {
    execCommands.add(command);
    return onExecBridge(command);
  }
}

GrpcByteStream _socketByteStream(Socket socket) {
  return GrpcByteStream(
    incoming: socket,
    outgoing: socket,
    done: socket.done,
    close: () async {
      socket.destroy();
    },
  );
}

Future<GrpcByteStream> _processBridgeByteStream(
  String executable,
  List<String> args, {
  String? workingDirectory,
}) async {
  final proc = await Process.start(
    executable,
    args,
    workingDirectory: workingDirectory,
  );
  final stderrSub = proc.stderr.listen((_) {});
  return GrpcByteStream(
    incoming: proc.stdout,
    outgoing: proc.stdin,
    done: proc.exitCode.then<void>((_) => stderrSub.cancel()),
    close: () async {
      await proc.stdin.close().catchError((_) {});
      proc.kill();
      await proc.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () => -1,
      );
      await stderrSub.cancel();
    },
  );
}

Future<void> _verifyVersionAndAttach(
  SshGrpcTransport transport, {
  required String ws,
  required String tab,
  required String expectedFeature,
}) async {
  final ver = await transport.version();
  expect(ver.protocol, 1);
  expect(ver.version, isNotEmpty);
  expect(ver.features, contains(expectedFeature));

  final session = transport.attach();
  final received = <AttachServerMessage>[];
  final done = Completer<void>();
  session.messages.listen(
    received.add,
    onDone: () {
      if (!done.isCompleted) done.complete();
    },
    onError: (Object e, StackTrace st) {
      if (!done.isCompleted) done.completeError(e, st);
    },
  );

  session.sendHello(ws: ws, tab: tab, deviceLabel: 'ssh-test');
  session.sendPing(Int64(1700000001234));
  session.sendRawJson(utf8.encode('{"type":"user","text":"alpha"}'));
  session.sendRawJson(utf8.encode('{"type":"user","text":"beta"}'));
  session.sendControl(
    AttachControl(requestId: 'ctrl-ssh', subtype: 'interrupt'),
  );
  await session.closeSend();
  await done.future.timeout(const Duration(seconds: 10));

  expect(received, hasLength(5));
  expect(received[0].relayEvent.relayType, 'ready');
  expect(received[0].relayEvent.reason, '$ws/$tab');
  expect(received[1].pong.timestampMs, Int64(1700000001234));
  expect(received[2].seq, Int64(1));
  expect(utf8.decode(received[2].rawJson), '{"type":"user","text":"alpha"}');
  expect(received[3].seq, Int64(2));
  expect(utf8.decode(received[3].rawJson), '{"type":"user","text":"beta"}');
  expect(received[4].relayEvent.relayType, 'control_ack');
  expect(received[4].relayEvent.requestId, 'ctrl-ssh');
  expect(received[4].relayEvent.reason, 'interrupt');
}

void main() {
  test('defaultDaemonSocketPath resolves state/jeansh/daemon.sock', () {
    final path = defaultDaemonSocketPath(
      environment: const {
        'HOME': '/Users/tester',
        'LOCALAPPDATA': r'C:\Users\tester\AppData\Local',
        'USERPROFILE': r'C:\Users\tester',
      },
    );
    if (Platform.isWindows) {
      expect(path, r'C:\Users\tester\AppData\Local\jeansh\state\daemon.sock');
    } else {
      expect(path, '/Users/tester/.local/state/jeansh/daemon.sock');
    }
  });

  test(
    'UnixGrpcTransport round-trips Version and Attach against Dart unix:// gRPC server',
    () async {
      final tmpDir = Directory.systemTemp.createTempSync('wren_dart_grpc_');
      final sockPath = '${tmpDir.path}/daemon.sock';
      final server = grpc.Server.create(services: [_TestDartDaemonService()]);
      await server.serve(
        address: InternetAddress(sockPath, type: InternetAddressType.unix),
        port: 0,
      );

      final transport = UnixGrpcTransport(socketPath: sockPath);
      try {
        final version = await transport.version();
        expect(version.protocol, 1);
        expect(version.version, '2.0.0');
        expect(version.pre, 'rc.1');
        expect(version.features, containsAll(['history', 'tail', 'backends']));

        final session = transport.attach();
        final received = <AttachServerMessage>[];
        final done = Completer<void>();
        session.messages.listen(
          received.add,
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          onError: (Object e, StackTrace st) {
            if (!done.isCompleted) done.completeError(e, st);
          },
        );

        session.sendHello(ws: 'ws-a', tab: 'tab-1', deviceLabel: 'dart-test');
        session.sendPing(Int64(1700000000456));
        session.sendRawJson(utf8.encode('{"type":"user","text":"hi"}'));
        session.sendControl(
          AttachControl(requestId: 'req-7', subtype: 'interrupt'),
        );
        await session.closeSend();
        await done.future.timeout(const Duration(seconds: 5));

        expect(received, hasLength(4));
        expect(received[0].relayEvent.relayType, 'ready');
        expect(received[0].relayEvent.reason, 'ws-a/tab-1');
        expect(received[1].pong.timestampMs, Int64(1700000000456));
        expect(received[2].seq, Int64(1));
        expect(utf8.decode(received[2].rawJson), '{"type":"user","text":"hi"}');
        expect(received[3].relayEvent.relayType, 'control_ack');
        expect(received[3].relayEvent.requestId, 'req-7');
        expect(received[3].relayEvent.reason, 'interrupt');
      } finally {
        await transport.close();
        await server.shutdown();
        tmpDir.deleteSync(recursive: true);
      }
    },
    skip: Platform.isWindows
        ? 'Dart InternetAddressType.unix is not supported on Windows'
        : null,
  );

  test(
    'UnixGrpcTransport round-trips Version and Attach against real Go unix:// server',
    () async {
      if (!await _hasGoToolchain()) {
        markTestSkipped('go toolchain not installed on PATH');
        return;
      }

      final tmpDir = Directory.systemTemp.createTempSync('wren_go_grpc_');
      final sockPath = '${tmpDir.path}/daemon.sock';
      final proc = await Process.start(
        'go',
        const [
          'test',
          '-v',
          '-count=1',
          '-run',
          '^TestUnixGRPCDaemonHelper\$',
          '.',
        ],
        workingDirectory: '${Directory.current.path}/agent',
        environment: {
          ...Platform.environment,
          'WREN_GRPC_TEST_SOCKET': sockPath,
        },
      );

      final ready = Completer<void>();
      final stderrBuf = StringBuffer();
      final stdoutSub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (line.startsWith('READY ') && !ready.isCompleted) {
              ready.complete();
            }
          });
      final stderrSub = proc.stderr
          .transform(utf8.decoder)
          .listen(stderrBuf.write);

      final transport = UnixGrpcTransport(socketPath: sockPath);
      try {
        await ready.future.timeout(
          const Duration(seconds: 90),
          onTimeout: () => throw TimeoutException(
            'Go Unix gRPC server did not become ready. stderr: $stderrBuf',
          ),
        );

        // 1. Unary Version RPC
        final ver = await transport.version();
        expect(ver.protocol, 1);
        expect(ver.version, isNotEmpty);
        expect(ver.features, contains('backends'));

        // 2. Full-duplex bidirectional Attach stream
        final session = transport.attach();
        final received = <AttachServerMessage>[];
        final done = Completer<void>();
        session.messages.listen(
          received.add,
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          onError: (Object e, StackTrace st) {
            if (!done.isCompleted) done.completeError(e, st);
          },
        );

        session.sendHello(ws: 'ws-e2e', tab: 'tab-9', deviceLabel: 'flutter');
        session.sendPing(Int64(1700000000999));
        session.sendRawJson(utf8.encode('{"type":"user","text":"one"}'));
        session.sendRawJson(utf8.encode('{"type":"user","text":"two"}'));
        session.sendControl(
          AttachControl(
            requestId: 'ctrl-1',
            subtype: 'set_model',
            model: 'sonnet',
          ),
        );
        await session.closeSend();
        await done.future.timeout(const Duration(seconds: 10));

        expect(received, hasLength(5));
        expect(received[0].relayEvent.relayType, 'ready');
        expect(received[0].relayEvent.reason, 'ws-e2e/tab-9');
        expect(received[1].pong.timestampMs, Int64(1700000000999));
        expect(received[2].seq, Int64(1));
        expect(
          utf8.decode(received[2].rawJson),
          '{"type":"user","text":"one"}',
        );
        expect(received[3].seq, Int64(2));
        expect(
          utf8.decode(received[3].rawJson),
          '{"type":"user","text":"two"}',
        );
        expect(received[4].relayEvent.relayType, 'control_ack');
        expect(received[4].relayEvent.requestId, 'ctrl-1');
        expect(received[4].relayEvent.reason, 'set_model');
      } finally {
        await transport.close();
        File('$sockPath.stop').writeAsStringSync('stop');
        final exitCode = await proc.exitCode.timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            proc.kill();
            return -1;
          },
        );
        await stdoutSub.cancel();
        await stderrSub.cancel();
        tmpDir.deleteSync(recursive: true);
        expect(exitCode, 0, reason: 'Go helper failed: $stderrBuf');
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip: Platform.isWindows
        ? 'Dart InternetAddressType.unix is not supported on Windows'
        : null,
  );

  test('buildBridgeCommand formats default and custom socket paths', () {
    expect(
      buildBridgeCommand(),
      r'"$HOME/.local/share/jeansh/jeansh-agent" bridge',
    );
    expect(
      buildBridgeCommand(remoteSocketPath: defaultRemoteDaemonSocketPath),
      r'"$HOME/.local/share/jeansh/jeansh-agent" bridge',
    );
    expect(
      buildBridgeCommand(
        agentBinary: '/usr/local/bin/jeansh-agent',
        remoteSocketPath: "/tmp/it's/daemon.sock",
      ),
      r"/usr/local/bin/jeansh-agent bridge --sock '/tmp/it'\''s/daemon.sock'",
    );
  });

  test(
    'SshGrpcTransport uses direct-streamlocal primary path against Dart server',
    () async {
      final server = grpc.Server.create(services: [_TestDartDaemonService()]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
      final port = server.port!;

      final opener = _FakeSshChannelOpener(
        onDirectStreamLocal: (path) async {
          final socket = await Socket.connect(
            InternetAddress.loopbackIPv4,
            port,
          );
          return _socketByteStream(socket);
        },
        onExecBridge: (_) => throw StateError('exec bridge should not run'),
      );

      final transport = SshGrpcTransport(
        opener: opener,
        remoteSocketPath: '/remote/state/daemon.sock',
      );
      try {
        await _verifyVersionAndAttach(
          transport,
          ws: 'ws-direct',
          tab: 'tab-1',
          expectedFeature: 'backends',
        );
        expect(transport.activeMode, SshGrpcTransportMode.directStreamLocal);
        expect(transport.lastDirectStreamLocalError, isNull);
        expect(opener.directPaths, ['/remote/state/daemon.sock']);
        expect(opener.execCommands, isEmpty);
      } finally {
        await transport.close();
        await server.shutdown();
      }
    },
  );

  test('SshGrpcTransport falls back to jeansh-agent bridge when direct-streamlocal is rejected', () async {
    final server = grpc.Server.create(services: [_TestDartDaemonService()]);
    await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
    final port = server.port!;

    final rejection = SSHChannelOpenError(1, 'administratively prohibited');
    final opener = _FakeSshChannelOpener(
      onDirectStreamLocal: (_) => Future<GrpcByteStream>.error(rejection),
      onExecBridge: (_) async {
        final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
        return _socketByteStream(socket);
      },
    );

    final transport = SshGrpcTransport(
      opener: opener,
      remoteSocketPath: '/remote/state/daemon.sock',
    );
    try {
      await _verifyVersionAndAttach(
        transport,
        ws: 'ws-fallback',
        tab: 'tab-2',
        expectedFeature: 'backends',
      );
      expect(transport.activeMode, SshGrpcTransportMode.stdioBridge);
      expect(transport.lastDirectStreamLocalError, same(rejection));
      expect(opener.directPaths, ['/remote/state/daemon.sock']);
      expect(opener.execCommands, [
        r'"$HOME/.local/share/jeansh/jeansh-agent" '
            "bridge --sock '/remote/state/daemon.sock'",
      ]);
    } finally {
      await transport.close();
      await server.shutdown();
    }
  });

  test(
    'SshGrpcTransport round-trips direct-streamlocal and real Go jeansh-agent bridge fallback',
    () async {
      if (!await _hasGoToolchain()) {
        markTestSkipped('go toolchain not installed on PATH');
        return;
      }

      final tmpDir = Directory.systemTemp.createTempSync('wren_ssh_go_grpc_');
      final sockPath = '${tmpDir.path}/daemon.sock';
      final agentBin = '${tmpDir.path}/jeansh-agent';

      // Build the real jeansh-agent binary so the fallback test exercises the
      // actual `jeansh-agent bridge --sock <path>` subcommand over stdio.
      final build = await Process.run('go', [
        'build',
        '-o',
        agentBin,
        '.',
      ], workingDirectory: '${Directory.current.path}/agent');
      expect(
        build.exitCode,
        0,
        reason: 'go build agent failed: ${build.stderr}',
      );

      final daemonProc = await Process.start(
        'go',
        const [
          'test',
          '-v',
          '-count=1',
          '-run',
          '^TestUnixGRPCDaemonHelper\$',
          '.',
        ],
        workingDirectory: '${Directory.current.path}/agent',
        environment: {
          ...Platform.environment,
          'WREN_GRPC_TEST_SOCKET': sockPath,
        },
      );

      final ready = Completer<void>();
      final stderrBuf = StringBuffer();
      final stdoutSub = daemonProc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (line.startsWith('READY ') && !ready.isCompleted) {
              ready.complete();
            }
          });
      final stderrSub = daemonProc.stderr
          .transform(utf8.decoder)
          .listen(stderrBuf.write);

      try {
        await ready.future.timeout(
          const Duration(seconds: 90),
          onTimeout: () => throw TimeoutException(
            'Go Unix gRPC server did not become ready. stderr: $stderrBuf',
          ),
        );

        // 1. Primary path: direct-streamlocal -> remote daemon.sock
        final directOpener = _FakeSshChannelOpener(
          onDirectStreamLocal: (path) async {
            final socket = await Socket.connect(
              InternetAddress(path, type: InternetAddressType.unix),
              0,
            );
            return _socketByteStream(socket);
          },
          onExecBridge: (_) => throw StateError('exec bridge should not run'),
        );
        final directTransport = SshGrpcTransport(
          opener: directOpener,
          remoteSocketPath: sockPath,
        );
        try {
          await _verifyVersionAndAttach(
            directTransport,
            ws: 'ws-go-direct',
            tab: 'tab-1',
            expectedFeature: 'backends',
          );
          expect(
            directTransport.activeMode,
            SshGrpcTransportMode.directStreamLocal,
          );
        } finally {
          await directTransport.close();
        }

        // 2. Fallback path: direct-streamlocal rejected -> real `jeansh-agent bridge`
        final bridgeOpener = _FakeSshChannelOpener(
          onDirectStreamLocal: (_) => Future<GrpcByteStream>.error(
            SSHChannelOpenError(1, 'AllowStreamLocalForwarding no'),
          ),
          onExecBridge: (_) => _processBridgeByteStream(agentBin, [
            'bridge',
            '--sock',
            sockPath,
          ]),
        );
        final bridgeTransport = SshGrpcTransport(
          opener: bridgeOpener,
          remoteSocketPath: sockPath,
          agentBinary: agentBin,
        );
        try {
          await _verifyVersionAndAttach(
            bridgeTransport,
            ws: 'ws-go-bridge',
            tab: 'tab-2',
            expectedFeature: 'backends',
          );
          expect(bridgeTransport.activeMode, SshGrpcTransportMode.stdioBridge);
          expect(
            bridgeTransport.lastDirectStreamLocalError,
            isA<SSHChannelOpenError>(),
          );
          expect(bridgeOpener.execCommands, [
            "$agentBin bridge --sock '$sockPath'",
          ]);
        } finally {
          await bridgeTransport.close();
        }
      } finally {
        File('$sockPath.stop').writeAsStringSync('stop');
        final exitCode = await daemonProc.exitCode.timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            daemonProc.kill();
            return -1;
          },
        );
        await stdoutSub.cancel();
        await stderrSub.cancel();
        tmpDir.deleteSync(recursive: true);
        expect(exitCode, 0, reason: 'Go helper failed: $stderrBuf');
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip: Platform.isWindows
        ? 'Dart InternetAddressType.unix is not supported on Windows'
        : null,
  );
}
