import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_pty/flutter_pty.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_layout.dart';
import 'package:sshbox/src/agent/agent_program.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart';
import 'package:sshbox/src/ui/tui.dart';

class _Pty implements Pty {
  @override
  Stream<Uint8List> get output => const Stream.empty();
  @override
  Future<int> get exitCode => Completer<int>().future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String? value) async {}
  @override
  Future<void> purgeHost(String hostId) async {}
}

typedef _Call = ({
  String exe,
  List<String> args,
  String? cwd,
  Map<String, String>? env,
});

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    agentLayout.reset();
  });

  test('a shell command names its kind and folder, nothing else is one', () {
    expect(
      windowsShellCommand('gitbash', r'C:\My Proj'),
      r'jeansh-shell gitbash C:\My Proj',
    );
    final p = parseWindowsShell(r'jeansh-shell powershell C:\My Proj')!;
    expect((p.kind, p.folder), ('powershell', r'C:\My Proj'));
    expect(parseWindowsShell('jeansh-shell zsh /x'), isNull);
    expect(parseWindowsShell('jeansh-shell powershell'), isNull);
    expect(parseWindowsShell('tmux new'), isNull);
    expect(
      powershellCd("C:\\it's"),
      "Set-Location -LiteralPath 'C:\\it''s'; Clear-Host\r",
    );
  });

  group('the tabs of a project with no tmux', () {
    test('are kept here: made, numbered, renamed, closed, nothing asked of a '
        'host', () async {
      final t = AgentTerminals.memory('w', 'p', r'C:\x');
      expect(t.loaded, isTrue);
      await t.refresh();
      expect(t.tabs, isEmpty);
      await t.ensureOne();
      expect(t.tabs.single.shell, 'powershell');
      expect(t.tabs.single.session, 'ade_w_p_1');
      final b = await t.add(shell: 'gitbash');
      expect((b!.n, b.shell, t.selected), (2, 'gitbash', 2));
      await t.rename(b, ' server ');
      expect(t.tabs.last.label, 'server');
      expect(t.tabs.last.shell, 'gitbash');
      expect(await t.busy(b), isTrue, reason: 'closing ends what runs');
      await t.close(b);
      expect([for (final x in t.tabs) x.n], [1]);
      expect(t.selected, 1);
      await t.close(t.tabs.single);
      expect(t.tabs, isEmpty);
      expect(t.selected, isNull);
      t.dispose();
    });

    test('a tab of tmux keeps its shell empty', () {
      expect(const TerminalTab(1, 'ade_w_p_1', '').shell, '');
    });
  });

  group('the shell on this Windows machine', () {
    const env = {'SystemRoot': r'C:\WINDOWS', 'USERPROFILE': r'C:\Users\me'};

    Future<_Call> start(
      String command, {
      Map<String, String> environment = env,
    }) async {
      final calls = <_Call>[];
      final session =
          await LocalTransport(
            startPty:
                (
                  executable, {
                  arguments = const [],
                  workingDirectory,
                  environment,
                  rows = 25,
                  columns = 80,
                  ackRead = false,
                }) {
                  calls.add((
                    exe: executable,
                    args: arguments,
                    cwd: workingDirectory,
                    env: environment,
                  ));
                  return _Pty();
                },
            windows: true,
            environment: environment,
          ).connect(
            host: localHost(),
            secrets: _NoSecrets(),
            columns: 80,
            rows: 25,
          );
      calls.clear();
      await (session as TerminalChannelCapable).openTerminal(command);
      await session.dispose();
      return calls.single;
    }

    test(
      'PowerShell in the project folder when it exists, else the profile',
      () async {
        final dir = Directory.systemTemp.createTempSync('winterm');
        addTearDown(() => dir.deleteSync(recursive: true));
        final a = await start(windowsShellCommand('powershell', dir.path));
        expect(
          a.exe,
          r'C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe',
        );
        expect(a.args, ['-NoLogo']);
        expect(a.cwd, dir.path);
        expect(a.env!['FORCE_HYPERLINK'], '1');
        final b = await start(
          windowsShellCommand('powershell', r'C:\gone\folder'),
        );
        expect(b.cwd, r'C:\Users\me');
      },
    );

    test(
      'Git Bash where Git is, and a plain refusal where it is not',
      () async {
        final dir = Directory.systemTemp.createTempSync('winterm');
        addTearDown(() => dir.deleteSync(recursive: true));
        final bash = File('${dir.path}/bash.exe')..writeAsStringSync('x');
        final a = await start(
          windowsShellCommand('gitbash', dir.path),
          environment: {...env, 'CLAUDE_CODE_GIT_BASH_PATH': bash.path},
        );
        expect(a.exe, bash.path);
        expect(a.args, ['--login', '-i']);
        await expectLater(
          start(windowsShellCommand('gitbash', dir.path)),
          throwsA(
            isA<SshSessionException>().having(
              (e) => e.message,
              'message',
              contains('Git for Windows is not installed'),
            ),
          ),
        );
      },
    );
  });

  test(
    'over Windows OpenSSH a terminal is PowerShell, sent into its folder',
    () async {
      final host = _WinTerm();
      final session = SessionManager().create(
        const HostProfile(id: 'w', label: 'w', host: 'w', username: 'u'),
        transport: (_, _) => host,
      );
      await session.connect(secrets: _NoSecrets());
      // Anything but a shell command, or a host not known to be Windows, is
      // passed as it is.
      (await session.openPty('tmux new')).close();
      expect(host.opened.last, 'tmux new');
      (await session.openPty(windowsShellCommand('powershell', r'C:\x')))
          .close();
      expect(host.opened.last, 'jeansh-shell powershell C:\\x');
      session.agentWindowsSsh = true;
      (await session.openPty('tmux new')).close();
      expect(host.opened.last, 'tmux new');
      (await session.openPty(windowsShellCommand('powershell', r"C:\it's")))
          .close();
      expect(host.opened.last, 'powershell.exe -NoLogo');
      expect(host.written, powershellCd(r"C:\it's"));
    },
  );

  group('the dock', () {
    const ws = Workspace(id: 'w', name: 'w');
    const project = AgentProject(id: 'p', name: 'p', path: r'C:\proj');

    Future<List<String>> pump(WidgetTester tester) async {
      final opened = <String>[];
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 700);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: AgentTerminalDock(
              workspace: ws,
              project: project,
              run: (_) async => throw StateError('a host was asked'),
              open: (command, cols, rows) async {
                opened.add(command);
                return (
                  output: const Stream<Uint8List>.empty(),
                  write: (_) {},
                  close: () {},
                );
              },
              windows: true,
            ),
          ),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      return opened;
    }

    testWidgets('makes a PowerShell tab by itself, offers Git Bash, says the '
        'tabs end with the window, and asks before closing', (tester) async {
      await agentLayout.setTerminal(AgentTerminalSize.normal);
      final opened = await pump(tester);
      expect(find.byKey(const ValueKey('terminal-ends-note')), findsOneWidget);
      expect(find.text('These end when this window closes'), findsOneWidget);
      expect(opened, [r'jeansh-shell powershell C:\proj']);
      await tester.tap(find.byKey(const ValueKey('terminal-add')));
      await tester.pumpAndSettle();
      expect(find.text('New PowerShell terminal'), findsOneWidget);
      await tester.tap(find.text('New Git Bash terminal'));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(opened.last, r'jeansh-shell gitbash C:\proj');
      expect(find.byKey(const ValueKey('terminal-tab-2')), findsOneWidget);
      await tester.longPress(find.byKey(const ValueKey('terminal-tab-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close…'));
      await tester.pumpAndSettle();
      expect(
        find.text('Something is running in it. Closing ends it.'),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('terminal-tab-2')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}

class _WinTerm
    implements SessionTransport, TerminalSession, TerminalChannelCapable {
  final opened = <String>[];
  String written = '';

  @override
  Future<CommandChannel> openTerminal(
    String command, {
    int columns = 120,
    int rows = 40,
  }) async {
    opened.add(command);
    return (
      output: const Stream<Uint8List>.empty(),
      write: (d) => written = utf8.decode(d),
      close: () {},
    );
  }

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
  final status = ValueNotifier(SessionStatus.connected);
  @override
  Stream<String> get output => const Stream.empty();
  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
