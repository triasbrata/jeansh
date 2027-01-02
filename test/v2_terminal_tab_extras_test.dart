import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/pane_chrome.dart';
import 'package:sshbox/src/ui/right_click.dart';
import 'package:sshbox/src/ui/terminal_page.dart';
import 'package:sshbox/src/ui/termul/tui_progress.dart';
import 'package:sshbox/src/ui/termul/tui_terminal_chrome.dart';
import 'package:sshbox/src/ui/termul/tui_toast.dart';
import 'package:sshbox/src/ui/v2/shell_scope.dart';
import 'package:sshbox/src/ui/v2/terminal_bars.dart';
import 'package:sshbox/src/ui/v2/terminal_find.dart';
import 'package:xterm2/xterm.dart';

import 'support/tmux_pane_host.dart';

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String? value) async {}
  @override
  Future<void> purgeHost(String hostId) async {}
}

class _PingShell
    implements SessionTransport, TerminalSession, CommandCapable, PingCapable {
  _PingShell({
    this.latency = const Duration(milliseconds: 18),
    this.succeedOnAttempt,
  });

  final Duration latency;

  /// If set, connect succeeds once attempt count reaches this number.
  final int? succeedOnAttempt;

  int connectCalls = 0;
  bool shouldFail = false;

  @override
  final ValueNotifier<SessionStatus> status =
      ValueNotifier(SessionStatus.connected);
  @override
  Stream<String> get output => const Stream.empty();
  @override
  String? failure;

  void drop([String reason = 'Network unreachable']) {
    failure = reason;
    status.value = SessionStatus.failed;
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
  }) async {
    connectCalls++;
    if (shouldFail &&
        (succeedOnAttempt == null || connectCalls < succeedOnAttempt!)) {
      throw const SshSessionException('Connection refused');
    }
    status.value = SessionStatus.connected;
    failure = null;
    return this;
  }

  @override
  Future<Duration> ping() async => latency;

  @override
  void send(String data) {}

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}

  @override
  Future<void> dispose() async {}

  @override
  Stream<String> run(String command, {bool pty = false}) =>
      Stream.value('sshbox\t42\t0\t-zsh\t/home/me/app');
}

class _SplittableTmuxHost extends TmuxPaneHost {
  final _extra = StreamController<Uint8List>();
  var _nextId = 1;
  var _hasTwo = false;

  @override
  Future<CommandChannel> open(String command) async {
    session ??= RegExp(r'sshbox-[a-z0-9]+').firstMatch(command)?.group(0);
    void send(String line) =>
        _extra.add(Uint8List.fromList(utf8.encode('$line\n')));
    send('%session-changed \$1 sshbox-test');
    return (
      output: _extra.stream,
      write: (data) {
        for (final cmd in utf8.decode(data).trim().split('\n')) {
          commands.add(cmd);
          if (hung) continue;
          final n = ++_nextId;
          if (cmd.startsWith('split-window')) {
            _hasTwo = true;
            send('%begin 1789000000 $n 1');
            send('%end 1789000000 $n 1');
            send(
              '%layout-change @1 '
              'b25d,80x24,0,0{40x24,0,0,1,39x24,41,0,2} '
              'b25d,80x24,0,0{40x24,0,0,1,39x24,41,0,2} ',
            );
            continue;
          }
          send('%begin 1789000000 $n 1');
          if (cmd.startsWith('display -p "#{window_id}')) {
            send(
              _hasTwo
                  ? '@1\tb25d,80x24,0,0{40x24,0,0,1,39x24,41,0,2}\t%2'
                  : '@1\tb25d,80x24,0,0,1\t%1',
            );
          } else if (cmd == "display-message -p '#{session_attached}'") {
            send('$attached');
          } else if (cmd.contains('#{default-shell}')) {
            send('/bin/zsh\t$program\t$folder');
          }
          send('%end 1789000000 $n 1');
        }
      },
      close: () {},
    );
  }
}

