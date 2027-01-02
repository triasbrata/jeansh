import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' as grpc;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_grpc_client.dart';
import 'package:sshbox/src/agent/agent_wake_hooks.dart';
import 'package:sshbox/src/agent/proto/wren_agent.pbgrpc.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/ui/settings_index.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/daemon_settings.dart';

const _box = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
  agentMode: true,
);

const _plain = HostProfile(
  id: 'plain',
  label: 'plain box',
  host: 'plain.example',
  username: 'me',
);

class _FakeResponseFuture<T> implements grpc.ResponseFuture<T> {
  _FakeResponseFuture(this._future);

  final Future<T> _future;

  @override
  Stream<T> asStream() => _future.asStream();

  @override
  Future<T> catchError(Function onError, {bool Function(Object error)? test}) =>
      _future.catchError(onError, test: test);

  @override
  Future<R> then<R>(
    FutureOr<R> Function(T value) onValue, {
    Function? onError,
  }) => _future.then(onValue, onError: onError);

  @override
  Future<T> timeout(Duration timeLimit, {FutureOr<T> Function()? onTimeout}) =>
      _future.timeout(timeLimit, onTimeout: onTimeout);

  @override
  Future<T> whenComplete(FutureOr<void> Function() action) =>
      _future.whenComplete(action);

  @override
  Future<void> cancel() async {}

  @override
  Future<Map<String, String>> get headers async => const {};

  @override
  Future<Map<String, String>> get trailers async => const {};
}

class _FakeAgentDaemonClient extends Fake implements AgentDaemonClient {
  _FakeAgentDaemonClient(this.features);

  final List<String> features;
  int versionCalls = 0;

  @override
  grpc.ResponseFuture<VersionResponse> version(
    VersionRequest request, {
    grpc.CallOptions? options,
  }) {
    versionCalls += 1;
    return _FakeResponseFuture<VersionResponse>(
      Future<VersionResponse>.value(
        VersionResponse(protocol: 1, version: '2.2.0', features: features),
      ),
    );
  }
}

class _FakeGrpcTransport implements GrpcHostTransport {
  _FakeGrpcTransport(this.client);

  @override
  final AgentDaemonClient client;

  @override
  Future<void> close() async {}

  @override
  Future<void> terminate() async {}
}

class _FakeDaemonHost {
  _FakeDaemonHost({
    this.running = true,
    this.pid = 4321,
    this.version = '2.2.0',
    this.serviceManager = 'launchd',
    this.serviceInstalled = true,
    this.servicePath = '/Users/me/Library/LaunchAgents/dev.jeansh.agent.plist',
    this.tabCount = 2,
  });

  bool running;
  int pid;
  String version;
  final String socket = '/home/me/.local/state/jeansh/daemon.sock';
  String serviceManager;
  bool serviceInstalled;
  String servicePath;
  int tabCount;

  String? statusError;
  String? restartError;
  String? installError;
  String? uninstallError;
  final List<String> commands = <String>[];

  Future<String> run(String command) async {
    commands.add(command);
    if (command.endsWith(' daemon status')) {
      if (statusError != null) {
        return jsonEncode({'error': statusError});
      }
      return jsonEncode({
        'running': running,
        'pid': running ? pid : 0,
        'version': running ? version : '',
        'socket': socket,
        'service_manager': serviceManager,
        'service_installed': serviceInstalled,
        if (servicePath.isNotEmpty) 'service_path': servicePath,
        'tabs': [
          for (var i = 0; i < (running ? tabCount : 0); i++)
            {'ws': 'ws-1', 'tab': 'tab-$i', 'state': 'running'},
        ],
      });
    }
    if (command.endsWith(' daemon restart')) {
      if (restartError != null) {
        return jsonEncode({'error': restartError});
      }
      running = true;
      pid += 100;
      return jsonEncode({
        'restarted': true,
        'was_running': true,
        'pid': pid,
        'service_manager': serviceManager,
        'socket': socket,
      });
    }
    if (command.endsWith(' daemon install')) {
      if (installError != null) {
        return jsonEncode({'error': installError});
      }
      serviceInstalled = true;
      running = true;
      if (pid <= 0) pid = 5000;
      return jsonEncode({
        'installed': true,
        'started': true,
        'service_manager': serviceManager,
        'service_path': servicePath,
        'socket': socket,
      });
    }
    if (command.endsWith(' daemon uninstall')) {
      if (uninstallError != null) {
        return jsonEncode({'error': uninstallError});
      }
      final wasRunning = running;
      serviceInstalled = false;
      running = false;
      return jsonEncode({
        'uninstalled': true,
        'was_running': wasRunning,
        'service_manager': serviceManager,
        'service_path': servicePath,
        'socket': socket,
      });
    }
    // Other sections on the Agents settings page also query the host.
    if (command.endsWith(' hook status')) {
      return jsonEncode({'ok': true, 'installed': false});
    }
    if (command.endsWith(' limit')) {
      return jsonEncode({'on': true});
    }
    if (command.endsWith(' providers list')) {
      return jsonEncode({'providers': const <Object>[]});
    }
    return '{}';
  }
}

