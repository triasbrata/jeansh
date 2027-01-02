import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_import.dart';
import 'package:sshbox/src/agent/agent_search.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/agent/agent_launcher.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'support/pointer.dart';

const _projects = [
  AgentProject(id: 'dev', name: 'dev', path: '/srv/dev'),
  AgentProject(id: 'ops', name: 'ops', path: '/srv/ops'),
];
const _agents = [
  LauncherAgent(ws: 'w', tab: 'ui', name: 'ui work', where: 'Dev › dev'),
  LauncherAgent(ws: 'w', tab: 'db', name: 'db migrate', where: 'Dev › ops'),
];
const _sessions = [
  ImportSession(
    sessionId: 'aaaaaaaa',
    cwd: '/srv/dev',
    name: 'old refactor',
    startedAt: 1700000000000,
  ),
  ImportSession(
    sessionId: 'bbbbbbbb',
    cwd: '/srv/other',
    name: 'billing probe',
    startedAt: 1700000100000,
  ),
];

/// The host's searches, each answered by the test.
class _Host {
  final runs = <StreamController<Uint8List>>[];

  Future<
    ({
      Stream<Uint8List> output,
      void Function(Uint8List) write,
      void Function() close,
    })
  >
  open(String command) async {
    final out = StreamController<Uint8List>();
    runs.add(out);
    return (output: out.stream, write: (Uint8List _) {}, close: () {});
  }

  void say(Map<String, Object?> line, [StreamController<Uint8List>? run]) =>
      (run ?? runs.last).add(utf8.encode('${jsonEncode(line)}\n'));

  void hit(String tab, [StreamController<Uint8List>? run]) => say({
    'ws': 'w',
    'tab': tab,
    'tab_name': 'found $tab',
    'role': 'user',
    'snippet': 'said in $tab',
  }, run);
}

Finder _key(String k) => find.byKey(ValueKey(k));
final _searching = _key('launcher-searching');
final _composer = _key('launcher-send');
final _run = _key('launcher-run');

/// Ends the search with the tree, as the launcher's opener does.
class _Owner extends StatefulWidget {
  const _Owner(this.search, this.child);
  final AgentSearch search;
  final Widget child;

  @override
  State<_Owner> createState() => _OwnerState();
}

class _OwnerState extends State<_Owner> {
  @override
  void dispose() {
    widget.search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

void main() {
  late _Host host;
  late List<(String, String)> asked;
  LauncherChoice? got;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    host = _Host();
    asked = [];
    got = null;
  });

  Future<bool> commands(String word, String folder) async {
    asked.add((word, folder));
    return const {'cd', 'htop', 'echo', 'ls', './go.sh'}.contains(word);
  }

