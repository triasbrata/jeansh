import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../db/db_links.dart';
import '../db/db_session.dart';
import '../db/history/favorite_queries.dart';
import '../db/history/last_used.dart';
import '../db/history/query_history.dart';
import '../db/safety/safety_gate.dart' hide SqlDialect;
import '../db/sql_browse.dart' show SqlTotal;
import '../db/wire.dart' show DbException, DbNeedsSecret;
import '../session/session_manager.dart';
import 'connect_sheet.dart';
import 'db_browser_page.dart' show DbOpener, DbTabPageState;
import 'db_safety_dialogs.dart';
import 'db_safety_ui.dart';
import 'sql/sql_editor.dart';
import 'sql/sql_workspace.dart';
import 'terminal_page.dart' show ConnectionError, openUrl;
import 'toast.dart';
import 'tui.dart';
import 'v2/home_mode.dart' show forFinger, showModeActions;
import 'v2/shell_scope.dart';
import 'v2/sidebar_row.dart' show SidebarRow;

/// A phone's icon button.
const _finger = BoxConstraints(
  minWidth: SidebarRow.touchHeight,
  minHeight: SidebarRow.touchHeight,
);

/// Connects [db] on the window's shared connections, asking about a host key
/// over [context], and notes when it was last used. With [ask] off, for a tab
/// nobody opened, a password that is not saved is not asked for.
Future<void> connectShared(
  BuildContext context,
  DbLinks links,
  DbConnection db,
  DbOpener open, {
  bool ask = true,
}) async {
  await links.connect(
    db.id,
    (onSignIn) => open(
      db,
      confirmHostKey: (check) async =>
          context.mounted && await confirmHostKey(context, check),
      onSignIn: onSignIn,
      askSecret: ask
          ? (question) async => context.mounted
                ? promptSecret(context, question, gone: links.letGo(db.id))
                : null
          : null,
    ),
  );
  if (links.of(db.id).session case final session?) {
    // Taken: what was typed to open it is saved now.
    final unsaved = await keepSecrets(session);
    if (unsaved != null && context.mounted) {
      showToast(
        context,
        unsaved,
        type: TuiToastType.warning,
        duration: const Duration(seconds: 5),
      );
    }
  }
  if (links.of(db.id).state == DbLinkState.on) {
    unawaited(const DbLastUsed().stamp(db.id));
  }
}

/// A page over a database's shared connection: it connects when the page is
/// first shown, and keeps what [builder] made while a lost connection is
/// away, so nothing typed or edited goes with it.
class DbLinkGate extends StatefulWidget {
  const DbLinkGate({
    super.key,
    required this.links,
    required this.db,
    required this.open,
    required this.builder,
    this.quiet = false,
  });

  final DbLinks links;
  final DbConnection db;
  final DbOpener open;
  final Widget Function(BuildContext context, DbSession session) builder;

  /// As [DbBrowserPage.quiet], for the connect made on first showing.
  final bool quiet;

  @override
  State<DbLinkGate> createState() => _DbLinkGateState();
}

class _DbLinkGateState extends State<DbLinkGate> {
  /// The last connection had, shown on while another is made.
  DbSession? _session;

