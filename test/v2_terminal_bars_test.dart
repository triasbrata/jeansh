import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/terminal_names.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/file_browser_page.dart';
import 'package:sshbox/src/ui/key_bar.dart';
import 'package:sshbox/src/ui/right_click.dart';
import 'package:sshbox/src/ui/terminal_page.dart';
import 'package:sshbox/src/ui/v2/followed_shell.dart';
import 'package:sshbox/src/ui/v2/shell_scope.dart';
import 'package:sshbox/src/ui/v2/terminal_bars.dart';
import 'package:xterm2/xterm.dart';

import 'fake_file_browser.dart';
import 'support/tmux_pane_host.dart';

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String? value) async {}
  @override
  Future<void> purgeHost(String hostId) async {}
}

/// A shell running `claude` in /home/me/app, with files to browse.
class _Shell
    implements
        SessionTransport,
        TerminalSession,
        FileBrowseCapable,
        CommandCapable {
  /// Held, the connect is not over until this is.
  Completer<void>? gate;

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async {
    await gate?.future;
    return this;
  }

  @override
  final status = ValueNotifier(SessionStatus.connected);
  @override
  Stream<String> get output => const Stream.empty();
  @override
  String? get failure => null;
  @override
  void send(String data) {}
  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}
  @override
  Future<void> dispose() async {}
  @override
  FileBrowser openFileBrowser() => FakeFileBrowser();
  @override
  Stream<String> run(String command, {bool pty = false}) =>
      Stream.value('sshbox\t42\t0\t-claude\t/home/me/app');
}

LiveSession _session(
  SessionTransport transport, {
  bool tmux = false,
  String? tmuxName,
}) {
  final session = LiveSession(
    tmuxName: tmuxName,
    host: HostProfile(
      id: 'box',
      label: 'box',
      host: '10.0.2.2',
      username: 'me',
      useTmux: tmux,
    ),
    transport: (_, _) => transport,
  );
  addTearDown(session.dispose);
  return session;
}

/// What the splits and the tab's own entry did.
final _done = <String>[];

