import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/session/tmux_stuck.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:xterm2/xterm.dart';

/// #1085: a tmux that will not give a terminal is said in words, with a way
/// to try again and a way to do without it.

const _ending = 'server exited unexpectedly';

/// The host: what its tmux answers, and the channels opened on it.
class _Host {
  /// What making a session prints, and what attaching one does; `ok` and an
  /// attach that works once empty.
  final makes = <String>[];
  final attaches = <String>[];

  /// What the look at a stuck server says.
  var look = 'stuck';

  final sessions = <String>[];
  var made = 0;
  var looked = 0;
  var attached = 0;
  final ptys = <String>[];

  Future<String> run(String command) async {
    if (command == clearStuckTmuxCommand) {
      looked++;
      return '$look\n';
    }
    if (command.contains('list-sessions')) {
      return [for (final s in sessions) '$s '].join('\n');
    }
    if (command.contains('new-session -d')) {
      made++;
      if (makes.isNotEmpty) return makes.removeAt(0);
      sessions.add(RegExp(r'ade_blur_svc_\d+').firstMatch(command)![0]!);
      return 'ok';
    }
    return '';
  }

  /// tmux's end of control mode: what it was told to say and then gone, or a
  /// session with one pane.
  Future<CommandChannel> open(String command) async {
    // The client that only listens for program names (#1226) is no terminal's.
    if (command.contains('ignore-size')) {
      return (
        output: const Stream<Uint8List>.empty(),
        write: (Uint8List _) {},
        close: () {},
      );
    }
    attached++;
    final output = StreamController<Uint8List>();
    void say(String line) =>
        output.add(Uint8List.fromList(utf8.encode('$line\n')));
    if (attaches.isNotEmpty) {
      final said = attaches.removeAt(0);
      scheduleMicrotask(() {
        say(said);
        unawaited(output.close());
      });
      return (output: output.stream, write: (Uint8List _) {}, close: () {});
    }
    scheduleMicrotask(() => say(r'%session-changed $1 ade'));
    var number = 0;
    return (
      output: output.stream,
      write: (Uint8List data) {
        for (final c in utf8.decode(data).trim().split('\n')) {
          say('%begin 1 ${++number} 1');
          if (c.startsWith('display -p "#{window_id}')) {
            say('@1\tb25d,80x24,0,0,1\t%1');
          }
          say('%end 1 $number 1');
        }
      },
      close: () {},
    );
  }

  Future<CommandChannel> pty(String command, int columns, int rows) async {
    ptys.add(command);
    final output = StreamController<Uint8List>();
    return (output: output.stream, write: (Uint8List _) {}, close: () {});
  }
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

const _project = AgentProject(id: 'svc', name: 'svc', path: '/srv/svc');

Future<void> _dock(WidgetTester tester, _Host host) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(
        body: SizedBox(
          height: 400,
          child: AgentTerminalDock(
            workspace: const Workspace(
              id: 'blur',
              name: 'blur',
              projects: [_project],
            ),
            project: _project,
            run: host.run,
            open: host.pty,
            openCommand: host.open,
          ),
        ),
      ),
    ),
  );
  addTearDown(() => tester.pumpWidget(const SizedBox()));
  await _frames(tester);
}

