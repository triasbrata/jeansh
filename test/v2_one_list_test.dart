// The sidebar's one list of tabs (#1101): All projects or one project picked,
// New Tab, and what is of no project at the end.

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_focus.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/models/project_colour.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/db_editor_page.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_fill.dart';
import 'package:sshbox/src/ui/termul/tui_look.dart';
import 'package:sshbox/src/ui/termul/tui_look_panel.dart';
import 'package:sshbox/src/ui/termul/tui_on_colour.dart';
import 'package:sshbox/src/ui/termul/tui_swatch.dart';
import 'package:sshbox/src/ui/tui.dart'
    show TermulPalette, jeanshTheme, tuiContrast;
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/phone_tabs.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'support/pointer.dart';

import 'fake_agent_host.dart';

const mine = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
  agentMode: true,
);

/// A shell that is up the moment it is asked for.
class _Shell implements SessionTransport, TerminalSession {
  @override
  final status = ValueNotifier(SessionStatus.connected);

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
  Stream<String> get output => const Stream.empty();

  @override
  Future<void> dispose() async {}

  /// send, resize and failure: nothing to do, nothing to say.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Map<String, dynamic> _project(String id, List<String> agents) => {
  'id': id,
  'name': id,
  'path': '/srv/$id',
  'tabs': [
    for (final agent in agents) {'id': '$id-$agent', 'name': agent},
  ],
};

/// The sidebar's connection: the workspace `shop` with `api`, `web` and the
/// empty `docs`, and a tmux terminal for each of the first two.
class _Box extends ChangeNotifier {
  final agent = FakeAgentHost()
    ..files['shop'] = {
      'v': 2,
      'id': 'shop',
      'name': 'shop',
      'projects': [
        _project('api', ['backend', 'closed']),
        _project('web', ['front']),
        _project('docs', const []),
      ],
      'updated': 'u0',
      'by': 'x',
    };

  // Tabs of their own: `@jeansh-project` set, so the sidebar lists them.
  final tmux = ['ade_shop_api_1/api', 'ade_shop_web_1/web'];

  Future<HomeLink?> connect(BuildContext context, HostProfile host) async =>
      HomeLink(
        run: (command) async {
          if (command.contains('list-sessions')) return tmux.join('\n');
          if (command.contains('new-session')) {
            tmux.add(RegExp(r"'(ade_[^']+)'").firstMatch(command)!.group(1)!);
            return 'ok';
          }
          return agent.run(command);
        },
        changes: this,
        isConnected: () => true,
        close: () {},
        tmux: true,
      );
}

const _notes = DbConnection(
  id: 'notes',
  kind: DbKind.sqlite,
  hostId: 'mine',
  port: 0,
  name: 'notes',
  database: '/srv/api/notes.sqlite',
);

const _stats = DbConnection(
  id: 'stats',
  kind: DbKind.redis,
  hostId: 'mine',
  port: 6379,
  name: 'stats',
);