Future<void> _pump(
  WidgetTester tester,
  LiveSession session, {
  bool beside = true,
  Size size = const Size(1000, 700),
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _done.clear();
  await tester.pumpWidget(
    MaterialApp(
      home: ShellScope(
        beside: beside,
        child: TabMenu(
          items: () => [('Duplicate session', () => _done.add('duplicate'))],
          actions: () => TabActions(
            splitSideBySide: () => _done.add('right'),
            splitStacked: () => _done.add('down'),
            close: () {},
          ),
          child: TerminalPage(
            session: session,
            secrets: _NoSecrets(),
            onOpenFile: (_, {line}) {},
            onOpenWeb: (_) {},
            onOpenChat: () {},
            onOpenGit: () {},
            onOpenDiff: (_) {},
            onSaveFileRoot: (_) async {},
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder _inHeader(String text) =>
    find.descendant(of: find.byType(TerminalHeader), matching: find.text(text));

Finder _inStatus(String text) => find.descendant(
  of: find.byType(TerminalStatusBar),
  matching: find.text(text),
);

final _desktop = TargetPlatformVariant.only(TargetPlatform.linux);
final _android = TargetPlatformVariant.only(TargetPlatform.android);

void main() {
  testWidgets('beside the sidebar a desktop has the header and status bar, '
      'and no key bar', (tester) async {
    final session = _session(_Shell());
    await session.connect(secrets: _NoSecrets());
    await _pump(tester, session);
    await _settle(tester);

    expect(find.byType(TerminalKeyBar), findsNothing);
    expect(_inHeader('claude'), findsOneWidget);
    expect(_inHeader('~/app'), findsOneWidget);
    expect(find.textContaining('tmux'), findsNothing);
    final terminal = session.terminal;
    for (final part in [
      'box',
      'claude',
      'UTF-8',
      'System monospace 13',
      '${terminal.viewWidth} × ${terminal.viewHeight}',
    ]) {
      expect(_inStatus(part), findsOneWidget, reason: part);
    }

    // The grid follows the terminal at its next write.
    terminal.resize(91, 17);
    terminal.write('x');
    await tester.pump();
    expect(_inStatus('91 × 17'), findsOneWidget);
  }, variant: _desktop);

  testWidgets('the header splits, and its menu has what the key bar had and '
      'the tab\'s own entries', (tester) async {
    final session = _session(_Shell());
    await session.connect(secrets: _NoSecrets());
    await _pump(tester, session);
    await _settle(tester);

    await tester.tap(find.byTooltip('Split right'));
    await tester.tap(find.byTooltip('Split down'));
    expect(_done, ['right', 'down']);

    await tester.tap(find.byTooltip('Terminal menu'));
    await tester.pumpAndSettle();
    for (final entry in [
      'Chat with Claude',
      'Git',
      'Browse files',
      'Upload a file to /tmp',
    ]) {
      expect(find.text(entry), findsOneWidget, reason: entry);
    }
    await tester.tap(find.text('Duplicate session'));
    await tester.pumpAndSettle();
    expect(_done.last, 'duplicate');

    await tester.tap(find.byTooltip('Terminal menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Browse files'));
    await tester.pumpAndSettle();
    expect(find.byType(FileBrowserPage), findsOneWidget);
  }, variant: _desktop);

  testWidgets('the status bar says when the connection is not up', (
    tester,
  ) async {
    final shell = _Shell()..gate = Completer<void>();
    final session = _session(shell);
    await _pump(tester, session);
    expect(_inStatus('box · offline'), findsOneWidget);
    // With nothing up there is nothing to split.
    await tester.tap(find.byTooltip('Split right'));
    expect(_done, isEmpty);

    final connecting = session.connect(secrets: _NoSecrets());
    await tester.pump();
    expect(_inStatus('box · connecting…'), findsOneWidget);
    shell.gate!.complete();
    await connecting;
    await _settle(tester);
    expect(_inStatus('box'), findsOneWidget);
    expect(_inHeader('claude'), findsOneWidget);
  }, variant: _desktop);

  testWidgets('a desktop too narrow for the sidebar keeps the key bar and has '
      'no header', (tester) async {
    final session = _session(_Shell());
    await session.connect(secrets: _NoSecrets());
    await _pump(tester, session, beside: false, size: const Size(700, 600));
    await _settle(tester);
    expect(find.byType(TerminalHeader), findsNothing);
    expect(find.byType(TerminalStatusBar), findsNothing);
    expect(find.byType(TerminalConnectionLine), findsNothing);
    expect(
      find.descendant(
        of: find.byType(TerminalKeyBar),
        matching: find.byTooltip('Browse files'),
      ),
      findsOneWidget,
    );
  }, variant: _desktop);

  testWidgets('a tablet beside the sidebar has the header and keeps its keys', (
    tester,
  ) async {
    final session = _session(_Shell());
    await session.connect(secrets: _NoSecrets());
    await _pump(tester, session);
    await _settle(tester);
    expect(find.byType(TerminalHeader), findsOneWidget);
    expect(find.byType(TerminalStatusBar), findsOneWidget);
    expect(find.byType(TerminalKeyBar), findsOneWidget);
    expect(find.text('ESC'), findsOneWidget);
  }, variant: _android);

  testWidgets('a phone has no header, and a line over the key bar while the '
      'connection is not up', (tester) async {
    final shell = _Shell()..gate = Completer<void>();
    final session = _session(shell);
    await _pump(tester, session, beside: false, size: const Size(400, 800));
    expect(find.byType(TerminalHeader), findsNothing);
    expect(find.text('box is disconnected'), findsOneWidget);

    final connecting = session.connect(secrets: _NoSecrets());
    await tester.pump();
    expect(find.text('Connecting to box…'), findsOneWidget);
    shell.gate!.complete();
    await connecting;
    await _settle(tester);
    expect(find.textContaining('Connecting'), findsNothing);
    expect(find.textContaining('disconnected'), findsNothing);
    expect(find.text('ESC'), findsOneWidget);
  }, variant: _android);

  // What Files and Git follow a shell by (#1315): another connection to the
  // same server that hangs must not send them to the host's root.
  testWidgets('a followed folder stays where another connection hangs', (
    tester,
  ) async {
    final server = <TmuxPaneHost>[];
    final hosts = [TmuxPaneHost(server), TmuxPaneHost(server)];
    final shells = [for (final host in hosts) _session(host, tmux: true)];
    for (final shell in shells) {
      unawaited(shell.connect(secrets: _NoSecrets()));
    }
    await _settle(tester);
    final followed = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            // The first asks for both, and its connection has hung.
            for (final (i, shell) in shells.indexed)
              Expanded(
                child: ShellFolder(
                  shell: shell,
                  onFolder: (folder) {
                    if (i == 1) followed.add(folder);
                  },
                  builder: (context, _) => const SizedBox(),
                ),
              ),
          ],
        ),
      ),
    );
    await _settle(tester);
    hosts[0].hung = true;
    hosts[1].folder = '/srv/on';
    for (var i = 0; i < 300; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(followed.toSet(), {'/srv', '/srv/on'});
    expect(followed.last, '/srv/on');
    await tester.pumpWidget(const SizedBox());
    // The hung connection's own wait ends.
    await tester.pump(const Duration(seconds: 5));
  }, variant: _desktop);

  testWidgets('a tmux tab names its session, and reads the focused pane', (
    tester,
  ) async {
    final session = _session(TmuxPaneHost(), tmux: true);
    await _pump(tester, session);
    unawaited(session.connect(secrets: _NoSecrets()));
    await _settle(tester);
    final name = session.tmuxName;
    expect(_inHeader('tmux · $name'), findsOneWidget);
    expect(_inStatus('tmux $name'), findsOneWidget);
    expect(_inHeader('zsh'), findsOneWidget);
    expect(_inHeader('/srv'), findsOneWidget);
    final pane = session.tmux!.focused!.terminal;
    expect(_inStatus('${pane.viewWidth} × ${pane.viewHeight}'), findsOneWidget);
    expect(find.byType(TerminalView), findsOneWidget);
  }, variant: _desktop);

  testWidgets('a terminal of the sidebar whose program nothing pushes is '
      'headed by the program read here, and a name given wins', (tester) async {
    final names = TerminalNames.of('box');
    final list = Object();
    // No client to push with: a tmux before 3.2, say.
    void read(String title) => names.listed(
      list,
      'ade_w_p_1/ $title',
      (_) async => throw StateError('Not connected.'),
    );
    addTearDown(() => names.leave(list));
    final session = _session(TmuxPaneHost(), tmux: true, tmuxName: 'ade_w_p_1');
    await _pump(tester, session);
    unawaited(session.connect(secrets: _NoSecrets()));
    read('');
    await _settle(tester);
    expect(session.title, 'Terminal 1');
    expect(_inHeader('zsh'), findsOneWidget);
    expect(_inHeader('Terminal 1'), findsNothing);

    read('logs');
    await _settle(tester);
    expect(_inHeader('logs'), findsOneWidget);
  }, variant: _desktop);

  testWidgets('a header drops an old pushed name for the program read here '
      'once nothing is heard', (tester) async {
    final names = TerminalNames.of('box');
    final list = Object();
    final output = StreamController<Uint8List>(sync: true);
    addTearDown(() => names.leave(list));
    var opens = 0;
    names.listed(list, 'ade_w_p_1/ ', (_) async {
      // The one client; turned away from then on.
      if (opens++ > 0) throw StateError('Not connected.');
      return (output: output.stream, write: (Uint8List _) {}, close: () {});
    });
    final session = _session(TmuxPaneHost(), tmux: true, tmuxName: 'ade_w_p_1');
    await _pump(tester, session);
    unawaited(session.connect(secrets: _NoSecrets()));
    await _settle(tester);
    for (final line in [
      '%session-changed \$0 ade_w_p_1',
      '%subscription-changed jeansh-names \$0 - - - : ade_w_p_1=vim ',
    ]) {
      output.add(Uint8List.fromList(utf8.encode('$line\n')));
    }
    await _settle(tester);
    expect(_inHeader('vim'), findsOneWidget);

    // It ends before it says anything new, and no other comes.
    unawaited(output.close());
    await tester.pump(ShellFolder.every);
    await _settle(tester);
    expect(_inHeader('zsh'), findsOneWidget);
    expect(_inHeader('vim'), findsNothing);
  }, variant: _desktop);
}