LiveSession _session(
  SessionTransport transport, {
  bool tmux = false,
  String wolMac = '',
}) {
  final session = LiveSession(
    host: HostProfile(
      id: 'box',
      label: 'box',
      host: '10.0.2.2',
      username: 'me',
      useTmux: tmux,
      wolMac: wolMac,
    ),
    transport: (_, _) => transport,
  );
  addTearDown(session.dispose);
  return session;
}

Future<void> _pumpPage(
  WidgetTester tester,
  LiveSession session, {
  bool beside = true,
  Size size = const Size(1000, 700),
  VoidCallback? onClose,
  TuiToastController? toasts,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final toastCtl = toasts ?? TuiToastController();
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => TuiToastHost(
        controller: toastCtl,
        child: child!,
      ),
      home: ShellScope(
        beside: beside,
        child: TabMenu(
          items: () => const [],
          actions: () => TabActions(
            splitSideBySide: () {},
            splitStacked: () {},
            swap: () {},
            close: onClose ?? () {},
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

Future<void> _settle(WidgetTester tester, [int steps = 6]) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpReconnect(WidgetTester tester, [int steps = 12]) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
    await tester.pump();
  }
}

final _desktop = TargetPlatformVariant.only(TargetPlatform.linux);
final _android = TargetPlatformVariant.only(TargetPlatform.android);

void main() {
  group('TerminalFinder unit tests', () {
    test('empty query returns no matches and empty label', () {
      final terminal = Terminal(maxLines: 100);
      terminal.write('hello world\r\n');
      final finder = TerminalFinder()..attach(terminal);
      expect(finder.matches, isEmpty);
      expect(finder.current, isNull);
      expect(finder.countLabel, isEmpty);
    });

    test('finds case-insensitive matches and wraps next/previous', () {
      final terminal = Terminal(maxLines: 100);
      terminal.write('Alpha beta alpha\r\n');
      terminal.write('gamma ALPHA\r\n');
      final finder = TerminalFinder()..search('alpha', terminal: terminal);

      expect(finder.matches, hasLength(3));
      expect(finder.countLabel, '1/3');
      expect(finder.current, (line: 0, start: 0, end: 5));

      finder.next();
      expect(finder.countLabel, '2/3');
      expect(finder.current, (line: 0, start: 11, end: 16));

      finder.next();
      expect(finder.countLabel, '3/3');
      expect(finder.current, (line: 1, start: 6, end: 11));

      // Wrap forward.
      finder.next();
      expect(finder.countLabel, '1/3');

      // Wrap backward.
      finder.previous();
      expect(finder.countLabel, '3/3');
    });

    test('no matches label and clear', () {
      final terminal = Terminal(maxLines: 100);
      terminal.write('nothing here\r\n');
      final finder = TerminalFinder()..search('xyz', terminal: terminal);
      expect(finder.matches, isEmpty);
      expect(finder.countLabel, 'No matches');

      finder.clear();
      expect(finder.query, isEmpty);
      expect(finder.countLabel, isEmpty);
    });
  });

  group('Find in terminal (S17)', () {
    testWidgets('header button opens find bar, cycles matches, and closes', (
      tester,
    ) async {
      final session = _session(_PingShell());
      await session.connect(secrets: _NoSecrets());
      session.terminal.write('error one\r\nok line\r\nERROR two\r\n');
      await _pumpPage(tester, session);
      await _settle(tester);

      expect(find.byType(TuiTerminalFindBar), findsNothing);
      await tester.tap(find.byTooltip('Find in terminal'));
      await _settle(tester);

      expect(find.byType(TuiTerminalFindBar), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('terminal-find-input')),
        'error',
      );
      await _settle(tester);

      expect(find.text('1/2'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('terminal-find-next')));
      await _settle(tester);
      expect(find.text('2/2'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('terminal-find-prev')));
      await _settle(tester);
      expect(find.text('1/2'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('terminal-find-close')));
      await _settle(tester);
      expect(find.byType(TuiTerminalFindBar), findsNothing);
    }, variant: _desktop);
  });

  group('Latency in status bar (S17)', () {
    testWidgets('displays measured round-trip ms when connected', (
      tester,
    ) async {
      final shell = _PingShell(latency: const Duration(milliseconds: 18));
      final session = _session(shell);
      await session.connect(secrets: _NoSecrets());
      await _pumpPage(tester, session);
      await _settle(tester);

      expect(
        find.descendant(
          of: find.byType(TerminalStatusBar),
          matching: find.text('box · 18 ms'),
        ),
        findsOneWidget,
      );
    }, variant: _desktop);

    test('measureLatency returns null when disconnected', () async {
      final session = _session(_PingShell());
      expect(await session.measureLatency(), isNull);
      expect(session.latencyMs, isNull);
    });
  });

  group('Automatic reconnect (S17 & S22p)', () {
    late List<Duration> savedDelays;

    setUp(() {
      savedDelays = LiveSession.reconnectDelays;
      LiveSession.reconnectDelays = const [Duration(milliseconds: 10)];
    });

    tearDown(() {
      LiveSession.reconnectDelays = savedDelays;
    });

    testWidgets('desktop shows reconnecting card, then Connection lost with '
        'Reconnect and Close tab after 5 failed tries', (tester) async {
      var closed = false;
      final shell = _PingShell();
      final session = _session(shell);
      await session.connect(secrets: _NoSecrets());
      await _pumpPage(tester, session, onClose: () => closed = true);
      await _settle(tester);

      shell.shouldFail = true;
      shell.drop();
      await tester.pump();

      expect(find.text('Reconnecting to box…'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(TerminalStatusBar),
          matching: find.byType(TuiSpinner),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(TerminalStatusBar),
          matching: find.text('box · reconnecting (1/5)…'),
        ),
        findsOneWidget,
      );

      // Let all 5 attempts run.
      await _pumpReconnect(tester);

      expect(session.reconnectFailed, isTrue);
      expect(find.text('Connection lost'), findsOneWidget);
      expect(find.byKey(const ValueKey('reconnect-retry')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('reconnect-close-tab')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(TerminalStatusBar),
          matching: find.text('box · offline'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('reconnect-close-tab')));
      await tester.pump();
      expect(closed, isTrue);
    }, variant: _desktop);

    testWidgets('desktop cancel stops auto-reconnect', (tester) async {
      LiveSession.reconnectDelays = const [Duration(seconds: 10)];
      final shell = _PingShell();
      final session = _session(shell);
      await session.connect(secrets: _NoSecrets());
      await _pumpPage(tester, session);
      await _settle(tester);

      shell.shouldFail = true;
      shell.drop();
      await tester.pump();

      expect(session.reconnecting, isTrue);
      await tester.tap(find.byKey(const ValueKey('reconnect-cancel')));
      await tester.pump();

      expect(session.reconnecting, isFalse);
      expect(find.text('Reconnecting to box…'), findsNothing);
    }, variant: _desktop);

    testWidgets('shows success toast when auto-reconnect succeeds', (
      tester,
    ) async {
      final shell = _PingShell(succeedOnAttempt: 3);
      final session = _session(shell);
      await session.connect(secrets: _NoSecrets());
      await _pumpPage(tester, session);
      await _settle(tester);

      shell.shouldFail = true;
      shell.drop();
      await _pumpReconnect(tester);

      expect(session.isConnected, isTrue);
      expect(find.text('Reconnected'), findsOneWidget);
      expect(find.byType(TuiReconnectCard), findsNothing);
    }, variant: _desktop);

    testWidgets('phone shows reconnecting pill and Couldn\'t reconnect dialog '
        'after 5 tries', (tester) async {
      var closed = false;
      final shell = _PingShell();
      final session = _session(shell, wolMac: 'aa:bb:cc:dd:ee:ff');
      await session.connect(secrets: _NoSecrets());
      await _pumpPage(
        tester,
        session,
        beside: false,
        size: const Size(400, 800),
        onClose: () => closed = true,
      );
      await _settle(tester);

      shell.shouldFail = true;
      shell.drop();
      await tester.pump();

      expect(find.text('Reconnecting… (1 of 5)'), findsOneWidget);

      await _pumpReconnect(tester);

      expect(find.text("Couldn't reconnect"), findsOneWidget);
      expect(
        find.text('box did not answer after 5 tries.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('dialog-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('dialog-wake')), findsOneWidget);
      expect(find.byKey(const ValueKey('dialog-close-tab')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('dialog-close-tab')));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
    }, variant: _android);

    testWidgets('TuiReconnectDialog omits Wake host when MAC is unknown and '
        'mentions tmux when active', (tester) async {
      var retried = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showTuiReconnectDialog(
                  context,
                  hostName: 'dev-box',
                  attempts: 5,
                  hasTmux: true,
                  onRetry: () => retried = true,
                  onCloseTab: () {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text("Couldn't reconnect"), findsOneWidget);
      expect(
        find.text(
          'dev-box did not answer after 5 tries. '
          'The tmux session keeps running on the host.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('dialog-wake')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('dialog-retry')));
      await tester.pumpAndSettle();
      expect(retried, isTrue);
    });
  });

  group('Phone pane chip and sheet (S22p)', () {
    testWidgets('shows 1/2 chip in split and switches panes via sheet', (
      tester,
    ) async {
      final host = _SplittableTmuxHost();
      final session = _session(host, tmux: true);
      await _pumpPage(
        tester,
        session,
        beside: false,
        size: const Size(400, 800),
      );
      unawaited(session.connect(secrets: _NoSecrets()));
      await _settle(tester, 10);

      // Split into 2 panes.
      await session.tmux!.split(sideBySide: true);
      await _settle(tester, 10);

      expect(session.tmux!.panes, hasLength(2));
      expect(find.byKey(const ValueKey('phone-pane-chip')), findsOneWidget);
      expect(find.text('1/2'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('phone-pane-chip')));
      await tester.pumpAndSettle();

      expect(find.text('Panes'), findsOneWidget);
      expect(find.text('Split pane'), findsOneWidget);
      expect(find.text('Close pane'), findsOneWidget);

      await tester.tap(find.textContaining('2 · '));
      await tester.pumpAndSettle();

      expect(find.text('2/2'), findsOneWidget);
    }, variant: _android);
  });

  group('Pane title bars in a split (S18)', () {
    setUp(() => PaneChrome.debugAlwaysExpanded = true);
    tearDown(() => PaneChrome.debugAlwaysExpanded = false);

    testWidgets('desktop tmux split shows pane title bars with menu and close',
        (tester) async {
      final host = _SplittableTmuxHost();
      final session = _session(host, tmux: true);
      await _pumpPage(tester, session);
      unawaited(session.connect(secrets: _NoSecrets()));
      await _settle(tester, 10);

      // Single pane has no title bar.
      expect(find.byKey(const ValueKey('pane-title-bar')), findsNothing);

      // Split into 2 panes.
      await session.tmux!.split(sideBySide: true);
      await _settle(tester, 10);

      expect(find.byKey(const ValueKey('pane-title-bar')), findsNWidgets(2));
      expect(find.byKey(const ValueKey('pane options')), findsNWidgets(2));
      expect(find.byKey(const ValueKey('pane close')), findsNWidgets(2));

      // Open pane options menu.
      await tester.tap(find.byKey(const ValueKey('pane options')).first);
      await tester.pumpAndSettle();
      expect(find.text('Split right'), findsOneWidget);
      expect(find.text('Split down'), findsOneWidget);
      expect(find.text('Swap with next pane'), findsOneWidget);
      expect(find.text('Close pane'), findsOneWidget);
    }, variant: _desktop);
  });
}