final _again = find.text('Try again');
final _without = find.text('Open without tmux');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a server that cannot be cleared is said in words, with Try '
      'again', (tester) async {
    final host = _Host()..makes.addAll([_ending, _ending]);
    await _dock(tester, host);

    expect(find.text(tmuxStuck), findsOneWidget);
    expect(find.textContaining(_ending), findsNothing);
    expect(_without, findsOneWidget);
    expect(host.looked, 1);
    // The dock reads the list again every few seconds, and it stays said.
    await tester.pump(const Duration(seconds: 6));
    expect(find.text(tmuxStuck), findsOneWidget);

    expect(host.made, 1, reason: 'not made again while it is stuck');
    await tester.tap(_again);
    await _frames(tester);
    expect((host.made, host.looked), (2, 2), reason: 'asked and looked again');
    expect(find.text(tmuxStuck), findsOneWidget);

    await tester.tap(_again);
    await _frames(tester);
    expect(host.made, 3);
    expect(find.text(tmuxStuck), findsNothing);
    expect(find.byType(TerminalView), findsOneWidget);
  });

  testWidgets('Open without tmux opens a plain shell in the folder', (
    tester,
  ) async {
    final host = _Host()..makes.addAll([_ending]);
    await _dock(tester, host);

    await tester.tap(_without);
    await _frames(tester);

    expect(host.ptys, [terminalPlainCommand('/srv/svc')]);
    expect(host.attached, 0, reason: 'no tmux at all');
    expect(find.byType(TerminalView), findsOneWidget);
    expect(find.text('These end when this window closes'), findsOneWidget);
    expect(find.byKey(const ValueKey('terminal-split-right')), findsNothing);
    // It is this window's own, so a look at the host's list leaves it.
    await tester.pump(const Duration(seconds: 6));
    expect(find.byType(TerminalView), findsOneWidget);
    expect(host.ptys, hasLength(1));
  });

  testWidgets('any other tmux error has both buttons too, and no look', (
    tester,
  ) async {
    final host = _Host()..makes.add('create session failed: no space left');
    await _dock(tester, host);

    expect(find.text('create session failed: no space left'), findsOneWidget);
    expect(_again, findsOneWidget);
    expect(_without, findsOneWidget);
    expect(host.looked, 0);
  });

  testWidgets('Try again shows a terminal made meanwhile, not a second one', (
    tester,
  ) async {
    final host = _Host()..makes.add(_ending);
    await _dock(tester, host);

    host.sessions.add('ade_blur_svc_1');
    await tester.tap(_again);
    await _frames(tester);

    expect(host.made, 1);
    expect(find.byType(TerminalView), findsOneWidget);
    expect(find.text(tmuxStuck), findsNothing);
  });

  testWidgets(
    'a server that was cleared gets its terminal, with nothing said',
    (tester) async {
      final host = _Host()
        ..makes.add(_ending)
        ..look = 'retry';
      await _dock(tester, host);

      expect(host.made, 2);
      expect(find.byType(TerminalView), findsOneWidget);
      expect(_again, findsNothing);
    },
  );

  testWidgets('a terminal whose attach is refused is looked at once, then says '
      'so, and can be tried again', (tester) async {
    final host = _Host()
      ..sessions.add('ade_blur_svc_1')
      ..attaches.addAll([_ending, _ending])
      ..look = 'retry';
    await _dock(tester, host);

    expect(host.looked, 1);
    expect(host.attached, 2, reason: 'once more, and no more');
    expect(find.text(tmuxStuck), findsOneWidget);
    expect(_without, findsOneWidget);

    await tester.tap(_again);
    await _frames(tester);
    expect(host.attached, 3);
    expect(find.byType(TerminalView), findsOneWidget);
    expect(find.text(tmuxStuck), findsNothing);
  });

  testWidgets('a refused attach is cleared and tried again with nothing said', (
    tester,
  ) async {
    final host = _Host()
      ..sessions.add('ade_blur_svc_1')
      ..attaches.add(_ending)
      ..look = 'retry';
    await _dock(tester, host);

    expect(host.attached, 2);
    expect(find.byType(TerminalView), findsOneWidget);
    expect(_again, findsNothing);
  });

  testWidgets('a tab whose attach is refused becomes a plain shell', (
    tester,
  ) async {
    final host = _Host()
      ..sessions.add('ade_blur_svc_1')
      ..attaches.add(_ending);
    await _dock(tester, host);

    await tester.tap(_without);
    await _frames(tester);

    expect(host.ptys, [terminalPlainCommand('/srv/svc')]);
    expect(find.byType(TerminalView), findsOneWidget);
    expect(find.text(tmuxStuck), findsNothing);
  });
}