class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final controller = V2ShellController();
  final box = _Box();
  final opened = <AgentFocus>[];
  final newTerminals = <String>[];
  final sessionOpens = <String>[];
  late HomeStore home = HomeStore(connect: box.connect);

  Future<LiveSession> shell({String? tmux}) async {
    final session = tmux == null
        ? sessions.open(mine, transport: (_, _) => _Shell())
        : sessions.create(mine, tmuxName: tmux, transport: (_, _) => _Shell());
    if (tmux != null) sessions.add(session);
    await session.connect(secrets: secrets);
    return session;
  }

  /// An agent and a terminal of each of `api` and `web`, a database and a file
  /// in `api`; and a plain shell, a file, a database and Settings of none.
  Future<void> fill(WidgetTester tester) async {
    await connect(tester);
    sessions.openAgent(
      mine,
      workspaceId: 'shop',
      agentTabId: 'api-backend',
      title: 'backend',
    );
    sessions.openAgent(
      mine,
      workspaceId: 'shop',
      agentTabId: 'web-front',
      title: 'front',
    );
    await shell(tmux: 'ade_shop_api_1');
    await shell(tmux: 'ade_shop_web_1');
    final plain = await shell();
    sessions.openFile(plain.id, '/srv/api/main.go');
    sessions.openFile(plain.id, '/etc/hosts');
    for (final db in const [_notes, _stats]) {
      sessions.openDb(db, db.name);
    }
    sessions.showPage(AppPage.settings, select: true);
    await _settle(tester);
  }

  Future<void> connect(WidgetTester tester) async {
    await home.connectHost(tester.element(find.byType(V2Shell)), mine);
    await _settle(tester);
  }

  Future<void> show(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    bool stripKnows = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: V2Shell(
          repository: repository,
          secrets: secrets,
          sessions: sessions,
          tabs: tabs,
          controller: controller,
          home: home,
          onOpenHost: (_) async {},
          onDeleteProfile: (_) async {},
          onOpenFile: (_, _, {line, highlight}) {},
          onOpenDiff: (_, _) {},
          onOpenAgent: (_, focus) => opened.add(focus),
          onNewTerminal: (host) => newTerminals.add(host.id),
          onOpenSession: (_, session) => sessionOpens.add(session),
          child: TabsShell(
            controller: tabs,
            repository: repository,
            secrets: secrets,
            sessions: sessions,
            // What the strip's chips know the projects by.
            agents: stripKnows ? home : null,
            onOpenHost: (_) async {},
            agentCard: (_) => const SizedBox(),
          ),
        ),
      ),
    );
    controller.showPlace();
    await _settle(tester);
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    home.dispose();
    await tester.pump(const Duration(seconds: 6));
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<_Rig> _open(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
  Brightness brightness = Brightness.light,
  TabLayout layout = TabLayout.vertical,
  bool stripKnows = false,
}) async {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'sshbox.telemetry.notice': true,
    V2Shell.dockedKey: true,
    ...prefs,
  });
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  await saveDatabases(const [_notes, _stats]);
  tabLayout.value = layout;
  addTearDown(() => tabLayout.value = TabLayout.horizontal);
  final rig = _Rig();
  addTearDown(rig.sessions.closeAll);
  await rig.repository.upsert(mine);
  await rig.show(tester, brightness: brightness, stripKnows: stripKnows);
  return rig;
}

Finder get _sidebar => find.byType(HomeMode);

Finder _row(String label) => find.descendant(
  of: _sidebar,
  matching: find.byWidgetPredicate((w) => w is SidebarRow && w.label == label),
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _settle(tester);
}

/// The sidebar's rows under New Tab, each as `label` or `label | second line`,
/// a database's rows and tree aside its connection row.
List<String> _list(WidgetTester tester) {
  final rows = find
      .descendant(of: _sidebar, matching: find.byType(SidebarRow))
      .evaluate()
      .toList();
  final said = [
    for (final element in rows)
      [
        (element.widget as SidebarRow).label,
        ...find
            .descendant(
              of: find.byElementPredicate((e) => e == element),
              matching: find.byType(SidebarStatus),
            )
            .evaluate()
            .map((e) => (e.widget as SidebarStatus).text),
      ].join(' | '),
  ];
  return said.sublist(said.indexOf('New Tab') + 1);
}

/// The labels the tabs go by, by what each is of.
String _tab(_Rig rig, {String? folder, bool settings = false}) =>
    shellTabs(rig.sessions)
        .firstWhere(
          (t) => settings ? t.settings : t.folder == folder && !t.database,
        )
        .label;

/// The sidebar's rows that close a tab.
Finder get _tabRows => find.descendant(
  of: _sidebar,
  matching: find.byWidgetPredicate((w) => w is SidebarRow && w.close != null),
);

Finder get _crosses =>
    find.descendant(of: _sidebar, matching: find.byIcon(Icons.close));

