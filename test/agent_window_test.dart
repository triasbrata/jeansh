import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/agent/agent_focus.dart';
import 'package:sshbox/src/agent/agent_install.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent_window.dart';
import 'package:sshbox/src/ui/tui.dart';

const _host = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
  agentMode: true,
);

Widget _page({
  required AgentConnect connect,
  required AgentEnsure ensure,
  required VoidCallback onClose,
  Widget Function(BuildContext, LiveSession)? body,
  ValueNotifier<AgentFocus?>? focus,
  VoidCallback? onOpenTerminal,
}) {
  final sessions = SessionManager();
  return MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: AgentWindowPage(
      host: _host,
      sessions: sessions,
      secrets: InMemorySecretStore(),
      onClose: onClose,
      connect: connect,
      ensure: ensure,
      body: body,
      focus: focus,
      onOpenTerminal: onOpenTerminal,
    ),
  );
}

void main() {
  late LiveSession session;
  late SessionManager manager;
  setUp(() {
    manager = SessionManager();
    session = manager.create(_host);
  });

  testWidgets('what the sidebar asks reaches the workspaces', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final focus = ValueNotifier<AgentFocus?>(null);
    await tester.pumpWidget(
      _page(
        connect: (_, _, _) async => session,
        ensure: (_, _) async => const AgentInstall.installed(
          path: '/h/jeansh-agent',
          version: '1.0.1',
        ),
        onClose: () {},
        focus: focus,
      ),
    );
    await tester.pump();
    await tester.pump();
    final view = tester.widget<AgentWorkspaceView>(
      find.byType(AgentWorkspaceView),
    );
    expect(view.focus, same(focus));
    // The databases of the window: a statement runs on a session of their
    // own, and a tap goes through safe mode.
    const db = DbConnection(
      id: 'd',
      kind: DbKind.postgres,
      hostId: 'no such host',
      port: 5432,
    );
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await expectLater(view.databases!.dial(db), throwsA(isA<DbException>()));
      expect(await view.databases!.confirm(db, 'SELECT 1'), true);
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('declining the install explains, installs nothing, and offers '
      'the host\'s terminal in one press', (tester) async {
    var terminals = 0;
    var ensured = 0;
    await tester.pumpWidget(
      _page(
        connect: (_, _, _) async => session,
        ensure: (_, _) async {
          ensured++;
          return const AgentInstall.declined();
        },
        onClose: () {},
        onOpenTerminal: () => terminals++,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Open terminal'));
    await tester.pump();
    expect((terminals, ensured), (1, 1));
  });

  testWidgets('a failed install offers the terminal too', (tester) async {
    var terminals = 0;
    await tester.pumpWidget(
      _page(
        connect: (_, _, _) async => session,
        ensure: (_, _) async => const AgentInstall.failed('no build for mips'),
        onClose: () {},
        onOpenTerminal: () => terminals++,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('no build for mips'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Open terminal'));
    await tester.pump();
    expect(terminals, 1);
  });

  testWidgets('declining the install explains, installs nothing, and with no '
      'terminal to offer the only way on is closing the tab', (tester) async {
    var closed = 0;
    var ensured = 0;
    await tester.pumpWidget(
      _page(
        connect: (_, _, _) async => session,
        ensure: (_, _) async {
          ensured++;
          return const AgentInstall.declined();
        },
        onClose: () => closed++,
      ),
    );
    await tester.pumpAndSettle();
    expect(ensured, 1);
    expect(
      find.textContaining('Nothing was installed on dev box'),
      findsOneWidget,
    );
    // Negative: no workspaces, no body.
    expect(find.text('body'), findsNothing);
    expect(find.bySemanticsLabel('Open terminal'), findsNothing);
    expect(closed, 0);
    await tester.tap(find.bySemanticsLabel('Close tab'));
    await tester.pump();
    expect(closed, 1);
  });

  testWidgets('an installed helper opens the window\'s body on the one '
      'session', (tester) async {
    LiveSession? seen;
    await tester.pumpWidget(
      _page(
        connect: (_, _, _) async => session,
        ensure: (_, _) async => const AgentInstall.installed(
          path: '/h/jeansh-agent',
          version: '1.0.1',
        ),
        onClose: () {},
        body: (_, s) {
          seen = s;
          return const Text('body');
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('body'), findsOneWidget);
    expect(seen, same(session));
    expect(find.textContaining('Nothing was installed'), findsNothing);
  });

  testWidgets('a failed install says why and Try again asks once more', (
    tester,
  ) async {
    var ensured = 0;
    await tester.pumpWidget(
      _page(
        connect: (_, _, _) async => session,
        ensure: (_, _) async {
          ensured++;
          return ensured == 1
              ? const AgentInstall.failed('The host will not run it.')
              : const AgentInstall.installed(path: '/p', version: '1.0.1');
        },
        onClose: () {},
        body: (_, _) => const Text('body'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('The host will not run it.'), findsOneWidget);
    expect(find.text('body'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Try again'));
    await tester.pumpAndSettle();
    expect(ensured, 2);
    expect(find.text('body'), findsOneWidget);
  });

  testWidgets('a connect sheet closed before connecting closes the window '
      'without asking about the helper', (tester) async {
    var closed = 0;
    var ensured = 0;
    await tester.pumpWidget(
      _page(
        connect: (_, _, _) async => null,
        ensure: (_, _) async {
          ensured++;
          return const AgentInstall.declined();
        },
        onClose: () => closed++,
      ),
    );
    await tester.pumpAndSettle();
    expect(closed, 1);
    expect(ensured, 0);
  });

  group('this machine', () {
    Widget local(
      SessionTransport Function() transport, {
      required AgentEnsure ensure,
      Widget Function(BuildContext, LiveSession)? body,
      VoidCallback? onClose,
    }) => MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: AgentWindowPage(
        host: localAgentHost(),
        sessions: SessionManager(),
        secrets: InMemorySecretStore(),
        onClose: onClose ?? () {},
        transport: (_, _) => transport(),
        ensure: ensure,
        body: body,
      ),
    );

    testWidgets('connects with no sheet and has no footer hint: that is the '
        'top bar\'s info icon now', (tester) async {
      LiveSession? seen;
      await tester.pumpWidget(
        local(
          _Up.new,
          ensure: (s, _) async {
            seen = s;
            return const AgentInstall.installed(path: '/p', version: '1.0.1');
          },
          body: (_, _) => const Text('body'),
        ),
      );
      await tester.pumpAndSettle();
      expect(seen?.host.id, localHostId);
      expect(seen?.isConnected, isTrue);
      expect(find.text('body'), findsOneWidget);
      expect(find.textContaining('Open from other devices'), findsNothing);
      expect(find.byTooltip('Hide this hint'), findsNothing);
    });

    testWidgets('a saved host\'s window has no such hint', (tester) async {
      await tester.pumpWidget(
        _page(
          connect: (_, _, _) async => SessionManager().create(_host),
          ensure: (_, _) async =>
              const AgentInstall.installed(path: '/p', version: '1.0.1'),
          onClose: () {},
          body: (_, _) => const Text('body'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('body'), findsOneWidget);
      expect(find.textContaining('Open from other devices'), findsNothing);
    });

    testWidgets('a shell that cannot start says why, and asks nothing about '
        'the helper', (tester) async {
      var ensured = 0;
      await tester.pumpWidget(
        local(
          () => throw const SshSessionException('no shell today'),
          ensure: (_, _) async {
            ensured++;
            return const AgentInstall.declined();
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(ensured, 0);
      expect(find.textContaining('no shell today'), findsOneWidget);
      expect(find.text('body'), findsNothing);
      expect(find.bySemanticsLabel('Try again'), findsOneWidget);
    });

    testWidgets('declining the install names this machine, not a host\'s '
        'settings', (tester) async {
      await tester.pumpWidget(
        local(_Up.new, ensure: (_, _) async => const AgentInstall.declined()),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Nothing was installed on This machine'),
        findsOneWidget,
      );
      expect(find.textContaining('Local card'), findsOneWidget);
      expect(find.textContaining("host's settings"), findsNothing);
    });
  });
}

/// A shell that is up the moment it is asked for.
class _Up implements SessionTransport, TerminalSession {
  @override
  final status = ValueNotifier(SessionStatus.connected);

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async => this;

  @override
  Stream<String> get output => const Stream.empty();

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
