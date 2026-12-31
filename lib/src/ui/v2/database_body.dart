import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/host_repository.dart';
import '../../data/profile_store.dart';
import '../../data/secret_store.dart';
import '../../db/db_links.dart';
import '../../db/db_session.dart';
import '../../db/history/favorite_queries.dart';
import '../../db/safety/safety_settings.dart' show DbEnvironment;
import '../../db/sql_engine.dart' show SqlRelation, SqlRelationKind;
import '../../models/host_profile.dart';
import '../../platform.dart';
import '../../session/session_manager.dart';
import '../db_browser_page.dart' show DbOpener;
import '../db_editor_page.dart';
import '../db_tab_pages.dart' show connectShared;
import '../tabs_shell.dart';
import '../termul/tui_on_colour.dart';
import '../termul/tui_row_close.dart';
import '../terminal_page.dart' show openUrl;
import '../toast.dart';
import '../tui.dart';
import 'home_mode.dart';
import 'home_store.dart';
import 'shell_scope.dart';
import 'sidebar_mode.dart';
import 'open_tabs.dart';
import 'sidebar_row.dart';

/// The sidebar's Database mode: the profile's connections, those with no host
/// first under This computer, then those of the host Home picks, each opening
/// into its tables, collections or keys, and the saved queries under them. On a phone it is the body of a whole screen:
/// rows and buttons sized for a finger, a sheet for each menu and question.
/// The shell brings a tab opened from here over it.
class DatabaseModeBody extends SidebarModeBody {
  DatabaseModeBody({
    required this.store,
    required this.sessions,
    required this.repository,
    required this.secrets,
    required this.open,
    required this.noHosts,
    FavoriteQueries? favorites,
  }) : favorites = favorites ?? PrefsFavoriteQueries();

  static const bodyKey = ValueKey('database-body');

  final HomeStore store;
  final SessionManager sessions;
  final HostRepository repository;
  final SecretStore secrets;
  final DbOpener open;

  /// Whether the profile showing has no host saved.
  final bool Function() noHosts;
  final FavoriteQueries favorites;

  _Model? _made;
  _Model get _model => _made ??= _Model(this);

  @override
  Widget build(BuildContext context) {
    final model = _model..touch = ShellScope.phone(context);
    final touch = model.touch;
    return ListenableBuilder(
      listenable: Listenable.merge([model, store, sessions, sessions.dbLinks]),
      builder: (context, _) {
        final host = noHosts() ? null : store.host;
        return Column(
          key: bodyKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 8),
            // A connection needs no workspace: a wide window whose host has
            // none shows the connections alone.
            if (host != null &&
                (touch || !store.known || store.workspace != null))
              HostHeader(store: store, touch: touch),
            if (model.databases != null) Expanded(child: _list(context, model)),
          ],
        );
      },
    );
  }

  /// What the sidebar's sections are built again for.
  Listenable get changes =>
      Listenable.merge([_model, sessions, sessions.dbLinks]);

  /// Home's Databases in the sidebar: every connection in one list, its tree
  /// under its row, then the saved queries. With [open], a row of an open tab
  /// stands for it.
  Widget homeSection(BuildContext context, [SidebarTabs? open]) =>
      _section(open, (model) => model.homeRows(context));

  /// A workspace's: the connections that are open and [where] takes, [of]
  /// naming each one's project on its second line. Built at once, not later by
  /// a builder: the sidebar asks which tabs these rows stand for before it
  /// lists the others.
  List<Widget> openRows(
    BuildContext context,
    SidebarTabs? open, {
    required bool Function(DbConnection db) where,
    String? Function(DbConnection db)? of,
    Color? colour,
    bool touch = false,
  }) {
    final model = _model
      ..touch = touch
      ..open = open
      ..of = of
      ..colour = colour;
    final rows = model.openRows(context, where);
    model
      ..open = null
      ..of = null
      ..colour = null;
    return rows;
  }

  /// Built at once, as [openRows] is.
  Widget _section(SidebarTabs? open, List<Widget> Function(_Model) rows) {
    final model = _model
      ..touch = false
      ..open = open;
    final column = Column(
      key: bodyKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows(model),
    );
    model.open = null;
    return column;
  }

  /// The saved connections, one to open picked from a menu under [anchor], or
  /// from a [sheet]; with none saved, the way to add one. An [anchor] still
  /// sliding to its place is [slid] from it when asked, and the menu opens at
  /// the place.
  Future<void> pickDatabase(
    BuildContext anchor, {
    required bool sheet,
    double Function()? slid,
  }) async {
    final model = _model;
    if (model.databases == null) await model.load();
    if (!anchor.mounted) return;
    final all = model.databases == null ? const <DbConnection>[] : model.shown;
    if (all.isEmpty) return model.add(anchor);
    final box = anchor.findRenderObject()! as RenderBox;
    await showModeActions(
      anchor,
      // Asked now: a first read of the list takes as long as the slide.
      box
          .localToGlobal(Offset(0, box.size.height))
          .translate(-(slid?.call() ?? 0), 0),
      [
        for (final db in all)
          menuAction(_Model._title(db), () => model.openDatabase(db)),
        const TuiMenuDivider(),
        menuAction('Add connection…', () => unawaited(model.add(anchor))),
      ],
      sheet: sheet,
    );
  }

  @override
  void dispose() => _made?.dispose();

  Widget _list(BuildContext context, _Model model) {
    final rows = [
      SidebarSection(
        'Connections',
        add: 'Add connection',
        onAdd: () => unawaited(model.add(context)),
        touch: model.touch,
      ),
      if (model.databases!.isEmpty)
        _NoConnections(
          onAdd: () => unawaited(model.add(context)),
          touch: model.touch,
        )
      else
        ...model.everyRow(context),
    ];
    return ListView.builder(
      // A tab covering a phone's screen disposes it: back comes to the same
      // place.
      key: const PageStorageKey('database-rows'),
      itemCount: rows.length,
      itemBuilder: (context, i) => rows[i],
    );
  }
}