void main() {
  testWidgets('one project lists its agents, closed ones too, its terminals, '
      'databases and tabs, then what is of no project; All projects lists '
      'what each lists, one after another, naming the project', (tester) async {
    final rig = await _open(tester);
    await rig.fill(tester);
    // A file of the sidebar's machine goes by its name alone.
    const file = 'main.go';
    const hosts = 'hosts';
    expect(_tab(rig, folder: '/srv/api/main.go'), 'my box · main.go');

    await _tap(tester, _row('api'));
    var rows = _list(tester);
    // What is the project's, then what is of none; nothing of web.
    expect(rows.take(3).toList(), [
      'backend | Not started',
      'closed | Not started',
      'Terminal 1 | /srv/api',
    ]);
    expect(rows.indexOf(file), greaterThan(rows.indexOf('notes · sqlite')));
    for (final label in [file, hosts, 'Settings', 'notes · sqlite']) {
      expect(
        rows.where((r) => r == label || r.startsWith('$label | ')),
        hasLength(1),
        reason: '$label in $rows',
      );
    }
    for (final label in ['front', 'Terminal 1 | /srv/web']) {
      expect(rows.where((r) => r.startsWith(label)), isEmpty, reason: label);
    }
    expect(rows.indexOf('my box | ~'), greaterThan(rows.indexOf(file)));
    expect(rows.where((r) => r.contains('· api')), isEmpty, reason: '$rows');

    await _tap(tester, _row('All projects'));
    expect(rig.home.allProjects, isTrue);
    rows = _list(tester);
    expect(rows.take(3).toList(), [
      'backend | Not started · api',
      'closed | Not started · api',
      'Terminal 1 | Terminal · api',
    ]);
    expect(rows, contains('$file | File · api'));
    expect(rows, contains('front | Not started · web'));
    expect(rows, contains('$hosts | File · outside projects'));
    expect(rows.where((r) => r.startsWith('Settings')), ['Settings']);
    // api's group, then web's, then what is of none.
    expect(
      rows.indexOf('$file | File · api'),
      lessThan(rows.indexOf('front | Not started · web')),
    );
    expect(
      rows.indexOf('front | Not started · web'),
      lessThan(rows.indexOf('$hosts | File · outside projects')),
    );
    // Every tab has one row. The two shells a terminal's row stands for go by
    // the terminal's name (#1226), and their row's ✕ is named for it.
    final labels = [for (final tab in shellTabs(rig.sessions)) tab.label];
    expect(labels.where((l) => l == 'Terminal 1'), hasLength(2));
    expect(labels.where((l) => l == 'my box'), hasLength(1));
    for (final label in {...labels}) {
      expect(
        find.descendant(of: _sidebar, matching: find.byTooltip('Close $label')),
        findsNWidgets(labels.where((l) => l == label).length),
        reason: label,
      );
    }
    await rig.end(tester);
  });

  testWidgets('every kind of tab row shows its ✕ only when pointed at', (
    tester,
  ) async {
    final rig = await _open(tester);
    await rig.fill(tester);
    await _tap(tester, _row('All projects'));
    await tester.pump(const Duration(seconds: 7));
    expect(_tabRows.evaluate(), isNotEmpty);
    expect(_crosses, findsNothing, reason: 'at rest');

    final mouse = await mouseAt(tester, const Offset(900, 1500));
    for (var i = 0; i < _tabRows.evaluate().length; i++) {
      final row = _tabRows.at(i);
      await tester.ensureVisible(row);
      await tester.pump();
      await mouse.moveTo(tester.getCenter(row));
      await _settle(tester);
      expect(
        find.descendant(of: row, matching: find.byIcon(Icons.close)),
        findsOneWidget,
        reason: 'row $i',
      );
      expect(_crosses, findsOneWidget, reason: 'row $i alone');
    }
    await rig.end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('on a phone every tab row keeps its ✕ in sight', (tester) async {
    final rig = await _open(tester);
    await rig.fill(tester);
    await _tap(tester, _row('All projects'));
    final rows = _tabRows.evaluate().length;
    expect(rows, greaterThan(7));
    expect(_crosses, findsNWidgets(rows));
    await rig.end(tester);
  });

  testWidgets('Horizontal lists no file or Settings, and no shell twice', (
    tester,
  ) async {
    final rig = await _open(tester, layout: TabLayout.horizontal);
    await rig.fill(tester);
    await _tap(tester, _row('api'));
    final rows = _list(tester);
    expect(rows.where((r) => r.startsWith('Terminal 1')), hasLength(1));
    expect(rows.where((r) => r == 'my box | ~'), hasLength(1));
    expect(rows.where((r) => r.startsWith('Settings')), isEmpty);
    await rig.end(tester);
  });

  testWidgets('the pick is kept, and a tab of another project that shows '
      'moves it there, but not off All projects', (tester) async {
    final rig = await _open(tester);
    await rig.fill(tester);
    await _tap(tester, _row('web'));
    expect(rig.home.picked?.id, 'web');

    // The api file shows.
    shellTabs(rig.sessions)
        .firstWhere((t) => t.folder == '/srv/api/main.go')
        .select();
    await _settle(tester);
    expect(rig.home.picked?.id, 'api');

    await _tap(tester, _row('All projects'));
    shellTabs(rig.sessions)
        .firstWhere((t) => t.tmux == 'ade_shop_web_1')
        .select();
    await _settle(tester);
    expect(rig.home.allProjects, isTrue);

    await rig.end(tester);
    rig.home = HomeStore(connect: rig.box.connect);
    await rig.show(tester);
    await rig.connect(tester);
    expect(rig.home.allProjects, isTrue);
    await _tap(tester, _row('web'));
    await rig.end(tester);
    rig.home = HomeStore(connect: rig.box.connect);
    await rig.show(tester);
    await rig.connect(tester);
    expect(rig.home.picked?.id, 'web');
    await rig.end(tester);
  });

  testWidgets('New Tab is there over an empty list, and its menu starts in the '
      'picked project, on All projects in the default', (tester) async {
    final rig = await _open(tester);
    await rig.connect(tester);
    await _tap(tester, _row('docs'));
    expect(_list(tester), isEmpty);

    Future<void> pick(String item) async {
      await _tap(tester, _row('New Tab'));
      await _tap(tester, find.text(item).last);
    }

    await pick('Agent');
    expect(rig.opened.last.project, 'docs');
    expect(rig.opened.last.newAgent, isTrue);

    await _tap(tester, _row('All projects'));
    await pick('Agent');
    expect(rig.opened.last.project, 'api', reason: 'the default');
    final sessions = [...rig.box.tmux];
    await pick('Terminal');
    expect(rig.newTerminals, ['mine']);
    expect(rig.box.tmux, sessions, reason: 'of no project: the app makes it');
    expect(rig.home.allProjects, isTrue);

    await pick('Database');
    expect(find.text('notes · sqlite'), findsWidgets);
    await _tap(tester, find.text('stats · redis').last);
    expect(rig.sessions.activeDb?.db.id, 'stats');
    await rig.end(tester);
  });

  testWidgets('All projects lists the closed agents and terminals of a '
      'project that is not picked, and each opens at a click', (tester) async {
    final rig = await _open(tester);
    await rig.connect(tester);
    await _tap(tester, _row('api'));
    expect(_row('front'), findsNothing);

    await _tap(tester, _row('All projects'));
    expect(_list(tester), [
      'backend | Not started · api',
      'closed | Not started · api',
      'Terminal 1 | Terminal · api',
      'front | Not started · web',
      'Terminal 1 | Terminal · web',
    ]);

    await _tap(tester, _row('front'));
    expect(rig.opened.last.project, 'web');
    expect(rig.opened.last.tab, 'web-front');
    await _tap(tester, _row('Terminal 1').last);
    expect(rig.sessionOpens, ['ade_shop_web_1']);
    expect(rig.opened, hasLength(1), reason: 'a tab, in no panel');
    expect(rig.home.allProjects, isTrue);
    await rig.end(tester);
  });

  testWidgets('with one project there is no All projects; a kept pick of it '
      'waits, and counts when a second is there', (tester) async {
    final rig = await _open(
      tester,
      prefs: {
        HomeStore.key: jsonEncode({
          'picked': <String, String>{},
          'hosts': {
            'mine': {
              'ws': 'shop',
              'all': ['shop'],
            },
          },
        }),
      },
    );
    await rig.connect(tester);
    expect(_row('All projects'), findsOneWidget);
    BuildContext context() => tester.element(find.byType(V2Shell));

    await rig.home.archive(context(), 'web');
    await rig.home.archive(context(), 'docs');
    await _settle(tester);
    const alone = [
      'backend | Not started',
      'closed | Not started',
      'Terminal 1 | /srv/api',
    ];
    expect(_row('All projects'), findsNothing);
    expect(rig.home.allProjects, isFalse);
    expect(rig.home.picked?.id, 'api');
    expect(_list(tester), alone);
    // Picking the one there is drops nothing.
    await _tap(tester, _row('api'));

    await rig.end(tester);
    rig.home = HomeStore(connect: rig.box.connect);
    await rig.show(tester);
    await rig.connect(tester);
    expect(_row('All projects'), findsNothing);
    expect(_list(tester), alone);

    await rig.home.restore(context(), 'web');
    await _settle(tester);
    expect(_row('All projects'), findsOneWidget);
    expect(rig.home.allProjects, isTrue);
    expect(_list(tester), contains('front | Not started · web'));
    await rig.end(tester);
  });

  testWidgets('a removed project\'s terminals are of no project, one moved to '
      'a project that is gone too; an archived one\'s are not', (tester) async {
    final rig = await _open(tester);
    (rig.box.agent.files['shop']!['projects'] as List).removeWhere(
      (p) => (p as Map)['id'] == 'web',
    );
    rig.box.tmux.addAll(['ade_shop_api_2/gone left', 'ade_shop_docs_1']);
    await rig.connect(tester);
    // api alone is left to show.
    await rig.home.archive(tester.element(find.byType(V2Shell)), 'docs');
    await _settle(tester);
    final rows = _list(tester);
    expect(rows.where((r) => r.endsWith('| ~')), [
      'Terminal 1 | ~',
      'left | ~',
    ], reason: '$rows');
    await rig.end(tester);
  });

  testWidgets('a file of another machine keeps that machine\'s name, and a '
      'tab renamed keeps its name', (tester) async {
    final rig = await _open(tester);
    const other = HostProfile(
      id: 'other',
      label: 'far box',
      host: 'far.example',
      username: 'me',
    );
    await rig.repository.upsert(other);
    await rig.connect(tester);
    final here = await rig.shell();
    final there = rig.sessions.open(other, transport: (_, _) => _Shell());
    await there.connect(secrets: rig.secrets);
    rig.sessions.openFile(here.id, '/etc/hosts');
    rig.sessions.openFile(here.id, '/etc/motd');
    rig.sessions.openFile(there.id, '/etc/fstab');
    // A tab the user renamed is kept by the shell's session and its path.
    rig.sessions.setTabTitle('f:${here.tmuxName}:/etc/motd', 'welcome');
    rig.sessions.select(here.id);
    await _settle(tester);
    expect(_row('hosts'), findsOneWidget);
    expect(_row('far box · fstab'), findsOneWidget);
    expect(_row('welcome'), findsOneWidget);
    await rig.end(tester);
  });

  testWidgets('an open database is one row: its connection\'s stands for its '
      'tab, and further queries are listed under it', (tester) async {
    final rig = await _open(tester);
    await rig.connect(tester);
    rig.sessions.openDb(_stats, 'stats');
    await _settle(tester);
    rig.sessions.showPage(AppPage.settings, select: true);
    await _settle(tester);
    Finder rows() => find.descendant(
      of: _sidebar,
      matching: find.byWidgetPredicate(
        (w) => w is SidebarRow && w.label.startsWith('stats'),
      ),
    );
    SidebarRow row() => tester.widget<SidebarRow>(_row('stats · redis'));
    expect(rows(), findsOneWidget);
    expect(row().selected, isFalse);

    // Its row is its tab: a tap shows it.
    await _tap(tester, _row('stats · redis'));
    expect(rig.sessions.activeDb, same(rig.sessions.dbTabs.single));
    expect(row().selected, isTrue);

    rig.sessions.openDb(_stats, 'Query 2', view: QueryTabView());
    await _settle(tester);
    expect(rows(), findsOneWidget);
    expect(_row('Query 2'), findsOneWidget);
    expect(
      tester.getTopLeft(_row('Query 2')).dy,
      greaterThan(tester.getTopLeft(_row('stats · redis')).dy),
    );
    expect(row().selected, isFalse);

    // Closing the row's tab leaves the connection's row, which takes the next.
    await _tap(
      tester,
      find.descendant(
        of: _row('stats · redis'),
        matching: find.byWidgetPredicate(
          (w) => w is SidebarAction && w.icon == Icons.close,
        ),
      ),
    );
    expect(rig.sessions.dbTabs.single.title, 'Query 2');
    expect(_row('Query 2'), findsNothing);
    expect(rows(), findsOneWidget);
    await rig.end(tester);
  });

  for (final (saved, picked) in const [
    (['api', 'web'], null),
    (['web'], 'web'),
  ]) {
    testWidgets('a kept list of ${saved.length} unfolded projects opens on '
        '${picked ?? 'All projects'}', (tester) async {
      final rig = await _open(
        tester,
        prefs: {
          HomeStore.key: jsonEncode({
            'picked': <String, String>{},
            'hosts': {
              'mine': {
                'ws': 'shop',
                'open': {'shop': 'web'},
                'unfolded': {'shop': saved},
              },
            },
          }),
        },
      );
      await rig.connect(tester);
      expect(rig.home.picked?.id, picked);
      expect(rig.home.allProjects, picked == null);
      await rig.end(tester);
    });
  }

  for (final (name, brightness, look) in const [
    ('a dark', Brightness.dark, ProfileLook()),
    ('a light', Brightness.light, ProfileLook()),
    (
      'a strong',
      Brightness.light,
      ProfileLook(preset: ProfileColour.teal, strength: 1, grain: 1),
    ),
  ]) {
    testWidgets('the second line reads on $name profile colour, on the picked '
        'row too', (tester) async {
      final rig = await _open(tester, brightness: brightness);
      await profileStore.setLook(profileStore.activeId, look);
      await rig.fill(tester);
      await _tap(tester, _row('All projects'));
      rig.sessions.select(null, agent: rig.sessions.agentTabs.first);
      await _settle(tester);
      final paint = lookPaint(profileStore.active.look, brightness);
      for (final (row, words) in const [
        ('backend', 'Not started · api'),
        ('front', 'Not started · web'),
      ]) {
        final text = tester.renderObject<RenderParagraph>(
          find.descendant(of: _row(row), matching: find.text(words)),
        );
        final ink = text.text.style!.color!;
        final wash = tester
            .widget<Material>(
              find
                  .descendant(of: _row(row), matching: find.byType(Material))
                  .first,
            )
            .color!;
        for (final stop in paint.gradient.colors) {
          final ground = Color.alphaBlend(
            wash,
            Color.lerp(stop, paint.ink, paint.grain)!,
          );
          expect(
            tuiContrast(ink, ground, over: ground),
            greaterThanOrEqualTo(4.5),
            reason: '$row on $ground',
          );
        }
      }
      await rig.end(tester);
    });
  }

  group('project colours', () {
    /// api, web and docs were saved with none: each has the one of its place.
    final given = [for (final c in ProjectColour.given) Color(c)];

    /// The colour of the icon [data] in [row].
    Color? ink(WidgetTester tester, Finder row, IconData data) => tester
        .widget<Icon>(find.descendant(of: row, matching: find.byIcon(data)))
        .color;

    /// [picked] as it reads where [row] stands.
    Color shade(WidgetTester tester, Finder row, Color picked) => tuiProjectInk(
      tester.element(
        find.descendant(of: row, matching: find.byType(Icon)).first,
      ),
      picked,
    );

    testWidgets("a project's folder and its tabs' icons wear its colour, and "
        'what is of no project is neutral', (tester) async {
      final rig = await _open(tester);
      await rig.fill(tester);
      await _tap(tester, _row('All projects'));
      for (final (label, icon, colour) in [
        ('api', Icons.folder_outlined, given[0]),
        ('web', Icons.folder_outlined, given[1]),
        ('backend', Icons.auto_awesome, given[0]),
        ('front', Icons.auto_awesome, given[1]),
        ('notes · sqlite', Icons.storage_outlined, given[0]),
        ('main.go', Icons.description_outlined, given[0]),
      ]) {
        final row = _row(label);
        expect(
          ink(tester, row, icon),
          shade(tester, row, colour),
          reason: label,
        );
      }
      // Both terminals are Terminal 1, each of its own project.
      final terminals = _row('Terminal 1');
      expect(
        [
          for (var i = 0; i < 2; i++)
            ink(tester, terminals.at(i), Icons.terminal),
        ],
        [
          shade(tester, terminals.first, given[0]),
          shade(tester, terminals.first, given[1]),
        ],
      );
      final p = TermulThemeData.of(
        tester.element(
          find.descendant(of: _row('api'), matching: find.byType(Icon)),
        ),
      ).palette;
      for (final label in ['hosts', 'stats · redis']) {
        expect(
          tester.widget<SidebarRow>(_row(label)).colour,
          isNull,
          reason: label,
        );
      }
      // Settings shows, and is picked: neutral, not the accent.
      final settings = tester.widget<SidebarRow>(_row('Settings'));
      expect(settings.selected, isTrue);
      expect(ink(tester, _row('Settings'), settings.icon!), p.text);
      await rig.end(tester);
    });

    testWidgets("the strip's chips wear them too", (tester) async {
      final rig = await _open(
        tester,
        layout: TabLayout.horizontal,
        stripKnows: true,
      );
      await rig.fill(tester);
      Finder inStrip(IconData data) => find.descendant(
        of: find.byType(TabStrip),
        matching: find.byIcon(data),
      );
      List<Color?> inks(IconData data) => [
        for (final icon in tester.widgetList<Icon>(inStrip(data))) icon.color,
      ];
      Color on(Color picked) {
        final at = tester.element(find.byType(TabStrip));
        final p = TermulThemeData.of(at).palette;
        return tuiProjectInk(at, picked, on: p.sidebar);
      }

      expect(inks(Icons.auto_awesome), [on(given[0]), on(given[1])]);
      final p = TermulThemeData.of(tester.element(find.byType(TabStrip)))
          .palette;
      // api's and web's shells, then the plain one.
      expect(inks(Icons.terminal), [on(given[0]), on(given[1]), p.muted]);
      expect(inks(Icons.description_outlined), [on(given[0]), p.muted]);
      // Settings shows, and is picked: neutral, not the accent.
      expect(inks(Icons.settings_outlined), [p.text]);
      // api's database wears the colour in place of its brand mark, and the
      // one of no project is neutral, its brand's red not to be read as one.
      expect(
        [
          for (final icon in inStrip(Icons.storage).evaluate())
            IconTheme.of(icon).color,
        ],
        [on(given[0]), p.muted],
      );
      expect(
        find.descendant(
          of: find.byType(TabStrip),
          matching: find.byType(DbBadge),
        ),
        findsNothing,
      );
      // A phone's strip says the same of the tab showing.
      tester.view.physicalSize = const Size(400, 900);
      rig.sessions.select(null, db: rig.sessions.dbTabs.last);
      await _settle(tester);
      final shown = find.descendant(
        of: find.byType(PhoneTabBar),
        matching: find.byIcon(Icons.storage),
      );
      expect(
        IconTheme.of(tester.element(shown)).color,
        TermulThemeData.of(tester.element(shown)).palette.muted,
      );
      await rig.end(tester);
    });

    testWidgets('a colour too pale for the sidebar is shown darker and kept as '
        'picked', (tester) async {
      const pale = ProjectColour(0xFFF0FFB0);
      final rig = await _open(tester);
      final projects = rig.box.agent.files['shop']!['projects'] as List;
      (projects[0] as Map<String, dynamic>)['colour'] = pale.toJson();
      await rig.connect(tester);
      final shown = ink(tester, _row('api'), Icons.folder_outlined)!;
      final look = lookPaint(profileStore.active.look, Brightness.light);
      expect(shown, isNot(pale.picked));
      expect(tuiContrast(shown, tuiHardestFill(look)), greaterThanOrEqualTo(3));
      expect(tester.widget<SidebarRow>(_row('api')).colour, pale.picked);
      await rig.end(tester);
    });

    testWidgets('a picked row of no project is neutral on a flat sidebar too', (
      tester,
    ) async {
      // With a look the ink and the accent are one colour, so no rig above
      // can tell them apart.
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Material(
            child: SidebarRow(
              label: 'my box',
              icon: Icons.terminal,
              selected: true,
              neutral: true,
              onTap: () {},
            ),
          ),
        ),
      );
      expect(
        ink(tester, find.byType(SidebarRow), Icons.terminal),
        TermulPalette.paper.text,
      );
      expect(TermulPalette.paper.text, isNot(TermulPalette.paper.accent));
    });

    Future<void> openPanel(WidgetTester tester) async {
      await tester.tapAt(
        tester.getCenter(_row('api')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await _tap(tester, find.text('Colour…'));
    }

    /// The preset at [at] of the panel's row.
    Future<Color> pick(WidgetTester tester, int at) async {
      final swatch = find
          .descendant(
            of: find.byType(TuiPresetRow),
            matching: find.byType(TuiSwatch),
          )
          .at(at);
      final colour = tester.widget<TuiSwatch>(swatch).color;
      await _tap(tester, swatch);
      return colour;
    }

    final preview = find.descendant(
      of: find.byType(TuiSidebarPreview),
      matching: find.byIcon(Icons.folder_outlined),
    );
    final older = find.textContaining('jeansh-agent on this host is older');
    Map<String, dynamic> saved(_Rig rig, int project) =>
        (rig.box.agent.files['shop']!['projects'] as List)[project]
            as Map<String, dynamic>;

    testWidgets('Colour… is the profile\'s panel with one dot and no grain, '
        'and what is picked is saved with the project', (tester) async {
      final rig = await _open(tester);
      await rig.connect(tester);
      await openPanel(tester);
      final panel = tester.widget<TuiLookPanel>(find.byType(TuiLookPanel));
      expect((panel.texture, panel.oneColour), (false, true));
      expect(find.byType(TuiGrainDial), findsNothing);
      expect(find.text('PREVIEW IN THE SIDEBAR'), findsOneWidget);
      // The preview shows the piece of the window's look under the row.
      expect(
        tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(TuiSidebarPreview),
                matching: find.byType(DecoratedBox),
              ),
            )
            .map((box) => box.decoration)
            .whereType<TuiFillDecoration>()
            .single
            .gradientBox,
        (const Offset(6, 6) - tester.getTopLeft(_row('api'))) &
            tester.view.physicalSize,
      );

      final picked = await pick(tester, 3);
      expect(picked, isNot(given[0]));
      final folder = _row('api');
      final shown = ink(tester, folder, Icons.folder_outlined);
      expect(shown, shade(tester, folder, picked));
      // As the sidebar will, to the shade.
      expect(tester.widget<Icon>(preview).color, shown);
      expect(older, findsNothing);
      expect(saved(rig, 0)['colour'], {
        'argb': picked.toARGB32(),
        'strength': 1.0,
      });
      expect(saved(rig, 1), isNot(contains('colour')));

      // Another device reads it from the workspace.
      await rig.end(tester);
      rig.home = HomeStore(connect: rig.box.connect);
      // Nothing kept of what was read: the host's file alone says it.
      await (await SharedPreferences.getInstance()).remove(HomeStore.key);
      await rig.show(tester);
      await rig.connect(tester);
      expect(tester.widget<SidebarRow>(_row('api')).colour, picked);
      expect(tester.widget<SidebarRow>(_row('web')).colour, given[1]);
      await rig.end(tester);
    });

    testWidgets('a host with an older agent keeps the colour until the app '
        'closes, and the panel says so', (tester) async {
      final rig = await _open(tester);
      rig.box.agent.oldColours = true;
      await rig.connect(tester);
      await openPanel(tester);
      expect(older, findsNothing);
      final picked = await pick(tester, 3);
      expect(older, findsOneWidget);
      expect(saved(rig, 0), isNot(contains('colour')));
      expect(tester.widget<SidebarRow>(_row('api')).colour, picked);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.byType(TuiLookPanel), findsNothing);
      expect(tester.widget<SidebarRow>(_row('api')).colour, picked);
      await openPanel(tester);
      expect(older, findsOneWidget);
      await rig.end(tester);
    });

    testWidgets('Move to project shows each folder in its colour, and No '
        'project neutral', (tester) async {
      final rig = await _open(tester);
      rig.box.tmux.add('ade_shop__3');
      await rig.connect(tester);
      await tester.tapAt(
        tester.getCenter(_row('Terminal 3')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await _tap(tester, find.text('Move to project'));
      expect(
        [
          for (final icon in tester.widgetList<TuiProjectIcon>(
            find.byType(TuiProjectIcon),
          ))
            icon.picked,
        ],
        [null, given[0], given[1], given[2]],
      );
      await rig.end(tester);
    });
  });
}