  @override
  void initState() {
    super.initState();
    widget.links.addListener(_changed);
    final state = widget.links.of(widget.db.id).state;
    _session = widget.links.of(widget.db.id).session;
    if (state == DbLinkState.off) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _connect(ask: !widget.quiet),
      );
    }
  }

  @override
  void dispose() {
    widget.links.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _connect({bool ask = true}) {
    if (!mounted) return;
    unawaited(
      connectShared(context, widget.links, widget.db, widget.open, ask: ask),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final link = widget.links.of(widget.db.id);
    final session = _session = link.session ?? _session;
    if (session == null) return _waiting(context, link, p);
    final lost = switch (link.state) {
      DbLinkState.on => null,
      DbLinkState.connecting => 'Connecting…',
      DbLinkState.failed => '${link.error}',
      DbLinkState.off => 'Not connected',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (lost != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    lost,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.red, fontSize: 12),
                  ),
                ),
                if (link.state != DbLinkState.connecting)
                  TuiButton(
                    label: 'Reconnect',
                    logName: 'Reconnect database',
                    variant: TuiButtonVariant.secondary,
                    onPressed: _connect,
                  ),
              ],
            ),
          ),
        Expanded(
          key: const ValueKey('db-content'),
          child: widget.builder(context, session),
        ),
      ],
    );
  }

  Widget _waiting(BuildContext context, DbLink link, TermulPalette p) {
    final signIn = link.signIn;
    if (link.state == DbLinkState.failed) {
      final error = link.error;
      return ConnectionError(
        message: '$error',
        retryLabel: error is DbNeedsSecret ? error.action : null,
        onRetry: _connect,
      );
    }
    if (signIn != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: AuthCheckPrompt(
            url: signIn,
            onOpen: () => openUrl(context, signIn),
          ),
        ),
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: link.state == DbLinkState.off
            ? [
                const Text('Not connected'),
                const SizedBox(height: 12),
                TuiButton(
                  label: 'Reconnect',
                  logName: 'Reconnect database',
                  onPressed: _connect,
                ),
              ]
            : const [TuiSpinner(), SizedBox(height: 16), Text('Connecting…')],
      ),
    );
  }
}

/// The band over a table or a query: its name, where it is, and what can be
/// done with it.
class _Head extends StatelessWidget {
  const _Head({
    required this.name,
    required this.where,
    this.unsaved = false,
    this.after = const [],
    this.end = const [],
  });

  final String name;
  final String where;
  final bool unsaved;

  /// Straight after [where].
  final List<Widget> after;

  /// At the right edge.
  final List<Widget> end;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final phone = ShellScope.phone(context);
    final title = Text(
      name,
      style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w700),
    );
    final place = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (unsaved) ...[
          Container(
            key: const ValueKey('unsaved-dot'),
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
        ],
        Flexible(
          child: Text(where, style: text.bodySmall!.copyWith(color: p.dim)),
        ),
      ],
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 58),
        child: Padding(
          // A phone has no width to spare on margins.
          padding: phone
              ? const EdgeInsets.fromLTRB(12, 4, 8, 4)
              : const EdgeInsets.fromLTRB(24, 8, 16, 8),
          child: Row(
            children: [
              Expanded(
                // A phone has the place under the name, as its board draws.
                child: phone
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [title, place, ...after],
                      )
                    : Wrap(
                        spacing: 24,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [title, place, ...after],
                      ),
              ),
              ...end,
            ],
          ),
        ),
      ),
    );
  }
}

/// An agent card's "Open in Database tab": a read runs there, a write is only
/// filled in. MongoDB and Redis have no SQL box to fill in: their browser
/// opens, and this answers false.
bool openStatement(
  SessionManager sessions,
  DbConnection db,
  String statement, {
  required String hostName,
  required bool run,
}) {
  final title = db.name.trim().isNotEmpty
      ? db.name.trim()
      : '${db.kind.label} on $hostName';
  if (db.kind.dialect == null) {
    sessions.openDb(db, title, hostName: hostName);
    return false;
  }
  sessions
          .openDb(
            db,
            title,
            view: QueryTabView()..runOnce = run,
            hostName: hostName,
          )
          .draft =
      statement;
  return true;
}

/// The safety gate of one tab, asking over its own page.
SafetyGate _gateFor(DbTab tab, BuildContext Function() context) => SafetyGate(
  connection: tab.db,
  label: '${tab.db.kind.label} on ${tab.hostName}',
  prompter: DialogGatePrompter(context),
  audit: PrefsQueryHistory(),
);

/// `12,418 rows`, `≈ 12,400 rows` where it is the server's estimate, or
/// nothing where the total is not known.
String rowsLabel(SqlTotal total) {
  final rows = total.rows;
  if (rows == null) return '';
  final digits = '$rows';
  final grouped = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) grouped.write(',');
    grouped.write(digits[i]);
  }
  return '${total.exact ? '' : '≈ '}$grouped row${rows == 1 ? '' : 's'}';
}