/// What the server holds, as read over one connection.
class _Tree {
  /// The session it was read over; another one reads again.
  DbSession? session;
  var loading = false;
  String? error;

  /// A SQL connection's tables and views.
  List<SqlRelation>? relations;

  /// MongoDB's collections by database, or Redis's keys under one blank one.
  Map<String, List<DbObject>>? objects;
  var capped = false;
}

class _Model extends ChangeNotifier {
  _Model(this.body) {
    databasesChanged.addListener(load);
    favoritesChanged.addListener(load);
    profileStore.addListener(load);
    body.repository.changes.addListener(load);
    _links.addListener(_readOpen);
    load();
  }

  final DatabaseModeBody body;
  SessionManager get _sessions => body.sessions;
  DbLinks get _links => body.sessions.dbLinks;

  /// The profile's saved databases; null until read.
  List<DbConnection>? databases;
  List<HostProfile> _hosts = const [];
  List<(DbConnection, FavoriteQuery)> queries = const [];

  /// Connections opened, and the nodes turned from how they start out.
  final _open = <String>{};
  final _turned = <String>{};
  final _trees = <String, _Tree>{};

  /// The row whose menu is up.
  String? _menuFor;

  var _disposed = false;
  var _attempt = 0;

  /// On a phone, as last built.
  var touch = false;

  /// While a sidebar listing the window's tabs builds its rows.
  SidebarTabs? open;

  /// While a sidebar builds its rows: the project of each, to be named.
  String? Function(DbConnection db)? of;

  /// And the colour of the project they are built for.
  Color? colour;

  /// Whether the saved queries have rows where the connections do.
  var _savedShown = false;

  void openDatabase(DbConnection db) => _sessions.openDb(
    db,
    db.displayName(_hosts.where((h) => h.id == db.hostId).firstOrNull),
    hostName: _hostName(db),
  );

  /// The tab open on [view] of [db], whether or not the sidebar lists tabs.
  DbTab? _tabOn(DbConnection db, bool Function(DbTabView? view) shows) =>
      _sessions.dbTabs
          .where((tab) => tab.db.id == db.id && shows(tab.view))
          .firstOrNull;

  /// The open tab showing [view] of [db], where the sidebar lists it.
  ShellTab? _held(DbConnection db, bool Function(DbTabView? view) shows) {
    final tab = _tabOn(db, shows);
    return tab == null ? null : open?.row(dbTabId(tab));
  }

