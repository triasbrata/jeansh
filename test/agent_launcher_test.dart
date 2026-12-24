import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_import.dart';
import 'package:sshbox/src/agent/agent_search.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/agent/agent_launcher.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/composer_chips.dart' show ContextGauge;
import 'package:sshbox/src/ui/tui.dart';

import 'fake_agent_host.dart';

const _projects = [
  AgentProject(id: 'dev', name: 'dev', path: '/srv/dev'),
  AgentProject(id: 'ops', name: 'ops', path: '/srv/ops'),
];
const _agents = [
  LauncherAgent(
    ws: 'w',
    tab: 'dev-ui',
    name: 'ui work',
    where: 'Dev › dev',
    status: 'running',
  ),
  LauncherAgent(ws: 'w', tab: 'ops-db', name: 'db migrate', where: 'Dev › ops'),
];
final _sessions = [
  const ImportSession(
    sessionId: 'aaaaaaaa-0000-4000-8000-000000000001',
    cwd: '/srv/dev',
    name: 'old refactor',
    startedAt: 1700000000000,
  ),
  const ImportSession(
    sessionId: 'bbbbbbbb-0000-4000-8000-000000000002',
    cwd: '/srv/other',
    name: 'billing probe',
    startedAt: 1700000100000,
  ),
];

AgentSearch _search() => AgentSearch((command) async {
  final out = StreamController<Uint8List>();
  scheduleMicrotask(() {
    out.add(utf8.encode('${jsonEncode({'done': true})}\n'));
    out.close();
  });
  return (output: out.stream, write: (_) {}, close: () {});
});

Finder _key(String k) => find.byKey(ValueKey(k));

