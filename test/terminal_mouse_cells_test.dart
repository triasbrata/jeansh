import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/terminal_page.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:xterm2/xterm.dart';

/// #996: the cell a program is told of is the cell drawn under the pointer.
///
/// Every page here has a top inset, as a page of the Mac's Agent window does
/// under the title bar's band.
const _band = 28.0;

/// tmux's end of control mode: one window, [split] into a pane over another or
/// not, taking whatever size the client says it has.
class _Tmux {
  _Tmux({this.split = false});

  final bool split;
  final _output = StreamController<Uint8List>();
  final sent = StringBuffer();
  var _number = 0;
  var _size = (80, 24);

  Future<CommandChannel> open(String command) async {
    scheduleMicrotask(() => say(r'%session-changed $1 ade'));
    return (output: _output.stream, write: _answer, close: () {});
  }

  void say(String line) =>
      _output.add(Uint8List.fromList(utf8.encode('$line\n')));

  String get _layout {
    final (w, h) = _size;
    if (!split) return 'b25d,${w}x$h,0,0,1';
    final top = h ~/ 2;
    return 'b25d,${w}x$h,0,0[${w}x$top,0,0,1,'
        '${w}x${h - top - 1},0,${top + 1},2]';
  }

  void _answer(Uint8List data) {
    for (final command in utf8.decode(data).trim().split('\n')) {
      final number = ++_number;
      say('%begin 1789000000 $number 1');
      if (command.startsWith('display -p "#{window_id}')) {
        say('@1\t$_layout\t%1');
      } else if (command.contains('mouse_button_flag')) {
        say('0\t1\t0\t1\t0\t1');
      }
      say('%end 1789000000 $number 1');
      final size = RegExp(r'^refresh-client -C (\d+)x(\d+)')
          .firstMatch(command);
      if (size != null) {
        _size = (int.parse(size[1]!), int.parse(size[2]!));
        say('%layout-change @1 $_layout $_layout *');
      }
      final keys = RegExp(r'^send-keys -t %\d+ -H (.*)$').firstMatch(command);
      if (keys != null) {
        sent.write(
          utf8.decode([
            for (final hex in keys[1]!.split(' ')) int.parse(hex, radix: 16),
          ]),
        );
      }
    }
  }
}

/// Claude Code's fullscreen view: the alternate screen, drags tracked, SGR.
const _modes = r'\033[?1049h\033[?1002h\033[?1006h';

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// Drags from one cell of the screen to another, each at the middle of where
/// that cell is painted.
Future<void> _drag(
  WidgetTester tester,
  Finder view,
  (int, int) from,
  (int, int) to,
) async {
  final render = tester.state<TerminalViewState>(view).renderTerminal;
  final terminal = tester.widget<TerminalView>(view).terminal;
  final scrolledBack = terminal.buffer.lines.length - terminal.viewHeight;
  Offset middle((int, int) cell) => render.localToGlobal(
    render.getOffset(CellOffset(cell.$1, scrolledBack + cell.$2)) +
        render.cellSize.center(Offset.zero),
  );

  final mouse = await tester.startGesture(
    middle(from),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  await mouse.moveTo(middle(to));
  await tester.pump();
  await mouse.up();
  await tester.pump(const Duration(milliseconds: 700));
}

/// What a drag between those cells tells the program, in SGR.
String _reports((int, int) from, (int, int) to) =>
    '\x1b[<0;${from.$1 + 1};${from.$2 + 1}M'
    '\x1b[<32;${to.$1 + 1};${to.$2 + 1}M'
    '\x1b[<0;${to.$1 + 1};${to.$2 + 1}m';

/// Every row of the terminal has room to be drawn: xterm2 cuts off at its own
/// padding, so an inset it took for padding would hide the top rows.
void _expectWholeGrid(WidgetTester tester, Finder view) {
  final render = tester.state<TerminalViewState>(view).renderTerminal;
  final all = Offset.zero & render.size;
  expect(
    render,
    paints
      ..clipRect(rect: all)
      ..clipRect(rect: all),
  );
}

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String? value) async {}
  @override
  Future<void> purgeHost(String hostId) async {}
}

class _Shell implements SessionTransport, TerminalSession {
  final sent = StringBuffer();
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
  String? get failure => null;
  @override
  void send(String data) => sent.write(data);
  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}
  @override
  Future<void> dispose() async {}
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => terminalSettings.value = TerminalSettings.defaultStyle);

  void window(WidgetTester tester) {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: _band);
    addTearDown(tester.view.reset);
  }

  for (final (split, fontSize) in [
    (false, 13.0),
    (false, 19.0),
    (true, 13.0),
  ]) {
    testWidgets('agent terminal${split ? ', split' : ''}, font $fontSize: a '
        'drag reports the cells under the pointer, resized too', (
      tester,
    ) async {
      window(tester);
      terminalSettings.value = terminalStyleOf('monospace', fontSize);
      final tmux = _Tmux(split: split);
      final height = ValueNotifier(600.0);
      addTearDown(height.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ValueListenableBuilder(
                valueListenable: height,
                builder: (context, height, _) => SizedBox(
                  height: height,
                  child: AgentTerminalView(
                    name: 'ade',
                    folder: '/srv/svc',
                    open: (command, cols, rows) async =>
                        throw StateError('a pty was opened'),
                    openCommand: tmux.open,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _frames(tester);
      tmux.say('%output %1 $_modes');
      if (split) tmux.say('%output %2 $_modes');
      await _frames(tester);
      // The bottom pane of a split: its cells are counted from its own top.
      final view = find.byType(TerminalView).last;

      for (final size in [600.0, 430.0]) {
        height.value = size;
        await _frames(tester);
        tmux.sent.clear();
        await _drag(tester, view, (3, 2), (20, 5));
        expect(
          tmux.sent.toString(),
          _reports((3, 2), (20, 5)),
          reason: '$size',
        );
        _expectWholeGrid(tester, view);
      }
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  testWidgets(
    'a normal tab: a drag reports the cells under the pointer, resized too',
    (tester) async {
      window(tester);
      final shell = _Shell();
      final session = LiveSession(
        host: const HostProfile(
          id: 'h',
          label: 'box',
          host: '192.0.2.1',
          username: 'me',
        ),
        transport: (_, _) => shell,
      );
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: TerminalPage(
            session: session,
            secrets: _NoSecrets(),
            onOpenFile: (path, {line}) {},
            onOpenWeb: (_) {},
            onOpenChat: () {},
            onOpenGit: () {},
            onOpenDiff: (_) {},
            onSaveFileRoot: (_) async {},
          ),
        ),
      );
      await session.connect(secrets: _NoSecrets());
      await tester.pump();
      session.terminal.write('\x1b[?1049h\x1b[?1002h\x1b[?1006h');
      await _frames(tester);
      final view = find.byType(TerminalView);

      for (final size in [const Size(1200, 900), const Size(900, 620)]) {
        tester.view.physicalSize = size;
        await _frames(tester);
        shell.sent.clear();
        await _drag(tester, view, (3, 2), (20, 5));
        expect(
          shell.sent.toString(),
          _reports((3, 2), (20, 5)),
          reason: '$size',
        );
        _expectWholeGrid(tester, view);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