  Future<void> open(
    WidgetTester tester, {
    List<LauncherAgent> agents = _agents,
    Future<List<ImportSession>> Function()? sessions,
    bool sessionsOnly = false,
    Future<bool> Function(String, String)? isCommand,
    Duration timeout = const Duration(seconds: 30),
    Size size = const Size(1000, 900),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final search = AgentSearch(host.open, timeout: timeout);
    await tester.pumpWidget(
      _Owner(
        search,
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => got = await showAgentLauncher(
                context,
                projects: _projects,
                agents: agents,
                search: search,
                loadSessions: sessions ?? () async => _sessions,
                defaults: AgentDefaults(),
                sessionsOnly: sessionsOnly,
                openers: true,
                machine: 'dev-box',
                isCommand: isCommand ?? commands,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    // Not settled: with the sessions still being read the spinner turns.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// A frame or two: the spinner never settles.
  Future<void> frame(WidgetTester tester, [int ms = 0]) async {
    if (ms > 0) await tester.pump(Duration(milliseconds: ms));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(_key('launcher-field'), text);
    await frame(tester);
  }

  /// The search has started and the command check has been answered.
  Future<void> paused(WidgetTester tester) => frame(tester, 700);

  Future<void> done(WidgetTester tester) async {
    host.say({'done': true});
    await frame(tester, 20);
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await frame(tester, 200);
  }

  Future<void> held(
    WidgetTester tester,
    LogicalKeyboardKey modifier,
    LogicalKeyboardKey k,
  ) async {
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(k);
    await tester.sendKeyUpEvent(modifier);
    await tester.pumpAndSettle();
  }

  final row = RegExp(
    r'^launcher-(new|run|terminal|database|agent-.*|session-.*)$',
  );
  Finder rowsFinder() => find.byWidgetPredicate(
    (w) =>
        w is TuiPickRow &&
        w.key is ValueKey<String> &&
        row.hasMatch((w.key! as ValueKey<String>).value),
  );

  /// The rows' ids, top to bottom.
  List<String> rows(WidgetTester tester) {
    final at = <String, double>{
      for (final e in rowsFinder().evaluate())
        (e.widget.key! as ValueKey<String>).value.substring(9): tester
            .getTopLeft(find.byWidget(e.widget))
            .dy,
    };
    return at.keys.toList()..sort((a, b) => at[a]!.compareTo(at[b]!));
  }

  String picked(WidgetTester tester) {
    for (final id in rows(tester)) {
      final light = find.descendant(
        of: _key('launcher-$id'),
        matching: find.byType(TuiRowLight),
      );
      if (!tester.widget<TuiRowLight>(light).selected) continue;
      final box = find.descendant(
        of: light,
        matching: find.byType(DecoratedBox),
      );
      if (box.evaluate().isNotEmpty &&
          (tester.widget<DecoratedBox>(box.first).decoration as BoxDecoration)
                  .color !=
              null) {
        return id;
      }
    }
    return '';
  }

  String written(WidgetTester tester) =>
      tester.widget<EditableText>(find.byType(EditableText)).controller.text;

  List<String> heard(WidgetTester tester) => [
    for (final a in tester.takeAnnouncements()) a.message,
  ];

  group('while it searches', () {
    testWidgets('the list ends with a row that says so, which nothing picks; '
        'the results take its place', (tester) async {
      await open(tester);
      expect(_searching, findsNothing);
      await type(tester, 'parser');
      expect(find.text('Searching conversations…'), findsOneWidget);
      expect(rows(tester), ['new']);
      expect(picked(tester), 'new');
      // Above New agent, which stays under the list.
      expect(
        tester.getRect(_searching).bottom,
        lessThanOrEqualTo(tester.getRect(_key('launcher-new')).top),
      );
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(picked(tester), 'new');
      expect(_composer, findsNothing);
      await paused(tester);
      host.hit('a');
      await frame(tester);
      expect(rows(tester), ['agent-w-a', 'new']);
      expect(_searching, findsOneWidget);
      await done(tester);
      expect(_searching, findsNothing);
    });

    testWidgets('the sessions not read yet are searched for too, and come in '
        'below what is there', (tester) async {
      final read = Completer<List<ImportSession>>();
      await open(tester, sessions: () => read.future);
      expect(_searching, findsOneWidget);
      await type(tester, 'r');
      await paused(tester);
      host.hit('a');
      await done(tester);
      expect(_searching, findsOneWidget);
      expect(rows(tester), ['agent-w-ui', 'agent-w-db', 'agent-w-a', 'new']);
      read.complete(_sessions);
      await frame(tester);
      expect(_searching, findsNothing);
      expect(rows(tester), [
        'agent-w-ui',
        'agent-w-db',
        'agent-w-a',
        'session-bbbbbbbb',
        'session-aaaaaaaa',
        'new',
      ]);
    });

    testWidgets('the row the pointer picked stays picked when results come', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'parser');
      expect(picked(tester), 'new');
      final mouse = await mouseAt(tester, Offset.zero);
      await mouse.moveTo(tester.getCenter(_key('launcher-new')));
      await frame(tester);
      await paused(tester);
      host.hit('a');
      await done(tester);
      expect(rows(tester), ['agent-w-a', 'new']);
      expect(picked(tester), 'new');
    });

    testWidgets('a row picked by hand stays picked and where it is when '
        'results come', (tester) async {
      await open(tester);
      await type(tester, 'r');
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(picked(tester), 'session-bbbbbbbb');
      final at = tester.getTopLeft(_key('launcher-session-bbbbbbbb'));
      await paused(tester);
      host.hit('a');
      await done(tester);
      expect(picked(tester), 'session-bbbbbbbb');
      expect(tester.getTopLeft(_key('launcher-session-bbbbbbbb')), at);
      expect(rows(tester).indexOf('agent-w-a'), 4, reason: 'below');
    });

    testWidgets('an old search answering after new words shows nothing', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'aaa');
      await paused(tester);
      await type(tester, 'bbb');
      await paused(tester);
      expect(host.runs, hasLength(2));
      host.hit('old', host.runs.first);
      await frame(tester);
      expect(rows(tester), ['new']);
      expect(_searching, findsOneWidget);
      host.hit('new');
      await done(tester);
      expect(rows(tester), ['agent-w-new', 'new']);
    });

    testWidgets('a screen reader hears the start and the number found, once '
        'each', (tester) async {
      await open(tester);
      heard(tester);
      await type(tester, 'pa');
      await type(tester, 'par');
      await paused(tester);
      host.hit('a');
      await frame(tester);
      host.hit('b');
      await frame(tester);
      expect(heard(tester), ['Searching conversations']);
      await done(tester);
      expect(heard(tester), ['2 found']);
    });
  });

  group('nothing and failure', () {
    testWidgets(
      'nothing found is said in one line where there is nothing else',
      (tester) async {
        await open(tester);
        await type(tester, 'qqq');
        await paused(tester);
        heard(tester);
        await done(tester);
        // Nothing to pick: the new agent's message, as before.
        await tester.pumpAndSettle();
        expect(_composer, findsOneWidget);
        expect(heard(tester), ['Nothing found']);
        await key(tester, LogicalKeyboardKey.escape);
        await paused(tester);
        await done(tester);
        expect(_composer, findsNothing);
        expect(find.text('Nothing found.'), findsOneWidget);
        expect(rows(tester), ['new']);
        expect(_searching, findsNothing);
      },
    );

    testWidgets('on the sessions only, a word none of them has', (
      tester,
    ) async {
      await open(tester, sessionsOnly: true);
      await type(tester, 'qqq');
      await paused(tester);
      expect(find.text('Nothing found.'), findsOneWidget);
      expect(rows(tester), isEmpty);
    });

    testWidgets('a search that failed says that, and no composer opens', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'qqq');
      await paused(tester);
      heard(tester);
      host.say({'error': 'no index'});
      await frame(tester);
      await tester.pumpAndSettle();
      expect(find.text('Search failed: no index'), findsOneWidget);
      expect(find.text('Nothing found.'), findsNothing);
      expect(_searching, findsNothing);
      expect(_composer, findsNothing);
      expect(heard(tester), ['Search failed']);
    });

    testWidgets('a search that takes too long says so', (tester) async {
      await open(tester, timeout: const Duration(seconds: 2));
      await type(tester, 'qqq');
      await paused(tester);
      await frame(tester, 2000);
      expect(find.text('Search timed out.'), findsOneWidget);
      expect(find.text('Nothing found.'), findsNothing);
      expect(_searching, findsNothing);
    });
  });

  group('a typed command', () {
    for (final typed in const ['cd dev', 'htop']) {
      testWidgets('"$typed" offers a terminal that runs it, never picked by '
          'itself', (tester) async {
        await open(tester);
        await type(tester, typed);
        expect(_run, findsNothing);
        expect(asked, isEmpty, reason: 'not before the typing pauses');
        await paused(tester);
        await done(tester);
        await tester.pumpAndSettle();
        expect(_composer, findsNothing, reason: 'the row counts');
        expect(rows(tester), ['run', 'new']);
        expect(picked(tester), 'new');
        expect(
          find.descendant(of: _run, matching: find.text(typed)),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: _run,
            matching: find.text('Run in a new terminal'),
          ),
          findsOneWidget,
        );
        expect(
          tester
              .widget<Text>(
                find.descendant(of: _run, matching: find.text(typed)),
              )
              .style!
              .fontFamily,
          TermulFonts.mono,
        );
        await key(tester, LogicalKeyboardKey.arrowUp);
        await key(tester, LogicalKeyboardKey.enter);
        final made = got! as LaunchTerminal;
        expect((made.command, made.projectId), (typed, ''));
        expect(asked, [(typed.split(' ').first, '~')]);
      });
    }

    testWidgets('a word that is no command offers nothing', (tester) async {
      await open(tester);
      await type(tester, 'refactor the parser');
      await paused(tester);
      expect(asked, [('refactor', '~')]);
      expect(_run, findsNothing);
      await done(tester);
      await tester.pumpAndSettle();
      expect(_composer, findsOneWidget);
    });

    testWidgets('quotes and ; reach the terminal as typed, the host hearing '
        'the first word alone, once', (tester) async {
      await open(tester);
      await type(tester, 'ls;');
      await paused(tester);
      await type(tester, 'echo "a; b"');
      await paused(tester);
      await type(tester, 'echo "a; b"; rm \'x y\'');
      await paused(tester);
      expect(asked, [('ls', '~'), ('echo', '~')]);
      await tester.tap(_run);
      await tester.pumpAndSettle();
      expect((got! as LaunchTerminal).command, 'echo "a; b"; rm \'x y\'');
    });

    testWidgets('several lines are no command', (tester) async {
      await open(tester);
      await type(tester, 'cd dev\nrm -r x');
      expect(written(tester), 'cd dev\nrm -r x', reason: 'not joined into one');
      await paused(tester);
      expect(asked, isEmpty);
      expect(_run, findsNothing);
    });

    testWidgets('a path is asked from the folder of the terminal\'s project', (
      tester,
    ) async {
      await open(tester);
      await type(tester, './go.sh now');
      await paused(tester);
      await done(tester);
      await tester.tap(_key('launcher-chip-run-project'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ops').last);
      await frame(tester, 700);
      expect(asked, [('./go.sh', '~'), ('./go.sh', '/srv/ops')]);
      expect(picked(tester), 'new', reason: 'choosing picks no row');
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.tab);
      await frame(tester, 700);
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchTerminal).projectId, '');
    });

    testWidgets('the composer waits for the host\'s word on it', (
      tester,
    ) async {
      final said = Completer<bool>();
      await open(tester, isCommand: (_, _) => said.future);
      await type(tester, 'qqq');
      await paused(tester);
      await done(tester);
      expect(_composer, findsNothing);
      expect(find.text('Nothing found.'), findsOneWidget);
      said.complete(false);
      await tester.pumpAndSettle();
      expect(_composer, findsOneWidget);
    });

    for (final (name, isCommand) in [
      ('no answer in time', (String _, String _) => Completer<bool>().future),
      (
        'an answer that failed',
        (String _, String _) => Future<bool>.error('gone'),
      ),
    ]) {
      testWidgets('$name: no row, and no error', (tester) async {
        await open(tester, isCommand: isCommand);
        await type(tester, 'cd dev');
        await paused(tester);
        await done(tester);
        await frame(tester, 6000);
        await tester.pumpAndSettle();
        expect(_run, findsNothing);
        expect(_composer, findsOneWidget);
        expect(shownToasts, isEmpty);
      });
    }
  });

  group('the order and Enter', () {
    testWidgets('openers, agents and conversations, then the terminal, then '
        'New agent; the first match is picked', (tester) async {
      await open(tester);
      await type(tester, 'r');
      await paused(tester);
      await done(tester);
      expect(rows(tester), [
        'agent-w-ui',
        'agent-w-db',
        'session-bbbbbbbb',
        'session-aaaaaaaa',
        'new',
      ]);
      expect(picked(tester), 'agent-w-ui');
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchSwitch).tab, 'ui');
    });

    testWidgets('a window too short to pin them scrolls them in the list', (
      tester,
    ) async {
      await open(tester, size: const Size(800, 360));
      await type(tester, 'cd a long line of words ' * 8);
      await paused(tester);
      await done(tester);
      expect(tester.takeException(), isNull);
      expect(rows(tester), ['run', 'new']);
    });

    testWidgets('New agent stays in view under 30 matches, one step up from '
        'the first', (tester) async {
      final many = [
        for (var i = 0; i < 30; i++)
          LauncherAgent(ws: 'w', tab: '$i', name: 'job $i', where: 'Dev'),
      ];
      await open(tester, agents: many, size: const Size(1000, 700));
      await type(tester, 'job');
      await paused(tester);
      await done(tester);
      final pinned = _key('launcher-new').hitTestable();
      expect(pinned, findsOneWidget);
      final at = tester.getTopLeft(pinned);
      expect(picked(tester), 'agent-w-0');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(picked(tester), 'new');
      await key(tester, LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(picked(tester), 'agent-w-29');
      expect(_key('launcher-agent-w-29').hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(pinned), at);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(picked(tester), 'new');
      await key(tester, LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(picked(tester), 'agent-w-0');
      expect(_key('launcher-agent-w-0').hitTestable(), findsOneWidget);
    });

    /// Words only a conversation has: New agent is picked until it is found.
    Future<void> found(WidgetTester tester, {required int after}) async {
      await open(tester);
      await type(tester, 'parser');
      await paused(tester);
      expect(picked(tester), 'new');
      host.hit('a');
      await done(tester);
      expect(picked(tester), 'agent-w-a');
      await frame(tester, after);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
    }

    testWidgets('Enter right before results come makes the agent', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'parser');
      await paused(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_composer, findsOneWidget);
    });

    testWidgets('Enter right after they moved the pick does what it did '
        'before', (tester) async {
      await found(tester, after: 100);
      expect(got, isNull);
      expect(_composer, findsOneWidget);
      expect(written(tester), 'parser');
    });

    testWidgets('and half a second later it opens what is picked', (
      tester,
    ) async {
      await found(tester, after: 600);
      expect((got! as LaunchSwitch).tab, 'a');
    });

    testWidgets('a pick by hand within that half second is what Enter runs', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'parser');
      await paused(tester);
      host.hit('a');
      await done(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect((got! as LaunchSwitch).tab, 'a');
    });

    for (final (platform, modifier, says) in [
      (TargetPlatform.macOS, LogicalKeyboardKey.metaLeft, '⌘Enter'),
      (TargetPlatform.linux, LogicalKeyboardKey.controlLeft, 'Ctrl+Enter'),
    ]) {
      testWidgets('$says makes the new agent whatever is picked, and New agent '
          'shows it', (tester) async {
        await open(tester);
        expect(find.text(says), findsNothing, reason: 'nothing typed');
        await type(tester, 'ui work');
        await paused(tester);
        await done(tester);
        expect(picked(tester), 'agent-w-ui');
        expect(
          find.descendant(of: _key('launcher-new'), matching: find.text(says)),
          findsOneWidget,
        );
        await held(tester, modifier, LogicalKeyboardKey.enter);
        expect(got, isNull);
        expect(_composer, findsOneWidget);
        expect(written(tester), 'ui work');
      }, variant: TargetPlatformVariant.only(platform));
    }
  });

  group('a hand-picked terminal row', () {
    /// Picked with the arrows: it is one up from New agent.
    Future<void> pickRun(WidgetTester tester) async {
      await key(tester, LogicalKeyboardKey.arrowUp);
      if (picked(tester) != 'run') {
        await key(tester, LogicalKeyboardKey.arrowUp);
      }
      expect(picked(tester), 'run');
    }

    testWidgets('keeps the pick when its project changes: Enter runs the '
        'command there, with one match above it', (tester) async {
      await open(
        tester,
        agents: const [
          LauncherAgent(ws: 'w', tab: 'l', name: 'ls dev notes', where: 'Dev'),
        ],
      );
      await type(tester, 'ls dev');
      await paused(tester);
      await done(tester);
      await pickRun(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final made = got! as LaunchTerminal;
      expect((made.command, made.projectId), ('ls dev', 'dev'));
      expect(asked, hasLength(1), reason: 'a name needs no folder');
    });

    testWidgets('with no match, Tab twice goes through the terminal\'s '
        'projects, not New agent\'s', (tester) async {
      await open(tester);
      await type(tester, 'ls xyz');
      await paused(tester);
      await done(tester);
      await pickRun(tester);
      await key(tester, LogicalKeyboardKey.tab);
      await key(tester, LogicalKeyboardKey.tab);
      await key(tester, LogicalKeyboardKey.enter);
      final made = got! as LaunchTerminal;
      expect((made.command, made.projectId), ('ls xyz', 'ops'));
    });

    testWidgets('of a path, stays while the new folder is asked about', (
      tester,
    ) async {
      final there = Completer<bool>();
      await open(
        tester,
        isCommand: (word, folder) async =>
            folder == '~' ? true : await there.future,
      );
      await type(tester, './go.sh');
      await paused(tester);
      await done(tester);
      await pickRun(tester);
      await key(tester, LogicalKeyboardKey.tab);
      await frame(tester, 700);
      expect(picked(tester), 'run');
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchTerminal).projectId, 'dev');
      there.complete(true);
    });

    testWidgets('that goes takes Enter with it for half a second', (
      tester,
    ) async {
      await open(
        tester,
        agents: const [
          LauncherAgent(ws: 'w', tab: 'g', name: 'run ./go.sh', where: 'Dev'),
        ],
        isCommand: (word, folder) async => folder == '~',
      );
      await type(tester, './go.sh');
      await paused(tester);
      await done(tester);
      await pickRun(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await frame(tester, 700);
      expect(_run, findsNothing, reason: 'no such file in dev');
      expect(picked(tester), 'agent-w-g');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await frame(tester);
      expect(got, isNull);
      expect(_composer, findsNothing);
      await frame(tester, 600);
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchSwitch).tab, 'g');
    });

    testWidgets('and a hit picked by hand stays when the search then fails', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'parser');
      await paused(tester);
      host.hit('a');
      host.hit('b');
      await frame(tester);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(picked(tester), 'agent-w-b');
      host.say({'error': 'index broke'});
      await frame(tester, 20);
      expect(find.text('Search failed: index broke'), findsOneWidget);
      expect(picked(tester), 'agent-w-b');
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchSwitch).tab, 'b');
    });
  });

  group('Enter that is not meant for the list', () {
    for (final (name, modifier) in [
      ('Enter', null),
      ('⌘Enter', LogicalKeyboardKey.metaLeft),
      ('Ctrl+Enter', LogicalKeyboardKey.controlLeft),
    ]) {
      testWidgets('$name ending an IME composition runs nothing', (
        tester,
      ) async {
        await open(tester);
        await type(tester, 'ui');
        await paused(tester);
        await done(tester);
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'ui',
            selection: TextSelection.collapsed(offset: 2),
            composing: TextRange(start: 0, end: 2),
          ),
        );
        await frame(tester);
        if (modifier != null) await tester.sendKeyDownEvent(modifier);
        final taken = await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        if (modifier != null) await tester.sendKeyUpEvent(modifier);
        await frame(tester);
        expect(taken, isFalse, reason: 'left to the input method');
        expect(got, isNull);
        expect(_composer, findsNothing);
      });
    }

    for (final (name, modifier) in [
      ('Enter', null),
      ('⌘Enter', LogicalKeyboardKey.metaLeft),
      ('Ctrl+Enter', LogicalKeyboardKey.controlLeft),
    ]) {
      testWidgets('$name right after the composer opened by itself sends '
          'nothing', (tester) async {
        await open(tester);
        await type(tester, 'qqq');
        await paused(tester);
        host.say({'done': true});
        await frame(tester, 20);
        expect(_composer, findsOneWidget);
        Future<void> press() async {
          if (modifier != null) await tester.sendKeyDownEvent(modifier);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          if (modifier != null) await tester.sendKeyUpEvent(modifier);
        }

        await press();
        await frame(tester);
        expect(got, isNull);
        await frame(tester, 600);
        expect(written(tester), 'qqq', reason: 'no new line either');
        await press();
        await tester.pumpAndSettle();
        expect((got! as LaunchNew).text, 'qqq');
      });
    }

    testWidgets('nor does the keyboard\'s own Send key, which stays up', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'qqq');
      await paused(tester);
      host.say({'done': true});
      await frame(tester, 20);
      // The field is tapped: an on-screen keyboard is up.
      await tester.showKeyboard(find.byType(EditableText));
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await frame(tester);
      expect(got, isNull);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await frame(tester, 600);
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pumpAndSettle();
      expect((got! as LaunchNew).text, 'qqq');
    });
  });

  group('typing goes on where the list and the composer swap', () {
    /// The field on show takes what the keyboard writes, with no click on it.
    Future<void> typesOn(WidgetTester tester, String text) async {
      await frame(tester, 20);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      tester.testTextInput.enterText(text);
      await frame(tester);
      expect(written(tester), text);
    }

    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

    testWidgets('after ⌘Enter, and after Esc back', (tester) async {
      await open(tester);
      await type(tester, 'ui work');
      await held(tester, LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.enter);
      expect(_composer, findsOneWidget);
      await typesOn(tester, 'ui work more');
      await key(tester, LogicalKeyboardKey.escape);
      expect(_composer, findsNothing);
      await typesOn(tester, 'ui');
    }, variant: mac);

    testWidgets('after Enter on New agent', (tester) async {
      await open(tester);
      await type(tester, 'ui work');
      await paused(tester);
      await done(tester);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(picked(tester), 'new');
      await key(tester, LogicalKeyboardKey.enter);
      expect(_composer, findsOneWidget);
      await typesOn(tester, 'ui work more');
    }, variant: mac);

    testWidgets('where the composer opens by itself', (tester) async {
      await open(tester);
      await type(tester, 'qqq');
      await paused(tester);
      await done(tester);
      expect(_composer, findsOneWidget);
      await typesOn(tester, 'qqq more');
    }, variant: mac);
  });

  group('asking the host', () {
    testWidgets('typing a word a key at a time asks once', (tester) async {
      await open(tester);
      for (var i = 1; i <= 'kubernetes'.length; i++) {
        await type(tester, 'kubernetes'.substring(0, i));
        await tester.pump(const Duration(milliseconds: 350));
      }
      await paused(tester);
      expect(asked, [('kubernetes', '~')]);
    });

    testWidgets('one question at a time, the next when it is answered', (
      tester,
    ) async {
      final first = Completer<bool>();
      final said = <String>[];
      await open(
        tester,
        isCommand: (word, _) {
          said.add(word);
          return word == 'aaa' ? first.future : Future.value(true);
        },
      );
      await type(tester, 'aaa');
      await paused(tester);
      await type(tester, 'ls');
      await paused(tester);
      expect(said, ['aaa']);
      first.complete(false);
      await frame(tester);
      expect(said, ['aaa', 'ls']);
      expect(_run, findsOneWidget);
    });

    testWidgets('a word that got no answer is not asked again', (tester) async {
      final said = <String>[];
      await open(
        tester,
        isCommand: (word, _) {
          said.add(word);
          return Future<bool>.error('gone');
        },
      );
      await type(tester, 'ls');
      await paused(tester);
      await type(tester, 'pwd');
      await paused(tester);
      await type(tester, 'ls -l');
      await paused(tester);
      expect(said, ['ls', 'pwd']);
    });

    testWidgets('a first word changed in the composer is asked about after '
        'Esc', (tester) async {
      await open(tester);
      await type(tester, 'qqq');
      // Its word asked: no pause is left running to ask the next.
      await paused(tester);
      await held(
        tester,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.enter,
      );
      await tester.enterText(_key('launcher-field'), 'htop -d 1');
      await key(tester, LogicalKeyboardKey.escape);
      await paused(tester);
      expect(asked.map((a) => a.$1), contains('htop'));
      expect(_run, findsOneWidget);
    });
  });

  testWidgets('a session list that failed says so, and no composer opens', (
    tester,
  ) async {
    await open(tester, sessions: () async => throw StateError('no'));
    expect(find.text('Sessions could not be listed.'), findsOneWidget);
    await type(tester, 'qqq');
    await paused(tester);
    await done(tester);
    await tester.pumpAndSettle();
    expect(find.text('Sessions could not be listed.'), findsOneWidget);
    expect(find.text('Nothing found.'), findsNothing);
    expect(_composer, findsNothing);
  });
}