void main() {
  late AgentDefaults defaults;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    defaults = AgentDefaults();
  });

  /// What the panel returned, once it has closed.
  LauncherChoice? got;
  var closed = false;

  /// Opens the panel over a fresh page.
  Future<void> open(
    WidgetTester tester, {
    bool sessionsOnly = false,
    List<LauncherAgent> agents = _agents,
    (String, String)? current,
    Size size = const Size(1000, 900),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    got = null;
    closed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              got = await showAgentLauncher(
                context,
                projects: _projects,
                agents: agents,
                search: _search(),
                loadSessions: () async => _sessions,
                defaults: defaults,
                sessionsOnly: sessionsOnly,
                machine: 'dev-box',
                current: current,
              );
              closed = true;
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await tester.pumpAndSettle();
  }

  /// The search answers after its debounce.
  Future<void> searched(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(_key('launcher-field'), text);
    await tester.pumpAndSettle();
  }

  String written(WidgetTester tester) =>
      tester.widget<EditableText>(find.byType(EditableText)).controller.text;

  Color? fill(WidgetTester tester, String row) =>
      (tester
                  .widget<Container>(
                    find
                        .descendant(
                          of: _key(row),
                          matching: find.byType(Container),
                        )
                        .first,
                  )
                  .decoration!
              as BoxDecoration)
          .color;

  final composer = _key('launcher-send');

  group('the launcher', () {
    testWidgets('an empty box lists the agents and sessions with no new-agent '
        'row; typing puts New agent first', (tester) async {
      await open(tester);
      expect(_key('launcher-new'), findsNothing);
      expect(find.textContaining('New agent'), findsNothing);
      expect(find.text('ui work'), findsOneWidget);
      expect(find.text('billing probe'), findsOneWidget);
      await type(tester, 'db');
      expect(find.text('New agent · db'), findsOneWidget);
      expect(find.text('Write prompt'), findsOneWidget);
      expect(find.text('in dev'), findsOneWidget);
      expect(
        find.descendant(
          of: _key('launcher-row-0'),
          matching: find.text('New agent · db'),
        ),
        findsOneWidget,
      );
      await searched(tester);
    });

    testWidgets('New agent turns the panel into the composer: the project and '
        'the machine above the box, the text in it; Escape goes back with the '
        'text, Escape again closes', (tester) async {
      await open(tester);
      await type(tester, 'ui work');
      await key(tester, LogicalKeyboardKey.enter);
      expect(composer, findsOneWidget);
      expect(written(tester), 'ui work');
      expect(find.text('New agent'), findsOneWidget);
      expect(find.text('dev'), findsOneWidget);
      expect(find.text('dev-box'), findsOneWidget);
      // A new agent has no context to show, and its one machine no menu.
      expect(find.byType(ContextGauge), findsNothing);
      expect(
        tester.getRect(_key('launcher-chip-machine')).bottom,
        lessThanOrEqualTo(tester.getRect(_key('composer-box')).top),
      );
      expect(
        tester.widget<IconButton>(_key('launcher-attach')).onPressed,
        isNull,
      );
      await key(tester, LogicalKeyboardKey.escape);
      expect(composer, findsNothing);
      expect(written(tester), 'ui work');
      expect(find.text('New agent · ui work'), findsOneWidget);
      expect(closed, isFalse);
      // Into it again, and back with the header's own button.
      await key(tester, LogicalKeyboardKey.enter);
      await tester.tap(_key('launcher-back'));
      await tester.pumpAndSettle();
      expect(composer, findsNothing);
      await key(tester, LogicalKeyboardKey.escape);
      expect(closed, isTrue);
      expect(got, isNull);
      await searched(tester);
    });

    testWidgets('text that matches nothing opens the composer by itself once '
        'the search has answered; it stays until Escape, and then until the '
        'text changes', (tester) async {
      await open(tester);
      await tester.enterText(_key('launcher-field'), 'rewrite the parser');
      await tester.pump();
      expect(composer, findsNothing, reason: 'still searching');
      await searched(tester);
      expect(composer, findsOneWidget);
      await type(tester, '');
      await searched(tester);
      expect(composer, findsOneWidget, reason: 'deleting does not go back');
      await type(tester, 'rewrite the parser');
      await key(tester, LogicalKeyboardKey.escape);
      await searched(tester);
      expect(composer, findsNothing);
      expect(written(tester), 'rewrite the parser');
      await type(tester, 'rewrite the parsers');
      await searched(tester);
      expect(composer, findsOneWidget);
    });

    testWidgets('a match keeps the list open', (tester) async {
      await open(tester);
      await type(tester, 'migrate');
      await searched(tester);
      expect(composer, findsNothing);
    });

    testWidgets('Enter in the composer sends what is written, Shift+Enter is '
        'a new line, and nothing written sends nothing', (tester) async {
      await open(tester);
      await type(tester, 'fix the login');
      await searched(tester);
      await type(tester, '');
      await key(tester, LogicalKeyboardKey.enter);
      expect(closed, isFalse);
      expect(tester.widget<TuiButton>(composer).onPressed, isNull);
      await type(tester, 'fix the login');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await key(tester, LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(written(tester), 'fix the login\n');
      await type(tester, 'fix the login\nand test it');
      await key(tester, LogicalKeyboardKey.enter);
      final made = got! as LaunchNew;
      expect(made.text, 'fix the login\nand test it');
      expect(made.projectId, 'dev');
      expect(made.model, 'default');
      expect(made.permission, 'default');
      await searched(tester);
    });

    testWidgets('the composer starts from what Settings says, and what is '
        'picked there goes with this agent only', (tester) async {
      await defaults.setModel('sonnet');
      await defaults.setPermission('plan');
      await open(tester);
      // The list sets nothing: the chips are the composer's.
      for (final chip in ['project', 'model', 'permission', 'machine']) {
        expect(_key('launcher-chip-$chip'), findsNothing);
      }
      await type(tester, 'x');
      await searched(tester);
      expect(find.text('Sonnet model'), findsOneWidget);
      expect(find.text('Plan'), findsOneWidget);
      await tester.tap(_key('launcher-chip-model'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Opus').last);
      await tester.pumpAndSettle();
      await tester.tap(_key('launcher-chip-project'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ops').last);
      await tester.pumpAndSettle();
      expect(find.text('Opus model'), findsOneWidget);
      expect(find.text('ops'), findsOneWidget);
      await tester.tap(_key('launcher-chip-permission'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Accept edits').last);
      await tester.pumpAndSettle();
      await tester.tap(composer);
      await tester.pumpAndSettle();
      final made = got! as LaunchNew;
      expect(
        (made.model, made.permission, made.projectId),
        ('opus', 'acceptEdits', 'ops'),
      );
      // The setting is as it was, and the next launcher starts from it.
      expect(defaults.value, (model: 'sonnet', permission: 'plan'));
      await open(tester);
      await type(tester, 'x');
      await searched(tester);
      expect(find.text('Sonnet model'), findsOneWidget);
      expect(find.text('Opus model'), findsNothing);
    });

    testWidgets('typing narrows to the agents and sessions that match, by '
        'name and by folder', (tester) async {
      await open(tester);
      await type(tester, 'migrate');
      expect(find.text('db migrate'), findsOneWidget);
      expect(find.text('Switch to agent'), findsOneWidget);
      expect(find.text('ui work'), findsNothing);
      expect(find.text('old refactor'), findsNothing);
      await type(tester, '/srv/other');
      expect(find.text('billing probe'), findsOneWidget);
      expect(find.text('Import & resume'), findsOneWidget);
      expect(find.text('db migrate'), findsNothing);
      await searched(tester);
    });

    testWidgets('Enter on an agent row switches to it, on a session row '
        'imports it, and the arrows move the fill', (tester) async {
      await open(tester);
      await type(tester, 'migrate');
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.enter);
      final sw = got! as LaunchSwitch;
      expect((sw.ws, sw.tab), ('w', 'ops-db'));
      await searched(tester);
      await open(tester);
      await type(tester, 'billing');
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchImport).session.sessionId, startsWith('bbbbbbbb'));
      await searched(tester);
      // A tap runs the row tapped.
      await open(tester);
      await tester.tap(find.text('db migrate'));
      await tester.pumpAndSettle();
      expect((got! as LaunchSwitch).tab, 'ops-db');
    });

    testWidgets('the row picked is filled, and to begin with it is not the '
        'agent on show', (tester) async {
      await open(tester, current: ('w', 'dev-ui'));
      final picked = TermulPalette.paper.selection;
      expect(fill(tester, 'launcher-row-0'), isNull);
      expect(fill(tester, 'launcher-row-1'), picked);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(fill(tester, 'launcher-row-0'), picked);
      expect(fill(tester, 'launcher-row-1'), isNull);
      await tester.tap(_key('launcher-go'));
      await tester.pumpAndSettle();
      expect((got! as LaunchSwitch).tab, 'dev-ui');
    });

    testWidgets('after a chip is picked the field has the focus again', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'x');
      await searched(tester);
      await tester.tap(_key('launcher-chip-permission'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Accept edits').last);
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchNew).permission, 'acceptEdits');
    });

    testWidgets('Escape closes it with nothing chosen', (tester) async {
      await open(tester);
      await key(tester, LogicalKeyboardKey.escape);
      expect(closed, isTrue);
      expect(got, isNull);
      expect(_key('launcher-field'), findsNothing);
    });

    testWidgets('the back gesture leaves the composer before the panel', (
      tester,
    ) async {
      await open(tester, size: const Size(400, 800));
      await type(tester, 'x');
      await searched(tester);
      expect(composer, findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(composer, findsNothing);
      expect(closed, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      await searched(tester);
    });

    testWidgets('Import several… is offered wherever sessions show, and not '
        'elsewhere', (tester) async {
      await open(tester);
      expect(find.text('Import several…'), findsOneWidget);
      await type(tester, 'migrate');
      expect(find.text('Import several…'), findsNothing);
      await type(tester, 'billing');
      await tester.tap(find.text('Import several…'));
      await tester.pumpAndSettle();
      expect(got, isA<LaunchImportSeveral>());
      await searched(tester);
    });

    testWidgets('on the sessions only there is no new agent, no agents and '
        'nothing to set', (tester) async {
      await open(tester, sessionsOnly: true);
      expect(find.text('ui work'), findsNothing);
      expect(find.text('billing probe'), findsOneWidget);
      expect(find.text('old refactor'), findsOneWidget);
      await type(tester, 'zzz');
      await searched(tester);
      expect(_key('launcher-new'), findsNothing);
      expect(composer, findsNothing);
      await type(tester, '');
      // The chip turns the agents back.
      await tester.tap(_key('launcher-filter-sessions'));
      await tester.pumpAndSettle();
      expect(find.text('ui work'), findsOneWidget);
    });

    testWidgets('a phone gets a full screen sheet', (tester) async {
      await open(tester, size: const Size(400, 800));
      expect(
        tester.getSize(find.byType(Dialog).first).width,
        400,
        reason: 'full width',
      );
      expect(tester.takeException(), isNull);
      // Its rows are two lines, the bar at the foot of the screen.
      expect(
        tester.getRect(find.text('billing probe')).bottom,
        lessThan(
          tester.getRect(find.textContaining('Import & resume').first).bottom,
        ),
      );
      expect(tester.getRect(_key('launcher-go')).bottom, greaterThan(760));
      expect(find.text('Import'), findsOneWidget);
      await type(tester, 'x');
      await searched(tester);
      expect(find.text('‹ Back'), findsOneWidget);
      expect(find.text('Default'), findsOneWidget);
      await tester.tap(find.text('‹ Back'));
      await tester.pumpAndSettle();
      expect(composer, findsNothing);
      await searched(tester);
    });
  });

  group('the defaults', () {
    test(
      'are saved and read back, and what is unknown is the default',
      () async {
        await defaults.setModel('haiku');
        await defaults.setPermission('acceptEdits');
        final back = AgentDefaults();
        await back.load();
        expect(back.value, (model: 'haiku', permission: 'acceptEdits'));
        SharedPreferences.setMockInitialValues({
          'sshbox.agent.defaultModel': 'gpt-9',
          'sshbox.agent.defaultPermission': 'yolo',
        });
        final odd = AgentDefaults();
        await odd.load();
        expect(odd.value, (model: 'default', permission: 'default'));
        await odd.setModel('not a model');
        expect(odd.value.model, 'default');
      },
    );
  });

  group('in the window', () {
    testWidgets('a new agent is started with the first message, sent once its '
        'chat is live', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.tap(_key('agent-new'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), 'fix the login');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      // The composer, on this window's host: Enter again sends.
      expect(
        find.descendant(
          of: _key('launcher-chip-machine'),
          matching: find.text('dev box'),
        ),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final start = h.host.commands.lastWhere((c) => c.contains(' start '));
      expect(start, contains("--tab 'dev-agent-1'"));
      expect(h.attached, contains('dev/dev-agent-1'));
      // Not before the chat is live and has replayed.
      expect(h.writes, isEmpty);
      h.attach.banner('attached');
      h.attach.banner('live');
      await tester.pump(const Duration(milliseconds: 50));
      expect(h.writes, hasLength(1));
      expect(h.writes.single, contains('fix the login'));
      // And once.
      h.attach.banner('live');
      await tester.pump(const Duration(milliseconds: 50));
      expect(h.writes, hasLength(1));
      await _end(tester);
    });

    testWidgets('with no text Enter goes to an agent not on show, and no '
        'empty agent is made', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      final shown = h.ws.selectedTabId;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(_key('launcher-new'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_key('launcher-field'), findsNothing);
      expect(h.ws.selectedTabId, isNot(shown));
      expect(h.host.commands.where((c) => c.contains('dev-agent-1')), isEmpty);
      await _end(tester);
    });

    testWidgets('Enter on an agent switches to it, in its project', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.tap(_key('agent-new'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), 'old tests');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(h.ws.selectedTabId, 'ops-tests');
      expect(h.ws.selectedProjectId, 'ops');
      await _end(tester);
    });

    testWidgets('Enter on a session of the machine imports it into this '
        'workspace, in the project of its folder, and opens it', (
      tester,
    ) async {
      final h = _Harness();
      h.host.importGroups = [
        {
          'cwd': '/srv/ops',
          'sessions': [
            {
              'id': '',
              'sessionId': 'dddddddd-0000-4000-8000-000000000004',
              'name': 'billing probe',
              'startedAt': 1700000000000,
              'state': 'done',
              'live': false,
              'busy': false,
            },
          ],
        },
      ];
      await _pump(tester, h);
      await tester.tap(_key('agent-new'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), 'billing');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        h.host.commands.where((c) => c.contains(' import adopt ')),
        hasLength(1),
      );
      expect(h.ws.selectedProjectId, 'ops', reason: 'the project of /srv/ops');
      final tab = h.ws.selected!.allTabs.firstWhere(
        (t) => t.session == 'dddddddd-0000-4000-8000-000000000004',
      );
      expect(h.ws.selectedTabId, tab.id);
      expect(h.attached.any((a) => a.contains(tab.id)), isTrue);
      await _end(tester);
    });

    testWidgets('a session already in a workspace is not offered to import', (
      tester,
    ) async {
      final h = _Harness();
      h.host.importGroups = [
        {
          'cwd': '/srv/dev',
          'sessions': [
            {
              'id': '',
              'sessionId': 'sa',
              'name': 'ui work again',
              'startedAt': 1700000000000,
              'state': 'done',
              'live': false,
              'busy': false,
            },
          ],
        },
      ];
      await _pump(tester, h);
      await tester.tap(_key('agent-new'));
      await tester.pumpAndSettle();
      expect(find.text('Import & resume'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await _end(tester);
    });
  });
}

class _Attach {
  final out = StreamController<Uint8List>();
  final List<String> written;
  _Attach(this.written);
  CommandChannel get channel => (
    output: out.stream,
    write: (b) => written.add(utf8.decode(b)),
    close: () {},
  );
  void banner(String kind) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind},
      })}\n',
    ),
  );
}

