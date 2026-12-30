// The panel under an agent: kinds on top, the picked kind's items in a column
// at the left, what can be done with the picked one at the top right (#1128).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_background.dart';
import 'package:sshbox/src/agent/agent_layout.dart';
import 'package:sshbox/src/agent/agent_processes.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart';
import 'package:sshbox/src/ui/agent/process_view.dart';
import 'package:sshbox/src/ui/agent/schedules_view.dart';
import 'package:sshbox/src/ui/own_keys.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'support/terminal_programs.dart';

/// The host's tmux, as far as the panel uses it.
class _Tmux {
  final sessions = <String, ({String title, String running})>{};
  final killed = <String>[];

  /// The sessions' `@jeansh-project`, and whether the host refuses to set it.
  final bound = <String, String>{};
  bool refusesBind = false;

  /// A host that takes its time over what a close asks, until completed.
  Completer<void>? slow;

  void make(int n, {String title = '', String running = 'zsh'}) =>
      sessions['ade_w_p_$n'] = (title: title, running: running);

  Future<String> run(String command) async {
    if (command.contains('list-sessions')) {
      return [
        for (final e in sessions.entries)
          '${e.key}/${bound[e.key] ?? ''} ${e.value.title}',
      ].join('\n');
    }
    final args = [
      for (final m in RegExp(
        r"'((?:[^']|'\\'')*)'",
      ).allMatches(command.substring(command.lastIndexOf("' sh ") + 5)))
        m.group(1)!,
    ];
    if (command.contains('new-session -d')) {
      sessions[args[0]] = (title: '', running: 'zsh');
      return 'ok';
    }
    if (command.contains('set-option') && command.contains('@jeansh-project')) {
      if (refusesBind) return 'no server here';
      bound[args[0]] = args[1];
      return 'ok';
    }
    if (command.contains('set-option')) {
      sessions[args[0]] = (title: args[1], running: 'zsh');
      return 'ok';
    }
    if (command.contains('list-panes')) {
      await slow?.future;
      return '${sessions[args[0]]?.running}\n';
    }
    if (command.contains('kill-session')) {
      sessions.remove(args[0]);
      killed.add(args[0]);
      return 'ok';
    }
    return '';
  }
}

const _project = AgentProject(id: 'p', name: 'svc', path: '/srv/svc');
const _workspace = Workspace(id: 'w', name: 'w', projects: [_project]);

AgentProcess _process(
  String id, {
  String? said,
  BgStatus status = BgStatus.running,
  bool stopping = false,
}) => AgentProcess(
  id: id,
  command: 'run $id',
  said: said ?? 'Process $id',
  status: status,
  stopping: stopping,
);

class _Rig {
  final tmux = _Tmux();
  final opened = <String>[];

  /// What a terminal prints as soon as it opens.
  String greeting = '';

  final processes = ValueNotifier<List<AgentProcess>>(const []);
  bool schedules = false;
  final stopped = <String>[];
  final dismissed = <String>[];
  bool folderMissing = false;
  bool windows = false;

  /// What "Open as tab" asked to have opened.
  final asTabs = <String>[];

  /// What the window says is on show.
  String? agentTab = 'a';
  bool active = true;

  /// What was typed into the ptys.
  final typed = <String>[];

  Future<CommandChannel> open(String command, int cols, int rows) async {
    opened.add(RegExp(r"sh '(ade_[^']+)'").firstMatch(command)!.group(1)!);
    final output = StreamController<Uint8List>();
    if (greeting.isNotEmpty) {
      output.add(Uint8List.fromList(utf8.encode(greeting)));
    }
    return (
      output: output.stream,
      write: (Uint8List data) => typed.add(utf8.decode(data)),
      close: () {},
    );
  }

  DockProcesses _dock(List<AgentProcess> list) => DockProcesses(
    agent: 'main',
    list: list,
    read: (p) async => ['output of ${p.id}'],
    cached: (_) => const [],
    onStop: (p) => stopped.add(p.id),
    onDismiss: (p) {
      dismissed.add(p.id);
      processes.value = [
        for (final other in processes.value)
          if (other.id != p.id) other,
      ];
    },
  );

  Widget app({TermulPalette palette = TermulPalette.paper}) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: jeanshTheme(palette),
    home: Scaffold(
      body: ValueListenableBuilder(
        valueListenable: processes,
        builder: (context, list, _) => AgentTerminalDock(
          workspace: _workspace,
          project: _project,
          run: tmux.run,
          open: open,
          folderMissing: folderMissing,
          windows: windows,
          agentTab: agentTab,
          active: active,
          onOpenAsTab: asTabs.add,
          pollEvery: const Duration(days: 1),
          processes: _dock(list),
          schedules: schedules
              ? DockSchedules(
                  jobs: const [],
                  history: const [],
                  cancelling: (_) => false,
                  onCancel: (_) {},
                  onRun: (_) {},
                )
              : null,
        ),
      ),
    ),
  );
}

Finder _k(String key) => find.byKey(ValueKey(key));

Future<void> _frames(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Rig rig, {
  Size size = const Size(1000, 500),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(rig.app());
  await _frames(tester);
}

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.tap(_k(key));
  await _frames(tester);
}

/// Whether the header's button takes no press.
bool _off(WidgetTester tester, String key) =>
    tester.widget<TuiIconButton>(_k(key)).onPressed == null;

/// The keyboard on a row, as Tab brings it there.
Future<void> _keys(WidgetTester tester, String key) async {
  tester.widget<SidebarRow>(_k(key)).focusNode!.requestFocus();
  await _frames(tester);
}

bool _picked(WidgetTester tester, String key) =>
    tester.widget<SidebarRow>(_k(key)).selected;

/// A tablet's long press and a desktop's right-click: whichever [variant] is.
Future<void> _menu(WidgetTester tester, Finder on) async {
  final mouse = await tester.startGesture(
    tester.getCenter(on),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryButton,
  );
  await mouse.up();
  await mouse.removePointer();
  await tester.pumpAndSettle();
}