/// One table's rows in a tab: the SQL browser's grid under a header naming
/// the table.
class DbTablePage extends StatefulWidget {
  const DbTablePage({
    super.key,
    required this.tab,
    required this.links,
    required this.open,
  });

  final DbTab tab;
  final DbLinks links;
  final DbOpener open;

  @override
  State<DbTablePage> createState() => _DbTablePageState();
}

class _DbTablePageState extends State<DbTablePage> implements DbTabPageState {
  final _rows = GlobalKey<SqlWorkspaceState>();
  late final SafetyGate _gate = _gateFor(widget.tab, () => context);
  late DbConnection _db;

  @override
  void didUpdateWidget(covariant DbTablePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // An edit saved from the sidebar: the safety settings and the address
    // are the new ones, not what the tab was opened with.
    if (!identical(_db, widget.tab.db)) {
      _db = widget.tab.db;
      _gate.adopt(_db);
    }
  }

  var _total = const SqlTotal.unknown();
  DbSession? _session;
  var _opened = false;

  TableTabView get _view => widget.tab.view! as TableTabView;

  @override
  void initState() {
    super.initState();
    _db = widget.tab.db;
    _gate.addListener(_tellReadOnly);
  }

  @override
  void dispose() {
    _gate.removeListener(_tellReadOnly);
    // The shared connection goes back to read-only if this tab held it open.
    _session?.releaseReadOnly(this);
    _gate.dispose();
    super.dispose();
  }

  void _tellReadOnly() => _session?.claimReadOnly(this, _gate.readOnly);

  @override
  Future<bool> mayDrop() async => await _rows.currentState?.mayDrop() ?? true;