class _DaemonLink {
  _DaemonLink({
    required _FakeDaemonHost hostAgent,
    bool up = true,
    HostProfile host = _box,
    GrpcAgentClient? grpc,
  }) : up = ValueNotifier(up),
       cli = AgentCli(hostAgent.run, grpc: grpc) {
    drop = AgentWakeHooks.register(
      AgentHookLink(
        host: host,
        cli: cli,
        isConnected: () => this.up.value,
        changes: this.up,
      ),
    );
    addTearDown(drop);
  }

  final ValueNotifier<bool> up;
  final AgentCli cli;
  late final VoidCallback drop;
}

Future<void> _openDaemonSettings(
  WidgetTester tester, {
  List<HostProfile> hosts = const [_box, _plain],
  Size size = const Size(1000, 1600),
}) async {
  SharedPreferences.setMockInitialValues({
    HostRepository.storageKey: jsonEncode([for (final h in hosts) h.toJson()]),
  });
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: const SettingsPage(initialSection: 'agents'),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tapWidget(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder _cardFor(String hostId) => find.byKey(ValueKey('daemon-host:$hostId'));

Finder _stateBadge(String hostId) =>
    find.byKey(ValueKey('daemon-state:$hostId'));

Finder _transportBadge(String hostId) =>
    find.byKey(ValueKey('daemon-transport:$hostId'));

Finder _managerBadge(String hostId) =>
    find.byKey(ValueKey('daemon-manager:$hostId'));

Finder _restartButton(String hostId) =>
    find.byKey(ValueKey('daemon-restart:$hostId'));

Finder _serviceSwitch(String hostId) =>
    find.byKey(ValueKey('daemon-service:$hostId'));

Finder _serviceSwitchTrack(String hostId) => find.descendant(
  of: _serviceSwitch(hostId),
  matching: find.byType(GestureDetector),
);

void main() {
  setUp(shownToasts.clear);

  testWidgets(
    'displays running state, daemon_grpc transport, and LaunchAgent metadata using Tui* components',
    (tester) async {
      final daemonClient = _FakeAgentDaemonClient(const [
        'history',
        'tail',
        'daemon_grpc',
      ]);
      final grpcClient = GrpcAgentClient(
        transportFactory: () => _FakeGrpcTransport(daemonClient),
      );
      addTearDown(grpcClient.close);

      final host = _FakeDaemonHost(
        running: true,
        pid: 7777,
        version: '2.2.0',
        serviceManager: 'launchd',
        serviceInstalled: true,
        tabCount: 3,
      );
      final link = _DaemonLink(hostAgent: host, grpc: grpcClient);

      await _openDaemonSettings(tester);
      expect(link.cli.usingGrpc, isTrue);

      expect(find.text('Host daemon'), findsOneWidget);
      expect(_cardFor('box'), findsOneWidget);
      expect(_cardFor('plain'), findsNothing);

      expect(
        find.descendant(of: _stateBadge('box'), matching: find.text('Running')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _transportBadge('box'),
          matching: find.text('daemon_grpc'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _managerBadge('box'),
          matching: find.text('LaunchAgent'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _cardFor('box'),
          matching: find.textContaining('PID 7777 · v2.2.0 · 3 tabs'),
        ),
        findsOneWidget,
      );

      final sw = tester.widget<TuiSwitch>(_serviceSwitch('box'));
      expect(sw.label, 'Install & enable LaunchAgent');
      expect(sw.value, isTrue);
      expect(sw.onChanged, isNotNull);

      final btn = tester.widget<TuiButton>(_restartButton('box'));
      expect(btn.onPressed, isNotNull);
    },
  );

  testWidgets(
    'displays stopped state and legacy transport when daemon is stopped and gRPC is unavailable',
    (tester) async {
      final host = _FakeDaemonHost(
        running: false,
        serviceManager: 'systemd',
        serviceInstalled: false,
        servicePath: '/home/me/.config/systemd/user/jeansh-agent.service',
      );
      _DaemonLink(hostAgent: host);

      await _openDaemonSettings(tester);

      expect(
        find.descendant(of: _stateBadge('box'), matching: find.text('Stopped')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _transportBadge('box'),
          matching: find.text('legacy'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _managerBadge('box'),
          matching: find.text('systemd'),
        ),
        findsOneWidget,
      );

      final sw = tester.widget<TuiSwitch>(_serviceSwitch('box'));
      expect(sw.label, 'Install & enable systemd service');
      expect(sw.value, isFalse);
      expect(sw.onChanged, isNotNull);
    },
  );

  testWidgets(
    'restart daemon button invokes daemon restart, refreshes status, and handles errors',
    (tester) async {
      final daemonClient = _FakeAgentDaemonClient(const [
        'history',
        'tail',
        'daemon_grpc',
      ]);
      final grpcClient = GrpcAgentClient(
        transportFactory: () => _FakeGrpcTransport(daemonClient),
        reconnectPolicy: const GrpcReconnectPolicy(
          initialDelay: Duration(milliseconds: 5),
          maxDelay: Duration(milliseconds: 10),
          jitterRatio: 0.0,
        ),
      );
      addTearDown(grpcClient.close);

      final host = _FakeDaemonHost(pid: 1000, running: true);
      final link = _DaemonLink(hostAgent: host, grpc: grpcClient);

      await _openDaemonSettings(tester);
      expect(link.cli.usingGrpc, isTrue);
      expect(
        find.descendant(
          of: _cardFor('box'),
          matching: find.textContaining('PID 1000'),
        ),
        findsOneWidget,
      );

      await _tapWidget(tester, _restartButton('box'));

      expect(
        host.commands.where((c) => c.endsWith(' daemon restart')),
        hasLength(1),
      );
      expect(link.cli.usingGrpc, isTrue);
      expect(
        find.descendant(
          of: _cardFor('box'),
          matching: find.textContaining('PID 1100'),
        ),
        findsOneWidget,
      );
      expect(shownToasts, contains('Restarted daemon on dev box.'));

      // Failure keeps status intact and enables retry.
      host.restartError = 'restart failed: socket busy';
      await _tapWidget(tester, _restartButton('box'));
      expect(
        find.descendant(
          of: _cardFor('box'),
          matching: find.text('restart failed: socket busy'),
        ),
        findsOneWidget,
      );
      expect(shownToasts, contains('restart failed: socket busy'));
      expect(
        tester.widget<TuiButton>(_restartButton('box')).onPressed,
        isNotNull,
      );

      await tester.pumpAndSettle(const Duration(seconds: 10));
    },
  );

  testWidgets(
    'LaunchAgent / systemd service toggle installs and uninstalls service',
    (tester) async {
      final host = _FakeDaemonHost(
        running: false,
        serviceManager: 'systemd',
        serviceInstalled: false,
        servicePath: '/home/me/.config/systemd/user/jeansh-agent.service',
      );
      _DaemonLink(hostAgent: host);

      await _openDaemonSettings(tester);

      expect(tester.widget<TuiSwitch>(_serviceSwitch('box')).value, isFalse);

      // Toggle ON -> daemon install
      await _tapWidget(tester, _serviceSwitchTrack('box'));
      expect(
        host.commands.where((c) => c.endsWith(' daemon install')),
        hasLength(1),
      );
      expect(tester.widget<TuiSwitch>(_serviceSwitch('box')).value, isTrue);
      expect(
        find.descendant(of: _stateBadge('box'), matching: find.text('Running')),
        findsOneWidget,
      );
      expect(shownToasts, contains('Enabled systemd on dev box.'));

      // Toggle OFF -> daemon uninstall
      await _tapWidget(tester, _serviceSwitchTrack('box'));
      expect(
        host.commands.where((c) => c.endsWith(' daemon uninstall')),
        hasLength(1),
      );
      expect(tester.widget<TuiSwitch>(_serviceSwitch('box')).value, isFalse);
      expect(
        find.descendant(of: _stateBadge('box'), matching: find.text('Stopped')),
        findsOneWidget,
      );
      expect(shownToasts, contains('Disabled systemd on dev box.'));

      // Failure preserves state.
      host.installError = 'systemctl failed';
      await _tapWidget(tester, _serviceSwitchTrack('box'));
      expect(tester.widget<TuiSwitch>(_serviceSwitch('box')).value, isFalse);
      expect(
        find.descendant(
          of: _cardFor('box'),
          matching: find.text('systemctl failed'),
        ),
        findsOneWidget,
      );
      expect(shownToasts, contains('systemctl failed'));

      await tester.pumpAndSettle(const Duration(seconds: 10));
    },
  );

  testWidgets(
    'disconnected host disables controls and refreshes automatically on reconnect',
    (tester) async {
      final host = _FakeDaemonHost(running: true, pid: 2222);
      final link = _DaemonLink(hostAgent: host, up: false);

      await _openDaemonSettings(tester);

      expect(
        find.descendant(
          of: _stateBadge('box'),
          matching: find.text('Disconnected'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _cardFor('box'),
          matching: find.text('Connect to check daemon status.'),
        ),
        findsOneWidget,
      );
      expect(tester.widget<TuiButton>(_restartButton('box')).onPressed, isNull);
      expect(tester.widget<TuiSwitch>(_serviceSwitch('box')).onChanged, isNull);
      expect(host.commands, isEmpty);

      // Connect -> automatically probes daemon status.
      link.up.value = true;
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: _stateBadge('box'), matching: find.text('Running')),
        findsOneWidget,
      );
      expect(
        tester.widget<TuiButton>(_restartButton('box')).onPressed,
        isNotNull,
      );
      expect(
        tester.widget<TuiSwitch>(_serviceSwitch('box')).onChanged,
        isNotNull,
      );
    },
  );

  testWidgets(
    'renders cleanly on narrow phone layout with no Agent hosts fallback',
    (tester) async {
      final host = _FakeDaemonHost(running: true, pid: 3333);
      _DaemonLink(hostAgent: host);

      await _openDaemonSettings(tester, size: const Size(390, 850));
      expect(find.byType(DaemonPerHost), findsOneWidget);
      expect(find.text('Host daemon'), findsOneWidget);
      await tester.ensureVisible(_cardFor('box'));
      await tester.pumpAndSettle();
      expect(_cardFor('box'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('shows empty fallback when no host uses Agent mode', (
    tester,
  ) async {
    await _openDaemonSettings(
      tester,
      hosts: const [_plain],
      size: const Size(390, 850),
    );
    final emptyMsg = find.text('No host uses Agent mode yet.');
    await tester.ensureVisible(emptyMsg);
    await tester.pumpAndSettle();
    expect(emptyMsg, findsOneWidget);
  });

  test('settings search finds Host daemon entry', () {
    for (final word in [
      'daemon',
      'grpc',
      'launchagent',
      'systemd',
      'restart',
    ]) {
      expect(
        searchSettings(word).map((e) => e.id),
        contains('agents.daemon'),
        reason: word,
      );
    }
  });
}