class _Harness {
  final host = FakeAgentHost();
  late final AgentWorkspaces ws;
  late final LiveSession session;
  final attached = <String>[];
  final writes = <String>[];
  final attaches = <_Attach>[];
  _Attach get attach => attaches.last;

  _Harness() {
    host.files['dev'] = {
      'v': 2,
      'id': 'dev',
      'name': 'Dev',
      'projects': [
        {
          'id': 'dev',
          'name': 'dev',
          'path': '/srv/dev',
          'tabs': [
            {'id': 'dev-ui', 'name': 'ui work', 'session': 'sa'},
          ],
        },
        {
          'id': 'ops',
          'name': 'ops',
          'path': '/srv/ops',
          'tabs': [
            {'id': 'ops-tests', 'name': 'old tests', 'session': 'sb'},
          ],
        },
      ],
      'updated': 'u0',
      'by': 'x',
    };
    host.states['dev/dev-ui'] = 'running';
    host.states['dev/ops-tests'] = 'sleeping';
    ws = AgentWorkspaces(AgentCli(host.run));
    session = SessionManager().create(
      const HostProfile(
        id: 'box',
        label: 'dev box',
        host: 'box.example',
        username: 'me',
        agentMode: true,
      ),
    );
  }

  Widget app() => MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: AgentWorkspaceView(
      session: session,
      onClose: () {},
      workspaces: ws,
      pollEvery: const Duration(days: 1),
      searchOpen: (command) async => _Attach(<String>[]).channelDone(),
      chatFor: (wsId, tab, sid) {
        attached.add('$wsId/${tab.id}');
        final mine = _Attach(writes);
        attaches.add(mine);
        return AgentChat(
          open: (_) async => mine.channel,
          ws: wsId,
          tab: tab.id,
          device: 'test',
          sessionId: sid,
          history: ws.cli.transcript,
        );
      },
    ),
  );
}

extension on _Attach {
  CommandChannel channelDone() {
    final c = StreamController<Uint8List>();
    scheduleMicrotask(() {
      c.add(utf8.encode('${jsonEncode({'done': true})}\n'));
      c.close();
    });
    return (output: c.stream, write: (_) {}, close: () {});
  }
}

Future<void> _pump(WidgetTester tester, _Harness h) async {
  tester.view
    ..physicalSize = const Size(1280, 900)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(h.app());
  await tester.pumpAndSettle();
}

Future<void> _end(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pumpWidget(const SizedBox());
}
