import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:xterm2/xterm.dart';

/// #997: a new terminal tab shows its first lines at once, with no scrolling.

const _prompt = r'dev $';

/// The host's tmux as the dock lists and makes its terminals.
class _Host {
  final sessions = <String>['ade_blur_svc_1'];

  Future<String> run(String command) async {
    if (command.contains('list-sessions')) {
      return [for (final s in sessions) '$s '].join('\n');
    }
    if (command.contains('new-session -d')) {
      sessions.add(RegExp(r"ade_blur_svc_\d+").firstMatch(command)![0]!);
      return 'ok';
    }
    return '';
  }
}

/// tmux's end of control mode for a session it has just made: tmux's own
/// 80x24, the shell's prompt on its first line, until the client says its size.
/// The capture of the pane, taken before that, is read together with the
/// layout that follows it, as happens against a real tmux.
class _Control {
  var _size = (80, 24);
  var _number = 0;
  final _output = StreamController<Uint8List>();
  final _held = <String>[];
  var _holding = false;

  /// The capture was taken at 24 rows and read with the new, smaller size.
  var resizedUnderCapture = false;

  Future<CommandChannel> open() async {
    scheduleMicrotask(() => _say([r'%session-changed $1 ade']));
    return (output: _output.stream, write: _answer, close: () {});
  }

  void _say(List<String> lines) {
    if (_holding) {
      _held.addAll(lines);
      return;
    }
    _output.add(Uint8List.fromList(utf8.encode('${lines.join('\n')}\n')));
  }

  String get _layout => 'b25d,${_size.$1}x${_size.$2},0,0,1';

  void _answer(Uint8List data) {
    for (final command in utf8.decode(data).trim().split('\n')) {
      final number = ++_number;
      var body = <String>[];
      if (command.startsWith('display -p "#{window_id}')) {
        body = ['@1\t$_layout\t%1'];
      } else if (command.startsWith('display -p -t %1')) {
        final values = {
          'cursor_flag': '1',
          'pane_width': '${_size.$1}',
          'pane_height': '${_size.$2}',
        };
        body = [
          RegExp(r'#\{(\w+)\}')
              .allMatches(command)
              .map((m) => values[m[1]] ?? '0')
              .join('\t'),
        ];
      } else if (command.startsWith('capture-pane')) {
        _holding = _size == (80, 24);
        body = [_prompt, for (var i = 1; i < _size.$2; i++) ''];
      }
      final size = RegExp(r'^refresh-client -C (\d+)x(\d+)')
          .firstMatch(command);
      final reply = [
        '%begin 1789000000 $number 1',
        ...body,
        '%end 1789000000 $number 1',
      ];
      if (size == null) {
        _say(reply);
        continue;
      }
      _size = (int.parse(size[1]!), int.parse(size[2]!));
      final release = _holding;
      _holding = false;
      resizedUnderCapture |= release;
      _say([
        if (release) ..._held,
        ...reply,
        '%layout-change @1 $_layout $_layout *',
      ]);
      _held.clear();
    }
  }
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a new terminal tab in the Agent panel paints its first line in '
      'view, with nothing to scroll', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    // The Mac's title bar band, which the Agent window's page keeps.
    tester.view.padding = const FakeViewPadding(top: 28);
    addTearDown(tester.view.reset);
    final host = _Host();
    final controls = <String, _Control>{};
    const project = AgentProject(id: 'svc', name: 'svc', path: '/srv/svc');
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              height: 260,
              child: AgentTerminalDock(
                workspace: const Workspace(
                  id: 'blur',
                  name: 'blur',
                  projects: [project],
                ),
                project: project,
                run: host.run,
                open: (command, cols, rows) async =>
                    throw StateError('a pty was opened'),
                openCommand: (command) {
                  final name = RegExp(r'ade_blur_svc_\d+')
                      .firstMatch(command)![0]!;
                  return (controls[name] = _Control()).open();
                },
              ),
            ),
          ),
        ),
      ),
    );
    await _frames(tester);

    await tester.tap(find.byKey(const ValueKey('terminal-add')));
    await _frames(tester);

    expect(controls['ade_blur_svc_2']!.resizedUnderCapture, isTrue);
    // Only the tab on show: the first one is offstage.
    final view = find.byType(TerminalView);
    final terminal = tester.widget<TerminalView>(view).terminal;
    expect(terminal.viewHeight, lessThan(24), reason: 'a panel, not 80x24');
    expect(terminal.buffer.lines[0].getText().trim(), _prompt);
    expect(
      terminal.buffer.lines.length,
      terminal.viewHeight,
      reason: 'nothing scrolled off',
    );
    final scroll = tester.state<ScrollableState>(
      find.descendant(of: view, matching: find.byType(Scrollable)),
    );
    expect(scroll.position.pixels, 0);
    final render = tester.state<TerminalViewState>(view).renderTerminal;
    final first = render.getOffset(CellOffset(0, 0)).dy;
    expect(first, greaterThanOrEqualTo(0));
    expect(first + render.cellSize.height, lessThan(render.size.height));
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