  @override
  void dispose() {
    _disposed = true;
    databasesChanged.removeListener(load);
    favoritesChanged.removeListener(load);
    profileStore.removeListener(load);
    body.repository.changes.removeListener(load);
    _links.removeListener(_readOpen);
    super.dispose();
  }

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    final attempt = ++_attempt;
    // A save tells before it is done.
    await null;
    final all = [
      for (final db in await loadDatabases())
        if (profileStore.shows(db.profileId)) db,
    ];
    final hosts = await body.repository.load();
    final saved = <(DbConnection, FavoriteQuery)>[
      for (final db in all)
        if (db.kind.isSql)
          for (final query in await body.favorites.list(db.id)) (db, query),
    ];
    if (_disposed || attempt != _attempt) return;
    databases = all;
    _hosts = hosts;
    queries = saved;
    _tell();
  }

  /// Those with no host, then those of the host Home picks, then the rest,
  /// each as saved.
  List<DbConnection> get shown {
    final mine = body.store.host?.id;
    return [
      for (final db in databases!)
        if (db.direct) db,
      for (final db in databases!)
        if (!db.direct && db.hostId == mine) db,
      for (final db in databases!)
        if (!db.direct && db.hostId != mine) db,
    ];
  }

  /// The connections with no host under one row of their own, open until
  /// closed; nothing where there are none.
  List<Widget> thisMachineGroup(BuildContext context) {
    final direct = [
      for (final db in shown)
        if (db.direct) db,
    ];
    if (direct.isEmpty) return const [];
    const node = 'this-machine';
    return [
      _node(
        node,
        thisMachineTitle,
        0,
        byDefault: true,
        bold: true,
        icon: isDesktop ? Icons.desktop_windows_outlined : Icons.smartphone,
      ),
      if (_isOpen(node, true))
        for (final db in direct)
          for (final row in connection(context, db))
            Padding(
              padding: const EdgeInsets.only(left: SidebarRow.indent),
              child: row,
            ),
    ];
  }

  List<Widget> homeRows(BuildContext context) {
    final all = databases;
    final none = all != null && all.isEmpty;
    void addOne() => unawaited(add(context));
    return [
      SidebarSection(
        'Databases',
        add: none ? null : 'Add database',
        onAdd: addOne,
      ),
      if (none)
        SidebarRow(
          label: 'Add database',
          icon: Icons.add,
          logName: 'Add database',
          onTap: addOne,
        )
      else if (all != null)
        ...everyRow(context),
    ];
  }

  /// Every connection, then the saved queries.
  List<Widget> everyRow(BuildContext context) {
    _savedShown = true;
    // Built first: their rows hold their tabs before a connection's row takes
    // what is left of its own.
    final saved = savedQueries(context);
    return [
      ...thisMachineGroup(context),
      for (final db in shown)
        if (!db.direct) ...connection(context, db),
      ...saved,
    ];
  }

  /// The tab [db]'s row stands for: its browser, else the first of its queries
  /// that no saved query's row stands for.
  DbTab? _own(DbConnection db) {
    DbTab? query;
    for (final tab in _sessions.dbTabs) {
      if (tab.db.id != db.id) continue;
      final view = tab.view;
      if (view == null) return tab;
      if (query == null &&
          view is QueryTabView &&
          !(_savedShown && queries.any((q) => q.$2.id == view.favorite))) {
        query = tab;
      }
    }
    return query;
  }

  /// Connected, on the way or in trouble, or with a tab of its own.
  List<Widget> openRows(
    BuildContext context,
    bool Function(DbConnection db) where,
  ) {
    bool isOpen(DbConnection db) {
      final link = _links.of(db.id);
      return link.state != DbLinkState.off ||
          link.dropped ||
          _sessions.dbTabs.any((tab) => tab.db.id == db.id);
    }

    _savedShown = false;
    return [
      if (databases != null)
        for (final db in shown)
          if (where(db) && isOpen(db)) ...connection(context, db),
    ];
  }

  List<Widget> savedQueries(BuildContext context) => [
    if (sql.isNotEmpty) ...[
      SidebarSection('Saved queries', touch: touch),
      for (final (db, query) in queries) savedQuery(context, db, query),
      Builder(
        builder: (row) => SidebarRow(
          label: 'New query',
          icon: Icons.add,
          touch: touch,
          logName: 'New query',
          onTap: () => unawaited(newQuery(row)),
        ),
      ),
    ],
  ];

  List<DbConnection> get sql => [
    for (final db in shown)
      if (db.kind.isSql) db,
  ];

  String _hostName(DbConnection db) =>
      db.hostName(_hosts.where((h) => h.id == db.hostId).firstOrNull);

  static String _title(DbConnection db) => db.name.trim().isEmpty
      ? db.kind.name
      : '${db.name.trim()} · ${db.kind.name}';

  /// Over the app's navigator: a host key is asked about even once this
  /// screen is covered.
  Future<void> _connect(BuildContext context, DbConnection db) => connectShared(
    Navigator.of(context, rootNavigator: true).context,
    _links,
    db,
    body.open,
  );

  /// Reads the tree of every open connection that is up and has none.
  void _readOpen() {
    for (final db in databases ?? const <DbConnection>[]) {
      final session = _links.of(db.id).session;
      if (session != null &&
          _open.contains(db.id) &&
          _trees[db.id]?.session != session) {
        unawaited(_readTree(db, session));
      }
    }
  }

  Future<void> _readTree(DbConnection db, DbSession session) async {
    final tree = _trees[db.id] ??= _Tree();
    tree
      ..session = session
      ..loading = true
      ..error = null;
    _tell();
    try {
      if (db.kind.isSql) {
        final relations = await session.sql!.relations();
        if (tree.session != session) return;
        tree.relations = relations;
      } else {
        final objects = await session.objects('');
        if (tree.session != session) return;
        tree
          ..objects = objects
          ..capped = session.capped(objects);
      }
    } catch (error) {
      if (tree.session != session) return;
      tree.error = '$error';
    }
    tree.loading = false;
    _tell();
  }

  void _tapConnection(BuildContext context, DbConnection db) {
    final link = _links.of(db.id);
    switch (link.state) {
      case DbLinkState.connecting:
        return;
      case DbLinkState.off || DbLinkState.failed:
        _open.add(db.id);
        unawaited(_connect(context, db));
      case DbLinkState.on:
        if (!_open.remove(db.id)) {
          _open.add(db.id);
          // Opened again, it is read again.
          unawaited(_readTree(db, link.session!));
        }
    }
    _tell();
  }

  /// A connection's row, which stands for its own tab, what it says of itself,
  /// its further queries and its tree.
  List<Widget> connection(BuildContext context, DbConnection db) {
    final link = _links.of(db.id);
    final unfolded = _open.contains(db.id) && link.state == DbLinkState.on;
    final list = open;
    // With no list of tabs here, the row opens and folds the connection alone.
    final own = list == null ? null : _own(db);
    final held = own == null ? null : list?.row(dbTabId(own));
    final close = held == null ? null : list!.close(held);
    final front = own != null && _sessions.activeDb == own;
    // Built ahead, its tables' rows taking their tabs.
    final tree = unfolded ? _tree(context, db) : const <Widget>[];
    // Its further queries, listed under it. A table's tab with no row, its
    // tree folded, stays with the rest of the tabs.
    final ids = {
      for (final tab in _sessions.dbTabs)
        if (tab.db.id == db.id && tab.view is! TableTabView) dbTabId(tab),
    };
    final more = [
      for (final tab in list?.unclaimed ?? const <ShellTab>[])
        if (ids.contains(tab.id)) list!.row(tab.id)!,
    ];
    final host = _hostName(db);
    final signIn = link.signIn;
    final failed = link.state == DbLinkState.failed;
    final state = switch (link.state) {
      DbLinkState.on => null,
      DbLinkState.connecting =>
        signIn == null ? 'Connecting…' : 'Sign in to go on',
      DbLinkState.failed =>
        _refused('${link.error}') ? 'Auth failed' : 'Connection failed',
      // Under This computer an address alone says so.
      DbLinkState.off => db.direct ? null : 'Not connected',
    };
    // Under This computer a row says where it dials instead.
    final where = !db.direct
        ? host
        : db.kind == DbKind.sqlite
        ? db.database
        : '${db.address}:${db.port}';
    final status = [where, ?state, ?of?.call(db)].join(' · ');
    // The row is built later, when the sidebar has moved on to the next.
    final tint = colour;
    return [
      Builder(
        builder: (row) {
          final p = TermulThemeData.of(row).palette;
          final dot = switch (link.state) {
            DbLinkState.on => p.green,
            DbLinkState.failed => p.red,
            _ => p.dim,
          };
          return _menu(
            (at) => _connectionMenu(
              context,
              db,
              at,
              held == null ? const [] : list!.menu(held),
            ),
            SidebarRow(
              label: _title(db),
              bold: true,
              touch: touch,
              chevron: unfolded ? SidebarChevron.open : SidebarChevron.closed,
              chevronAtEnd: true,
              // With a tab, a tap on the row goes to it and the chevron folds.
              onChevron: own == null ? null : () => _tapConnection(context, db),
              chevronLabel: unfolded ? 'Fold' : 'Unfold',
              icon: Icons.storage_outlined,
              colour: tint,
              selected: _menuFor == db.id || front,
              logName: 'Database connection',
              onTap: own == null
                  ? () => _tapConnection(context, db)
                  : () => _sessions.select(null, db: own),
              subtitle: _statusLine(row, db, status, failed ? p.red : p.muted),
              close: close,
              trailing: link.state == DbLinkState.connecting
                  ? const SidebarSpinner()
                  : Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Container(
                        key: ValueKey('db-dot-${db.id}'),
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: dot,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
            ),
          );
        },
      ),
      if (signIn != null)
        _under(
          TuiButton(
            label: 'Open sign-in',
            logName: 'Open sign-in',
            variant: TuiButtonVariant.secondary,
            onPressed: () => openUrl(context, signIn),
          ),
        ),
      if (failed)
        _under(
          TuiButton(
            label: 'Retry',
            logName: 'Retry database',
            variant: TuiButtonVariant.secondary,
            onPressed: () {
              _open.add(db.id);
              unawaited(_connect(context, db));
            },
          ),
        ),
      if (link.dropped)
        _under(
          TuiButton(
            label: 'Reconnect',
            logName: 'Reconnect database',
            variant: TuiButtonVariant.secondary,
            onPressed: () {
              _open.add(db.id);
              unawaited(_connect(context, db));
            },
          ),
        ),
      if (more.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(left: SidebarRow.indent),
          child: isDesktop
              ? list!.rows(more, colour: tint)
              // A finger's long press opens the sheet the tables' rows do.
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final tab in more)
                      _menu(
                        (at) => _rowMenu(context, tab.id, at, list.menu(tab)),
                        list!.tabRow(tab, colour: tint),
                      ),
                  ],
                ),
        ),
      ...tree,
    ];
  }

  static bool _refused(String error) =>
      error.toLowerCase().contains('auth') ||
      error.toLowerCase().contains('password');

  Widget _under(Widget child) => Padding(
    padding: const EdgeInsets.fromLTRB(40, 0, 8, 4),
    child: Align(
      alignment: Alignment.centerLeft,
      child: forFinger(child, touch: touch),
    ),
  );

  List<Widget> _tree(BuildContext context, DbConnection db) {
    final tree = _trees[db.id];
    if (tree == null) return const [];
    final error = tree.error;
    if (error != null) {
      return [
        _note(context, error),
        _under(
          TuiButton(
            label: 'Retry',
            logName: 'Retry list',
            variant: TuiButtonVariant.secondary,
            onPressed: () => unawaited(_readTree(db, tree.session!)),
          ),
        ),
      ];
    }
    if (tree.relations == null && tree.objects == null) {
      return [
        SidebarRow(
          label: 'Loading…',
          touch: touch,
          depth: 1,
          chevron: SidebarChevron.loading,
        ),
      ];
    }
    return switch (db.kind) {
      DbKind.mongo => _collections(context, db, tree),
      DbKind.redis => _keys(context, db, tree),
      _ => _tables(context, db, tree.relations!),
    };
  }

  Widget _note(BuildContext context, String text) => Builder(
    builder: (context) => Padding(
      padding: const EdgeInsets.fromLTRB(26, 4, 8, 4),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall!.copyWith(
          fontSize: 11,
          color: TermulThemeData.of(context).palette.dim,
        ),
      ),
    ),
  );

  bool _isOpen(String node, bool byDefault) =>
      _turned.contains(node) != byDefault;

  Widget _node(
    String node,
    String label,
    int depth, {
    required bool byDefault,
    IconData? icon,
    bool bold = false,
  }) => SidebarRow(
    label: label,
    bold: bold,
    depth: depth,
    touch: touch,
    chevron: _isOpen(node, byDefault)
        ? SidebarChevron.open
        : SidebarChevron.closed,
    icon: icon,
    logName: 'Database node',
    onTap: () {
      if (!_turned.remove(node)) _turned.add(node);
      _tell();
    },
  );

  /// Tables under their database, with PostgreSQL's schemas between.
  List<Widget> _tables(
    BuildContext context,
    DbConnection db,
    List<SqlRelation> relations,
  ) {
    final groups = <String, List<SqlRelation>>{};
    for (final relation in relations) {
      (groups[relation.schema] ??= []).add(relation);
    }
    final database = (db.database.isEmpty ? db.kind.database : db.database)
        .split('/')
        .last;
    final rows = <Widget>[];
    if (relations.isEmpty) return [_note(context, 'No tables')];
    void list(List<SqlRelation> tables, int depth) {
      for (final table in tables) {
        rows.add(_table(context, db, table, depth));
      }
    }

    if (db.kind == DbKind.postgres) {
      final node = '${db.id}/';
      rows.add(_node(node, database, 1, byDefault: true));
      if (!_isOpen(node, true)) return rows;
      for (final MapEntry(key: schema, value: tables) in groups.entries) {
        final node = '${db.id}/$schema';
        final byDefault = schema == 'public' || groups.length == 1;
        rows.add(
          _node(
            node,
            schema,
            2,
            byDefault: byDefault,
            icon: Icons.layers_outlined,
          ),
        );
        if (_isOpen(node, byDefault)) list(tables, 3);
      }
      return rows;
    }
    // MySQL's databases are its schemas; SQLite has its one file.
    for (final MapEntry(key: schema, value: tables) in groups.entries) {
      final node = '${db.id}/$schema';
      final byDefault = schema == database || groups.length == 1;
      rows.add(
        _node(
          node,
          db.kind == DbKind.sqlite ? database : schema,
          1,
          byDefault: byDefault,
        ),
      );
      if (_isOpen(node, byDefault)) list(tables, 2);
    }
    return rows;
  }

  Widget _table(
    BuildContext context,
    DbConnection db,
    SqlRelation table,
    int depth,
  ) {
    final view = TableTabView(table.schema, table.name);
    final row = '${db.id}/${view.key}';
    final active = _sessions.activeDb;
    void openTable() =>
        _sessions.openDb(db, table.name, view: view, hostName: _hostName(db));
    final estimate = table.rowEstimate;
    final list = open;
    final held = _held(db, (shown) => shown?.key == view.key);
    final close = held == null ? null : list!.close(held);
    final opened = _tabOn(db, (shown) => shown?.key == view.key) != null;
    return _menu(
      (at) => _rowMenu(context, row, at, [
        // A tab open on it is there to be picked, not opened.
        if (!opened)
          TuiMenuItem(
            value: openTable,
            label: 'Open',
            leading: const Icon(Icons.table_chart_outlined, size: 14),
            logName: 'Open table',
          ),
        TuiMenuItem(
          value: () => unawaited(_copy(context, table.name)),
          label: 'Copy name',
          leading: const Icon(Icons.copy_outlined, size: 14),
          logName: 'Copy table name',
        ),
        if (held != null) ...[const TuiMenuDivider(), ...list!.menu(held)],
      ]),
      SidebarRow(
        label: table.name,
        depth: depth,
        touch: touch,
        icon:
            table.kind == SqlRelationKind.view ||
                table.kind == SqlRelationKind.materializedView
            ? Icons.table_view_outlined
            : Icons.table_chart_outlined,
        selected:
            _menuFor == row ||
            (active != null &&
                active.db.id == db.id &&
                active.view?.key == view.key),
        close: close,
        // A finger's ✕ takes the count's place.
        trailing: estimate == null || (!isDesktop && close != null)
            ? null
            : _Count(rowCount(estimate)),
        logName: 'Database table',
        onTap: openTable,
      ),
    );
  }

  Future<void> _copy(BuildContext context, String name) async {
    await Clipboard.setData(ClipboardData(text: name));
    if (context.mounted) showToast(context, 'Copied');
  }

  /// The database's own browser tab, asked to show [name].
  void _browse(DbConnection db, String group, String name) {
    final host = _hosts.where((h) => h.id == db.hostId).firstOrNull;
    _sessions
        .openDb(db, db.displayName(host), hostName: db.hostName(host))
        .show
        .value = (
      group: group,
      name: name,
    );
  }

  List<Widget> _collections(BuildContext context, DbConnection db, _Tree tree) {
    final groups = tree.objects!;
    final rows = <Widget>[];
    for (final MapEntry(key: database, value: collections) in groups.entries) {
      final node = '${db.id}/$database';
      final byDefault = database == db.database || groups.length == 1;
      rows.add(_node(node, database, 1, byDefault: byDefault));
      if (!_isOpen(node, byDefault)) continue;
      for (final collection in collections) {
        rows.add(
          SidebarRow(
            label: collection.name,
            depth: 2,
            touch: touch,
            icon: Icons.table_chart_outlined,
            logName: 'Database collection',
            onTap: () => _browse(db, database, collection.name),
          ),
        );
      }
    }
    return rows.isEmpty ? [_note(context, 'No collections')] : rows;
  }

  List<Widget> _keys(BuildContext context, DbConnection db, _Tree tree) {
    final keys = [for (final list in tree.objects!.values) ...list];
    if (keys.isEmpty) return [_note(context, 'No keys')];
    return [
      for (final key in keys)
        SidebarRow(
          label: key.name,
          depth: 1,
          touch: touch,
          icon: Icons.key_outlined,
          logName: 'Database key',
          onTap: () => _browse(db, '', key.name),
        ),
      if (tree.capped)
        _note(context, 'The first ${keys.length} keys. Open one to search.'),
    ];
  }

  Widget savedQuery(
    BuildContext context,
    DbConnection db,
    FavoriteQuery query,
  ) {
    final active = _sessions.activeDb;
    final view = active?.view;
    final row = '${db.id}/favorite/${query.id}';
    void openQuery() => _sessions.openDb(
      db,
      query.name,
      view: QueryTabView(favorite: query.id),
      hostName: _hostName(db),
    );
    final list = open;
    bool mine(DbTabView? shown) =>
        shown is QueryTabView && shown.favorite == query.id;
    final held = _held(db, mine);
    final close = held == null ? null : list!.close(held);
    final opened = _tabOn(db, mine) != null;
    return _menu(
      (at) => _rowMenu(context, row, at, [
        if (!opened) ...[
          TuiMenuItem(
            value: openQuery,
            label: 'Open',
            leading: const Icon(Icons.star_outline, size: 14),
            logName: 'Open saved query',
          ),
          const TuiMenuDivider(),
        ],
        TuiMenuItem(
          value: () => unawaited(_forget(context, db, query)),
          label: 'Remove…',
          destructive: true,
          leading: const Icon(Icons.delete_outline, size: 14),
          logName: 'Remove saved query',
        ),
        if (held != null) ...[const TuiMenuDivider(), ...list!.menu(held)],
      ]),
      SidebarRow(
        label: query.name,
        touch: touch,
        icon: Icons.star_outline,
        selected:
            _menuFor == row ||
            (active?.db.id == db.id &&
                view is QueryTabView &&
                view.favorite == query.id),
        close: close,
        logName: 'Saved query',
        onTap: openQuery,
      ),
    );
  }

  Future<void> _forget(
    BuildContext context,
    DbConnection db,
    FavoriteQuery query,
  ) async {
    const title = 'Remove query';
    const message = 'Remove this saved query?';
    const detail = 'It is kept on this device only, so there is no way back.';
    final go = touch
        ? await showTuiConfirmSheet(
            Navigator.of(context, rootNavigator: true).context,
            title: title,
            message: message,
            detail: detail,
            confirmLabel: 'Remove',
            cancelLabel: 'Cancel',
            confirmVariant: TuiButtonVariant.danger,
          )
        : await showTuiConfirmDialog(
            context,
            title: title,
            message: message,
            detail: detail,
            confirmLabel: 'Remove',
            cancelLabel: 'Cancel',
          );
    if (go == true) await body.favorites.remove(db.id, query.id);
  }

  void _query(DbConnection db) => _sessions.openDb(
    db,
    'New query',
    view: QueryTabView(),
    hostName: _hostName(db),
  );

  /// An empty query on the connection in front, else the first one up, else
  /// the only one; with several to choose from, the one picked.
  Future<void> newQuery(BuildContext row) async {
    final all = sql;
    final front = _sessions.activeDb?.db.id;
    final db =
        all.where((db) => db.id == front).firstOrNull ??
        all
            .where((db) => _links.of(db.id).state == DbLinkState.on)
            .firstOrNull ??
        (all.length == 1 ? all.first : null);
    if (db != null) return _query(db);
    final box = row.findRenderObject()! as RenderBox;
    await showModeActions(row, box.localToGlobal(Offset(0, box.size.height)), [
      for (final db in all) menuAction(_title(db), () => _query(db)),
    ], sheet: touch);
  }

  /// A right-click or a long press opens [open] where it was.
  Widget _menu(Future<void> Function(Offset at) open, Widget child) =>
      GestureDetector(
        onSecondaryTapUp: (d) => unawaited(open(d.globalPosition)),
        onLongPressStart: (d) => unawaited(open(d.globalPosition)),
        child: child,
      );

  Future<void> _rowMenu(
    BuildContext context,
    String row,
    Offset at,
    List<TuiMenuEntry<VoidCallback>> entries, {
    String? title,
  }) async {
    _menuFor = row;
    _tell();
    await showModeActions(context, at, entries, sheet: touch, title: title);
    _menuFor = null;
    _tell();
  }

  /// Where the connection stands, then the environment it is tagged with
  /// in its colour and a read-only mark, as the Hosts card shows them.
  Widget _statusLine(
    BuildContext row,
    DbConnection db,
    String status,
    Color c,
  ) {
    final style = Theme.of(row).textTheme.bodySmall!
        .copyWith(fontSize: 11, color: c);
    final env = db.safety.env;
    final marks = <InlineSpan>[
      if (env != DbEnvironment.none)
        TextSpan(
          text: ' · ${env.label.toLowerCase()}',
          style: TextStyle(color: env.color, fontWeight: FontWeight.w700),
        ),
      if (db.safety.readOnly) const TextSpan(text: ' · read-only'),
    ];
    if (marks.isEmpty) {
      return Builder(
        builder: (context) => Text(
          status,
          maxLines: 1,
          softWrap: false,
          overflow: TuiFadeOut.overflowOf(context),
          style: style,
        ),
      );
    }
    return Builder(
      builder: (context) => Text.rich(
        TextSpan(text: status, children: marks),
        maxLines: 1,
        softWrap: false,
        overflow: TuiFadeOut.overflowOf(context),
        style: style,
      ),
    );
  }

  Future<void> _connectionMenu(
    BuildContext context,
    DbConnection db,
    Offset at,
    List<TuiMenuEntry<VoidCallback>> tabEntries,
  ) {
    final up =
        _links.of(db.id).state == DbLinkState.on ||
        _links.of(db.id).state == DbLinkState.connecting;
    return _rowMenu(context, db.id, at, title: _title(db), [
      // A new query is always to be had; the browser only where it has no tab.
      if (db.kind.isSql || _tabOn(db, (view) => view == null) == null)
        TuiMenuItem(
          value: () => db.kind.isSql ? _query(db) : _browseAll(db),
          label: db.kind.isSql ? 'New query' : 'Open',
          leading: const Icon(Icons.add, size: 14),
          logName: 'New query',
        ),
      TuiMenuItem(
        value: up
            ? () => _links.disconnect(db.id)
            : () {
                _open.add(db.id);
                unawaited(_connect(context, db));
              },
        label: up ? 'Disconnect' : 'Connect',
        leading: Icon(up ? Icons.close : Icons.power_outlined, size: 14),
        logName: up ? 'Disconnect database' : 'Connect database',
      ),
      TuiMenuItem(
        value: () => unawaited(_edit(context, db)),
        label: 'Edit…',
        leading: const Icon(Icons.edit_outlined, size: 14),
        logName: 'Edit database',
      ),
      // The phone's sheet is drawn without one.
      if (!touch) const TuiMenuDivider(),
      TuiMenuItem(
        value: () => unawaited(_remove(context, db)),
        label: 'Remove…',
        destructive: true,
        leading: const Icon(Icons.delete_outline, size: 14),
        logName: 'Remove database',
      ),
      if (tabEntries.isNotEmpty) ...[const TuiMenuDivider(), ...tabEntries],
    ]);
  }

  void _browseAll(DbConnection db) => _sessions.openDb(
    db,
    db.displayName(_hosts.where((h) => h.id == db.hostId).firstOrNull),
    hostName: _hostName(db),
  );

  Future<List<HostProfile>> _profileHosts() =>
      body.repository.inProfile(profileStore.activeId);

  Future<void> add(BuildContext context) async {
    final hosts = await _profileHosts();
    if (!context.mounted) return;
    await editDatabase(
      context,
      hosts: hosts,
      secrets: body.secrets,
      style: v2DbEditorStyle(phone: touch),
    );
  }

  Future<void> _edit(BuildContext context, DbConnection db) async {
    final hosts = await _profileHosts();
    if (!context.mounted) return;
    final saved = await editDatabase(
      context,
      hosts: hosts,
      secrets: body.secrets,
      existing: db,
      style: v2DbEditorStyle(phone: touch),
    );
    if (!saved) return;
    // What it connects to may have changed, or the editor's Delete removed
    // it: the connection and the open tabs follow what is saved now.
    final now = (await loadDatabases()).where((d) => d.id == db.id).firstOrNull;
    _sessions.databaseChanged(
      db.id,
      now,
      hostName: now == null ? null : _hostName(now),
    );
  }

  Future<void> _remove(BuildContext context, DbConnection db) async {
    if (!await deleteDatabase(context, db, body.secrets, sheet: touch)) return;
    _sessions.databaseChanged(db.id, null);
  }
}

