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

  Future<LauncherChoice?> Function() open(
    WidgetTester tester, {
    bool sessionsOnly = false,
    List<LauncherAgent> agents = _agents,
  }) {
    tester.view
      ..physicalSize = const Size(1000, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    LauncherChoice? choice;
    var done = false;
    return () async {
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                choice = await showAgentLauncher(
                  context,
                  projects: _projects,
                  agents: agents,
                  search: _search(),
                  loadSessions: () async => _sessions,
                  defaults: defaults,
                  sessionsOnly: sessionsOnly,
                );
                done = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return Future.value(done ? choice : null);
    };
  }

  group('the launcher', () {
    testWidgets('row 1 is always a new agent: with no text an empty one, '
        'with text one started by it', (tester) async {
      await open(tester)();
      expect(find.text('New agent'), findsOneWidget);
      expect(find.text('Start'), findsOneWidget);
      await tester.enterText(_key('launcher-field'), 'db');
      await tester.pump();
      expect(find.text("Start a new agent: 'db'"), findsOneWidget);
      // Row 1 stays first however many rows match.
      final first = tester.getTopLeft(_key('launcher-row-0'));
      expect(
        tester.getTopLeft(find.text("Start a new agent: 'db'")).dy,
        greaterThanOrEqualTo(first.dy),
      );
      expect(
        tester.getTopLeft(find.text("Start a new agent: 'db'")).dy,
        lessThan(tester.getTopLeft(_key('launcher-row-1')).dy),
      );
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('Enter on row 1 starts a new agent with the text', (
      tester,
    ) async {
      LauncherChoice? got;
      tester.view
        ..physicalSize = const Size(1000, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => got = await showAgentLauncher(
                context,
                projects: _projects,
                agents: _agents,
                search: _search(),
                loadSessions: () async => _sessions,
                defaults: defaults,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), 'fix the login');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final made = got! as LaunchNew;
      expect(made.text, 'fix the login');
      expect(made.projectId, 'dev');
      expect(made.model, 'default');
      expect(made.permission, 'default');
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('typing narrows to the agents and sessions that match, by '
        'name and by folder', (tester) async {
      await open(tester)();
      // Nothing typed: the recent agents and sessions.
      expect(find.text('ui work'), findsOneWidget);
      expect(find.text('billing probe'), findsOneWidget);
      await tester.enterText(_key('launcher-field'), 'migrate');
      await tester.pump();
      expect(find.text('db migrate'), findsOneWidget);
      expect(find.text('Switch to agent'), findsOneWidget);
      expect(find.text('ui work'), findsNothing);
      expect(find.text('old refactor'), findsNothing);
      await tester.enterText(_key('launcher-field'), '/srv/other');
      await tester.pump();
      expect(find.text('billing probe'), findsOneWidget);
      expect(find.text('Import & resume'), findsOneWidget);
      expect(find.text('db migrate'), findsNothing);
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('Enter on an agent row switches to it, on a session row '
        'imports it, and the arrows move the fill', (tester) async {
      Future<LauncherChoice?> pick(String text, int downs) async {
        LauncherChoice? got;
        await tester.pumpWidget(
          MaterialApp(
            theme: jeanshTheme(TermulPalette.paper),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async => got = await showAgentLauncher(
                  context,
                  projects: _projects,
                  agents: _agents,
                  search: _search(),
                  loadSessions: () async => _sessions,
                  defaults: defaults,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.enterText(_key('launcher-field'), text);
        await tester.pump();
        for (var i = 0; i < downs; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        }
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 500));
        return got;
      }

      tester.view
        ..physicalSize = const Size(1000, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final sw = await pick('migrate', 1) as LaunchSwitch;
      expect((sw.ws, sw.tab), ('w', 'ops-db'));
      final imp = await pick('billing', 1) as LaunchImport;
      expect(imp.session.sessionId, startsWith('bbbbbbbb'));
      // Up from the first row stays on it.
      final first = await pick('migrate', 0) as LaunchNew;
      expect(first.text, 'migrate');
    });

    testWidgets('the highlighted row is filled with the accent', (
      tester,
    ) async {
      await open(tester)();
      final accent = TermulPalette.paper.accent;
      Color? fill(String key) => tester
          .widget<Container>(
            find
                .descendant(of: _key(key), matching: find.byType(Container))
                .first,
          )
          .color;
      expect(fill('launcher-row-0'), accent);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(fill('launcher-row-0'), isNot(accent));
      expect(fill('launcher-row-1'), accent);
    });

    testWidgets('the chips show what Settings says, and a pick changes this '
        'agent only', (tester) async {
      await defaults.setModel('sonnet');
      await defaults.setPermission('plan');
      LauncherChoice? got;
      tester.view
        ..physicalSize = const Size(1000, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<void> launch() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: jeanshTheme(TermulPalette.paper),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async => got = await showAgentLauncher(
                  context,
                  projects: _projects,
                  agents: _agents,
                  search: _search(),
                  loadSessions: () async => _sessions,
                  defaults: defaults,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
      }

      await launch();
      expect(find.text('dev'), findsWidgets);
      expect(find.text('Sonnet model'), findsOneWidget);
      expect(find.text('Plan'), findsOneWidget);
      await tester.tap(_key('launcher-chip-model'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Opus').last);
      await tester.pumpAndSettle();
      expect(find.text('Opus model'), findsOneWidget);
      await tester.tap(_key('launcher-chip-project'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ops').last);
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), 'x');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final made = got! as LaunchNew;
      expect(
        (made.model, made.permission, made.projectId),
        ('opus', 'plan', 'ops'),
      );
      // The setting is as it was, and the next launcher starts from it.
      expect(defaults.value, (model: 'sonnet', permission: 'plan'));
      await launch();
      expect(find.text('Sonnet model'), findsOneWidget);
      expect(find.text('Opus model'), findsNothing);
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('after a chip is picked the field has the focus again, so '
        'Enter starts the agent', (tester) async {
      LauncherChoice? got;
      tester.view
        ..physicalSize = const Size(1000, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => got = await showAgentLauncher(
                context,
                projects: _projects,
                agents: _agents,
                search: _search(),
                loadSessions: () async => _sessions,
                defaults: defaults,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(_key('launcher-chip-permission'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Accept edits').last);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect((got! as LaunchNew).permission, 'acceptEdits');
    });

    testWidgets('Escape closes it with nothing chosen', (tester) async {
      LauncherChoice? got = const LaunchSwitch('x', 'y');
      tester.view
        ..physicalSize = const Size(1000, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => got = await showAgentLauncher(
                context,
                projects: _projects,
                agents: _agents,
                search: _search(),
                loadSessions: () async => _sessions,
                defaults: defaults,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(got, isNull);
      expect(_key('launcher-field'), findsNothing);
    });

    testWidgets('Import several sessions… is the last row wherever sessions '
        'show, and not elsewhere', (tester) async {
      await open(tester)();
      final last = find.text('Import several sessions…');
      expect(last, findsOneWidget);
      expect(
        tester.getTopLeft(last).dy,
        greaterThan(tester.getTopLeft(find.text('billing probe')).dy),
      );
      await tester.enterText(_key('launcher-field'), 'migrate');
      await tester.pump();
      expect(find.text('Import several sessions…'), findsNothing);
      await tester.enterText(_key('launcher-field'), 'billing');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_key('launcher-field'), findsNothing);
    });

    testWidgets('Enter on Import several sessions… returns it', (tester) async {
      LauncherChoice? got;
      tester.view
        ..physicalSize = const Size(1000, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => got = await showAgentLauncher(
                context,
                projects: _projects,
                agents: _agents,
                search: _search(),
                loadSessions: () async => _sessions,
                defaults: defaults,
                sessionsOnly: true,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Import several sessions…'));
      await tester.pumpAndSettle();
      expect(got, isA<LaunchImportSeveral>());
    });

    testWidgets('on the sessions only, there is no new agent row and no '
        'agents', (tester) async {
      await open(tester, sessionsOnly: true)();
      expect(find.text('New agent'), findsNothing);
      expect(find.text('ui work'), findsNothing);
      expect(find.text('billing probe'), findsOneWidget);
      expect(find.text('old refactor'), findsOneWidget);
      // The chip turns the agents and the new row back.
      await tester.tap(_key('launcher-filter-sessions'));
      await tester.pumpAndSettle();
      expect(find.text('New agent'), findsOneWidget);
      expect(find.text('ui work'), findsOneWidget);
    });

    testWidgets('a phone gets a full screen sheet', (tester) async {
      tester.view
        ..physicalSize = const Size(400, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAgentLauncher(
                context,
                projects: _projects,
                agents: _agents,
                search: _search(),
                loadSessions: () async => _sessions,
                defaults: defaults,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(Dialog).first).width,
        400,
        reason: 'full width',
      );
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
        'chat is live; with no text nothing is sent', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.tap(_key('agent-new'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), 'fix the login');
      await tester.pump();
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

    testWidgets('with no text the agent is empty: nothing is sent', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('New agent'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        h.host.commands.where((c) => c.contains("--tab 'dev-agent-1'")),
        hasLength(1),
      );
      h.attach.banner('attached');
      h.attach.banner('live');
      await tester.pump(const Duration(milliseconds: 50));
      expect(h.writes, isEmpty);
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