final _linux = TargetPlatformVariant.only(TargetPlatform.linux);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    agentLayout.reset();
    agentTerminalResizeDelay = Duration.zero;
  });

  group('the kinds at the top', () {
    testWidgets('a kind with nothing in it has no tab, except Terminal, and '
        'Processes counts what still runs', (tester) async {
      final rig = _Rig();
      await _pump(tester, rig);
      expect(_k('terminal-kind-terminal'), findsOneWidget);
      expect(_k('terminal-kind-processes'), findsNothing);
      expect(_k('terminal-kind-schedules'), findsNothing);
      expect(find.byType(TuiCountBadge), findsNothing);

      rig.schedules = true;
      rig.processes.value = [
        _process('a'),
        _process('b'),
        _process('c', status: BgStatus.failed),
      ];
      await _frames(tester);
      expect(_k('terminal-kind-schedules'), findsOneWidget);
      expect(tester.widget<TuiCountBadge>(find.byType(TuiCountBadge)).count, 2);
      // A pill beside the word, not as tall as the panel's head.
      expect(tester.getSize(find.byType(TuiCountBadge)).height, lessThan(20));
      // Nothing has a tab of its own up there.
      expect(find.text('Process a'), findsNothing);
      expect(find.text('Terminal 1'), findsOneWidget, reason: 'the name');
    });

    testWidgets('a kind tapped in a folded panel opens it', (tester) async {
      final rig = _Rig()..processes.value = [_process('a')];
      await agentLayout.setTerminal(AgentTerminalSize.folded);
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      expect(_k('process-row-a'), findsOneWidget);
    });
  });

  group('the column', () {
    testWidgets('a terminal is called after its program, at the top right and '
        'in the column', (tester) async {
      final rig = _Rig();
      await _pump(tester, rig);
      final says = await hearPrograms('agent', {'ade_w_p_1': 'zsh'});
      await _frames(tester);
      expect(tester.widget<TuiText>(_k('terminal-name')).data, 'zsh');

      await _tap(tester, 'terminal-add');
      says({'ade_w_p_1': 'zsh', 'ade_w_p_2': 'zsh'});
      await _frames(tester);
      expect(tester.widget<SidebarRow>(_k('terminal-row-1')).label, 'zsh');
      expect(tester.widget<SidebarRow>(_k('terminal-row-2')).label, 'zsh 2');

      says({'ade_w_p_1': 'htop', 'ade_w_p_2': 'zsh'});
      await tester.pump(const Duration(seconds: 2));
      expect(tester.widget<SidebarRow>(_k('terminal-row-1')).label, 'htop');
      expect(tester.widget<SidebarRow>(_k('terminal-row-2')).label, 'zsh 2');
    });

    testWidgets('one terminal alone has none and is named at the top right; a '
        'second one brings it, the picked row filled', (tester) async {
      final rig = _Rig();
      await _pump(tester, rig);
      expect(_k('terminal-column'), findsNothing);
      expect(tester.widget<TuiText>(_k('terminal-name')).data, 'Terminal 1');

      await _tap(tester, 'terminal-add');
      expect(_k('terminal-column'), findsOneWidget);
      expect(_k('terminal-name'), findsNothing);
      expect(tester.getSize(_k('terminal-column')).width, 180);
      expect(_picked(tester, 'terminal-row-1'), isFalse);
      expect(_picked(tester, 'terminal-row-2'), isTrue);
      await _tap(tester, 'terminal-row-1');
      expect(_picked(tester, 'terminal-row-1'), isTrue);
      // Neither terminal was opened again by the column coming.
      expect(rig.opened, ['ade_w_p_1', 'ade_w_p_2']);
    });

    testWidgets('no terminal: none, and no name or action on one', (
      tester,
    ) async {
      final rig = _Rig();
      await _pump(tester, rig);
      await _tap(tester, 'terminal-close');
      expect(_k('terminal-empty'), findsOneWidget);
      expect(_k('terminal-column'), findsNothing);
      for (final key in [
        'terminal-name',
        'terminal-close',
        'terminal-more',
        'terminal-split-right',
      ]) {
        expect(_k(key), findsNothing, reason: key);
      }
      expect(_k('terminal-add'), findsOneWidget);
    });

    testWidgets('many processes with long names scroll, each cut short with '
        'the full text in its tooltip', (tester) async {
      final long = 'Watch the deploy of ${'every last service ' * 8}';
      final rig = _Rig()
        ..processes.value = [
          for (var i = 0; i < 20; i++) _process('p$i', said: '$long$i'),
        ];
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      expect(_k('terminal-column'), findsOneWidget);
      expect(find.byTooltip('${long}0, Running'), findsOneWidget);
      expect(tester.getSize(_k('process-row-p0')).width, lessThan(180));
      expect(
        tester.getRect(_k('process-row-p19')).top,
        greaterThan(500),
        reason: 'below the panel until scrolled',
      );
      await tester.drag(_k('terminal-column-list'), const Offset(0, -2000));
      await _frames(tester);
      expect(_k('process-row-p19').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: _linux);

    testWidgets('one process alone still has its row', (tester) async {
      final rig = _Rig()..processes.value = [_process('a')];
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      expect(_k('process-row-a'), findsOneWidget);
      expect(find.text('Processes of main'), findsOneWidget);
    });

    testWidgets('its edge drags down to icons only, where the tooltip and the '
        'top right give the name, and the width is kept', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2, title: 'build');
      await _pump(tester, rig);
      double width() => tester.getSize(_k('terminal-column')).width;
      expect(width(), 180);
      expect(find.byTooltip('build'), findsNothing);

      Future<void> drag(double by) async {
        await tester.drag(
          find.byKey(TuiSideColumn.gripKey),
          Offset(by, 0),
          kind: PointerDeviceKind.mouse,
        );
        await _frames(tester);
      }

      await drag(60);
      expect(width(), 240);
      await drag(-200);
      expect(width(), 44);
      expect(find.text('build'), findsNothing);
      expect(find.byTooltip('build'), findsOneWidget);
      expect(tester.widget<TuiText>(_k('terminal-name')).data, 'Terminal 1');
      await _tap(tester, 'terminal-row-2');
      expect(tester.widget<TuiText>(_k('terminal-name')).data, 'build');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('sshbox.agent.terminal.column'), 44);
      agentLayout.reset();
      await agentLayout.load();
      expect(agentLayout.terminalColumn, 44);

      await drag(100);
      expect(width(), 144);
      expect(find.text('build'), findsOneWidget);
      await drag(900);
      expect(width(), 320);
      expect(tester.takeException(), isNull);
    }, variant: _linux);

    testWidgets('a row has a ✕ under the pointer, which asks first where '
        'something runs', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2, running: 'vim');
      await _pump(tester, rig);
      expect(_k('terminal-row-close-2'), findsNothing);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(_k('terminal-row-2')));
      await _frames(tester);
      await tester.tap(_k('terminal-row-close-2'));
      await tester.pumpAndSettle();
      expect(
        find.text('Something is running in it. Closing ends it.'),
        findsOneWidget,
      );
      expect(rig.tmux.killed, isEmpty);
      await tester.tap(find.bySemanticsLabel('Close'));
      await _frames(tester);
      expect(rig.tmux.killed, ['ade_w_p_2']);
    }, variant: _linux);

    testWidgets('a row\'s menu renames and closes it', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2);
      await _pump(tester, rig);
      await _menu(tester, _k('terminal-row-2'));
      await tester.tap(find.text('Rename…'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'logs');
      await tester.tap(find.bySemanticsLabel('Save'));
      await tester.pumpAndSettle();
      expect(find.text('logs'), findsOneWidget);
      await _menu(tester, _k('terminal-row-2'));
      await tester.tap(find.text('Close…'));
      await _frames(tester, 10);
      expect(rig.tmux.killed, ['ade_w_p_2']);
    }, variant: _linux);

    testWidgets('it takes the arrows, Enter and Delete, which asks as the ✕ '
        'does', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2, running: 'vim')
        ..tmux.make(3);
      await _pump(tester, rig);
      Future<void> key(LogicalKeyboardKey k) async {
        await tester.sendKeyEvent(k);
        await _frames(tester);
      }

      await _keys(tester, 'terminal-row-1');
      await key(LogicalKeyboardKey.arrowDown);
      expect(_picked(tester, 'terminal-row-1'), isTrue, reason: 'only moved');
      await key(LogicalKeyboardKey.delete);
      expect(
        find.text('Something is running in it. Closing ends it.'),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel('Keep it'));
      await tester.pumpAndSettle();
      expect(rig.tmux.killed, isEmpty);

      await _keys(tester, 'terminal-row-1');
      await key(LogicalKeyboardKey.arrowDown);
      await key(LogicalKeyboardKey.arrowDown);
      await key(LogicalKeyboardKey.arrowDown);
      await key(LogicalKeyboardKey.arrowUp);
      await key(LogicalKeyboardKey.enter);
      expect(_picked(tester, 'terminal-row-2'), isTrue);
      // Enter hands the typing to the terminal.
      expect(
        FocusManager.instance.primaryFocus!.context!
            .findAncestorWidgetOfExactType<AgentTerminalView>()
            ?.name,
        'ade_w_p_2',
      );

      await _keys(tester, 'terminal-row-3');
      await key(LogicalKeyboardKey.delete);
      await _frames(tester);
      expect(rig.tmux.killed, ['ade_w_p_3']);
    }, variant: _linux);

    testWidgets('Delete takes an ended process away and leaves a running one, '
        'and on a Mac it is ⌘⌫', (tester) async {
      final rig = _Rig()
        ..processes.value = [
          _process('a'),
          _process('b', status: BgStatus.failed),
        ];
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      await _keys(tester, 'process-row-a');
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await _frames(tester);
      expect(rig.dismissed, isEmpty);
      await _tap(tester, 'process-row-b');
      await _keys(tester, 'process-row-b');
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await _frames(tester);
      expect(rig.dismissed, isEmpty, reason: 'a bare ⌫ is for typing');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await _frames(tester);
      expect(rig.dismissed, ['b']);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });

  group('the actions at the top right', () {
    testWidgets('are the picked terminal\'s: new, split, close, and more with '
        'the rename', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2);
      await _pump(tester, rig);
      final at = [
        for (final key in [
          'terminal-add',
          'terminal-split-right',
          'terminal-split-down',
          'terminal-close',
          'terminal-more',
          'terminal-maximize',
        ])
          tester.getCenter(_k(key)).dx,
      ];
      expect(at, [...at]..sort());
      expect(_k('process-stop'), findsNothing);

      await _tap(tester, 'terminal-more');
      await tester.pumpAndSettle();
      expect(find.text('Split side by side'), findsNothing, reason: 'buttons');
      await tester.tap(find.text('Rename…'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'server');
      await tester.tap(find.bySemanticsLabel('Save'));
      await tester.pumpAndSettle();
      expect(find.text('server'), findsOneWidget);

      await _tap(tester, 'terminal-close');
      expect(rig.tmux.killed, ['ade_w_p_1']);
    }, variant: _linux);

    const buttons = [
      'terminal-add',
      'terminal-split-right',
      'terminal-split-down',
      'terminal-close',
      'terminal-more',
      'process-stop',
      'process-close',
      'terminal-maximize',
    ];
    List<String> shown() => [
      for (final key in buttons)
        if (_k(key).evaluate().isNotEmpty) key,
    ];

    testWidgets('follow the picked tab: none that cannot act, and maximise '
        'keeps its place', (tester) async {
      final rig = _Rig()
        ..schedules = true
        ..processes.value = [
          _process('a'),
          _process('b', status: BgStatus.failed),
        ];
      await _pump(tester, rig);
      final maximize = tester.getCenter(_k('terminal-maximize'));
      await _tap(tester, 'terminal-kind-processes');
      expect(_picked(tester, 'process-row-a'), isTrue);
      expect(shown(), ['process-stop', 'terminal-maximize']);
      expect(tester.getCenter(_k('terminal-maximize')), maximize);
      await _tap(tester, 'process-stop');
      expect(rig.stopped, ['a']);

      await _tap(tester, 'process-row-b');
      expect(shown(), ['process-close', 'terminal-maximize']);
      expect(tester.getCenter(_k('terminal-maximize')), maximize);
      await _tap(tester, 'process-close');
      expect(rig.dismissed, ['b']);
      // Gone with its ✕: the next one is on show.
      expect(_picked(tester, 'process-row-a'), isTrue);

      await _tap(tester, 'terminal-kind-schedules');
      expect(shown(), ['terminal-maximize']);
      expect(tester.getCenter(_k('terminal-maximize')), maximize);

      // A new terminal is the Terminal tab, then +.
      await _tap(tester, 'terminal-kind-terminal');
      expect(shown(), contains('terminal-add'));
    }, variant: _linux);

    testWidgets('a stop under way stays, not to be pressed again', (
      tester,
    ) async {
      final rig = _Rig()..processes.value = [_process('a', stopping: true)];
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      expect(shown(), ['process-stop', 'terminal-maximize']);
      expect(_off(tester, 'process-stop'), isTrue);
      expect(find.byTooltip('Stopping…'), findsOneWidget);
    }, variant: _linux);

    testWidgets('a process that ends between the press and the release on '
        'Stop is not closed', (tester) async {
      final rig = _Rig()..processes.value = [_process('a')];
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      final press = await tester.startGesture(
        tester.getCenter(_k('process-stop')),
        kind: PointerDeviceKind.mouse,
      );
      await _frames(tester);
      rig.processes.value = [_process('a', status: BgStatus.completed)];
      await _frames(tester);
      await press.up();
      await _frames(tester);
      expect(rig.dismissed, isEmpty);
      expect(rig.stopped, isEmpty);
      expect(_k('process-a'), findsOneWidget);
    }, variant: _linux);
  });

  group('the mark of a process', () {
    const states = {
      BgStatus.running: 'Running',
      BgStatus.completed: 'Done',
      BgStatus.failed: 'Failed',
      BgStatus.stopped: 'Stopped',
      BgStatus.ended: 'Ended',
    };

    for (final MapEntry(key: status, value: word) in states.entries) {
      testWidgets('for $status is a bolt, its state said in words', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        final rig = _Rig()..processes.value = [_process('a'), _process('z')];
        await _pump(tester, rig);
        await _tap(tester, 'terminal-kind-processes');
        // It ends while on show: one that ended well stays until left.
        rig.processes.value = [_process('a', status: status), _process('z')];
        await _frames(tester);
        Finder inMark(Type type) => find.descendant(
          of: _k('process-mark-a'),
          matching: find.byType(type),
        );
        final bolt = tester.widget<TuiBolt>(inMark(TuiBolt));
        expect(bolt.color, processDot(TermulPalette.paper, status));
        expect(bolt.size, 15);
        // Filled while it runs, drawn in outline once ended: not colour alone.
        if (status == BgStatus.running) {
          expect(tester.widget<Icon>(inMark(Icon)).icon, Icons.bolt);
        } else {
          expect(inMark(Icon), findsNothing);
          final glyph = tester.widget<RichText>(inMark(RichText)).text;
          expect(glyph.style!.foreground!.style, PaintingStyle.stroke);
        }
        expect(
          tester.getSemantics(
            find.descendant(
              of: _k('process-row-a'),
              matching: find.byType(InkWell),
            ),
          ),
          isSemantics(label: '$word\nProcess a'),
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is Tooltip && w.message == 'Process a, $word',
          ),
          findsOneWidget,
        );
        semantics.dispose();
      }, variant: _linux);
    }

    testWidgets('is on the Processes tab too', (tester) async {
      final rig = _Rig()..processes.value = [_process('a')];
      await _pump(tester, rig);
      expect(
        find.descendant(
          of: _k('terminal-kind-processes'),
          matching: find.byType(Icon),
        ),
        findsNothing,
        reason: 'only the picked tab wears its icon',
      );
      await _tap(tester, 'terminal-kind-processes');
      expect(
        find.descendant(
          of: _k('terminal-kind-processes'),
          matching: find.byIcon(Icons.bolt),
        ),
        findsOneWidget,
      );
    }, variant: _linux);
  });

  group('the output of a process', () {
    testWidgets('that is short starts at the top, in a normal panel and a '
        'maximised one', (tester) async {
      final rig = _Rig()..processes.value = [_process('a')];
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      void atTop() {
        final view = tester.getRect(_k('process-output'));
        final command = tester.getRect(_k('process-command'));
        final output = tester.getRect(find.text('output of a'));
        expect(command.top - view.top, 10);
        expect(output.top - command.bottom, 8);
      }

      atTop();
      await _tap(tester, 'terminal-maximize');
      await _frames(tester);
      atTop();
    }, variant: _linux);
  });

  group('a column of icons', () {
    _Rig rig() => _Rig()
      ..tmux.make(1)
      ..tmux.make(2, title: 'build')
      ..processes.value = [_process('a'), _process('b')];

    Future<void> icons(WidgetTester tester) async {
      agentLayout.dragTerminalColumn(0);
      await _frames(tester);
    }

    /// The icon, a process's bolt too, in the middle of its row, and the row
    /// in the middle of the column.
    void centred(WidgetTester tester, String key, Type mark) {
      final row = tester.getRect(_k(key));
      final icon = tester.getRect(
        find.descendant(of: _k(key), matching: find.byType(mark)),
      );
      expect((icon.center.dx - row.center.dx).abs(), lessThanOrEqualTo(.5));
      expect((icon.center.dy - row.center.dy).abs(), lessThanOrEqualTo(.5));
      final column = tester.getRect(_k('terminal-column'));
      // The column's last pixel is its line.
      expect(row.left - column.left, column.right - 1 - row.right);
    }

    testWidgets('the icon is in the middle of its row, picked or not, and the '
        'row keeps its name', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pump(tester, rig());
      await icons(tester);
      centred(tester, 'terminal-row-1', Icon);
      centred(tester, 'terminal-row-2', Icon);
      expect(
        tester.getSemantics(_k('terminal-row-2')),
        isSemantics(label: 'build', isButton: true, isSelected: false),
      );
      await _tap(tester, 'terminal-row-2');
      centred(tester, 'terminal-row-1', Icon);
      centred(tester, 'terminal-row-2', Icon);
      expect(
        tester.getSemantics(_k('terminal-row-2')),
        isSemantics(label: 'build', isSelected: true),
      );

      await _tap(tester, 'terminal-kind-processes');
      centred(tester, 'process-row-a', TuiBolt);
      centred(tester, 'process-row-b', TuiBolt);
      expect(
        tester.getSemantics(_k('process-row-b')),
        // Its mark's state is read after the name.
        isSemantics(label: 'Process b\nRunning', isSelected: false),
      );
      semantics.dispose();
    });

    for (final (kind, rows) in [
      ('terminal', {'terminal-row-1': 'Terminal 1', 'terminal-row-2': 'build'}),
      (
        'processes',
        {
          'process-row-a': 'Process a, Running',
          'process-row-b': 'Process b, Running',
        },
      ),
    ]) {
      testWidgets('the tooltip of a row of $kind opens beside the column, one '
          'at a time', (tester) async {
        await _pump(tester, rig());
        await icons(tester);
        if (kind == 'processes') {
          await _tap(tester, 'terminal-kind-processes');
        }
        final [first, second] = rows.entries.toList();
        Rect card(String message) => tester.getRect(
          find
              .ancestor(
                of: find.text(message).last,
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(900, 20));
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(_k(first.key)));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 300));
        final row = tester.getRect(_k(first.key));
        final at = card(first.value);
        expect(
          at.left,
          greaterThan(tester.getRect(_k('terminal-column')).right),
        );
        expect((at.center.dy - row.center.dy).abs(), lessThanOrEqualTo(.5));
        for (final other in rows.keys) {
          expect(at.overlaps(tester.getRect(_k(other))), isFalse);
        }

        // The next one comes without the first wait, and alone.
        await mouse.moveTo(tester.getCenter(_k(second.key)));
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump(const Duration(milliseconds: 300));
        final next = card(second.value);
        expect(
          (next.center.dy - tester.getRect(_k(second.key)).center.dy).abs(),
          lessThanOrEqualTo(.5),
        );
        expect(
          find.ancestor(
            of: find.text(first.value),
            matching: find.byType(FadeTransition),
          ),
          findsNothing,
        );
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
    }
  });

  group('too narrow for a column', () {
    for (final platform in [TargetPlatform.linux, TargetPlatform.android]) {
      testWidgets('the picked name opens the list', (tester) async {
        final rig = _Rig()
          ..tmux.make(1)
          ..tmux.make(2, title: 'a very long name of a terminal ' * 4)
          ..processes.value = [_process('a', said: 'long words ' * 20)];
        await _pump(tester, rig, size: const Size(390, 500));
        expect(_k('terminal-column'), findsNothing);
        // The kinds are their icons, so that the name has room.
        expect(find.text('Terminal'), findsNothing);
        expect(tester.getSize(_k('terminal-picker')).width, greaterThan(60));
        expect(
          tester.getRect(_k('terminal-kind-processes')).right,
          // The count is in the tab, so nothing stands between the two.
          lessThanOrEqualTo(tester.getRect(_k('terminal-picker')).left),
        );
        expect(tester.takeException(), isNull);
        // The splits make room: they are under more.
        expect(_k('terminal-split-right'), findsNothing);
        expect(_k('terminal-close'), findsOneWidget);
        await _tap(tester, 'terminal-picker');
        await tester.pumpAndSettle();
        expect(
          find.byType(TuiSheet),
          platform == TargetPlatform.android ? findsOneWidget : findsNothing,
        );
        await tester.tap(find.textContaining('a very long name').last);
        await tester.pumpAndSettle();
        expect(rig.opened.last, 'ade_w_p_2');

        await _tap(tester, 'terminal-more');
        await tester.pumpAndSettle();
        expect(find.text('Split side by side'), findsOneWidget);
        expect(find.text('Split one above the other'), findsOneWidget);
        await tester.tapAt(const Offset(2, 2));
        await tester.pumpAndSettle();

        await _tap(tester, 'terminal-kind-processes');
        expect(_k('terminal-column'), findsNothing);
        expect(_k('terminal-picker'), findsOneWidget);
        expect(_k('process-stop'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, variant: TargetPlatformVariant.only(platform));
    }
  });

  group('closing and dismissing', () {
    /// Two clicks where the mouse is, 400 ms apart.
    Future<void> twice(
      WidgetTester tester,
      TestGesture mouse,
      Offset at,
    ) async {
      for (var i = 0; i < 2; i++) {
        await mouse.moveTo(at);
        await mouse.down(at);
        await mouse.up();
        await _frames(tester, 8);
      }
    }

    testWidgets('a second click where the last process\'s ✕ was ends no '
        'terminal', (tester) async {
      final rig = _Rig()
        ..processes.value = [_process('a', status: BgStatus.failed)]
        ..tmux.make(1)
        ..tmux.make(2);
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(_k('process-row-a')));
      await _frames(tester);
      await twice(tester, mouse, tester.getCenter(_k('process-close-a')));
      expect(rig.dismissed, ['a']);
      expect(rig.tmux.killed, isEmpty);
      await mouse.removePointer();
    }, variant: _linux);

    testWidgets('a process gone by itself under the mouse leaves terminal rows '
        'that hold still, their ✕ deaf until the mouse moves', (tester) async {
      final rig = _Rig()
        ..processes.value = [_process('a')]
        ..tmux.make(1)
        ..tmux.make(2)
        ..tmux.make(3);
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      // Where the second terminal's ✕ will be.
      await _tap(tester, 'terminal-kind-terminal');
      final row = tester.getRect(_k('terminal-row-2'));
      await mouse.moveTo(row.center);
      await _frames(tester);
      final at = tester.getCenter(_k('terminal-row-close-2'));
      await mouse.moveTo(const Offset(600, 300));
      await _tap(tester, 'terminal-kind-processes');
      await mouse.moveTo(at);
      await _frames(tester);
      rig.processes.value = const [];
      await _frames(tester);
      await mouse.down(at);
      await mouse.up();
      await _frames(tester);
      expect(rig.tmux.killed, isEmpty);
      // Moved, the ✕ is the user's again, and the rows stay put after it.
      await mouse.moveTo(tester.getCenter(_k('terminal-row-1')));
      await _frames(tester);
      await twice(tester, mouse, at);
      expect(rig.tmux.killed, ['ade_w_p_2']);
      expect(_k('row-gone-t2'), findsOneWidget);
      await mouse.removePointer();
    }, variant: _linux);

    testWidgets('the header\'s ✕ clicked twice closes one terminal', (
      tester,
    ) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2)
        ..tmux.make(3);
      await _pump(tester, rig);
      final at = tester.getCenter(_k('terminal-close'));
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tapAt(at);
      await _frames(tester);
      expect(rig.tmux.killed, ['ade_w_p_1']);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tapAt(at);
      await _frames(tester);
      expect(rig.tmux.killed, ['ade_w_p_1', 'ade_w_p_2']);
    }, variant: _linux);

    testWidgets('a close the host hangs over holds up no other row, and is '
        'not asked twice', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2)
        ..tmux.make(3);
      await _pump(tester, rig);
      final slow = rig.tmux.slow = Completer<void>();
      await _keys(tester, 'terminal-row-1');
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      // The same row again: nothing more.
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      rig.tmux.slow = null;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await _frames(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await _frames(tester);
      expect(rig.tmux.killed, ['ade_w_p_2']);
      slow.complete();
      await _frames(tester, 10);
      expect(rig.tmux.killed, ['ade_w_p_2', 'ade_w_p_1']);
    }, variant: _linux);

    testWidgets('a row ended on another device hands its keyboard to the '
        'next', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2)
        ..tmux.make(3);
      await _pump(tester, rig);
      await tester.tapAt(
        tester.getCenter(_k('terminal-body')),
        kind: PointerDeviceKind.mouse,
      );
      await _keys(tester, 'terminal-row-2');
      rig.tmux.sessions.remove('ade_w_p_2');
      final dynamic dock = tester.state(find.byType(AgentTerminalDock));
      await (dock.testTerminals() as AgentTerminals).refresh();
      await _frames(tester);
      expect(
        tester
            .widget<SidebarRow>(_k('terminal-row-3'))
            .focusNode!
            .hasPrimaryFocus,
        isTrue,
      );
      rig.typed.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      expect(rig.typed, isEmpty);
    }, variant: _linux);

    testWidgets('a second click on a row\'s ✕ takes no neighbour: the rows '
        'hold still while the mouse is on them', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2)
        ..tmux.make(3);
      await _pump(tester, rig);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(_k('terminal-row-2')));
      await _frames(tester);
      final at = tester.getCenter(_k('terminal-row-close-2'));
      final below = tester.getRect(_k('terminal-row-3'));
      Future<void> click() async {
        await mouse.moveTo(at);
        await mouse.down(at);
        await mouse.up();
        await tester.pump(const Duration(milliseconds: 450));
        await _frames(tester);
      }

      await click();
      expect(rig.tmux.killed, ['ade_w_p_2']);
      await click();
      expect(rig.tmux.killed, ['ade_w_p_2']);
      expect(_k('row-gone-t2'), findsOneWidget);
      expect(_k('terminal-row-close-2'), findsNothing);
      expect(tester.getRect(_k('terminal-row-3')), below);
      // The mouse leaves: the place closes up.
      await mouse.moveTo(const Offset(600, 300));
      await _frames(tester);
      expect(_k('row-gone-t2'), findsNothing);
      await mouse.removePointer();
    }, variant: _linux);

    testWidgets('down to one terminal the column stays while the mouse is on '
        'it, and goes when it leaves', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2);
      await _pump(tester, rig);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(_k('terminal-row-2')));
      await _frames(tester);
      await mouse.down(tester.getCenter(_k('terminal-row-close-2')));
      await mouse.up();
      await _frames(tester);
      expect(_k('terminal-column'), findsOneWidget);
      expect(_k('row-gone-t2'), findsOneWidget);
      await mouse.moveTo(const Offset(600, 300));
      await _frames(tester);
      expect(_k('terminal-column'), findsNothing);
      await mouse.removePointer();
    }, variant: _linux);

    testWidgets('Delete twice on a busy terminal asks once', (tester) async {
      final rig = _Rig()
        ..tmux.make(1, running: 'vim')
        ..tmux.make(2);
      await _pump(tester, rig);
      await _keys(tester, 'terminal-row-1');
      final slow = rig.tmux.slow = Completer<void>();
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      slow.complete();
      await tester.pumpAndSettle();
      expect(
        find.text('Something is running in it. Closing ends it.'),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel('Keep it'));
      await tester.pumpAndSettle();
      expect(rig.tmux.killed, isEmpty);
    }, variant: _linux);

    testWidgets('Delete goes on row by row, and never into a terminal', (
      tester,
    ) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2)
        ..tmux.make(3);
      await _pump(tester, rig);
      await _keys(tester, 'terminal-row-1');
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await _frames(tester);
      }
      // The last one left has no row: the keyboard is nowhere, not in it.
      expect(rig.tmux.killed, ['ade_w_p_1', 'ade_w_p_2']);
      expect(rig.typed, isEmpty);
    }, variant: _linux);

    testWidgets('dismissing the picked process goes to the next, and only the '
        'last brings the terminal back, without the keyboard', (tester) async {
      final rig = _Rig()
        ..processes.value = [
          _process('a', status: BgStatus.failed),
          _process('b', status: BgStatus.failed),
          _process('c', status: BgStatus.failed),
        ];
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      await _tap(tester, 'process-row-b');
      await _keys(tester, 'process-row-b');
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await _frames(tester);
      expect(_picked(tester, 'process-row-c'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await _frames(tester);
      expect(_picked(tester, 'process-row-a'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await _frames(tester);
      expect(rig.dismissed, ['b', 'c', 'a']);
      expect(_k('terminal-name'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await _frames(tester);
      expect(rig.typed, isEmpty);
    }, variant: _linux);

    testWidgets('the ✕ at the top goes to the next process too', (
      tester,
    ) async {
      final rig = _Rig()
        ..processes.value = [
          _process('a', status: BgStatus.failed),
          _process('b', status: BgStatus.failed),
        ];
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      await _tap(tester, 'process-close');
      expect(rig.dismissed, ['a']);
      expect(_picked(tester, 'process-row-b'), isTrue);
    }, variant: _linux);

    testWidgets('a process that ends under a click on Stop keeps its output', (
      tester,
    ) async {
      final rig = _Rig()..processes.value = [_process('a')];
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      final stop = tester.getCenter(_k('process-stop'));
      rig.processes.value = [_process('a', status: BgStatus.completed)];
      await _frames(tester);
      await tester.tapAt(stop);
      await _frames(tester);
      expect(rig.dismissed, isEmpty);
      expect(_k('process-a'), findsOneWidget);
    }, variant: _linux);

    testWidgets('Enter on a ✕ reached with Tab presses the ✕, not the row', (
      tester,
    ) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2);
      await _pump(tester, rig);
      await _keys(tester, 'terminal-row-2');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await _frames(tester);
      expect(
        FocusManager.instance.primaryFocus,
        isNot(tester.widget<SidebarRow>(_k('terminal-row-2')).focusNode),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(tester);
      expect(rig.tmux.killed, ['ade_w_p_2']);
    }, variant: _linux);

    testWidgets('a process that goes leaves no place behind for the keyboard', (
      tester,
    ) async {
      final rig = _Rig()..processes.value = [_process('a'), _process('b')];
      await _pump(tester, rig);
      await _tap(tester, 'terminal-kind-processes');
      final dock = tester.state(find.byType(AgentTerminalDock)) as dynamic;
      expect(dock.testRowNodes(), ['pa', 'pb']);
      rig.processes.value = [_process('a')];
      await _frames(tester);
      expect(dock.testRowNodes(), ['pa']);
    }, variant: _linux);
  });

  group('a tab of its own', () {
    testWidgets('+ makes the panel\'s own, which the sidebar does not list', (
      tester,
    ) async {
      final rig = _Rig()..tmux.make(1);
      await _pump(tester, rig);
      await _tap(tester, 'terminal-add');
      expect(_k('terminal-row-2'), findsOneWidget);
      final side = AgentTerminals(rig.tmux.run, 'w', 'p', '/srv/svc');
      addTearDown(side.dispose);
      await side.refresh();
      expect(side.tabs, hasLength(2));
      expect(sidebarTerminals(side.tabs, hasPanel: true), isEmpty);
    }, variant: _linux);

    testWidgets('the panel does not list one that is a tab of its own', (
      tester,
    ) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2)
        ..tmux.bound['ade_w_p_2'] = 'p';
      await _pump(tester, rig);
      expect(find.text('Terminal 1'), findsOneWidget);
      expect(find.text('Terminal 2'), findsNothing);
      expect(rig.opened, ['ade_w_p_1']);
    }, variant: _linux);

    testWidgets('Open as tab in a row\'s menu binds it, leaves the panel and '
        'opens it, ending nothing', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2);
      await _pump(tester, rig);
      await _menu(tester, _k('terminal-row-2'));
      await tester.tap(find.text('Open as tab'));
      await tester.pumpAndSettle();
      expect(rig.tmux.bound, {'ade_w_p_2': 'p'});
      expect(rig.asTabs, ['ade_w_p_2']);
      expect(find.text('Terminal 2'), findsNothing);
      expect(rig.tmux.killed, isEmpty);
      expect(rig.tmux.sessions.keys, ['ade_w_p_1', 'ade_w_p_2']);
    }, variant: _linux);

    testWidgets('Open as tab in ⋯ takes the last one, and makes no other', (
      tester,
    ) async {
      final rig = _Rig()..tmux.make(1);
      await _pump(tester, rig);
      await _tap(tester, 'terminal-more');
      await tester.tap(find.text('Open as tab'));
      await tester.pumpAndSettle();
      expect(rig.asTabs, ['ade_w_p_1']);
      expect(_k('terminal-empty'), findsOneWidget);
      expect(rig.tmux.sessions.keys, ['ade_w_p_1']);
    }, variant: _linux);

    testWidgets('a host that will not mark it keeps it, and says so', (
      tester,
    ) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.refusesBind = true;
      await _pump(tester, rig);
      await _tap(tester, 'terminal-more');
      await tester.tap(find.text('Open as tab'));
      await _frames(tester);
      expect(rig.asTabs, isEmpty);
      expect(
        find.text('The terminal could not be opened as a tab.'),
        findsOneWidget,
      );
      expect(find.text('Terminal 1'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
    }, variant: _linux);

    testWidgets('a Windows shell has no tmux to open a tab on', (tester) async {
      final rig = _Rig()..windows = true;
      await _pump(tester, rig);
      await _tap(tester, 'terminal-more');
      expect(find.text('Rename…'), findsOneWidget);
      expect(find.text('Open as tab'), findsNothing);
    }, variant: _linux);
  });

  group('the keyboard let go of', () {
    /// Whether what holds the keyboard keeps it from the composer.
    bool kept() => OwnKeys.holds(FocusManager.instance.primaryFocus?.context);

    testWidgets('folded, no row takes keys: Delete ends nothing', (
      tester,
    ) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2);
      await _pump(tester, rig);
      await _keys(tester, 'terminal-row-1');
      expect(kept(), isTrue);
      await agentLayout.setTerminal(AgentTerminalSize.folded);
      await _frames(tester);
      expect(kept(), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await _frames(tester);
      // Nor can one be given the keyboard while it is folded.
      tester
          .widget<SidebarRow>(
            find.byKey(const ValueKey('terminal-row-1'), skipOffstage: false),
          )
          .focusNode!
          .requestFocus();
      await _frames(tester);
      expect(kept(), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await _frames(tester);
      expect(rig.tmux.killed, isEmpty);
    }, variant: _linux);

    testWidgets(
      'a row lets go at a press elsewhere, a click on Processes too',
      (tester) async {
        final rig = _Rig()
          ..tmux.make(1)
          ..tmux.make(2)
          ..processes.value = [_process('a')];
        await _pump(tester, rig);
        await _keys(tester, 'terminal-row-1');
        // Where nothing takes the keyboard: the column under its last row.
        await tester.tapAt(
          tester.getBottomLeft(_k('terminal-column')) + const Offset(20, -8),
          kind: PointerDeviceKind.mouse,
        );
        await _frames(tester);
        expect(kept(), isFalse);
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await _frames(tester);
        expect(rig.tmux.killed, isEmpty);

        await _keys(tester, 'terminal-row-1');
        await tester.tap(
          _k('terminal-kind-processes'),
          kind: PointerDeviceKind.mouse,
        );
        await _frames(tester);
        expect(kept(), isFalse);
      },
      variant: _linux,
    );

    for (final what in ['another agent', 'another project']) {
      testWidgets('a row lets go when $what is shown', (tester) async {
        final rig = _Rig()
          ..tmux.make(1)
          ..tmux.make(2);
        await _pump(tester, rig);
        await _keys(tester, 'terminal-row-1');
        what == 'another agent' ? rig.agentTab = 'b' : rig.active = false;
        await tester.pumpWidget(rig.app());
        await _frames(tester);
        expect(kept(), isFalse);
      }, variant: _linux);
    }
  });

  group('the column and the bar', () {
    testWidgets('the rows stand as far from the column\'s left edge as from '
        'its right', (tester) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2);
      await _pump(tester, rig);
      final column = tester.getRect(_k('terminal-column'));
      final row = tester.getRect(_k('terminal-row-1'));
      final left = row.left - column.left;
      expect(left, greaterThanOrEqualTo(4));
      // The edge's own line is the column's last one.
      expect(column.right - 1 - row.right, moreOrLessEquals(left, epsilon: .5));
    }, variant: _linux);

    testWidgets('the folder and the state stand apart from the buttons', (
      tester,
    ) async {
      final rig = _Rig()
        ..tmux.make(1)
        ..tmux.make(2)
        ..processes.value = [_process('a')];
      await _pump(tester, rig);
      double gap(Finder words, String button) =>
          tester.getRect(_k(button)).left - tester.getRect(words).right;
      expect(
        gap(find.text('/srv/svc'), 'terminal-add'),
        greaterThanOrEqualTo(8),
      );
      await _tap(tester, 'terminal-kind-processes');
      expect(
        gap(_k('process-outcome'), 'process-stop'),
        greaterThanOrEqualTo(16),
      );
    }, variant: _linux);

    testWidgets('a dock too narrow for them says the outcome and the missing '
        'folder over the body', (tester) async {
      final rig = _Rig()
        ..folderMissing = true
        ..tmux.make(1)
        ..processes.value = [_process('a', status: BgStatus.failed)];
      await _pump(tester, rig, size: const Size(390, 500));
      final said = _k('terminal-said');
      expect(
        find.descendant(
          of: said,
          matching: find.text('folder missing, opened in ~'),
        ),
        findsOneWidget,
      );
      await _tap(tester, 'terminal-kind-processes');
      expect(
        find.descendant(of: said, matching: _k('process-outcome')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      // A wide one has its bar for both.
      tester.view.physicalSize = const Size(1000, 500);
      await _frames(tester);
      expect(said, findsNothing);
      expect(_k('process-outcome'), findsOneWidget);
    }, variant: _linux);

    for (final platform in [TargetPlatform.linux, TargetPlatform.android]) {
      testWidgets('a terminal picked from the narrow list is typed into', (
        tester,
      ) async {
        final rig = _Rig()
          ..tmux.make(1)
          ..tmux.make(2);
        await _pump(tester, rig, size: const Size(390, 500));
        await tester.tap(_k('terminal-picker'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Terminal 2'));
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus!.context!
              .findAncestorWidgetOfExactType<AgentTerminalView>()
              ?.name,
          'ade_w_p_2',
        );
      }, variant: TargetPlatformVariant.only(platform));

      testWidgets('a process gone while the narrow list is open gives the one '
          'after it', (tester) async {
        final rig = _Rig()
          ..processes.value = [_process('a'), _process('b'), _process('c')];
        await _pump(tester, rig, size: const Size(390, 500));
        await _tap(tester, 'terminal-kind-processes');
        await tester.tap(_k('terminal-picker'));
        await tester.pumpAndSettle();
        rig.processes.value = [_process('a'), _process('c')];
        await tester.pumpAndSettle();
        await tester.tap(find.text('Process b'));
        await tester.pumpAndSettle();
        expect(_k('process-c'), findsOneWidget);
      }, variant: TargetPlatformVariant.only(platform));
    }
  });
}