/// `812`, `12.4k`, `3.1M`: a row estimate in the room a sidebar row has.
String rowCount(int rows) {
  if (rows < 1000) return '$rows';
  final (value, unit) = rows < 999950
      ? (rows / 1000, 'k')
      : rows < 999950000
      ? (rows / 1000000, 'M')
      : (rows / 1000000000, 'B');
  return '${value.toStringAsFixed(1)}$unit';
}

class _Count extends StatelessWidget {
  const _Count(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontFamily: TermulFonts.mono,
      fontSize: 11,
      color: TermulThemeData.of(context).palette.dim,
    ),
  );
}

class _NoConnections extends StatelessWidget {
  const _NoConnections({required this.onAdd, required this.touch});

  final VoidCallback onAdd;
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tuiGlass(context, 0.5),
        border: Border.all(color: p.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.storage_outlined, size: 16, color: p.dim),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'No connections',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium!.copyWith(
                    color: p.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Add a database to browse its tables.',
            style: text.bodySmall!.copyWith(color: p.dim),
          ),
          const SizedBox(height: 10),
          forFinger(
            TuiButton(
              label: 'Add connection',
              logName: 'Add connection',
              onPressed: onAdd,
            ),
            touch: touch,
          ),
        ],
      ),
    );
  }
}
