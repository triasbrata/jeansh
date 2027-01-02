import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_import.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/ui/agent/agent_import.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_agent_host.dart';

const _a = 'aaaaaaaa-0000-4000-8000-000000000001';
const _b = 'bbbbbbbb-0000-4000-8000-000000000002';
const _c = 'cccccccc-0000-4000-8000-000000000003';

Map<String, dynamic> _session(
  String id,
  String name, {
  int started = 1700000000000,
  bool live = false,
  bool busy = false,
}) => {
  'id': live ? 'bg$id'.substring(0, 6) : '',
  'sessionId': id,
  'name': name,
  'startedAt': started,
  'state': busy ? 'working' : (live ? 'idle' : 'done'),
  'live': live,
  'busy': busy,
};

/// Three sessions in two folders.
List<Map<String, dynamic>> _three() => [
  {
    'cwd': '/srv/svc-auth',
    'sessions': [_session(_a, 'fix login', started: 1700000200000)],
  },
  {
    'cwd': '/home/me/media',
    'sessions': [
      _session(_b, 'tests', started: 1700000100000),
      _session(_c, 'ui', started: 1700000000000),
    ],
  },
];

void main() {
  late FakeAgentHost host;
  late AgentWorkspaces ws;
  setUp(() {
    host = FakeAgentHost()..importGroups = _three();
    ws = AgentWorkspaces(AgentCli(host.run, device: 'mac'));
  });

  group('the list', () {
    test('import list is read as groups of sessions by folder', () async {
      final groups = await ws.cli.importList();
      expect(groups.map((g) => g.cwd), ['/srv/svc-auth', '/home/me/media']);
      expect(groups[1].sessions.map((s) => s.title), ['tests', 'ui']);
      expect(groups[0].sessions.single.stateLabel, 'done');
    });

    test('state words: busy, idle, done; a name falls back to the id', () {
      expect(
        ImportSession(
          sessionId: _a,
          cwd: '/x',
          live: true,
          busy: true,
        ).stateLabel,
        'busy',
      );
      expect(
        ImportSession(sessionId: _a, cwd: '/x', live: true).stateLabel,
        'idle',
      );
      expect(ImportSession(sessionId: _a, cwd: '/x').stateLabel, 'done');
      expect(
        ImportSession(sessionId: _a, cwd: '/x').title,
        startsWith('Session aaaaaaaa'),
      );
    });

    test(
      'a row with no session id, and a group with none left, are dropped',
      () {
        final groups = parseImportList({
          'groups': [
            {
              'cwd': '/x',
              'sessions': [
                {'id': 'z', 'name': 'no session id'},
              ],
            },
            {'cwd': '/y', 'sessions': []},
            'junk',
          ],
        });
        expect(groups, isEmpty);
      },
    );

    test('a session in a workspace is named by it', () async {
      await ws.create(name: 'Blur', path: '/srv/svc-auth');
      await ws.importSessions([
        ImportSession(sessionId: _a, cwd: '/srv/svc-auth', name: 'fix login'),
      ], wsId: 'blur');
      expect(importedInto(_a, ws.workspaces), 'Blur');
      expect(importedInto(_b, ws.workspaces), isNull);
    });
  });

  group('importing', () {
    Future<List<ImportSession>> all() async => [
      for (final g in await ws.cli.importList()) ...g.sessions,
    ];

    test('three sessions in two folders make two projects and three agent '
        'tabs in a new workspace, each resumed by import adopt', () async {
      final out = await ws.importSessions(await all(), newName: 'Mixed');
      expect(out.summary, 'Imported 3 sessions into 2 projects');
      expect(out.failures, isEmpty);
      final w = ws.workspaces.single;
      expect(w.name, 'Mixed');
      expect(w.projects.map((p) => p.path).toSet(), {
        '/srv/svc-auth',
        '/home/me/media',
      });
      expect(
        w.projects.firstWhere((p) => p.path == '/home/me/media').tabs,
        hasLength(2),
      );
      expect(w.allTabs.map((t) => t.session).toSet(), {_a, _b, _c});
      expect(
        host.commands.where((c) => c.contains('import adopt')),
        hasLength(3),
      );
      // Never a stop, never --stop.
      expect(host.commands.where((c) => c.contains('--stop')), isEmpty);
      expect(host.commands.where((c) => c.contains(' stop ')), isEmpty);
      // Selected: the new workspace, its first imported agent.
      expect(ws.selectedId, 'mixed');
      expect(ws.selectedTab, isNotNull);
    });

    test('a project with the same path is reused, not made twice', () async {
      await ws.create(name: 'Blur', path: '/home/me/media/');
      final out = await ws.importSessions([
        for (final s in await all())
          if (s.cwd == '/home/me/media') s,
      ], wsId: 'blur');
      expect(out.summary, 'Imported 2 sessions into 1 project');
      final w = ws.workspaces.single;
      expect(w.projects, hasLength(1));
      expect(
        w.projects.single.tabs.map((t) => t.name),
        containsAll(['main', 'tests', 'ui']),
      );
    });

    test('one session refused is listed with its reason and the others '
        'still come in', () async {
      host.adoptRefusals[_b] = 'no session in claude agents';
      final out = await ws.importSessions(await all(), newName: 'Mixed');
      expect(out.imported, 2);
      expect(out.failures.single.title, 'tests');
      expect(out.failures.single.reason, contains('no session'));
      expect(ws.workspaces.single.allTabs.map((t) => t.session).toSet(), {
        _a,
        _c,
      });
    });

    test('a folder whose every session failed makes no project', () async {
      host.adoptRefusals[_a] = 'gone';
      final out = await ws.importSessions(await all(), newName: 'Mixed');
      expect(out.projects, 1);
      expect(ws.workspaces.single.projects.map((p) => p.path), [
        '/home/me/media',
      ]);
    });

    test('nothing coming in saves no workspace', () async {
      host.adoptRefusals
        ..[_a] = 'x'
        ..[_b] = 'x'
        ..[_c] = 'x';
      final out = await ws.importSessions(await all(), newName: 'Mixed');
      expect(out.imported, 0);
      expect(ws.workspaces, isEmpty);
      expect(host.files, isEmpty);
    });

    test(
      'a running session is added and left alone: no adopt, no stop',
      () async {
        final live = ImportSession(
          sessionId: _a,
          cwd: '/srv/svc-auth',
          name: 'busy one',
          live: true,
          busy: true,
        );
        final out = await ws.importSessions([live], newName: 'Mixed');
        expect(out.imported, 1);
        expect(out.keptRunning, 1);
        expect(host.commands.where((c) => c.contains('import adopt')), isEmpty);
        expect(host.commands.where((c) => c.contains(' stop ')), isEmpty);
        expect(ws.workspaces.single.allTabs.single.session, _a);
      },
    );

    test(
      'a workspace moved by another device saves nothing and says so',
      () async {
        await ws.create(name: 'Blur', path: '/srv/svc-auth');
        host.beforePut = () =>
            host.otherDeviceWrites('blur', (d) => d['name'] = 'renamed');
        final out = await ws.importSessions([
          ImportSession(sessionId: _b, cwd: '/home/me/media', name: 'tests'),
        ], wsId: 'blur');
        expect(out.error, contains('another device'));
        expect(out.imported, 0);
        // What was resumed is let go again.
        expect(host.commands.where((c) => c.contains(' stop ')), isNotEmpty);
      },
    );

    test(
      'with neither a workspace nor a name there is nothing to do',
      () async {
        final out = await ws.importSessions(await all());
        expect(out.error, isNotNull);
        expect(host.commands.where((c) => c.contains('import adopt')), isEmpty);
      },
    );
  });

  group('the dialog', () {
    Future<void> open(
      WidgetTester tester, {
      Size size = const Size(900, 900),
    }) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showImportSessions(context, ws: ws),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await ws.load();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('step 1 lists the sessions by folder with state and a '
        'filter; Next waits for a pick', (tester) async {
      await open(tester);
      expect(find.text('/srv/svc-auth'), findsOneWidget);
      expect(find.text('/home/me/media'), findsOneWidget);
      expect(find.text('fix login'), findsOneWidget);
      expect(find.textContaining('done'), findsWidgets);
      final next = find.byKey(const ValueKey('import-next'));
      expect(tester.widget<TuiButton>(next).onPressed, isNull);
      await tester.enterText(
        find.byKey(const ValueKey('import-filter')),
        'tests',
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('import-session-$_b')),
          matching: find.text('tests'),
        ),
        findsOneWidget,
      );
      expect(find.text('fix login'), findsNothing);
      expect(find.text('/srv/svc-auth'), findsNothing);
    });

    testWidgets('a session already in a workspace says so and cannot be '
        'picked', (tester) async {
      await ws.create(name: 'Blur', path: '/srv/svc-auth');
      await ws.importSessions([
        ImportSession(sessionId: _a, cwd: '/srv/svc-auth', name: 'fix login'),
      ], wsId: 'blur');
      await open(tester);
      expect(find.text('Already in Blur'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('import-session-$_a')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TuiButton>(find.byKey(const ValueKey('import-next')))
            .onPressed,
        isNull,
      );
    });

    testWidgets('a working session can be picked, with a note that it keeps '
        'running', (tester) async {
      host.importGroups = [
        {
          'cwd': '/x',
          'sessions': [_session(_a, 'live one', live: true, busy: true)],
        },
      ];
      await open(tester);
      expect(find.textContaining('keeps running'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('import-session-$_a')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TuiButton>(find.byKey(const ValueKey('import-next')))
            .onPressed,
        isNotNull,
      );
    });

    testWidgets('step 2 picks an existing workspace or names a new one; '
        'step 3 is the summary', (tester) async {
      await ws.create(name: 'Blur', path: '/srv/other');
      await open(tester);
      for (final id in [_a, _b, _c]) {
        await tester.tap(find.byKey(ValueKey('import-session-$id')));
      }
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-next')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('import-target-blur')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('import-target-new')));
      await tester.pumpAndSettle();
      // A new workspace needs its name.
      expect(
        tester
            .widget<TuiButton>(find.byKey(const ValueKey('import-run')))
            .onPressed,
        isNull,
      );
      await tester.enterText(
        find.byKey(const ValueKey('import-new-name')),
        'Imported',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-run')));
      await tester.pumpAndSettle();
      expect(find.text('Imported 3 sessions into 2 projects'), findsOneWidget);
      expect(ws.workspaces.map((w) => w.name), ['Blur', 'Imported']);
      await tester.tap(find.byKey(const ValueKey('import-done')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('import-summary')), findsNothing);
    });

    testWidgets('the summary lists a failure with its reason', (tester) async {
      host.adoptRefusals[_b] = 'claude is not signed in';
      await open(tester);
      for (final id in [_a, _b]) {
        await tester.tap(find.byKey(ValueKey('import-session-$id')));
      }
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-next')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('import-new-name')),
        'W',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-run')));
      await tester.pumpAndSettle();
      expect(find.text('Imported 1 session into 1 project'), findsOneWidget);
      expect(
        find.textContaining('tests: claude is not signed in'),
        findsOneWidget,
      );
    });

    testWidgets('on a phone the dialog is a full screen, its buttons at the '
        'foot', (tester) async {
      await open(tester, size: const Size(400, 800));
      expect(find.byType(Dialog), findsOneWidget);
      final box = tester.getSize(find.byType(Dialog));
      expect(box.width, 400);
      expect(box.height, 800);
      final next = tester.getRect(find.byKey(const ValueKey('import-next')));
      expect(next.bottom, 800 - TermulCards.dialogPadding.bottom);
    });

    testWidgets('a keyboard on a low window scrolls the dialog, the field '
        'keeping the keys', (tester) async {
      await open(tester, size: const Size(800, 360));
      await tester.tap(find.byKey(const ValueKey('import-session-$_a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-next')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-target-new')));
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byKey(const ValueKey('import-new-name')),
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      // No overflow, which would have failed the test, and the same field.
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    });

    testWidgets('large text on a small phone scrolls rather than overflowing', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      // An overflow would fail the test.
      await open(tester, size: const Size(320, 480));
      final next = find.byKey(const ValueKey('import-next'));
      await tester.ensureVisible(next);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-cancel')));
      await tester.pumpAndSettle();
      expect(find.byType(ImportSessionsDialog), findsNothing);
    });

    testWidgets('it is the shared card: its title as written, the search box, '
        'a check row a session, a radio row a workspace and a field with its '
        'name', (tester) async {
      final semantics = tester.ensureSemantics();
      host.importGroups = [
        {
          'cwd': '/x',
          'sessions': [_session(_a, 'a long name ' * 40)],
        },
      ];
      await ws.create(name: 'Blur', path: '/srv/other');
      await open(tester);
      expect(find.byType(TuiDialog), findsOneWidget);
      expect(
        find.text('Import Claude sessions · 1 of 2 · Pick sessions'),
        findsOneWidget,
      );
      expect(find.byType(TuiSearchBox), findsOneWidget);
      final row = find.byKey(const ValueKey('import-session-$_a'));
      expect(tester.widget(row), isA<TuiCheckboxRow>());
      // The name takes two lines at most.
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: row,
                matching: find.textContaining('a long name'),
              ),
            )
            .maxLines,
        2,
      );
      expect(
        tester.getSemantics(row),
        isSemantics(
          hasCheckedState: true,
          isChecked: false,
          hasTapAction: true,
        ),
      );
      expect(tester.getSemantics(row).label, contains('done'));
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(tester.getSemantics(row), isSemantics(isChecked: true));
      await tester.tap(find.byKey(const ValueKey('import-next')));
      await tester.pumpAndSettle();
      expect(find.byType(TuiRadioRow), findsNWidgets(2));
      await tester.tap(find.byKey(const ValueKey('import-target-new')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TuiField>(find.byKey(const ValueKey('import-new-name')))
            .label,
        'Workspace name',
      );
      semantics.dispose();
    });

    testWidgets('a host Claude Code has no sessions on says so', (
      tester,
    ) async {
      host.importGroups = [];
      await open(tester);
      expect(find.textContaining('no sessions'), findsOneWidget);
    });

    testWidgets('displays agy sessions alongside Claude with backend badges, '
        'filters by backend, and adopts with --backend agy and tab metadata', (
      tester,
    ) async {
      const agyId = 'dddddddd-0000-4000-8000-000000000004';
      host.importGroups = [
        {
          'cwd': '/srv/svc-auth',
          'sessions': [
            _session(_a, 'claude task', started: 1700000200000),
            {
              'id': '',
              'sessionId': agyId,
              'name': 'agy task',
              'backend': 'agy',
              'startedAt': 1700000300000,
              'updatedAt': 1700000300000,
              'state': 'done',
              'live': false,
              'busy': false,
            },
          ],
        },
      ];
      await open(tester);
      expect(
        find.text('Import agent sessions · 1 of 2 · Pick sessions'),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('import-backend-$agyId')),
          matching: find.text('Antigravity'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('import-backend-$_a')),
          matching: find.text('Claude'),
        ),
        findsOneWidget,
      );

      // Filter by backend name.
      await tester.enterText(
        find.byKey(const ValueKey('import-filter')),
        'antigravity',
      );
      await tester.pumpAndSettle();
      expect(find.text('agy task'), findsOneWidget);
      expect(find.text('claude task'), findsNothing);

      // Pick and import the agy session.
      await tester.tap(find.byKey(const ValueKey('import-session-$agyId')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-next')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('import-new-name')),
        'AgyWs',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('import-run')));
      await tester.pumpAndSettle();

      expect(find.text('Imported 1 session into 1 project'), findsOneWidget);
      final adoptCmd = host.commands.singleWhere(
        (c) => c.contains('import adopt'),
      );
      expect(adoptCmd, contains("--session '$agyId'"));
      expect(adoptCmd, contains("--backend 'agy'"));

      final importedTab = ws.workspaces.single.allTabs.single;
      expect(importedTab.session, agyId);
      expect(importedTab.backend, AgentBackend.agy);

      // Persisted workspace JSON keeps backend: agy.
      final savedWs = host.files.values.single;
      expect(
        (savedWs['projects'] as List).single['tabs'].single['backend'],
        'agy',
      );

      // Subsequent resume / ensureStarted keeps backend: agy.
      await ws.ensureStarted(ws.workspaces.single.id, importedTab.id);
      final startCmd = host.commands.lastWhere((c) => c.contains(' start '));
      expect(startCmd, contains("--backend 'agy'"));
      expect(startCmd, contains("--resume '$agyId'"));

      await tester.tap(find.byKey(const ValueKey('import-done')));
      await tester.pumpAndSettle();
    });
  });

  group('agy parsing and status', () {
    test(
      'parseImportList parses backend and updatedAt, defaulting to claude',
      () {
        final groups = parseImportList({
          'groups': [
            {
              'cwd': '/srv/app',
              'sessions': [
                {
                  'sessionId': _a,
                  'name': 'legacy claude',
                  'startedAt': 1700000000000,
                },
                {
                  'sessionId': _b,
                  'name': 'agy conv',
                  'backend': 'agy',
                  'updatedAt': 1700000500000,
                  'state': 'active',
                  'live': true,
                  'busy': true,
                },
              ],
            },
          ],
        });
        final rows = groups.single.sessions;
        expect(rows[0].backend, AgentBackend.claude);
        expect(rows[0].backendLabel, 'Claude');
        expect(rows[1].backend, AgentBackend.agy);
        expect(rows[1].backendLabel, 'Antigravity');
        expect(rows[1].started, isNotNull);
        expect(rows[1].stateLabel, 'busy');
      },
    );

    test('importStatus passes --backend when specified', () async {
      await ws.cli.sessionStatus(_b, backend: AgentBackend.agy);
      expect(
        host.commands.last,
        contains("import status --session '$_b' --backend 'agy'"),
      );
    });
  });
}
