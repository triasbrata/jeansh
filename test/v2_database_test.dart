import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/session/secret_ask.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/history/favorite_queries.dart';
import 'package:sshbox/src/db/safety/safety_settings.dart';
import 'package:sshbox/src/db/sql_browse.dart' show SqlTotal;
import 'package:sshbox/src/db/sql_engine.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/db_browser_page.dart';
import 'package:sshbox/src/ui/db_safety_ui.dart';
import 'package:sshbox/src/ui/db_tab_pages.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/sql/sql_workspace.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/database_body.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/machine_picker.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

const box = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
);

const orders = DbConnection(
  id: 'orders',
  kind: DbKind.postgres,
  hostId: 'mine',
  port: 5432,
  name: 'orders',
  database: 'shop',
);

/// What a connection holds; `created_at` is no column of it.
class _Engine implements SqlEngine {
  final runs = <String>[];

  /// Holds the next run until completed.
  Completer<void>? hold;
  var stoppable = false;
  var cancelled = 0;
  var tables = const [
    SqlRelation(schema: 'audit', name: 'log'),
    SqlRelation(schema: 'public', name: 'orders', rowEstimate: 12418),
    SqlRelation(schema: 'public', name: 'customers', rowEstimate: 3100),
    SqlRelation(schema: 'public', name: 'recent', kind: SqlRelationKind.view),
  ];
  Object? listFails;

  /// Holds the next listing until completed.
  Completer<void>? listing;

  @override
  SqlDialect get dialect => SqlDialect.postgres;

  @override
  Future<List<SqlResultSet>> run(String sql, {int maxRows = 1000}) async {
    runs.add(sql);
    await hold?.future;
    final wrong = sql.indexOf('created_at');
    if (wrong >= 0) {
      throw DbException(
        'ERROR: column "created_at" does not exist\n'
        'Hint: try ordered_at\n'
        'Position: ${wrong + 1}',
      );
    }
    return [
      const SqlResultSet(
        columns: ['id', 'name'],
        rows: [
          ['1', 'first'],
          ['2', 'second'],
        ],
      ),
    ];
  }

  @override
  Future<List<SqlRelation>> relations({String? schema}) async {
    await listing?.future;
    if (listFails case final error?) throw error;
    return [
      for (final t in tables)
        if (schema == null || t.schema == schema) t,
    ];
  }

  @override
  Future<SqlTableInfo> describe(String schema, String table) async =>
      SqlTableInfo(
        schema: schema,
        name: table,
        columns: const [
          SqlColumnInfo(name: 'id', type: 'bigint', primaryKey: true),
          SqlColumnInfo(name: 'name', type: 'text'),
        ],
      );

  @override
  Future<List<String>> schemas() async => ['public'];
  @override
  Future<String> serverVersion() async => '16';
  @override
  Future<String> explain(String sql, {bool analyze = false}) async => '';
  @override
  Future<void> runInTransaction(List<String> statements) async {}
  @override
  bool get canCancel => stoppable;
  @override
  Future<void> cancel() async => cancelled++;
  @override
  Future<void> close() async {}
}

class _Session extends DbSession {
  _Session(this.engine, {this.listed = const {}});

  final _Engine engine;
  final Map<String, List<DbObject>> listed;
  final ssh = ValueNotifier(SessionStatus.connected);
  var closed = false;

  @override
  ValueNotifier<SessionStatus> get sshStatus => ssh;
  @override
  SqlEngine? get sql => engine;
  @override
  String get hint => '';
  @override
  Future<Map<String, List<DbObject>>> objects(
    String filter, {
    String? type,
  }) async => listed;
  @override
  bool capped(Map<String, List<DbObject>> objects) => objects[''] != null;
  @override
  Future<String> queryFor(String group, String name) async => '';
  @override
  Future<DbResult> run(String query) async => const DbResult();
  final readOnly = <bool>[];
  @override
  void setReadOnly(bool readOnly) => this.readOnly.add(readOnly);
  final released = <Object>[];
  @override
  void releaseReadOnly(Object owner) => released.add(owner);
  @override
  Future<void> close() async => closed = true;
}

/// Stands for the SSH connection and the server behind it.
class _Server {
  final engine = _Engine();
  final sessions = <_Session>[];

  /// What each connect was asked to dial.
  final dialed = <DbConnection>[];
  Map<String, List<DbObject>> listed = const {};

  /// Thrown by the next connect.
  Object? refuses;

  /// Asked for before the next connect finishes, which then never does.
  Uri? signIn;

  /// Connects that start and never end.
  var silent = false;

  /// Asked about before the next connect.
  HostKeyCheck? hostKey;
  bool? trusted;

  Future<DbSession> open(
    DbConnection db, {
    required Future<bool> Function(HostKeyCheck check) confirmHostKey,
    required void Function(Uri) onSignIn,
    required AskSecret? askSecret,
  }) async {
    if (signIn case final url?) {
      onSignIn(url);
      return Completer<DbSession>().future;
    }
    if (silent) return Completer<DbSession>().future;
    if (hostKey case final check?) {
      hostKey = null;
      trusted = await confirmHostKey(check);
    }
    if (refuses case final error?) {
      refuses = null;
      throw error;
    }
    dialed.add(db);
    final session = _Session(engine, listed: listed);
    sessions.add(session);
    return session;
  }
}

class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final controller = V2ShellController();
  final home = HomeStore(connect: (_, _) async => null);
  final server = _Server();
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The v2 window with one host and [databases], on what lists them: Home's
/// sidebar, or a phone's Database screen; without [mode] a phone stays on
/// the Home page.
Future<_Rig> _open(
  WidgetTester tester, {
  List<DbConnection> databases = const [orders],
  List<HostProfile> hosts = const [box],
  List<(String, String)> saved = const [],
  Size size = const Size(1300, 900),
  bool mode = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'sshbox.telemetry.notice': true,
    // A tablet, as a test is by default, keeps its sidebar open.
    V2Shell.dockedKey: true,
  });
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  final rig = _Rig();
  addTearDown(rig.home.dispose);
  addTearDown(rig.sessions.closeAll);
  for (final host in hosts) {
    await rig.repository.upsert(host);
  }
  await saveDatabases(databases);
  for (final (name, sql) in saved) {
    await PrefsFavoriteQueries().add('orders', name, sql);
  }
  await tester.pumpWidget(
    MaterialApp(
      home: V2Shell(
        repository: rig.repository,
        secrets: rig.secrets,
        sessions: rig.sessions,
        tabs: rig.tabs,
        controller: rig.controller,
        onOpenHost: (_) async {},
        home: rig.home,
        onOpenFile: (_, _, {line, highlight}) {},
        onOpenDiff: (_, _) {},
        onOpenAgent: (_, _) {},
        onDeleteProfile: (_) async {},
        openDatabase: rig.server.open,
        child: TabsShell(
          controller: rig.tabs,
          repository: rig.repository,
          secrets: rig.secrets,
          sessions: rig.sessions,
          onOpenHost: (_) async {},
          openDatabase: rig.server.open,
        ),
      ),
    ),
  );
  await _settle(tester);
  if (mode && size.width < V2Shell.narrowBelow) {
    await _tap(tester, find.bySemanticsLabel('Database mode'));
  }
  return rig;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

Finder get _sidebar => find.byKey(DatabaseModeBody.bodyKey);

Finder _row(String label) => find.descendant(
  of: _sidebar,
  matching: find.byWidgetPredicate((w) => w is SidebarRow && w.label == label),
);

Finder _said(String text) =>
    find.descendant(of: _sidebar, matching: find.text(text));

/// The connection editor on a desktop: the Hosts page behind it has an Add
/// database button of its own.
Finder inDialog(Finder f) =>
    find.descendant(of: find.byType(Dialog), matching: f);

/// The sidebar's action or row of that name; the Hosts page has one too.
Finder _sidebarSaid(String label) =>
    find.descendant(of: _sidebar, matching: find.bySemanticsLabel(label));

/// The entries of the menu a right-click on [row] opens, none of them twice.
Future<List<String>> _menuLabels(WidgetTester tester, Finder row) async {
  await _rightClick(tester, row);
  final labels = [
    for (final entry in tester.widgetList<TuiMenuRow>(find.byType(TuiMenuRow)))
      entry.label,
  ];
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await _settle(tester);
  expect(find.byType(TuiMenuRow), findsNothing);
  expect(labels.toSet(), hasLength(labels.length), reason: '$labels');
  return labels;
}

Future<void> _rightClick(WidgetTester tester, Finder finder) async {
  await tester.tap(finder, buttons: kSecondaryMouseButton);
  await _settle(tester);
}

SidebarRow _sidebarRow(WidgetTester tester, String label) =>
    tester.widget<SidebarRow>(_row(label));

/// Whether the field over the sidebar says Home: a database's tab is no
/// machine's, and leaves the list it was opened from.
bool _atHome(WidgetTester tester) =>
    tester.widget<PlaceField>(find.byType(PlaceField)).atHome;

Color _dot(WidgetTester tester) =>
    (tester
                .widget<Container>(find.byKey(const ValueKey('db-dot-orders')))
                .decoration!
            as BoxDecoration)
        .color!;

Finder _shown(String text) => find.text(text).hitTestable();

Future<void> _type(WidgetTester tester, String sql) async {
  await tester.enterText(find.byKey(const ValueKey('sql-box')), sql);
  await _settle(tester);
}