  @override
  Widget build(BuildContext context) {
    final phone = ShellScope.phone(context);
    final total = rowsLabel(_total);
    final refresh = IconButton(
      tooltip: 'Refresh',
      // Compact would take its height off a finger's.
      visualDensity: phone ? VisualDensity.standard : VisualDensity.compact,
      constraints: phone ? _finger : null,
      iconSize: 16,
      icon: const Icon(Icons.refresh),
      onPressed: () => unawaited(_rows.currentState?.reload()),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Head(
          name: _view.table,
          where: phone
              ? [widget.tab.hostName, if (total.isNotEmpty) total].join(' · ')
              : '${widget.tab.db.kind.name} · ${widget.tab.hostName}',
          after: phone
              ? const []
              : [
                  Text(
                    total,
                    key: const ValueKey('table-total'),
                    style: Theme.of(context).textTheme.bodySmall!.copyWith(
                      color: TermulThemeData.of(context).palette.muted,
                    ),
                  ),
                  refresh,
                ],
          end: [if (phone) refresh],
        ),
        Expanded(
          child: DbLinkGate(
            links: widget.links,
            db: widget.tab.db,
            open: widget.open,
            quiet: widget.tab.restored,
            builder: (context, session) {
              if (!identical(session, _session)) {
                _session = session;
                _tellReadOnly();
              }
              if (!_opened) {
                _opened = true;
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => unawaited(
                    _rows.currentState?.openTable(_view.schema, _view.table),
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DbEnvBar(gate: _gate),
                  Expanded(
                    child: SqlWorkspace(
                      key: _rows,
                      engine: session.sql!,
                      gate: _gate,
                      hostName: widget.tab.hostName,
                      phoneGrid: true,
                      onTotal: (total) => setState(() => _total = total),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

/// The SQL editor in a tab, on a saved query or a new one.
class DbQueryPage extends StatefulWidget {
  const DbQueryPage({
    super.key,
    required this.tab,
    required this.links,
    required this.open,
    required this.onChanged,
  });

  final DbTab tab;
  final DbLinks links;
  final DbOpener open;

  /// The tab's name or unsaved mark changed.
  final VoidCallback onChanged;

  @override
  State<DbQueryPage> createState() => _DbQueryPageState();
}

class _DbQueryPageState extends State<DbQueryPage> implements DbTabPageState {
  final _editor = GlobalKey<SqlEditorState>();
  late final SafetyGate _gate = _gateFor(widget.tab, () => context);
  late DbConnection _db;

  @override
  void didUpdateWidget(covariant DbQueryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // An edit saved from the sidebar: the safety settings and the address
    // are the new ones, not what the tab was opened with.
    if (!identical(_db, widget.tab.db)) {
      _db = widget.tab.db;
      _gate.adopt(_db);
    }
  }

  final FavoriteQueries _favorites = PrefsFavoriteQueries();
  DbSession? _session;

  /// What the saved query holds; empty for a new one. Null until read.
  String? _saved;

  QueryTabView get _view => widget.tab.view! as QueryTabView;

  @override
  void initState() {
    super.initState();
    _db = widget.tab.db;
    _gate.addListener(_tellReadOnly);
    favoritesChanged.addListener(_read);
    unawaited(_read());
  }

  @override
  void dispose() {
    favoritesChanged.removeListener(_read);
    _gate.removeListener(_tellReadOnly);
    // The shared connection goes back to read-only if this tab held it open.
    _session?.releaseReadOnly(this);
    _gate.dispose();
    super.dispose();
  }

  void _tellReadOnly() => _session?.claimReadOnly(this, _gate.readOnly);

  /// Reads the saved query this tab holds: its text and name, or that it
  /// has gone.
  Future<void> _read() async {
    // Not while the tab is being built, or a save has the list half told.
    await null;
    if (!mounted) return;
    final id = _view.favorite;
    final favorite = id == null
        ? null
        : (await _favorites.list(widget.tab.db.id))
              .where((f) => f.id == id)
              .firstOrNull;
    if (!mounted || id != _view.favorite) return;
    if (favorite == null) _view.favorite = null;
    setState(() => _saved = favorite?.sql ?? '');
    final renamed = favorite != null && widget.tab.title != favorite.name;
    if (renamed) widget.tab.title = favorite.name;
    _mark(
      _editor.currentState?.text ?? widget.tab.draft ?? _saved!,
      renamed: renamed,
    );
  }

  /// Keeps [text] with the tab, and marks it where it is not what is saved.
  void _mark(String text, {bool renamed = false}) {
    final saved = _saved;
    if (saved == null) return;
    final dirty = text.trim() != saved.trim();
    widget.tab.draft = dirty ? text : null;
    if (dirty == widget.tab.dirty && !renamed) return;
    setState(() => widget.tab.dirty = dirty);
    widget.onChanged();
  }

  /// Keeps the box's text: over the saved query it is, or as a new one under
  /// a name asked for.
  Future<void> _save() async {
    // With no connection there is no box yet, and the tab holds the text.
    final text =
        (_editor.currentState?.text ?? widget.tab.draft ?? _saved ?? '').trim();
    if (text.isEmpty) {
      showToast(context, 'Nothing to keep', type: TuiToastType.warning);
      return;
    }
    final id = widget.tab.db.id;
    try {
      final favorite = _view.favorite;
      if (favorite != null) {
        _saved = text;
        await _favorites.update(id, favorite, text);
      } else {
        final taken = [for (final f in await _favorites.list(id)) f.name];
        if (!mounted) return;
        final name = await askFavoriteName(context, sql: text, taken: taken);
        if (name == null || !mounted) return;
        final added = await _favorites.add(id, name, text);
        _view.favorite = added.id;
        widget.tab.title = added.name;
        _saved = text;
      }
    } on DbException catch (error) {
      if (mounted) {
        showToast(context, error.message, type: TuiToastType.warning);
      }
      return;
    }
    if (!mounted) return;
    setState(() {});
    _mark(_editor.currentState?.text ?? text, renamed: true);
  }

  // History and Favorites are kept on this device, so both open with no
  // connection too, where there is no box yet to open them.

  Future<void> _showHistory() async {
    final editor = _editor.currentState;
    if (editor != null) return editor.history();
    _keepForLater(
      await showQueryHistory(
        context,
        history: PrefsQueryHistory(),
        connectionId: widget.tab.db.id,
        favorites: _favorites,
      ),
    );
  }

  Future<void> _showFavorites() async {
    final editor = _editor.currentState;
    if (editor != null) return editor.showFavorites();
    _keepForLater(
      await showFavoriteQueries(context, _favorites, widget.tab.db.id),
    );
  }

  /// Keeps a query picked with no connection, for the box to start with.
  void _keepForLater(String? sql) {
    if (sql == null || !mounted) return;
    // Connected while the list was open.
    final editor = _editor.currentState;
    if (editor != null) return editor.load(sql);
    _mark(sql);
    showToast(context, 'Not connected: the query waits in the box');
  }

  @override
  Future<bool> mayDrop() async {
    if (!widget.tab.dirty || !mounted) return true;
    const title = 'Unsaved';
    const message = 'Discard the changes to this query?';
    const detail = 'They were never saved.';
    final go = ShellScope.phone(context)
        ? await showTuiConfirmSheet(
                Navigator.of(context, rootNavigator: true).context,
                title: title,
                message: message,
                detail: detail,
                confirmLabel: 'Discard',
                cancelLabel: 'Keep editing',
                confirmVariant: TuiButtonVariant.danger,
              ) ==
              true
        : await showTuiConfirmDialog(
            context,
            title: title,
            message: message,
            detail: detail,
            confirmLabel: 'Discard',
            cancelLabel: 'Keep editing',
          );
    if (go) {
      widget.tab
        ..draft = null
        ..dirty = false;
    }
    return go;
  }

  @override
  Widget build(BuildContext context) {
    final db = widget.tab.db;
    final database = db.database.isEmpty ? db.kind.database : db.database;
    final saved = _saved;
    final phone = ShellScope.phone(context);
    final more = <TuiMenuEntry<VoidCallback>>[
      menuAction(
        'Run all',
        () => unawaited(_editor.currentState?.run(all: true)),
      ),
      menuAction('History', () => unawaited(_showHistory())),
      menuAction(
        'Save to favorites',
        () => unawaited(_editor.currentState?.saveFavorite()),
      ),
      menuAction('Favorites', () => unawaited(_showFavorites())),
      menuAction(
        'Export result…',
        () => unawaited(_editor.currentState?.export()),
      ),
    ];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): _save,
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Head(
            name: widget.tab.title,
            where: [
              // A SQLite database is a path: its file says enough.
              if (database.isNotEmpty) database.split('/').last,
              db.kind.name,
              widget.tab.hostName,
            ].join(' · '),
            unsaved: widget.tab.dirty,
            end: [
              if (widget.tab.dirty)
                forFinger(
                  TuiButton(
                    label: 'Save',
                    logName: 'Save query',
                    variant: TuiButtonVariant.secondary,
                    onPressed: _save,
                  ),
                  touch: phone,
                ),
              if (phone)
                Builder(
                  builder: (button) => IconButton(
                    tooltip: 'More',
                    constraints: _finger,
                    icon: const Icon(Icons.more_horiz),
                    onPressed: () => unawaited(
                      showModeActions(button, Offset.zero, more, sheet: true),
                    ),
                  ),
                )
              else
                TuiMenuButton<VoidCallback>(
                  tooltip: 'More',
                  icon: '⋯',
                  entries: more,
                  onSelected: (act) => act(),
                ),
            ],
          ),
          Expanded(
            child: saved == null
                ? const SizedBox()
                : DbLinkGate(
                    links: widget.links,
                    db: db,
                    open: widget.open,
                    quiet: widget.tab.restored,
                    builder: (context, session) {
                      if (!identical(session, _session)) {
                        _session = session;
                        _tellReadOnly();
                      }
                      if (_view.runOnce) {
                        _view.runOnce = false;
                        WidgetsBinding.instance.addPostFrameCallback(
                          (_) => _editor.currentState?.run(all: true),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DbEnvBar(gate: _gate),
                          Expanded(
                            child: SqlEditor(
                              key: _editor,
                              page: true,
                              engine: session.sql!,
                              connectionId: db.id,
                              connectionName:
                                  '${db.kind.label} on ${widget.tab.hostName}',
                              gate: _gate,
                              history: PrefsQueryHistory(),
                              // The connection's favorites: ★ Save, the list
                              // and a star on each history entry, as in the
                              // browser.
                              favorites: _favorites,
                              initialText: widget.tab.draft ?? saved,
                              onText: _mark,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
