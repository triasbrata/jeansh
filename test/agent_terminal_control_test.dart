import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/services.dart' show Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/session/tmux.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart';
import 'package:sshbox/src/ui/pane_chrome.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:xterm2/xterm.dart';

/// The terminal under an agent runs tmux's control mode, as a normal tab's
/// does: Jeansh draws the panes, so tmux's own status bar never appears.
/// tmux's end of it is a stand-in answering each command with an empty reply
/// and the layout to the question of where things stand.
class _Tmux {
  _Tmux(this.layout);

  final String layout;
  final _output = StreamController<Uint8List>();
  final commands = <String>[];
  final opened = <String>[];
  var _number = 0;

  late final CommandChannel channel = (
    output: _output.stream,
    write: _answer,
    close: () {},
  );

  Future<CommandChannel> open(String command) async {
    opened.add(command);
    scheduleMicrotask(() => say(r'%session-changed $1 ade_blur_svc_1'));
    return channel;
  }

  void say(String line) =>
      _output.add(Uint8List.fromList(utf8.encode('$line\n')));

  void _answer(Uint8List data) {
    for (final command in utf8.decode(data).trim().split('\n')) {
      commands.add(command);
      final number = ++_number;
      final reply = ['%begin 1789000000 $number 1'];
      if (command.startsWith('display -p "#{window_id}')) {
        reply.add('@1\t$layout\t%1');
      }
      reply.add('%end 1789000000 $number 1');
      reply.forEach(say);
    }
  }
}

Future<void> _frames(WidgetTester tester, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUp(() => PaneChrome.debugAlwaysExpanded = true);
  tearDown(() => PaneChrome.debugAlwaysExpanded = false);

  test('the dock runs the same control-mode client a tab does, in the '
      "agent's folder, with the window following the client that moved", () {
    final dock = TmuxSession.agentCommand('ade_blur_svc_1', "/srv/it's");
    expect(dock, contains(' -u -C '));
    // The folder is entered, not given to tmux's -c (#1046).
    expect(dock, contains('${TmuxSession.enterFolder}exec "\$t" -u -C '));
    expect(dock, contains('new-session -A -s "\$n" \\; set-option'));
    expect(dock, contains(r'set-option window-size latest'));
    // The name and the folder are arguments, never script.
    expect(dock, endsWith(r"""2>&1' sh 'ade_blur_svc_1' '/srv/it'\''s'"""));
    // It is not plain tmux in a pty: that draws tmux's status bar.
    expect(dock, isNot(contains('exec "\$t" -u new-session')));
    // A normal tab's own command is untouched.
    final tab = TmuxSession.command('sshbox-abc');
    expect(tab, isNot(contains('window-size')));
    expect(tab, isNot(contains('cd -- ')));
    expect(tab, endsWith('new-session -A -s "\$n" 2>&1\' sh \'sshbox-abc\''));
  });

  Future<(_Tmux, ValueNotifier<AgentTerminalInput?>)> pump(
    WidgetTester tester,
    String layout,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tmux = _Tmux(layout);
    final input = ValueNotifier<AgentTerminalInput?>(null);
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: SizedBox(
            height: 600,
            child: AgentTerminalView(
              name: 'ade_blur_svc_1',
              folder: '/srv/svc',
              typeInto: input,
              open: (command, cols, rows) async =>
                  throw StateError('a pty was opened: $command'),
              openCommand: tmux.open,
            ),
          ),
        ),
      ),
    );
    await _frames(tester);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
    });
    return (tmux, input);
  }

  testWidgets('it attaches in control mode, draws what the pane writes and '
      'opens no pty', (tester) async {
    final (tmux, _) = await pump(tester, 'b25d,80x24,0,0,1');
    expect(tmux.opened, hasLength(1));
    expect(tmux.opened.single, contains(' -C '));
    expect(tmux.opened.single, contains("'ade_blur_svc_1' '/srv/svc'"));

    tmux.say(r'%output %1 hello\040there');
    await _frames(tester);
    final terminal = tester
        .widget<TerminalView>(find.byType(TerminalView))
        .terminal;
    expect(terminal.buffer.lines[0].getText(), startsWith('hello there'));
  });

  testWidgets('text for the terminal is typed into the pane once tmux has '
      'attached', (tester) async {
    final (tmux, input) = await pump(tester, 'b25d,80x24,0,0,1');
    input.value = const AgentTerminalInput(
      wsId: 'x',
      projectId: 'y',
      text: 'ls -la',
    );
    await _frames(tester);
    expect(input.value, isNull, reason: 'taken');
    expect(tmux.commands.any((c) => c.contains('send-keys')), isTrue);
    expect(tmux.commands.join('\n'), contains('6c'));
  });

  testWidgets('a window split in two draws both panes, as a tab does', (
    tester,
  ) async {
    await pump(tester, 'b25d,80x24,0,0{40x24,0,0,1,39x24,41,0,2}');
    expect(find.byType(TerminalView), findsNWidgets(2));
  });

  testWidgets(
    'a click on the terminal takes the typing from a box that had it',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final tmux = _Tmux('b25d,80x24,0,0,1');
      final box = FocusNode();
      addTearDown(box.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: Column(
              children: [
                TextField(focusNode: box),
                SizedBox(
                  height: 500,
                  child: AgentTerminalView(
                    name: 'ade_blur_svc_1',
                    folder: '/srv/svc',
                    typeInto: ValueNotifier(null),
                    open: (command, cols, rows) async =>
                        throw StateError('a pty was opened'),
                    openCommand: tmux.open,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await _frames(tester);
      box.requestFocus();
      await tester.pump();
      expect(box.hasFocus, isTrue);
      final mouse = await tester.startGesture(
        tester.getCenter(find.byType(TerminalView)),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.up();
      await _frames(tester, 3);
      expect(box.hasFocus, isFalse, reason: 'the click moved the typing');
      final view = tester.widget<TerminalView>(find.byType(TerminalView));
      expect(view.focusNode!.hasFocus, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('the pane menu splits the terminal through tmux and offers '
      'Close pane once there are two', (tester) async {
    final (tmux, _) = await pump(tester, 'b25d,80x24,0,0,1');
    final click = await tester.startGesture(
      tester.getCenter(find.byType(TerminalView)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await click.up();
    await tester.pumpAndSettle();
    expect(find.text('Split pane vertically'), findsOneWidget);
    await tester.tap(find.text('Split pane vertically'));
    await tester.pumpAndSettle();
    await _frames(tester);
    expect(
      tmux.commands.any(
        (c) => c.startsWith('split-window -h -t %1 -c "#{pane_current_path}"'),
      ),
      isTrue,
      reason: tmux.commands.join(' | '),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('with two panes the menu closes the focused one through tmux', (
    tester,
  ) async {
    final (tmux, _) = await pump(
      tester,
      'b25d,80x24,0,0{40x24,0,0,1,39x24,41,0,2}',
    );
    final click = await tester.startGesture(
      tester.getCenter(find.byType(TerminalView).first),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await click.up();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Close pane'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close pane'));
    await tester.pumpAndSettle();
    await _frames(tester);
    expect(
      tmux.commands.any((c) => c.startsWith('kill-pane -t %1')),
      isTrue,
      reason: tmux.commands.join(' | '),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