void main() {
  testWidgets('no connection: Home has the row that adds one, and no +', (
    tester,
  ) async {
    await _open(tester, databases: []);
    expect(_said('DATABASES'), findsOneWidget);
    expect(_row('New query'), findsNothing);
    expect(find.byTooltip('Add database'), findsNothing);
    await _tap(tester, _row('Add database'));
    expect(inDialog(find.text('Add database')), findsOneWidget);
  });

  testWidgets('the + beside Databases adds one too', (tester) async {
    await _open(tester);
    expect(_row('Add database'), findsNothing);
    await _tap(tester, _sidebarSaid('Add database'));
    expect(inDialog(find.text('Add database')), findsOneWidget);
  });

  testWidgets('with no host saved, a connection is still added', (
    tester,
  ) async {
    await _open(tester, hosts: [], databases: []);
    expect(_said('DATABASES'), findsOneWidget);
    await _tap(tester, _row('Add database'));
    await _tap(tester, inDialog(find.text('Save')));
    expect((await loadDatabases()).single.direct, isTrue);
    expect(_row('postgres'), findsOneWidget);
  });

  testWidgets('connections with no host are grouped under This machine', (
    tester,
  ) async {
    const local = DbConnection(
      id: 'local-pg',
      kind: DbKind.postgres,
      hostId: '',
      port: 5432,
      name: 'dev',
    );
    final rig = await _open(tester, databases: const [orders, local]);
    final group = _row('This machine');
    expect(group, findsOneWidget);
    Offset at(Finder f) => tester.getTopLeft(f);
    // Saved last, its group comes first, the host's connection after it.
    expect(at(group).dy, lessThan(at(_row('dev · postgres')).dy));
    expect(
      at(_row('dev · postgres')).dy,
      lessThan(at(_row('orders · postgres')).dy),
    );
    // Indented under the group; the host's is under none.
    expect(at(_row('dev · postgres')).dx, greaterThan(at(group).dx));
    expect(at(_row('orders · postgres')).dx, at(group).dx);
    // Its row says where it dials, no host, and connects with none.
    expect(_said('localhost:5432'), findsOneWidget);
    expect(_said('my box · Not connected'), findsOneWidget);
    // Closed, the group hides its own only.
    await _tap(tester, group);
    expect(_row('dev · postgres'), findsNothing);
    expect(_row('orders · postgres'), findsOneWidget);
    await _tap(tester, group);
    await _tap(tester, _row('dev · postgres'));
    expect(rig.server.dialed.single.direct, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('with every connection through a host there is no such group', (
    tester,
  ) async {
    await _open(tester);
    expect(_row('This device'), findsNothing);
    expect(_row('This machine'), findsNothing);
  });

  testWidgets('a connection connects at a click and lists what it holds', (
    tester,
  ) async {
    final rig = await _open(tester);
    expect(_row('orders · postgres'), findsOneWidget);
    expect(_said('my box · Not connected'), findsOneWidget);
    expect(rig.server.sessions, isEmpty);

    await _tap(tester, _row('orders · postgres'));
    expect(_said('my box'), findsWidgets);
    expect(_row('shop'), findsOneWidget);
    expect(_row('public'), findsOneWidget);
    expect(_sidebarRow(tester, 'orders').trailing, isNotNull);
    expect(_said('12.4k'), findsOneWidget);
    expect(_said('3.1k'), findsOneWidget);
    expect(_row('recent'), findsOneWidget);
    // Only `public` starts open.
    expect(_row('audit'), findsOneWidget);
    expect(_row('log'), findsNothing);
    await _tap(tester, _row('audit'));
    expect(_row('log'), findsOneWidget);
    await _tap(tester, _row('public'));
    expect(_row('orders'), findsNothing);
    await _tap(tester, _row('shop'));
    expect(_row('public'), findsNothing);
    await _tap(tester, _row('shop'));
    await _tap(tester, _row('public'));

    // Closed and opened again, the server is asked again.
    rig.server.engine.tables = const [
      SqlRelation(schema: 'public', name: 'payments', rowEstimate: 812),
    ];
    await _tap(tester, _row('orders · postgres'));
    expect(_row('shop'), findsNothing);
    await _tap(tester, _row('orders · postgres'));
    expect(_row('payments'), findsOneWidget);
    expect(_said('812'), findsOneWidget);
    expect(rig.server.sessions, hasLength(1));
  });

  testWidgets('a list that cannot be read says why and is asked again', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.server.engine.listFails = const DbException('permission denied');
    await _tap(tester, _row('orders · postgres'));
    expect(_said('permission denied'), findsOneWidget);
    rig.server.engine.listFails = null;
    await _tap(tester, _said('Retry'));
    expect(_row('customers'), findsOneWidget);
    expect(_said('permission denied'), findsNothing);
  });

  testWidgets('a refused password says so, and Retry connects', (tester) async {
    final rig = await _open(tester);
    rig.server.refuses = const DbException('password authentication failed');
    await _tap(tester, _row('orders · postgres'));
    expect(_said('my box · Auth failed'), findsOneWidget);
    expect(
      _dot(tester),
      TermulThemeData.of(tester.element(_sidebar)).palette.red,
    );
    expect(_row('shop'), findsNothing);
    await _tap(tester, _said('Retry'));
    expect(_row('shop'), findsOneWidget);
    expect(_said('Retry'), findsNothing);
  });

  testWidgets('any other failure is not called a refused password', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.server.refuses = const DbException('connection refused');
    await _tap(tester, _row('orders · postgres'));
    expect(_said('my box · Connection failed'), findsOneWidget);
  });

  testWidgets('a lost connection offers Reconnect', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    expect(_said('Reconnect'), findsNothing);

    rig.server.sessions.single.ssh.value = SessionStatus.closed;
    await _settle(tester);
    expect(_said('my box · Not connected'), findsOneWidget);
    expect(_row('shop'), findsNothing);
    expect(rig.server.sessions.single.closed, isTrue);

    await _tap(tester, _said('Reconnect'));
    expect(_row('shop'), findsOneWidget);
    expect(rig.server.sessions, hasLength(2));
  });

  testWidgets('a sign-in asked for is offered on the row', (tester) async {
    final rig = await _open(tester);
    rig.server.signIn = Uri.parse('sshbox://login');
    await _tap(tester, _row('orders · postgres'));
    expect(_said('my box · Sign in to go on'), findsOneWidget);
    expect(_said('Open sign-in'), findsOneWidget);
    // Only a web, mail or phone link is opened, and this one is none.
    await _tap(tester, _said('Open sign-in'));
    expect(find.textContaining('Not opened: a sshbox: link'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    // A second click does not start another connect.
    await _tap(tester, _row('orders · postgres'));
    expect(_said('Open sign-in'), findsOneWidget);
  });

  testWidgets('a table opens in a tab of its own, once', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));

    expect(rig.sessions.dbTabs.single.view, isA<TableTabView>());
    expect(rig.sessions.dbTabs.single.title, 'orders');
    expect(find.byType(DbTablePage), findsOneWidget);
    expect(find.byType(SqlWorkspace), findsOneWidget);
    expect(find.text('postgres · my box'), findsOneWidget);
    // Two rows is the whole table here, so the total is exact.
    expect(find.text('2 rows'), findsOneWidget);
    expect(find.text('first'), findsOneWidget);
    expect(_atHome(tester), isTrue);
    expect(_sidebarRow(tester, 'orders').selected, isTrue);
    expect(_sidebarRow(tester, 'customers').selected, isFalse);
    // The one connection serves the tree and the tab.
    expect(rig.server.sessions, hasLength(1));

    final asked = rig.server.engine.runs.length;
    await _tap(tester, find.byTooltip('Refresh'));
    expect(rig.server.engine.runs.length, greaterThan(asked));

    await _tap(tester, _row('customers'));
    await _tap(tester, _row('orders'));
    expect(rig.sessions.dbTabs, hasLength(2));
    expect(_sidebarRow(tester, 'orders').selected, isTrue);
  });

  testWidgets('Vertical: a table\'s and a saved query\'s row hold their tab, '
      'and Open lists it once the row is gone', (tester) async {
    tabLayout.value = TabLayout.vertical;
    addTearDown(() => tabLayout.value = TabLayout.horizontal);
    final rig = await _open(tester, saved: const [('top', 'select 1')]);
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));
    await _tap(tester, _row('top'));
    expect(rig.sessions.dbTabs, hasLength(2));

    Finder closes(String row) => find.descendant(
      of: _row(row),
      matching: find.byWidgetPredicate(
        (w) => w is SidebarAction && w.icon == Icons.close,
      ),
    );
    expect(closes('orders'), findsOneWidget);
    expect(closes('top'), findsOneWidget);
    expect(closes('customers'), findsNothing);
    expect(find.text('OPEN'), findsNothing, reason: 'each has its row');

    // Folding the connection takes the table's row, and Open has the tab.
    await _tap(tester, _row('orders · postgres'));
    expect(find.text('OPEN'), findsOneWidget);
    await _tap(tester, _row('orders · postgres'));
    expect(find.text('OPEN'), findsNothing);

    await _tap(tester, closes('orders'));
    expect(rig.sessions.dbTabs, hasLength(1));
    expect(closes('orders'), findsNothing);
  });

  testWidgets('a row\'s menu offers Open only where no tab is on it, and no '
      'entry twice', (tester) async {
    addTearDown(() => tabLayout.value = TabLayout.horizontal);
    final rig = await _open(tester, saved: const [('top', 'select 1')]);
    await _tap(tester, _row('orders · postgres'));
    expect(await _menuLabels(tester, _row('orders')), ['Open', 'Copy name']);
    expect(await _menuLabels(tester, _row('top')), ['Open', 'Remove…']);

    await _tap(tester, _row('orders'));
    await _tap(tester, _row('top'));
    expect(rig.sessions.dbTabs, hasLength(2));
    expect(await _menuLabels(tester, _row('orders')), ['Copy name']);
    expect(await _menuLabels(tester, _row('top')), ['Remove…']);
    // Tab layout Vertical, where the rows carry their tab's entries too.
    tabLayout.value = TabLayout.vertical;
    await _settle(tester);
    for (final row in ['orders', 'top']) {
      final labels = await _menuLabels(tester, _row(row));
      expect(labels, isNot(contains('Open')), reason: row);
      expect(labels, contains('Close tab'), reason: row);
    }
    // A new query is always to be had on an SQL connection.
    expect(
      await _menuLabels(tester, _row('orders · postgres')),
      contains('New query'),
    );
  });

  testWidgets('Vertical: a connection\'s row with a query open goes to it, '
      'and its chevron folds', (tester) async {
    tabLayout.value = TabLayout.vertical;
    addTearDown(() => tabLayout.value = TabLayout.horizontal);
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _rightClick(tester, _row('orders · postgres'));
    await _tap(tester, find.text('New query').last);
    await _tap(tester, _row('orders'));
    final [query, table] = rig.sessions.dbTabs;
    expect(rig.sessions.activeDb, same(table));
    expect(find.text('OPEN'), findsNothing);

    await _tap(tester, _row('orders · postgres'));
    expect(rig.sessions.activeDb, same(query));
    expect(_row('customers'), findsOneWidget, reason: 'not folded');
    Finder chevron(String label) => find.descendant(
      of: _row('orders · postgres'),
      matching: find.bySemanticsLabel(label),
    );
    await _tap(tester, chevron('Fold'));
    expect(_row('customers'), findsNothing);
    await _tap(tester, chevron('Unfold'));
    expect(_row('customers'), findsOneWidget);
    expect(rig.sessions.activeDb, same(query));
  });

  testWidgets("a lost connection keeps the table's page, with Reconnect", (
    tester,
  ) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));
    rig.server.sessions.single.ssh.value = SessionStatus.failed;
    await _settle(tester);

    final page = find.byType(DbTablePage);
    expect(find.text('first'), findsOneWidget);
    expect(
      find.descendant(of: page, matching: find.text('Not connected')),
      findsOneWidget,
    );
    await _tap(
      tester,
      find.descendant(of: page, matching: find.text('Reconnect')),
    );
    expect(
      find.descendant(of: page, matching: find.text('Not connected')),
      findsNothing,
    );
    expect(rig.server.sessions, hasLength(2));
  });

  testWidgets("a table's right-click opens it or copies its name", (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _rightClick(tester, _row('customers'));
    expect(_sidebarRow(tester, 'customers').selected, isTrue);
    await _tap(tester, find.text('Copy name'));
    expect(copied, 'customers');
    expect(rig.sessions.dbTabs, isEmpty);
    expect(_sidebarRow(tester, 'customers').selected, isFalse);

    await tester.longPress(_row('customers'));
    await _settle(tester);
    await _tap(tester, find.text('Open'));
    expect(rig.sessions.dbTabs.single.title, 'customers');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("a connection's right-click: new query, disconnect, connect", (
    tester,
  ) async {
    final rig = await _open(tester);
    await _rightClick(tester, _row('orders · postgres'));
    // The host's card behind the menu says Connect too.
    await _tap(
      tester,
      find.descendant(
        of: find.byWidgetPredicate((w) => w is PopupMenuItem),
        matching: find.text('Connect'),
      ),
    );
    expect(_row('shop'), findsOneWidget);

    await _rightClick(tester, _row('orders · postgres'));
    await _tap(tester, find.text('Disconnect'));
    expect(_said('my box · Not connected'), findsOneWidget);
    expect(_said('Reconnect'), findsNothing);
    expect(rig.server.sessions.single.closed, isTrue);

    await _rightClick(tester, _row('orders · postgres'));
    await _tap(
      tester,
      find
          .descendant(
            of: find.byType(Overlay).first,
            matching: find.text('New query'),
          )
          .last,
    );
    expect(rig.sessions.dbTabs.single.view, isA<QueryTabView>());
    expect(find.byType(DbQueryPage), findsOneWidget);
  });

  testWidgets('the connection menu matches the board', (tester) async {
    await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _rightClick(tester, _row('orders · postgres'));
    expect(
      [
        for (final entry in tester.widgetList(
          find.byWidgetPredicate((w) => w is PopupMenuEntry),
        ))
          entry is PopupMenuItem
              ? (entry.child as dynamic).label as String
              : '—',
      ],
      ['New query', 'Disconnect', 'Edit…', '—', 'Remove…'],
    );
  });

  testWidgets("on a phone, the connection's sheet matches the board", (
    tester,
  ) async {
    await _open(tester, size: const Size(390, 844));
    await _tap(tester, _row('orders · postgres'));
    await tester.longPress(_row('orders · postgres'));
    await _settle(tester);
    final sheet = find.byType(BottomSheet);
    expect(
      [
        for (final option in tester.widgetList<TuiSheetOption>(
          find.descendant(of: sheet, matching: find.byType(TuiSheetOption)),
        ))
          option.label,
      ],
      ['New query', 'Disconnect', 'Edit…', 'Remove…'],
    );
    expect(
      find.descendant(of: sheet, matching: find.byType(Divider)),
      findsNothing,
    );
  });

  testWidgets('Edit… opens the editor on the connection', (tester) async {
    await _open(tester);
    await _rightClick(tester, _row('orders · postgres'));
    await _tap(tester, find.text('Edit…'));
    expect(inDialog(find.text('Add database')), findsNothing);
    expect(find.text('Edit database'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'shop'), findsOneWidget);
  });

  testWidgets('Remove… asks, then drops the connection and its tabs', (
    tester,
  ) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));

    await _rightClick(tester, _row('orders · postgres'));
    await _tap(tester, find.text('Remove…'));
    await _tap(tester, find.text('Cancel'));
    expect(rig.sessions.dbTabs, hasLength(1));

    await _rightClick(tester, _row('orders · postgres'));
    await _tap(tester, find.text('Remove…'));
    await _tap(tester, find.text('Delete'));
    expect(rig.sessions.dbTabs, isEmpty);
    expect(_row('orders · postgres'), findsNothing);
    expect(_row('Add database'), findsOneWidget);
    expect(rig.server.sessions.single.closed, isTrue);
    expect(await loadDatabases(), isEmpty);
  });

  testWidgets("Edit… then Delete closes that database's tabs too", (
    tester,
  ) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));
    expect(rig.sessions.dbTabs, hasLength(1));

    await _rightClick(tester, _row('orders · postgres'));
    await _tap(tester, find.text('Edit…'));
    await _tap(tester, find.text('Delete').first);
    // The question the editor's Delete asks.
    await _tap(tester, find.text('Delete').last);
    expect(await loadDatabases(), isEmpty);
    expect(rig.sessions.dbTabs, isEmpty);
    expect(rig.server.sessions.single.closed, isTrue);
  });

  testWidgets("Edit… reaches the database's open tabs: their settings and "
      'what Reconnect dials', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));
    final tab = rig.sessions.dbTabs.single;
    expect(tab.db.name, 'orders');
    expect(rig.server.dialed.single.port, 5432);

    await _rightClick(tester, _row('orders · postgres'));
    await _tap(tester, find.text('Edit…'));
    await tester.enterText(
      find.widgetWithText(TextFormField, 'orders'),
      'sales',
    );
    await _tap(tester, find.text('Save'));
    expect(tab.db.name, 'sales', reason: 'the open tab holds what is saved');
    expect((await loadDatabases()).single.name, 'sales');
    expect(rig.server.sessions.single.closed, isTrue);

    final page = find.byType(DbTablePage);
    await _tap(
      tester,
      find.descendant(of: page, matching: find.text('Reconnect')),
    );
    expect(rig.server.dialed.last.name, 'sales');
    expect(rig.server.sessions, hasLength(2));
  });

  testWidgets("an edit's safety settings reach the open tab's gate, which "
      'tells its session', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));
    final session = rig.server.sessions.single;
    final was = session.readOnly.last;

    rig.sessions.databaseChanged(
      'orders',
      DbConnection(
        id: 'orders',
        kind: DbKind.postgres,
        hostId: 'mine',
        port: 5432,
        name: 'orders',
        database: 'shop',
        safety: DbSafety(
          env: DbEnvironment.development,
          level: 1,
          readOnly: !was,
        ),
      ),
    );
    await _settle(tester);
    expect(session.readOnly.last, !was);
  });

  Finder bar() => find.byType(TuiPendingBar);
  Finder inBar(Finder f) => find.descendant(of: bar(), matching: f);
  Finder button(String label) =>
      find.byWidgetPredicate((w) => w is TuiButton && w.label == label);
  List<String> barButtons(WidgetTester tester) => [
    for (final b in tester.widgetList<TuiButton>(inBar(find.byType(TuiButton))))
      b.label,
  ];
  Future<void> edit(WidgetTester tester, String cell, String to) async {
    await _tap(tester, find.text(cell));
    await tester.enterText(find.byType(TextField).last, to);
    await _tap(tester, button('OK'));
  }

  testWidgets('the changes bar shows the count and the designed buttons', (
    tester,
  ) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));
    // The header: each column's type after its name, a key on the primary
    // one, and numbers set to the right.
    expect(find.text('bigint'), findsOneWidget);
    expect(find.byKey(const ValueKey('primary-key')), findsOneWidget);
    expect(tester.widget<Text>(find.text('first')).textAlign, TextAlign.left);
    expect(bar(), findsNothing);

    await edit(tester, 'first', 'one');
    expect(inBar(find.text('1 unsaved change')), findsOneWidget);
    await edit(tester, 'second', 'two');
    expect(inBar(find.text('2 unsaved changes')), findsOneWidget);
    // In the board's order.
    expect(barButtons(tester), ['Discard', 'Preview SQL', 'Save']);
    expect(rig.server.engine.runs.where((q) => q.contains('UPDATE')), isEmpty);

    await _tap(tester, button('Discard'));
    expect(bar(), findsNothing);
    expect(find.text('first'), findsOneWidget);
  });

  testWidgets('on a production database the changes bar says where', (
    tester,
  ) async {
    await _open(
      tester,
      databases: const [
        DbConnection(
          id: 'orders',
          kind: DbKind.postgres,
          hostId: 'mine',
          port: 5432,
          name: 'orders',
          database: 'shop',
          safety: DbSafety(env: DbEnvironment.production, level: 3),
        ),
      ],
    );
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));
    await edit(tester, 'first', 'one');
    expect(
      inBar(find.text('1 unsaved change on my box (PRODUCTION)')),
      findsOneWidget,
    );
    expect(barButtons(tester), ['Discard', 'Preview SQL', 'Save…']);
  });

  testWidgets('a closed tab lets go of the write switch it held on the shared '
      'connection', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));
    final session = rig.server.sessions.single;
    expect(session.released, isEmpty);
    rig.sessions.closeDb(rig.sessions.dbTabs.single);
    await _settle(tester);
    expect(session.released, hasLength(1));
  });

  testWidgets("a connection row marks its environment in the environment's "
      'colour and a read-only connection', (tester) async {
    const prod = DbConnection(
      id: 'orders',
      kind: DbKind.postgres,
      hostId: 'mine',
      port: 5432,
      name: 'orders',
      database: 'shop',
      safety: DbSafety(env: DbEnvironment.production, level: 3, readOnly: true),
    );
    await _open(tester, databases: const [prod]);
    expect(
      _said('my box · Not connected · production · read-only'),
      findsOneWidget,
    );
    final line = tester.widget<Text>(
      _said('my box · Not connected · production · read-only'),
    );
    final production = (line.textSpan! as TextSpan).children!.first as TextSpan;
    expect(production.style!.color, DbEnvironment.production.color);
  });

  testWidgets('a connection with no environment and not read-only wears no '
      'mark', (tester) async {
    await _open(tester);
    expect(_said('my box · Not connected'), findsOneWidget);
  });

  testWidgets("a query tab has the connection's favorites: save, the list "
      'and a star on each history entry', (tester) async {
    final rig = await _open(tester, saved: const [('daily', 'SELECT 1')]);
    await _tap(tester, _row('New query'));
    Future<void> menu(String entry) async {
      await _tap(tester, find.bySemanticsLabel('More'));
      await _tap(tester, find.text(entry));
    }

    await menu('Favorites');
    expect(find.text('daily'), findsWidgets);
    expect(
      find.text('No favorites yet. Save a query with ★ Save.'),
      findsNothing,
    );
    await tester.tapAt(const Offset(5, 5));
    await _settle(tester);

    await _type(tester, 'SELECT 7');
    await menu('Save to favorites');
    await tester.enterText(
      find.byKey(const ValueKey('favorite-name')),
      'seven',
    );
    await tester.pump();
    await _tap(
      tester,
      find.byWidgetPredicate((w) => w is TuiButton && w.label == 'Save').last,
    );
    expect(
      (await PrefsFavoriteQueries().list('orders')).map((f) => f.name),
      contains('seven'),
    );

    await _tap(tester, find.text('Run'));
    expect(rig.server.engine.runs, contains('SELECT 7'));
    await menu('History');
    // Kept as 'seven', so its star is filled.
    expect(find.byTooltip('In favorites'), findsOneWidget);
  });

  Future<void> more(WidgetTester tester, String entry) async {
    await _tap(tester, find.bySemanticsLabel('More'));
    await _tap(tester, find.text(entry));
  }

  testWidgets("a query tab has Favorites and it lists the connection's saved "
      'queries', (tester) async {
    final rig = await _open(tester, saved: const [('daily', 'SELECT 1')]);
    await PrefsFavoriteQueries().add('another', 'not mine', 'SELECT 9');
    // With no connection there is no box yet: both lists still open.
    rig.server.refuses = const DbException('connection refused');
    await _tap(tester, _row('New query'));
    expect(find.byKey(const ValueKey('sql-box')), findsNothing);

    await more(tester, 'History');
    expect(find.text('Nothing here yet'), findsOneWidget);
    await _tap(tester, find.text('Close'));

    await more(tester, 'Favorites');
    final list = find.byKey(const ValueKey('favorites'));
    expect(
      find.descendant(of: list, matching: find.text('daily')),
      findsOneWidget,
    );
    expect(find.text('not mine'), findsNothing);
    // A pick waits in the box, and nothing runs.
    await _tap(tester, find.text('Run'));
    expect(rig.sessions.dbTabs.single.draft, 'SELECT 1');
    expect(rig.server.engine.runs, isEmpty);
    expect(
      find.text('Not connected: the query waits in the box'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));

    // Save keeps it under a name though no box was built.
    await _tap(tester, find.text('Save'));
    expect(find.byKey(const ValueKey('favorite-sql')), findsOneWidget);
    await _tap(tester, find.text('Cancel'));

    await _tap(tester, find.text('Retry'));
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('sql-box')))
          .controller!
          .text,
      'SELECT 1',
    );
    expect(rig.server.engine.runs, isEmpty);
  });

  testWidgets('a starred History entry appears in Favorites and in the '
      "sidebar's Saved queries", (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _row('New query'));
    await _type(tester, 'SELECT 42');
    await _tap(tester, find.text('Run'));
    expect(_row('answer'), findsNothing);

    await more(tester, 'History');
    expect(find.byIcon(Icons.star), findsNothing);
    await _tap(tester, find.byIcon(Icons.star_border));
    await tester.enterText(
      find.byKey(const ValueKey('favorite-name')),
      'answer',
    );
    await tester.pump();
    await _tap(
      tester,
      find.byWidgetPredicate((w) => w is TuiButton && w.label == 'Save').last,
    );
    expect(find.byIcon(Icons.star), findsOneWidget);
    expect(find.byIcon(Icons.star_border), findsNothing);
    await _tap(tester, find.text('Close'));
    await tester.pump(const Duration(seconds: 5));

    expect(_row('answer'), findsOneWidget);
    await more(tester, 'Favorites');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('favorites')),
        matching: find.text('answer'),
      ),
      findsOneWidget,
    );
    await _tap(tester, find.text('Run').last);
    expect(rig.server.engine.runs, ['SELECT 42', 'SELECT 42']);
  });

  testWidgets('a query: running, its rows, then an error on its line', (
    tester,
  ) async {
    final rig = await _open(tester);
    await _tap(tester, _row('New query'));
    expect(find.text('shop · postgres · my box'), findsOneWidget);
    expect(find.text('Save'), findsNothing);

    await _type(tester, 'SELECT *\nFROM orders');
    final lines = find.byKey(const ValueKey('sql-lines'));
    expect(tester.widget<Text>(lines).textSpan!.toPlainText(), '1\n2');
    rig.server.engine.hold = Completer<void>();
    await _tap(tester, find.text('Run'));
    expect(find.text('Running…'), findsOneWidget);
    rig.server.engine.hold!.complete();
    await _settle(tester);
    expect(find.text('Run'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('sql-note'))).data,
      startsWith('2 rows · '),
    );

    await _tap(tester, find.byTooltip('Run again'));
    expect(rig.server.engine.runs, ['SELECT *\nFROM orders', isNotEmpty]);

    await _type(tester, 'SELECT *\nFROM orders\nWHERE created_at > now()');
    await _tap(tester, find.text('Run'));
    final card = find.byKey(const ValueKey('sql-error'));
    String said(int i) => tester
        .widget<SelectableText>(
          find
              .descendant(of: card, matching: find.byType(SelectableText))
              .at(i),
        )
        .data!;
    expect(said(0), 'ERROR: column "created_at" does not exist');
    expect(said(1), 'LINE 3: WHERE created_at > now()\nHint: try ordered_at');
    final marked = find.byKey(const ValueKey('sql-error-line'));
    expect(marked, findsOneWidget);
    // Beside the third number.
    final top = tester.getTopLeft(lines).dy;
    final line = tester.getSize(lines).height / 3;
    expect(
      tester.getTopLeft(marked).dy,
      moreOrLessEquals(top + 2 * line, epsilon: 2),
    );
    // The text is still to be edited, and the mark goes with the edit.
    await _type(tester, 'SELECT 1');
    expect(marked, findsNothing);
    expect(card, findsOneWidget);
    expect(said(1), contains('LINE 3: WHERE created_at > now()'));
  });

  testWidgets('a new query is saved under a name, then over itself', (
    tester,
  ) async {
    final rig = await _open(tester);
    await _tap(tester, _row('New query'));
    await _type(tester, 'SELECT 1');
    final tab = rig.sessions.dbTabs.single;
    expect(tab.dirty, isTrue);
    expect(find.text('New query •'), findsOneWidget);
    expect(find.byKey(const ValueKey('unsaved-dot')), findsOneWidget);

    await _tap(tester, find.text('Save'));
    await tester.enterText(
      find.byKey(const ValueKey('favorite-name')),
      'slow orders',
    );
    await _settle(tester);
    await _tap(tester, find.text('Save').last);
    expect(tab.dirty, isFalse);
    expect(tab.title, 'slow orders');
    expect(_row('slow orders'), findsOneWidget);
    expect(_sidebarRow(tester, 'slow orders').selected, isTrue);
    expect(find.byKey(const ValueKey('unsaved-dot')), findsNothing);
    expect(_atHome(tester), isTrue);

    await _type(tester, 'SELECT 2');
    expect(find.text('slow orders •'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _settle(tester);
    expect(tab.dirty, isFalse);
    final kept = await PrefsFavoriteQueries().list('orders');
    expect(
      [for (final f in kept) (f.name, f.sql)],
      [('slow orders', 'SELECT 2')],
    );
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a saved query opens in a tab, and closing an edited one asks', (
    tester,
  ) async {
    final rig = await _open(tester, saved: [('slow orders', 'SELECT 9')]);
    await _tap(tester, _row('slow orders'));
    expect(find.text('SELECT 9'), findsOneWidget);
    await _tap(tester, _row('slow orders'));
    final tab = rig.sessions.dbTabs.single;
    expect(tab.dirty, isFalse);

    await _type(tester, 'SELECT 10');
    final close = find.byTooltip('Close slow orders •');
    await _tap(tester, close);
    await _tap(tester, find.text('Keep editing'));
    expect(rig.sessions.dbTabs, hasLength(1));
    expect(find.text('SELECT 10'), findsOneWidget);
    await _tap(tester, close);
    await _tap(tester, find.text('Discard'));
    expect(rig.sessions.dbTabs, isEmpty);
    expect(tab.dirty, isFalse);
  });

  testWidgets('a saved query gone from the device leaves its text unsaved', (
    tester,
  ) async {
    final rig = await _open(tester, saved: [('slow orders', 'SELECT 9')]);
    await _tap(tester, _row('slow orders'));
    final favorite = (await PrefsFavoriteQueries().list('orders')).single;
    await PrefsFavoriteQueries().remove('orders', favorite.id);
    await _settle(tester);
    expect(_row('slow orders'), findsNothing);
    expect((rig.sessions.dbTabs.single.view! as QueryTabView).favorite, isNull);
    expect(rig.sessions.dbTabs.single.dirty, isTrue);
  });

  testWidgets('New query with two connections asks which, then takes the one '
      'in front', (tester) async {
    final rig = await _open(
      tester,
      databases: const [
        orders,
        DbConnection(
          id: 'other',
          kind: DbKind.mysql,
          hostId: 'mine',
          port: 3306,
          name: 'other',
        ),
      ],
    );
    await _tap(tester, _row('New query'));
    await _tap(tester, find.text('other · mysql').last);
    expect(rig.sessions.dbTabs.single.db.id, 'other');
    await _tap(tester, _row('New query'));
    expect([for (final t in rig.sessions.dbTabs) t.db.id], ['other', 'other']);
  });

  testWidgets("MongoDB's collections open in its browser", (tester) async {
    const notes = DbConnection(
      id: 'notes',
      kind: DbKind.mongo,
      hostId: 'mine',
      port: 27017,
      name: 'notes',
      database: 'app',
    );
    final rig = await _open(tester, databases: const [notes]);
    rig.server.listed = const {
      'admin': [(name: 'system.users', type: 'collection')],
      'app': [(name: 'posts', type: 'collection')],
    };
    expect(_row('New query'), findsNothing);
    await _tap(tester, _row('notes · mongo'));
    expect(_row('posts'), findsOneWidget);
    expect(_row('system.users'), findsNothing);
    await tester.tap(_row('posts'));
    final tab = rig.sessions.dbTabs.single;
    expect(tab.view, isNull);
    expect(tab.show.value, (group: 'app', name: 'posts'));
    await _settle(tester);
    expect(find.byType(DbBrowserPage), findsOneWidget);
  });

  testWidgets("Redis's keys are listed, and say when there are more", (
    tester,
  ) async {
    const cache = DbConnection(
      id: 'cache',
      kind: DbKind.redis,
      hostId: 'mine',
      port: 6379,
    );
    final rig = await _open(tester, databases: const [cache]);
    rig.server.listed = const {
      '': [(name: 'session:1', type: 'string')],
    };
    await _tap(tester, _row('redis'));
    expect(_said('The first 1 keys. Open one to search.'), findsOneWidget);
    // Its browser has a tab now, so there is nothing to open.
    await tester.tap(_row('session:1'));
    expect(rig.sessions.dbTabs.single.show.value?.name, 'session:1');
    expect(await _menuLabels(tester, _row('redis')), isNot(contains('Open')));
    rig.sessions.closeDb(rig.sessions.dbTabs.single);
    await _settle(tester);
    await _rightClick(tester, _row('redis'));
    await _tap(tester, find.text('Open').last);
    expect(rig.sessions.dbTabs, hasLength(1));
  });

  testWidgets("the browser's side list shows when the card has room", (
    tester,
  ) async {
    // v1's own threshold window.
    final rig = await _open(tester, size: const Size(720, 900));
    rig.server.listed = const {
      'public': [
        (name: 'orders', type: 'BASE TABLE'),
        (name: 'customers', type: 'BASE TABLE'),
      ],
    };
    if (find.byTooltip('Hide sidebar').evaluate().isNotEmpty) {
      await _tap(tester, find.byTooltip('Hide sidebar'));
    }
    rig.sessions.openDb(orders, 'orders');
    await _settle(tester);

    final page = find.byType(DbBrowserPage);
    Finder inPage(Finder of) => find.descendant(of: page, matching: of);
    final filter = inPage(
      find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.hintText?.startsWith('Filter') ?? false),
      ),
    );
    // A phone's one-panel flow, in place of the list beside the workspace.
    final phone = inPage(find.byKey(const ValueKey('phone-engine')));

    // Collapsed: the list and the grid side by side.
    expect(phone, findsNothing);
    expect(filter.hitTestable(), findsOneWidget);
    expect(inPage(find.byType(SqlWorkspace)).hitTestable(), findsOneWidget);
    await tester.enterText(filter, 'cust');
    await _tap(tester, inPage(find.text('SQL')));
    await _type(tester, 'SELECT 42');

    // Open: the card is too narrow, and the SQL box stays with its text.
    await _tap(tester, find.byTooltip('Show sidebar'));
    expect(inPage(find.byTooltip('Back')).hitTestable(), findsOneWidget);
    expect(inPage(find.text('SELECT 42')).hitTestable(), findsOneWidget);
    await _tap(tester, inPage(find.byTooltip('Back')));
    expect(phone, findsOneWidget);
    expect(inPage(find.text('cust')), findsOneWidget);
    expect(inPage(find.text('customers')), findsOneWidget);

    await _tap(tester, find.byTooltip('Hide sidebar'));
    expect(phone, findsNothing);
    expect(inPage(find.text('cust')), findsOneWidget);
    expect(inPage(find.text('SELECT 42')).hitTestable(), findsOneWidget);
    // A desktop's sidebar stands beside the card; a tablet's lies over it.
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  Finder detail(String key) => find.byKey(ValueKey('detail-$key'));
  final grid = find.byType(TuiDataGrid);
  final detailButton = find.byWidgetPredicate(
    (w) => w is TuiButton && w.label == 'Detail',
  );
  String? detailName(WidgetTester tester) => tester
      .widget<SelectableText>(find.byKey(const ValueKey('detail-value-name')))
      .data;

  /// The browser's page on a table, the side list beside it.
  Future<void> openTable(WidgetTester tester, {required Size size}) async {
    final rig = await _open(tester, size: size);
    // Not the connection's own name, which the page's head has too.
    rig.server.listed = const {
      'public': [(name: 'customers', type: 'BASE TABLE')],
    };
    if (size.width < 1000 &&
        find.byTooltip('Hide sidebar').evaluate().isNotEmpty) {
      await _tap(tester, find.byTooltip('Hide sidebar'));
    }
    rig.sessions.openDb(orders, 'orders');
    await _settle(tester);
    await _tap(
      tester,
      find.descendant(
        of: find.byType(DbBrowserPage),
        matching: find.text('customers'),
      ),
    );
  }

  testWidgets('in a narrow card the row detail opens over the grid', (
    tester,
  ) async {
    // The side list shows and leaves the grid a few hundred pixels.
    await openTable(tester, size: const Size(720, 900));
    final workspace = tester.getRect(find.byType(SqlWorkspace));
    expect(workspace.width, lessThan(600));

    await tester.longPress(find.text('second'));
    await _settle(tester);
    await _tap(tester, find.text('Show details'));
    expect(detail('drawer'), findsOneWidget);
    expect(detail('slot'), findsNothing);
    expect(tester.getSize(grid).width, workspace.width);
    expect(tester.getRect(detail('drawer')).right, workspace.right);
    expect(detailName(tester), 'second');

    // A wider card docks it, and a narrow one puts it back over the grid,
    // with the same row and the same grid.
    final rows = tester.element(grid);
    tester.view.physicalSize = const Size(1300, 900);
    await _settle(tester);
    expect(detail('slot'), findsOneWidget);
    expect(detail('drawer'), findsNothing);
    expect(detailName(tester), 'second');
    expect(tester.element(grid), same(rows));
    tester.view.physicalSize = const Size(720, 900);
    await _settle(tester);
    expect(detail('drawer'), findsOneWidget);
    expect(detailName(tester), 'second');
    expect(tester.element(grid), same(rows));

    await _tap(tester, find.byTooltip('Close detail'));
    expect(detail('panel'), findsNothing);
    await _tap(tester, detailButton);
    expect(detailName(tester), 'second');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(detail('panel'), findsNothing);
  });

  testWidgets('in a wide card it docks and the grid keeps its minimum width', (
    tester,
  ) async {
    await openTable(tester, size: const Size(1300, 900));
    await _tap(tester, detailButton);
    expect(detail('slot'), findsOneWidget);
    expect(detail('drawer'), findsNothing);
    expect(tester.getRect(grid).right, tester.getRect(detail('divider')).left);

    // Dragged as wide as it goes, the detail leaves the grid its width.
    await tester.drag(detail('divider'), const Offset(-1000, 0));
    await _settle(tester);
    expect(tester.getSize(grid).width, 340);
  });

  testWidgets('a desktop window made narrow keeps the tab it had', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.server.listed = const {
      'public': [(name: 'orders', type: 'BASE TABLE')],
    };
    rig.sessions.openDb(orders, 'orders');
    await _settle(tester);
    final page = find.byType(DbBrowserPage);
    await _tap(
      tester,
      find.descendant(of: page, matching: find.text('orders')).last,
    );
    final state = tester.state(page);

    for (final size in const [Size(400, 800), Size(1300, 900)]) {
      tester.view.physicalSize = size;
      await _settle(tester);
      expect(tester.state(page), same(state), reason: '$size');
    }
    expect(rig.server.sessions, hasLength(1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('an open database follows the sidebar to a machine, into its '
      'list of tabs, and back to Home', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, find.byKey(const ValueKey('machine:mine')));
    Finder listed(String label) => find.descendant(
      of: find.byType(HomeMode),
      matching: find.byWidgetPredicate(
        (w) => w is SidebarRow && w.label == label,
      ),
    );
    expect(listed('orders · postgres'), findsOneWidget);
    expect(listed('customers'), findsOneWidget);
    await _tap(tester, find.bySemanticsLabel('Home').first);
    expect(_row('customers'), findsOneWidget);
    expect(rig.server.sessions, hasLength(1));
  });

  testWidgets('a host key is asked about, and the use is noted', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.server.hostKey = (
      host: box,
      address: '10.0.0.5',
      fingerprint: 'SHA256:abc',
      keyType: 'ssh-ed25519',
      pinned: null,
      otherAddress: null,
    );
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, find.text('Trust & connect'));
    expect(rig.server.trusted, isTrue);
    expect(_row('shop'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getKeys().where((k) => k.startsWith('sshbox.db')),
      contains(contains('lastUsed')),
    );
  });

  testWidgets('a tab whose database is not up says where it stands', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.server.refuses = const DbException('connection refused');
    rig.sessions.openDb(
      orders,
      'orders',
      view: const TableTabView('public', 'orders'),
      hostName: 'my box',
    );
    await _settle(tester);
    final page = find.byType(DbTablePage);
    Finder within(String text) =>
        find.descendant(of: page, matching: find.text(text));
    expect(within('connection refused'), findsOneWidget);
    await _tap(tester, within('Try again'));
    expect(within('first'), findsOneWidget);

    // A second tab, on a connection asked for and not yet there.
    rig.sessions.dbLinks.disconnect('orders');
    rig.server.signIn = Uri.parse('sshbox://login');
    rig.sessions.openDb(
      orders,
      'customers',
      view: const TableTabView('public', 'customers'),
      hostName: 'my box',
    );
    await _settle(tester);
    expect(within('Open link'), findsOneWidget);
    await _tap(tester, within('Open link'));
    expect(find.textContaining('Not opened: a sshbox: link'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    rig.sessions.dbLinks.disconnect('orders');
    await _settle(tester);
    expect(within('Not connected'), findsOneWidget);
    rig.server
      ..signIn = null
      ..silent = true;
    await _tap(tester, within('Reconnect'));
    expect(within('Connecting…'), findsOneWidget);
    rig.sessions.dbLinks.disconnect('orders');
    await _settle(tester);
  });

  testWidgets('a read-only connection holds its tabs to reads', (tester) async {
    final rig = await _open(
      tester,
      databases: const [
        DbConnection(
          id: 'orders',
          kind: DbKind.postgres,
          hostId: 'mine',
          port: 5432,
          name: 'orders',
          database: 'shop',
          safety: DbSafety(env: DbEnvironment.production, readOnly: true),
        ),
      ],
    );
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('orders'));
    expect(rig.server.sessions.single.readOnly, [true]);
    expect(find.text('READ-ONLY'), findsOneWidget);
    final tab = rig.sessions.dbTabs.single;
    // Its environment marks the tab, table or not.
    expect(find.byKey(ValueKey('tab-env-${tab.id}')), findsOneWidget);
    await _tap(tester, find.byTooltip('Close orders'));
    expect(rig.sessions.dbTabs, isEmpty);

    await _tap(tester, _row('New query'));
    expect(find.text('READ-ONLY'), findsOneWidget);
    expect(rig.server.sessions.single.readOnly, [true, true]);
  });

  testWidgets("a query's menu: run all, history, export", (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _row('New query'));
    Future<void> menu(String entry) async {
      await _tap(tester, find.bySemanticsLabel('More'));
      await _tap(tester, find.text(entry));
    }

    await menu('Export result…');
    expect(find.text('No result to export'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));

    await _type(tester, 'SELECT 1; SELECT 2');
    await menu('Run all');
    expect(rig.server.engine.runs, ['SELECT 1', 'SELECT 2']);
    await menu('History');
    expect(find.textContaining('SELECT 2'), findsWidgets);
    await tester.tapAt(const Offset(5, 5));
    await _settle(tester);
    await menu('Export result…');
    expect(find.textContaining('CSV'), findsWidgets);
  });

  testWidgets('a running query can be stopped, and tables complete', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.server.engine.stoppable = true;
    await _tap(tester, _row('New query'));
    await _type(tester, 'SELECT * FROM cust');
    expect(find.byKey(const ValueKey('hint-customers')), findsOneWidget);
    await _type(tester, 'SELECT 1');
    rig.server.engine.hold = Completer<void>();
    await _tap(tester, find.text('Run'));
    await _tap(tester, find.text('Cancel'));
    expect(rig.server.engine.cancelled, 1);
    rig.server.engine.hold!.complete();
    await _settle(tester);
    expect(find.text('Cancel'), findsNothing);
  });

  testWidgets('what cannot be kept is said, and a name given up keeps '
      'nothing', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _row('New query'));
    Future<void> save() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await _settle(tester);
    }

    await _tap(tester, find.byKey(const ValueKey('sql-box')));
    await save();
    expect(find.text('Nothing to keep'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));

    await _type(tester, 'SELECT 1');
    await save();
    await _tap(tester, find.text('Cancel'));
    expect(await PrefsFavoriteQueries().list('orders'), isEmpty);
    expect(rig.sessions.dbTabs.single.dirty, isTrue);

    await _type(tester, 'x' * (maxFavoriteSql + 1));
    await save();
    await tester.enterText(find.byKey(const ValueKey('favorite-name')), 'big');
    await _settle(tester);
    await _tap(tester, find.text('Save').last);
    expect(
      find.text('That query is too long to keep as a favorite.'),
      findsOneWidget,
    );
    expect(await PrefsFavoriteQueries().list('orders'), isEmpty);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("a saved query's right-click opens or removes it", (
    tester,
  ) async {
    final rig = await _open(tester, saved: [('slow orders', 'SELECT 9')]);
    await _rightClick(tester, _row('slow orders'));
    await _tap(tester, find.text('Open'));
    expect(rig.sessions.dbTabs.single.title, 'slow orders');

    await _rightClick(tester, _row('slow orders'));
    await _tap(tester, find.text('Remove…'));
    await _tap(tester, find.text('Cancel'));
    expect(_row('slow orders'), findsOneWidget);
    await _rightClick(tester, _row('slow orders'));
    await _tap(tester, find.text('Remove…'));
    await _tap(tester, find.text('Remove'));
    expect(_row('slow orders'), findsNothing);
  });

  testWidgets('a tab takes a name given to it, and a saved query renamed', (
    tester,
  ) async {
    final rig = await _open(tester, saved: [('slow orders', 'SELECT 9')]);
    await _tap(tester, _row('slow orders'));
    final favorite = (await PrefsFavoriteQueries().list('orders')).single;
    await PrefsFavoriteQueries().rename('orders', favorite.id, 'slowest');
    await _settle(tester);
    expect(rig.sessions.dbTabs.single.title, 'slowest');
    expect(_atHome(tester), isTrue);
    expect(activeTabName(rig.sessions), 'slowest');
    rig.sessions.setTabTitle(rig.sessions.dbTabs.single.stableKey, 'mine');
    await _settle(tester);
    expect(_atHome(tester), isTrue);
    expect(activeTabName(rig.sessions), 'mine');
  });

  testWidgets('New query goes to the connection that is up', (tester) async {
    final rig = await _open(
      tester,
      databases: const [
        DbConnection(id: 'a', kind: DbKind.mysql, hostId: 'mine', port: 3306),
        orders,
      ],
    );
    await _tap(tester, _row('orders · postgres'));
    await _tap(tester, _row('New query'));
    expect(rig.sessions.dbTabs.single.db.id, 'orders');
  });

  testWidgets("MySQL's databases and SQLite's file hold their tables", (
    tester,
  ) async {
    final rig = await _open(
      tester,
      databases: const [
        DbConnection(
          id: 'my',
          kind: DbKind.mysql,
          hostId: 'mine',
          port: 3306,
          database: 'public',
        ),
        DbConnection(
          id: 'lite',
          kind: DbKind.sqlite,
          hostId: 'mine',
          port: 0,
          database: '/var/lib/app.db',
        ),
      ],
    );
    await _tap(tester, _row('mysql'));
    expect(_row('public'), findsOneWidget);
    expect(_row('customers'), findsOneWidget);
    expect(_row('audit'), findsOneWidget);
    expect(_row('log'), findsNothing);
    await _tap(tester, _row('mysql'));

    rig.server.engine.tables = const [
      SqlRelation(schema: 'main', name: 'notes'),
    ];
    await _tap(tester, _row('sqlite'));
    expect(_row('app.db'), findsOneWidget);
    expect(_row('notes'), findsOneWidget);
    await _rightClick(tester, _row('sqlite'));
    await _tap(tester, find.text('New query').last);
    expect(find.text('app.db · sqlite · my box'), findsOneWidget);

    rig.server.engine.tables = const [];
    await _tap(tester, _row('sqlite'));
    await _tap(tester, _row('sqlite'));
    expect(_said('No tables'), findsOneWidget);
  });

  testWidgets('a connection saved anew is let go of', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _row('orders · postgres'));
    await _rightClick(tester, _row('orders · postgres'));
    await _tap(tester, find.text('Edit…'));
    await _tap(tester, find.text('Save'));
    expect(rig.server.sessions.single.closed, isTrue);
    expect(_said('my box · Not connected'), findsOneWidget);
  });

  testWidgets('the connections of the host picked come first', (tester) async {
    await _open(
      tester,
      databases: const [
        DbConnection(id: 'x', kind: DbKind.redis, hostId: 'gone', port: 1),
        orders,
      ],
    );
    expect(
      tester.getTopLeft(_row('orders · postgres')).dy,
      lessThan(tester.getTopLeft(_row('redis')).dy),
    );
    expect(_said('a deleted host · Not connected'), findsOneWidget);
  });

  test('row estimates take the room a row has', () {
    expect(rowCount(812), '812');
    expect(rowCount(12418), '12.4k');
    expect(rowCount(999949), '999.9k');
    expect(rowCount(999999), '1.0M');
    expect(rowCount(3100000000), '3.1B');
  });

  test("a table's total as its header writes it", () {
    expect(rowsLabel(const SqlTotal(12418, exact: true)), '12,418 rows');
    expect(rowsLabel(const SqlTotal(1, exact: true)), '1 row');
    expect(rowsLabel(const SqlTotal(1200000)), '≈ 1,200,000 rows');
    expect(rowsLabel(const SqlTotal.unknown()), '');
  });

  group('on a phone', () {
    const phone = Size(390, 780);

    Finder option(String label) => find.widgetWithText(TuiSheetOption, label);

    double height(WidgetTester tester, Finder finder) =>
        tester.getSize(finder).height;

    Future<void> hold(WidgetTester tester, Finder finder) async {
      await tester.longPress(finder);
      await _settle(tester);
    }

    Future<void> back(WidgetTester tester) async {
      await tester.binding.handlePopRoute();
      await _settle(tester);
    }

    Finder button(String label) =>
        find.byWidgetPredicate((w) => w is TuiButton && w.label == label);
    // An icon button's ground is the theme's square; a finger's reach round
    // it is the whole button.
    Finder finger(String tip) => find.ancestor(
      of: find.byTooltip(tip),
      matching: find.byType(IconButton),
    );

    testWidgets('every row and button is tall enough for a finger', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        size: phone,
        saved: [('slow orders', 'SELECT 9')],
      );
      double row(String label) => height(tester, _row(label));
      expect(row('orders · postgres'), greaterThanOrEqualTo(44));
      expect(
        height(tester, find.bySemanticsLabel('Add connection')),
        greaterThanOrEqualTo(44),
      );
      expect(row('slow orders'), greaterThanOrEqualTo(44));
      expect(row('New query'), greaterThanOrEqualTo(44));
      expect(row('my box'), greaterThanOrEqualTo(44), reason: 'the switcher');

      rig.server.engine.listing = Completer<void>();
      await _tap(tester, _row('orders · postgres'));
      expect(row('Loading…'), greaterThanOrEqualTo(44));
      rig.server.engine.listing!.complete();
      await _settle(tester);
      for (final label in ['shop', 'public', 'orders', 'recent']) {
        expect(row(label), greaterThanOrEqualTo(44), reason: label);
      }
      rig.server.sessions.single.ssh.value = SessionStatus.closed;
      await _settle(tester);
      expect(height(tester, button('Reconnect')), greaterThanOrEqualTo(44));
    });

    testWidgets('the empty cards have buttons for a finger', (tester) async {
      await _open(tester, size: phone, databases: []);
      expect(
        height(tester, button('Add connection')),
        greaterThanOrEqualTo(44),
      );
      await _tap(tester, _said('Add connection'));
      expect(find.text('Add database'), findsOneWidget);
    });

    testWidgets('with no host, its button too', (tester) async {
      await _open(tester, size: phone, hosts: [], databases: []);
      expect(
        height(tester, button('Add connection')),
        greaterThanOrEqualTo(44),
      );
    });

    testWidgets('the tree and the list under them are on a desktop as before', (
      tester,
    ) async {
      await _open(tester);
      expect(height(tester, _row('orders · postgres')), lessThan(50));
      await _tap(tester, _row('orders · postgres'));
      expect(height(tester, _row('shop')), lessThan(44));
      await _rightClick(tester, _row('shop'));
      expect(find.byType(TuiSheetOption), findsNothing);
    });

    testWidgets("a table's tab comes over the screen, and back finds the "
        'tree where it was left', (tester) async {
      final rig = await _open(tester, size: phone);
      rig.server.engine.tables = [
        for (var i = 0; i < 40; i++)
          SqlRelation(schema: 'public', name: 't$i', rowEstimate: i),
      ];
      await _tap(tester, _row('orders · postgres'));
      await tester.drag(_sidebar, const Offset(0, -600));
      await _settle(tester);
      expect(_row('orders · postgres'), findsNothing, reason: 'scrolled off');
      final at = tester.getTopLeft(_row('t20'));

      await _tap(tester, _row('t20'));
      expect(_sidebar, findsNothing);
      expect(find.byType(DbTablePage), findsOneWidget);
      // The place under the name, with the count, and the grid, not cards.
      expect(find.text('my box · 2 rows'), findsOneWidget);
      expect(find.byType(TuiDataGrid), findsOneWidget);
      expect(find.byKey(const ValueKey('row-cards')), findsNothing);
      expect(tester.takeException(), isNull);
      expect(height(tester, finger('Refresh')), greaterThanOrEqualTo(44));

      await back(tester);
      expect(find.byType(DbTablePage), findsNothing);
      expect(tester.getTopLeft(_row('t20')), at);
      // The tab already showing under it comes over again.
      await _tap(tester, _row('t20'));
      expect(find.byType(DbTablePage), findsOneWidget);
      expect(rig.sessions.dbTabs, hasLength(1));
    });

    testWidgets('a tap on a row of the grid opens its detail, and a field '
        'there edits it', (tester) async {
      await _open(tester, size: phone);
      await _tap(tester, _row('orders · postgres'));
      await _tap(tester, _row('orders'));

      await _tap(tester, find.text('first'));
      expect(find.byType(TuiDialog), findsNothing);
      expect(find.byKey(const ValueKey('detail-drawer')), findsOneWidget);
      expect(find.byType(TuiPendingBar), findsNothing);

      await _tap(tester, find.byKey(const ValueKey('detail-value-name')));
      await tester.enterText(find.byType(TextField).last, 'one');
      await _tap(
        tester,
        find.byWidgetPredicate((w) => w is TuiButton && w.label == 'OK'),
      );
      expect(find.text('1 unsaved change'), findsOneWidget);
    });

    testWidgets('a long press opens a sheet, and removing asks in one', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        size: phone,
        saved: [('slow orders', 'SELECT 9')],
      );
      await _tap(tester, _row('orders · postgres'));

      await hold(tester, _row('orders'));
      expect(option('Open'), findsOneWidget);
      await _tap(tester, option('Copy name'));
      await tester.pump(const Duration(seconds: 6));

      await hold(tester, _row('slow orders'));
      await _tap(tester, option('Remove…'));
      expect(find.byType(TuiSheet), findsOneWidget);
      expect(find.text('Remove this saved query?'), findsOneWidget);
      await _tap(tester, button('Cancel'));
      expect(_row('slow orders'), findsOneWidget);
      await hold(tester, _row('slow orders'));
      await _tap(tester, option('Remove…'));
      await _tap(tester, button('Remove'));
      expect(_row('slow orders'), findsNothing);

      await hold(tester, _row('orders · postgres'));
      // The sheet is headed by the connection it is about.
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('orders · postgres'),
        ),
        findsOneWidget,
      );
      for (final label in ['New query', 'Disconnect', 'Edit…']) {
        expect(option(label), findsOneWidget, reason: label);
      }
      await _tap(tester, option('Remove…'));
      expect(find.byType(TuiSheet), findsOneWidget);
      await _tap(tester, button('Cancel'));
      expect(await loadDatabases(), hasLength(1));
      await hold(tester, _row('orders · postgres'));
      await _tap(tester, option('Remove…'));
      await _tap(tester, button('Delete'));
      expect(await loadDatabases(), isEmpty);
      expect(rig.server.sessions.single.closed, isTrue);
    });

    testWidgets('which connection a new query is on is picked in a sheet', (
      tester,
    ) async {
      final rig = await _open(
        tester,
        size: phone,
        databases: const [
          orders,
          DbConnection(
            id: 'other',
            kind: DbKind.postgres,
            hostId: 'mine',
            port: 5432,
            name: 'other',
          ),
        ],
      );
      await _tap(tester, _row('New query'));
      expect(option('orders · postgres'), findsOneWidget);
      await _tap(tester, option('other · postgres'));
      expect(rig.sessions.dbTabs.single.db.id, 'other');
      expect(find.byType(DbQueryPage), findsOneWidget);
    });

    testWidgets('the workspace switcher opens a sheet', (tester) async {
      await _open(tester, size: phone);
      await _tap(tester, _row('my box'));
      expect(option('New workspace…'), findsOneWidget);
    });

    testWidgets('a query runs, is saved and left behind, on a small phone', (
      tester,
    ) async {
      final rig = await _open(tester, size: const Size(360, 640));
      await _tap(tester, _row('New query'));
      expect(find.byType(DbQueryPage), findsOneWidget);
      await _type(tester, 'SELECT * FROM orders');
      final run = button('Run');
      expect(height(tester, run), greaterThanOrEqualTo(44));
      rig.server.engine
        ..hold = Completer<void>()
        ..stoppable = true;
      await _tap(tester, _shown('Run'));
      expect(height(tester, button('Cancel')), greaterThanOrEqualTo(44));
      rig.server.engine.hold!.complete();
      await _settle(tester);
      expect(find.byKey(const ValueKey('sql-note')), findsOneWidget);
      expect(
        height(
          tester,
          find.byWidgetPredicate(
            (w) => w is TuiIconButton && w.tooltip == 'Run again',
          ),
        ),
        greaterThanOrEqualTo(44),
      );
      expect(height(tester, button('Save')), greaterThanOrEqualTo(44));

      await _type(tester, 'SELECT created_at FROM orders');
      await _tap(tester, _shown('Run'));
      expect(find.byKey(const ValueKey('sql-error')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _tap(tester, find.byTooltip('More'));
      expect(option('Run all'), findsOneWidget);
      expect(option('Export result…'), findsOneWidget);
      await _tap(tester, option('History'));
      expect(find.byType(TuiSheetOption), findsNothing);
      await back(tester);

      // Closing the edited tab asks in a sheet.
      final close = find.bySemanticsLabel('Close New query •');
      await _tap(tester, close);
      expect(find.byType(TuiSheet), findsOneWidget);
      await _tap(tester, button('Keep editing'));
      expect(rig.sessions.dbTabs, hasLength(1));
      await _tap(tester, close);
      await _tap(tester, button('Discard'));
      expect(rig.sessions.dbTabs, isEmpty);
    });
  });

  group('the connection editor', () {
    const second = HostProfile(
      id: 'two',
      label: 'other box',
      host: '10.0.0.6',
      username: 'me',
    );

    Finder tile(String kind) => find.byKey(ValueKey('engine-$kind'));
    // Labels are drawn in capitals; a field is found by the label it was given.
    Finder field(String label) => find.descendant(
      of: find.byWidgetPredicate((w) => w is TuiField && w.label == label),
      matching: find.byType(TextFormField),
    );
    Finder label(String text) => find.byWidgetPredicate(
      (w) => w is Text && w.data?.toLowerCase() == text.toLowerCase(),
    );
    Finder dropdown(String label) =>
        find.byWidgetPredicate((w) => w is TuiDropdown && w.label == label);
    String valueOf(WidgetTester tester, String label) => tester
        .widget<TextField>(
          find.descendant(
            of: find.byWidgetPredicate(
              (w) => w is TuiField && w.label == label,
            ),
            matching: find.byType(TextField),
          ),
        )
        .controller!
        .text;
    Future<void> openAdd(WidgetTester tester) =>
        _tap(tester, _sidebarSaid('Add database'));

    Finder chip(String column) => find.byKey(ValueKey('mask-$column'));
    Finder segment(String label) =>
        find.byWidgetPredicate((w) => w is TuiButton && w.label == label);
    final production = DbConnection(
      id: 'orders',
      kind: DbKind.postgres,
      hostId: 'mine',
      port: 5432,
      name: 'orders',
      database: 'shop',
      safety: DbSafety.defaultsFor(DbEnvironment.production),
    );

    Future<void> openEdit(WidgetTester tester) async {
      await _rightClick(tester, _row('orders · postgres'));
      await _tap(tester, find.text('Edit…'));
    }

    Future<void> scrolled(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await _settle(tester);
      await _tap(tester, finder);
    }

    testWidgets('AI access asks by default, with its masked columns, and a '
        'column can be taken off and another added', (tester) async {
      await _open(tester);
      await openEdit(tester);
      expect(find.text('AI access'), findsOneWidget);
      expect(find.text('Masked columns'), findsOneWidget);
      expect(
        find.text('An alias or an expression can get past name masking.'),
        findsOneWidget,
      );
      for (final column in ['password', 'token', 'secret', 'email']) {
        expect(chip(column), findsOneWidget);
      }
      expect(
        find.text('Results are sent to Anthropic with this conversation.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('ai-production-warning')), findsNothing);

      await scrolled(tester, chip('token'));
      expect(chip('token'), findsNothing);
      Future<void> add(String name) async {
        await scrolled(tester, segment('+ Add column'));
        await tester.enterText(field('Column name'), name);
        await _tap(
          tester,
          find.descendant(of: find.byType(TuiDialog), matching: segment('Add')),
        );
      }

      await add(' ssn ');
      expect(chip('ssn'), findsOneWidget);
      // Already there, whatever its case: not twice; nothing is not a column.
      await add('SSN');
      await add('  ');
      expect(chip('SSN'), findsNothing);
      await _tap(tester, segment('Save'));

      final saved = (await loadDatabases()).single;
      expect(saved.maskedColumns, ['password', 'secret', 'email', 'ssn']);
      expect(saved.aiAccess, DbAiAccess.ask);
    });

    testWidgets('Never hides the masked columns and is kept', (tester) async {
      await _open(tester);
      await openEdit(tester);
      await scrolled(tester, segment('Never'));
      expect(find.text('Masked columns'), findsNothing);
      await _tap(tester, segment('Save'));
      expect((await loadDatabases()).single.aiAccess, DbAiAccess.never);

      await openEdit(tester);
      expect(find.text('Masked columns'), findsNothing);
      await scrolled(tester, segment('Ask'));
      expect(find.text('Masked columns'), findsOneWidget);
    });

    testWidgets('a production connection warns that results go to Claude, '
        'unless it is Never', (tester) async {
      await _open(tester, databases: [production]);
      await openEdit(tester);
      expect(
        find.text(
          'Production database. If an agent may use it, query results are '
          'sent to Claude.',
        ),
        findsOneWidget,
      );
      await scrolled(tester, segment('Never'));
      expect(find.byKey(const ValueKey('ai-production-warning')), findsNothing);
    });

    testWidgets('on a phone the column is added from a sheet', (tester) async {
      await _open(tester, size: const Size(390, 780), databases: [production]);
      await tester.longPress(_row('orders · postgres'));
      await _settle(tester);
      await _tap(tester, find.widgetWithText(TuiSheetOption, 'Edit…'));
      expect(
        find.text(
          'Production database. If you allow it, query results are sent to '
          'Claude.',
        ),
        findsOneWidget,
      );
      expect(tester.getSize(chip('email')).height, greaterThanOrEqualTo(44));
      await scrolled(tester, segment('+ Add column'));
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.enterText(field('Column name'), 'phone');
      await _tap(
        tester,
        find.descendant(of: find.byType(BottomSheet), matching: segment('Add')),
      );
      expect(chip('phone'), findsOneWidget);
    });

    testWidgets('on a desktop it is a dialog: engines, fields, safety', (
      tester,
    ) async {
      await _open(tester);
      await openAdd(tester);
      expect(find.byType(Dialog), findsOneWidget);
      expect(inDialog(find.text('Add database')), findsOneWidget);
      expect(
        inDialog(find.text('Reached directly or through a saved host.')),
        findsOneWidget,
      );
      expect(inDialog(find.text('Import URI')), findsOneWidget);
      for (final kind in DbKind.values) {
        expect(tile(kind.name), findsOneWidget, reason: kind.name);
      }
      // Fields on the left, the safety part to their right.
      final host = tester.getTopLeft(find.byType(DropdownField<String>));
      final safety = tester.getTopLeft(find.text('SAFETY'));
      expect(safety.dx, greaterThan(host.dx + 300));
      expect(dropdown('Environment'), findsOneWidget);
      expect(find.text('Read-only'), findsOneWidget);
      expect(dropdown('Safe mode'), findsOneWidget);
      expect(find.text('Trusted for good'), findsOneWidget);
      expect(find.text('Delete'), findsNothing, reason: 'nothing to delete');

      await _tap(tester, inDialog(find.text('Cancel')));
      expect(find.byType(Dialog), findsNothing);
      expect(await loadDatabases(), hasLength(1));
    });

    testWidgets('an engine takes its port, and SQLite asks for a file', (
      tester,
    ) async {
      await _open(tester);
      await openAdd(tester);
      expect(valueOf(tester, 'Port'), '5432');
      await _tap(tester, tile('mysql'));
      expect(valueOf(tester, 'Port'), '3306');
      await _tap(tester, tile('sqlite'));
      // A phone's SQLite file is a host's.
      expect(inDialog(label('File on the host')), findsOneWidget);
      expect(inDialog(label('Address')), findsNothing);
      // (`password` is also a masked column of the AI part.)
      expect(field('Password'), findsNothing);
      expect(find.text("Create the file if it doesn't exist"), findsOneWidget);
      await _tap(tester, tile('mongo'));
      expect(inDialog(label('Authentication database')), findsOneWidget);
      await _tap(tester, tile('redis'));
      expect(inDialog(label('Database number')), findsOneWidget);
    });

    testWidgets(
      'Save with its host deleted says so, in a toast and the field',
      (tester) async {
        await _open(tester, hosts: [second]);
        await tester.longPress(_row('orders · postgres'));
        await _settle(tester);
        await _tap(tester, find.text('Edit…'));
        await _tap(tester, inDialog(find.text('Save')));
        expect(
          find.text('Its host was deleted. Pick another, or clear it.'),
          findsNWidgets(2),
        );
        expect(find.byType(Dialog), findsOneWidget);
        expect((await loadDatabases()).single.hostId, 'mine');
      },
    );

    testWidgets('a bad port and a bad Redis number are named under theirs', (
      tester,
    ) async {
      await _open(tester);
      await openAdd(tester);
      await _tap(tester, tile('redis'));
      await tester.enterText(
        find.widgetWithText(TextFormField, '6379'),
        '70000',
      );
      await tester.enterText(field('Database number'), 'cache');
      await _tap(tester, inDialog(find.text('Save')));
      expect(find.text('Port must be between 1 and 65535'), findsOneWidget);
      expect(find.text('A number, like 0'), findsOneWidget);
    });

    testWidgets(
      'Production opens read-only at level 3, trusted for a session',
      (tester) async {
        await _open(tester);
        await openAdd(tester);
        await _tap(tester, dropdown('Environment'));
        await _tap(tester, find.text('Production').last);
        expect(
          find.text(
            'Production connections can be trusted for a session only.',
          ),
          findsOneWidget,
        );
        expect(find.text('3 · Confirm data changes'), findsOneWidget);
        expect(
          tester
              .widget<TuiSwitch>(find.widgetWithText(TuiSwitch, 'Read-only'))
              .value,
          isTrue,
        );
        await tester.enterText(field('Name'), 'billing');
        await _tap(tester, inDialog(find.text('Save')));
        expect(find.byType(Dialog), findsNothing);
        final saved = (await loadDatabases()).firstWhere(
          (db) => db.name == 'billing',
        );
        expect(saved.safety.env, DbEnvironment.production);
        expect(saved.safety.readOnly, isTrue);
        expect(saved.safety.level, 3);
        expect(_row('billing · postgres'), findsOneWidget);
      },
    );

    testWidgets('Import URI fills the fields, and says why it refuses one', (
      tester,
    ) async {
      await _open(tester);
      await openAdd(tester);
      await _tap(tester, inDialog(find.text('Import URI')));
      // The board's card: 480 wide, as tall as its one field and no more.
      final card = tester.getSize(find.byType(TuiRaised).last);
      expect(card.width, 480);
      expect(card.height, lessThan(320));
      await tester.enterText(
        field('URI'),
        'mongodb+srv://u@cluster.example/app',
      );
      await _tap(tester, find.text('Import'));
      expect(find.textContaining('mongodb+srv'), findsWidgets);
      expect(find.text('Import'), findsOneWidget, reason: 'still asking');
      await tester.enterText(field('URI'), 'mysql://app@db.local:3307/shop');
      await _tap(tester, find.text('Import'));
      expect(valueOf(tester, 'Port'), '3307');
      expect(valueOf(tester, 'Address'), 'db.local');
      expect(valueOf(tester, 'User'), 'app');
      expect(valueOf(tester, 'Database'), 'shop');
    });

    testWidgets('editing: Delete at the bottom left asks, then deletes', (
      tester,
    ) async {
      await _open(tester);
      await _rightClick(tester, _row('orders · postgres'));
      await _tap(tester, find.text('Edit…'));
      expect(inDialog(find.text('Edit database')), findsOneWidget);
      final delete = tester.getTopLeft(inDialog(find.text('Delete')));
      final save = tester.getTopLeft(inDialog(find.text('Save')));
      expect(delete.dx, lessThan(save.dx));
      expect((delete.dy - save.dy).abs(), lessThan(8));

      await _tap(tester, inDialog(find.text('Delete')));
      expect(find.text('Delete this database?'), findsOneWidget);
      expect(find.text('Delete database'), findsNothing);
      expect(
        find.text(
          'Its saved password goes too. Nothing changes on the server.',
        ),
        findsOneWidget,
      );
      await _tap(tester, find.text('Cancel').last);
      expect(await loadDatabases(), hasLength(1));
      await _tap(tester, inDialog(find.text('Delete')));
      await _tap(tester, find.text('Delete').last);
      expect(await loadDatabases(), isEmpty);
      expect(find.byType(Dialog), findsNothing);
    });

    group('on a phone', () {
      const phone = Size(390, 780);

      testWidgets('it is a page: back and Save above, engines two to a row', (
        tester,
      ) async {
        await _open(tester, size: phone);
        await _tap(tester, find.bySemanticsLabel('Add connection'));
        expect(find.byType(Dialog), findsNothing);
        expect(find.text('Add database'), findsOneWidget);
        expect(find.byTooltip('Back'), findsOneWidget);
        expect(find.text('Save'), findsOneWidget);
        final y = {
          for (final kind in DbKind.values)
            kind.name: tester.getTopLeft(tile(kind.name)),
        };
        expect(y['postgres']!.dy, y['mysql']!.dy);
        expect(y['mariadb']!.dy, y['sqlite']!.dy);
        expect(y['mongo']!.dy, y['redis']!.dy);
        expect(y['mariadb']!.dy, greaterThan(y['postgres']!.dy));
        expect(y['mysql']!.dx, greaterThan(y['postgres']!.dx));
        // Import URI above the engines; the safety part last.
        expect(
          tester.getTopLeft(find.text('Import URI')).dy,
          lessThan(y['postgres']!.dy),
        );
        await tester.dragUntilVisible(
          find.text('Trusted for good'),
          find.byType(SingleChildScrollView).last,
          const Offset(0, -200),
        );
        expect(find.text('SAFETY'), findsOneWidget);
        await _tap(tester, find.byTooltip('Back'));
        expect(find.text('Add database'), findsNothing);
      });

      testWidgets('Import URI is a sheet that shows the refusal', (
        tester,
      ) async {
        await _open(tester, size: phone);
        await _tap(tester, find.bySemanticsLabel('Add connection'));
        await _tap(tester, find.text('Import URI'));
        expect(find.byType(BottomSheet), findsOneWidget);
        await tester.enterText(field('URI'), 'rediss://cache.example:6380/0');
        await _tap(tester, find.text('Import'));
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(find.textContaining('rediss'), findsWidgets);
        await tester.enterText(field('URI'), 'redis://cache.example:6380/2');
        await _tap(tester, find.text('Import'));
        expect(find.byType(BottomSheet), findsNothing);
        expect(valueOf(tester, 'Port'), '6380');
        expect(valueOf(tester, 'Database number'), '2');
      });

      testWidgets('editing: Delete is the last item, and it asks', (
        tester,
      ) async {
        await _open(tester, size: phone);
        await tester.longPress(_row('orders · postgres'));
        await _settle(tester);
        await _tap(tester, find.widgetWithText(TuiSheetOption, 'Edit…'));
        expect(find.text('Edit database'), findsOneWidget);
        await tester.dragUntilVisible(
          find.text('Delete'),
          find.byType(SingleChildScrollView).last,
          const Offset(0, -200),
        );
        expect(
          tester.getTopLeft(find.text('Delete')).dy,
          greaterThan(tester.getTopLeft(find.text('Trusted for good')).dy),
        );
        await _tap(tester, find.text('Delete'));
        expect(find.text('Delete this database?'), findsOneWidget);
        await _tap(tester, find.text('Delete').last);
        expect(await loadDatabases(), isEmpty);
      });
    });
  });

  testWidgets("an agent's read opens in a query tab and runs once; a write is "
      'only filled in', (tester) async {
    final rig = await _open(tester);
    openStatement(
      rig.sessions,
      orders,
      'SELECT id FROM orders',
      hostName: 'my box',
      run: true,
    );
    await _settle(tester);
    expect(rig.server.engine.runs, ['SELECT id FROM orders']);
    final read = rig.sessions.activeDb!.view! as QueryTabView;
    expect(read.runOnce, false);

    openStatement(
      rig.sessions,
      orders,
      'DELETE FROM orders',
      hostName: 'my box',
      run: false,
    );
    await _settle(tester);
    expect(rig.sessions.activeDb!.draft, 'DELETE FROM orders');
    expect(rig.server.engine.runs, hasLength(1));
  });

  // #1160: the Home page opened v1's full-page editor, not v2's.
  group('the editor from the Home page', () {
    Finder onHome(Finder f) =>
        find.descendant(of: find.byType(HostsPage), matching: f);
    final card = find.byWidgetPredicate(
      (w) => w is HomeRow && w.title == 'orders',
    );

    Future<void> tapOnHome(WidgetTester tester, Finder f) async {
      await Scrollable.ensureVisible(tester.element(onHome(f)), alignment: .5);
      await _settle(tester);
      await _tap(tester, onHome(f));
    }

    Future<void> addFromHome(WidgetTester tester) =>
        tapOnHome(tester, find.bySemanticsLabel('Add database'));

    Future<void> editFromHome(WidgetTester tester) async {
      await tapOnHome(
        tester,
        find.descendant(
          of: card,
          matching: find.byType(TuiMenuButton<VoidCallback>),
        ),
      );
      await _tap(tester, find.text('Edit'));
    }

    testWidgets("in a window its tile and a card's Edit open the dialog, "
        'with all the page had', (tester) async {
      await _open(tester);
      await addFromHome(tester);
      expect(inDialog(find.text('Add database')), findsOneWidget);
      expect(inDialog(find.text('Delete')), findsNothing);
      await _tap(tester, inDialog(find.text('Cancel')));

      await editFromHome(tester);
      expect(inDialog(find.text('Edit database')), findsOneWidget);
      expect(inDialog(find.text('Import URI')), findsOneWidget);
      expect(inDialog(find.text('SAFETY')), findsOneWidget);
      expect(inDialog(find.byType(DbAiAccessForm)), findsOneWidget);
      await _tap(tester, inDialog(find.text('Delete')));
      await _tap(tester, find.text('Delete').last);
      expect(await loadDatabases(), isEmpty);
      expect(find.byType(Dialog), findsNothing);
      expect(card, findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('under the phone width they open the phone page', (
      tester,
    ) async {
      await _open(tester, size: const Size(390, 780), mode: false);
      await addFromHome(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(find.text('Add database'), findsOneWidget);
      await _tap(tester, find.byTooltip('Back'));

      await editFromHome(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(find.text('Edit database'), findsOneWidget);
      expect(find.text('Import URI'), findsOneWidget);
      expect(find.text('SAFETY'), findsOneWidget);
      expect(find.byType(DbAiAccessForm), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
    });
  });
}
