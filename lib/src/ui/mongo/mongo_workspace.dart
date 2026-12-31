import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../db/history/mongo_query_history.dart';
import '../../db/mongo_engine.dart';
import '../../db/mongo_format.dart';
import '../../db/mongo_json.dart';
import '../../db/mongo_pending.dart';
import '../../db/safety/safety_gate.dart';
import '../../db/wire.dart' show DbException;
import '../../platform.dart';
import '../termul/components.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../toast.dart';
import 'mongo_doc_editor.dart';
import 'mongo_doc_views.dart';
import 'mongo_history_panel.dart';
import 'mongo_indexes.dart';
import 'mongo_schema_tab.dart';
import 'mongo_shell_tabs.dart';

enum MongoView { list, json, table }

enum _Tab { documents, aggregate, schema, indexes, command }

const mongoPageSizes = [10, 25, 50, 100];

/// An icon button's side: 48 dp where a finger presses it.
double? get _reach => isDesktop ? null : kMinInteractiveDimension;

/// The MongoDB browser: a database and collection tree with counts, and for
/// the collection open its documents a page at a time under a query bar, as
/// List, JSON or Table, edited only *pending* until Save, and its indexes.
/// Every write goes through the safety [gate] with the exact command.
class MongoWorkspace extends StatefulWidget {
  const MongoWorkspace({
    super.key,
    required this.engine,
    this.gate,
    this.prefsKey = 'default',
    this.queryStore,
  });

  final MongoEngine engine;

  /// Asked before any command that changes data or structure. Null lets them
  /// go.
  final DbSafetyGate? gate;

  /// What the chosen view is remembered under: the connection's id.
  final String prefsKey;

  /// Where each collection's recent and favorite queries are kept. Null: the
  /// device's preferences.
  final MongoQueryStore? queryStore;

  @override
  State<MongoWorkspace> createState() => MongoWorkspaceState();
}

class MongoWorkspaceState extends State<MongoWorkspace> {
  /// From this width the tree stays beside the collection: the same as the
  /// database browser's side list, so a v2 card shows it where v1 did.
  static const _wideFrom = 640.0;

  /// The tree and the collection move between the wide and narrow layouts
  /// with what was typed and scrolled in them.
  final _treeKey = GlobalKey();
  final _contentKey = GlobalKey();

  Map<String, List<MongoCollection>>? _tree;
  String? _treeError;
  final _counts = <String, int?>{};
  final _folded = <String>{};
  final _find = TextEditingController();
  final _findFocus = FocusNode();

  String? _db;
  String? _coll;
  var _phoneList = true;
  var _tab = _Tab.documents;
  var _indexesOpened = false;
  var _schemaOpened = false;
  var _view = MongoView.list;

  final _filter = TextEditingController();
  final _project = TextEditingController();
  final _sort = TextEditingController();
  final _skip = TextEditingController();
  var _size = 25;
  var _options = false;
  final _problems = <String, JsonProblem>{};

  MongoPage? _page;
  MongoQuery? _shown;
  String? _error;
  var _loading = false;
  var _attempt = 0;

  late final MongoQueryStore _store =
      widget.queryStore ?? PrefsMongoQueryStore();
  List<MongoRecentQuery> _recentList = const [];
  final _filterFocus = FocusNode();
  final _filterLink = LayerLink();
  final _filterKey = GlobalKey();
  final _suggest = OverlayPortalController();
  var _hi = -1;
  var _suggestionsOff = false;
  double _filterWidth = 520;

  var _pending = MongoPending();
  var _saving = false;
  int? _selected;

  @override
  void initState() {
    super.initState();
    _find.addListener(() => setState(() {}));
    _filterFocus.addListener(_focusChanged);
    unawaited(_loadView());
    unawaited(_loadTree());
  }

  @override
  void dispose() {
    _attempt++;
    _filterFocus.dispose();
    _findFocus.dispose();
    for (final c in [_find, _filter, _project, _sort, _skip]) {
      c.dispose();
    }
    super.dispose();
  }

  String get _viewKey => 'sshbox.db.mongo.view.${widget.prefsKey}';

  Future<void> _loadView() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final name = prefs.getString(_viewKey);
      final view = MongoView.values.where((v) => v.name == name).firstOrNull;
      if (view != null && mounted) setState(() => _view = view);
    } catch (_) {
      // The default view.
    }
  }

  Future<void> _setView(MongoView v) async {
    setState(() => _view = v);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_viewKey, v.name);
    } catch (_) {
      // Kept for this run only.
    }
  }

  Future<void> _loadTree() async {
    setState(() {
      _treeError = null;
    });
    try {
      final tree = await widget.engine.tree();
      if (!mounted) return;
      setState(() {
        _tree = tree;
        // System databases start folded.
        _folded.addAll(
          tree.keys.where(
            (d) => const {'admin', 'local', 'config'}.contains(d),
          ),
        );
      });
      for (final db in tree.keys) {
        if (!_folded.contains(db)) unawaited(_loadCounts(db));
      }
    } on DbException catch (e) {
      if (mounted) setState(() => _treeError = e.message);
    }
  }

  Future<void> _loadCounts(String db) async {
    for (final c in _tree?[db] ?? const <MongoCollection>[]) {
      final key = '$db.${c.name}';
      if (_counts.containsKey(key) || c.isView) continue;
      _counts[key] = null;
      final n = await widget.engine.estimatedCount(db, c.name);
      if (!mounted) return;
      setState(() => _counts[key] = n);
    }
  }

  /// Whether pending changes may go: none, or the user said so.
  Future<bool> mayDrop() async {
    if (_pending.isEmpty || !mounted) return true;
    final go = await showTuiConfirmDialog(
      context,
      title: 'Unsaved',
      message: 'Discard ${_n(_pending.count)}?',
      detail:
          'They were never saved to the database, and there is no way back '
          'to them.',
      confirmLabel: 'Discard',
      cancelLabel: 'Keep editing',
    );
    if (go && mounted) setState(() => _pending = MongoPending());
    return go;
  }

  static String _n(int n) => '$n document${n == 1 ? '' : 's'}';

  Future<void> openCollection(String db, String coll) async {
    if (!await mayDrop()) return;
    setState(() {
      _db = db;
      _coll = coll;
      _tab = _Tab.documents;
      _indexesOpened = false;
      _phoneList = false;
      _filter.clear();
      _project.clear();
      _sort.clear();
      _skip.clear();
      _problems.clear();
      _page = null;
      _selected = null;
      _recentList = const [];
    });
    unawaited(_loadRecents());
    await _read(skip: 0);
  }

  /// Reads the query bar's fields; null, with the problems marked, when one
  /// is not JSON.
  MongoQuery? _query({int? skip}) {
    final problems = <String, JsonProblem>{};
    Map<String, Object?>? parse(String name, TextEditingController c) {
      try {
        return parseJsonObject(c.text);
      } on JsonProblem catch (e) {
        problems[name] = e;
        return null;
      }
    }

    final filter = parse('filter', _filter);
    final project = parse('project', _project);
    final sort = parse('sort', _sort);
    final skipText = _skip.text.trim();
    final skipN = skipText.isEmpty ? 0 : int.tryParse(skipText);
    if (skipN == null || skipN < 0) {
      problems['skip'] = JsonProblem('A whole number, 0 or more', 0, 1, 1);
    }
    setState(() {
      _problems
        ..clear()
        ..addAll(problems);
    });
    if (problems.isNotEmpty) return null;
    return MongoQuery(
      db: _db!,
      collection: _coll!,
      filter: filter!,
      projection: project!.isEmpty ? null : project,
      sort: sort!.isEmpty ? null : sort,
      size: _size,
      skip: skip ?? skipN!,
    );
  }

  /// Marks problems as the fields change, so Find is off before anything is
  /// sent.
  void _recheck() => _query(skip: 0);

  /// Whether the query ran without an error.
  Future<bool> _read({int? skip}) async {
    if (_db == null) return false;
    final q = _query(skip: skip);
    if (q == null) return false;
    final attempt = ++_attempt;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.engine.find(q);
      if (!mounted || attempt != _attempt) return false;
      setState(() {
        _page = page;
        _shown = q;
        _loading = false;
        _selected = null;
      });
      return true;
    } on DbException catch (e) {
      if (!mounted || attempt != _attempt) return false;
      setState(() {
        _error = e.message;
        _loading = false;
      });
      return false;
    }
  }

  Future<void> _go(int skip) async {
    if (!await mayDrop()) return;
    await _read(skip: skip < 0 ? 0 : skip);
  }

  /// A slice of the Schema tab: its filter goes in the query bar and the
  /// Documents tab runs it.
  void _filterFromSchema(Map<String, Object?> filter) {
    setState(() {
      _tab = _Tab.documents;
      _filter.text = jsonEncode(filter);
    });
    _recheck();
    if (_problems.isEmpty) unawaited(_findNow());
  }

  Future<void> _findNow() async {
    _suggestionsOff = true;
    _syncSuggestions();
    if (!await mayDrop()) return;
    final ok = await _read(skip: int.tryParse(_skip.text.trim()) ?? 0);
    if (ok) await _record();
  }

  // ---- query history ----------------------------------------------------

  String? get _scope => _db == null || _coll == null
      ? null
      : mongoQueryScope(widget.prefsKey, _db!, _coll!);

  Future<void> _loadRecents() async {
    final scope = _scope;
    if (scope == null) return;
    try {
      final r = await _store.recents(scope);
      if (mounted && scope == _scope) setState(() => _recentList = r);
    } on Object {
      // History is a convenience: a store that will not read stays empty.
    }
  }

  /// Keeps the query now shown, which ran without an error.
  Future<void> _record() async {
    final scope = _scope;
    final q = _shown;
    if (scope == null || q == null) return;
    try {
      final saved = MongoSavedQuery(
        filter: jsonEncode(q.filter),
        project: q.projection == null ? '' : jsonEncode(q.projection),
        sort: q.sort == null ? '' : jsonEncode(q.sort),
        size: q.size == 25 ? null : q.size,
        skip: q.skip,
      );
      await _store.record(scope, saved);
      await _loadRecents();
    } on Object {
      // Not being able to keep a query never costs the user the result.
    }
  }

  /// Puts a kept query into the query bar.
  void _fill(MongoSavedQuery q) {
    setState(() {
      _filter.text = q.filter;
      _project.text = q.project;
      _sort.text = q.sort;
      _skip.text = q.skip == 0 ? '' : '${q.skip}';
      if (q.size != null && mongoPageSizes.contains(q.size)) _size = q.size!;
      if (q.project.isNotEmpty || q.sort.isNotEmpty || q.skip != 0) {
        _options = true;
      }
    });
    _recheck();
  }

  Future<void> _openHistory() async {
    final scope = _scope;
    if (scope == null) return;
    final title = 'Queries in $_db.$_coll';
    var closed = false;
    late BuildContext sheet;
    Widget panel() => MongoHistoryPanel(
      store: _store,
      scope: scope,
      title: title,
      onFill: _fill,
      onRun: (q) {
        _fill(q);
        if (!closed) {
          closed = true;
          Navigator.of(sheet).pop();
        }
        unawaited(_findNow());
      },
    );
    if (MediaQuery.sizeOf(context).width < 600) {
      await showTuiSheet<void>(
        context,
        builder: (ctx) {
          sheet = ctx;
          return Flexible(child: panel());
        },
      );
    } else {
      await showDialog<void>(
        context: context,
        builder: (ctx) {
          sheet = ctx;
          return TuiDialog(
            title: 'History',
            maxWidth: 620,
            actions: [
              TuiButton(
                key: const ValueKey('history-close'),
                label: 'Close',
                logName: 'Mongo history close',
                variant: TuiButtonVariant.secondary,
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ],
            child: SizedBox(
              height: (MediaQuery.sizeOf(ctx).height * .6).clamp(240.0, 460.0),
              child: panel(),
            ),
          );
        },
      );
    }
    closed = true;
    await _loadRecents();
  }

  // ---- suggestions while typing -----------------------------------------

  /// The filters run here before, newest first, one each, narrowed by what
  /// is typed.
  List<MongoRecentQuery> get _suggestions {
    final typed = _filter.text.replaceAll(RegExp(r'\s'), '').toLowerCase();
    final seen = <String>{};
    final out = <MongoRecentQuery>[];
    for (final r in _recentList) {
      final f = r.query.filter;
      if (!seen.add(f)) continue;
      final flat = f.replaceAll(RegExp(r'\s'), '').toLowerCase();
      if (typed.isNotEmpty && (flat == typed || !flat.contains(typed))) {
        continue;
      }
      out.add(r);
      if (out.length == 8) break;
    }
    return out;
  }

  void _focusChanged() {
    if (_filterFocus.hasFocus) {
      _suggestionsOff = false;
      _hi = -1;
    }
    _syncSuggestions();
  }

  void _syncSuggestions() {
    if (!mounted) return;
    final show =
        _filterFocus.hasFocus && !_suggestionsOff && _suggestions.isNotEmpty;
    if (show && !_suggest.isShowing) {
      _suggest.show();
    } else if (!show && _suggest.isShowing) {
      _suggest.hide();
    }
    setState(() {});
  }

  void _point(int i) {
    if (i != _hi) setState(() => _hi = i);
  }

  void _pick(MongoRecentQuery r) {
    setState(() {
      _filter.text = r.query.filter;
      _filter.selection = TextSelection.collapsed(offset: _filter.text.length);
      _hi = -1;
      _suggestionsOff = true;
    });
    _recheck();
    _syncSuggestions();
  }

  KeyEventResult _suggestKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (!_suggest.isShowing) return KeyEventResult.ignored;
    final list = _suggestions;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowDown) {
      setState(() => _hi = (_hi + 1).clamp(0, list.length - 1));
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      setState(() => _hi = (_hi - 1).clamp(-1, list.length - 1));
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape) {
      _suggestionsOff = true;
      _syncSuggestions();
      return KeyEventResult.handled;
    }
    if ((k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.tab) &&
        _hi >= 0 &&
        _hi < list.length) {
      _pick(list[_hi]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---- editing ----------------------------------------------------------

  bool get _readOnly => widget.gate?.readOnly ?? false;

  /// Whether a single edit may go straight to the database: the safe-mode
  /// level asks nothing (level 1, or data changes trusted) and the
  /// connection is not read-only.
  bool get _quickWrite {
    final g = widget.gate;
    if (g == null) return true;
    if (g.readOnly) return false;
    return g.level == 1 || g.trusted.contains(TrustKind.data);
  }

  Future<void> _edit(Map<String, Object?> doc) async {
    final pendingEdit = _pending.edits[idKey(doc['_id'])];
    final base = pendingEdit?.was ?? doc;
    final shown = pendingEdit?.now ?? doc;
    final r = await showMongoDocEditor(
      context,
      doc: shown,
      isNew: false,
      quickWrite: _quickWrite,
    );
    if (r == null || !mounted) return;
    setState(() => _pending.edit(base, r.doc));
    if (r.saveNow) await _save();
  }

  Future<void> _clone(Map<String, Object?> doc) async {
    final copy = {
      for (final e in doc.entries)
        if (e.key != '_id') e.key: e.value,
    };
    final r = await showMongoDocEditor(
      context,
      doc: copy,
      isNew: true,
      title: 'Clone document',
    );
    if (r == null || !mounted) return;
    setState(() => _pending.inserts.add(r.doc));
  }

  Future<void> _insert() async {
    final r = await showMongoDocEditor(context, doc: const {}, isNew: true);
    if (r == null || !mounted) return;
    setState(() => _pending.inserts.add(r.doc));
  }

  Future<void> _preview() async {
    final writes = _pending.commands(_db!, _coll!);
    await showDialog<void>(
      context: context,
      builder: (ctx) => TuiDialog(
        title: 'Commands',
        maxWidth: 640,
        actions: [
          TuiButton(
            label: 'Close',
            variant: TuiButtonVariant.secondary,
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ],
        child: SingleChildScrollView(
          child: SelectableText(
            writes.map((w) => w.text).join('\n\n'),
            key: const ValueKey('mongo-preview'),
            style: TextStyle(
              fontFamily: TermulFonts.mono,
              fontSize: 12,
              color: TermulThemeData.of(ctx).palette.text,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _discard() async {
    if (!mounted) return;
    final go = await showTuiConfirmDialog(
      context,
      title: 'Unsaved',
      message: 'Discard ${_n(_pending.count)}?',
      confirmLabel: 'Discard',
      cancelLabel: 'Keep editing',
    );
    if (go && mounted) setState(() => _pending = MongoPending());
  }

  /// Saves everything pending, in the order update, delete, insert, once the
  /// gate allows the exact commands.
  Future<void> _save() async {
    if (_pending.isEmpty || _saving) return;
    final db = _db!;
    final coll = _coll!;
    final writes = _pending.commands(db, coll);
    final gate = widget.gate;
    if (gate != null) {
      final r = await gate.check([
        for (final w in writes) PlannedCommand.mongo(w.line),
      ], affectedRows: _pending.count);
      if (!r.allowed) {
        if (mounted && r.message.isNotEmpty) {
          showToast(
            context,
            'Not saved\n${r.message}',
            type: TuiToastType.warning,
          );
        }
        return;
      }
    }
    if (!mounted) return;
    setState(() => _saving = true);
    var saved = 0;
    String? stale;
    try {
      for (final w in writes) {
        final result = await widget.engine.write(db, w.command);
        saved += result.n;
        if (w.kind == 'update' && result.n < w.count) {
          stale =
              '${w.count - result.n} of ${w.count} documents changed on the '
              'server since they were loaded, and were left alone. Reload '
              'shows them as they are now.';
        }
        // What went is no longer pending.
        switch (w.kind) {
          case 'update':
            _pending.edits.clear();
          case 'delete':
            _pending.deletes.clear();
          case 'insert':
            _pending.inserts.clear();
        }
      }
    } on DbException catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showToast(
          context,
          'Not all saved\n${e.message}',
          type: TuiToastType.error,
        );
        await _read(skip: _shown?.skip ?? 0);
      }
      return;
    }
    if (!mounted) return;
    setState(() => _saving = false);
    showToast(
      context,
      stale ?? 'Saved ${_n(saved)}',
      type: stale == null ? TuiToastType.success : TuiToastType.warning,
    );
    await _read(skip: _shown?.skip ?? 0);
  }

  // ---- build ------------------------------------------------------------

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final wide = c.maxWidth >= _wideFrom;
      if (wide) {
        return Row(
          children: [
            SizedBox(width: 280, child: _treePane()),
            const VerticalDivider(width: 1),
            Expanded(child: _content(wide: true)),
          ],
        );
      }
      return _phoneList || _coll == null ? _treePane() : _content(wide: false);
    },
  );

  Widget _treePane() {
    final p = TermulThemeData.of(context).palette;
    final tree = _tree;
    final q = _find.text.trim().toLowerCase();
    return Column(
      key: _treeKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: TuiSearchBox(
                  controller: _find,
                  focusNode: _findFocus,
                  hint: 'filter db.collection',
                  touch: TermulCards.phone(context),
                  onClear: _find.clear,
                ),
              ),
              TuiIconButton(
                key: const ValueKey('mongo-refresh-tree'),
                icon: '',
                data: Icons.refresh,
                size: _reach,
                tooltip: 'Refresh',
                onPressed: () async {
                  _counts.clear();
                  await _loadTree();
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: _treeError != null
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(_treeError!, style: TextStyle(color: p.red)),
                )
              : tree == null
              ? const Center(child: TuiSpinner())
              : ListView(
                  children: [
                    for (final e in tree.entries) ..._dbRows(e.key, e.value, q),
                    if (tree.values.every((l) => l.isEmpty))
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('No collections'),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  List<Widget> _dbRows(String db, List<MongoCollection> colls, String q) {
    final p = TermulThemeData.of(context).palette;
    final kept = [
      for (final c in colls)
        if (q.isEmpty || '$db.${c.name}'.toLowerCase().contains(q)) c,
    ];
    if (q.isNotEmpty && kept.isEmpty) return const [];
    final folded = q.isEmpty && _folded.contains(db);
    return [
      InkWell(
        key: ValueKey('mongo-db-$db'),
        onTap: () {
          setState(() {
            if (!_folded.remove(db)) _folded.add(db);
          });
          if (!_folded.contains(db)) unawaited(_loadCounts(db));
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(
            children: [
              Text(folded ? '▸ ' : '▾ ', style: TextStyle(color: p.muted)),
              Expanded(
                child: Text(
                  db,
                  style: TextStyle(
                    color: p.accent,
                    fontFamily: TermulFonts.mono,
                    fontSize: 13,
                  ),
                ),
              ),
              Text(
                '${colls.length}',
                style: TextStyle(color: p.dim, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
      if (!folded)
        for (final c in kept)
          InkWell(
            key: ValueKey('mongo-coll-$db.${c.name}'),
            onTap: () => openCollection(db, c.name),
            child: Container(
              color: db == _db && c.name == _coll ? p.selection : null,
              padding: const EdgeInsets.fromLTRB(28, 7, 12, 7),
              child: Row(
                children: [
                  Text(
                    c.isView ? '◌ ' : '{} ',
                    style: TextStyle(color: p.dim, fontSize: 12),
                  ),
                  Expanded(
                    child: Text(
                      c.name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.text,
                        fontFamily: TermulFonts.mono,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  if (_counts['$db.${c.name}'] != null)
                    Text(
                      '~${_short(_counts['$db.${c.name}']!)}',
                      key: ValueKey('mongo-count-$db.${c.name}'),
                      style: TextStyle(color: p.dim, fontSize: 11),
                    ),
                ],
              ),
            ),
          ),
    ];
  }

  static String _short(int n) {
    if (n >= 1000000) {
      return '${(n / 1000000).toStringAsFixed(n >= 10000000 ? 0 : 1)}M';
    }
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k';
    return '$n';
  }

  Widget _content({required bool wide}) {
    final p = TermulThemeData.of(context).palette;
    if (_coll == null) {
      return Center(
        child: Text('Pick a collection', style: TextStyle(color: p.muted)),
      );
    }
    return Column(
      key: _contentKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(wide),
        // Every tab stays built once opened, so a pipeline or a command
        // typed is still there when the user comes back.
        Expanded(
          child: IndexedStack(
            key: ValueKey('tabs-$_db.$_coll'),
            index: _tab.index,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _documents(p),
              ),
              MongoAggregate(
                engine: widget.engine,
                gate: widget.gate,
                db: _db!,
                collection: _coll!,
              ),
              if (_schemaOpened)
                MongoSchema(
                  engine: widget.engine,
                  db: _db!,
                  collection: _coll!,
                  onFilter: _filterFromSchema,
                )
              else
                const SizedBox.shrink(),
              if (_indexesOpened)
                MongoIndexes(
                  engine: widget.engine,
                  gate: widget.gate,
                  db: _db!,
                  collection: _coll!,
                )
              else
                const SizedBox.shrink(),
              MongoCommand(
                engine: widget.engine,
                gate: widget.gate,
                db: _db!,
                collection: _coll!,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _header(bool wide) {
    final p = TermulThemeData.of(context).palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (!wide)
            TuiButton(
              key: const ValueKey('mongo-back'),
              label: '‹ Collections',
              variant: TuiButtonVariant.secondary,
              onPressed: () async {
                if (await mayDrop()) setState(() => _phoneList = true);
              },
            ),
          Text(
            '$_db.$_coll',
            style: TextStyle(
              color: p.text,
              fontFamily: TermulFonts.mono,
              fontSize: 14,
            ),
          ),
          TuiSelect<_Tab>(
            options: const [
              (_Tab.documents, 'Documents'),
              (_Tab.aggregate, 'Aggregate'),
              (_Tab.schema, 'Schema'),
              (_Tab.indexes, 'Indexes'),
              (_Tab.command, 'Command'),
            ],
            value: _tab,
            onChanged: (t) async {
              if (t != _Tab.documents && !await mayDrop()) return;
              setState(() {
                _tab = t;
                if (t == _Tab.indexes) _indexesOpened = true;
                if (t == _Tab.schema) _schemaOpened = true;
              });
            },
          ),
          if (_tab == _Tab.documents) ...[
            TuiSelect<MongoView>(
              options: const [
                (MongoView.list, 'List'),
                (MongoView.json, 'JSON'),
                (MongoView.table, 'Table'),
              ],
              value: _view,
              onChanged: _setView,
            ),
            TuiButton(
              key: const ValueKey('mongo-insert'),
              label: '+ Document',
              logName: 'Mongo insert document',
              variant: TuiButtonVariant.secondary,
              onPressed: _readOnly ? null : _insert,
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _documents(TermulPalette p) => [
    _queryBar(p),
    Expanded(child: _body(p)),
    if (!_pending.isEmpty) _pendingBar(p),
    _footer(p),
  ];

  Widget _queryBar(TermulPalette p) {
    Widget field(
      String name,
      String label,
      TextEditingController c,
      String hint, {
      FocusNode? focus,
    }) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TuiField(
          label: label,
          controller: c,
          hint: hint,
          focusNode: focus,
          autocorrect: false,
          enableSuggestions: false,
          errorText: _problems[name]?.toString(),
          onChanged: (_) {
            _recheck();
            if (focus != null) {
              _suggestionsOff = false;
              _hi = -1;
              _syncSuggestions();
            }
          },
          onSubmitted: (_) => _findNow(),
        ),
        if (_problems[name] != null && name != 'skip')
          MongoProblemSnippet(text: c.text, problem: _problems[name]!),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 22),
                child: Tooltip(
                  message: 'History and favorites',
                  child: TuiButton(
                    key: const ValueKey('mongo-history'),
                    label: '◷ ▾',
                    logName: 'Mongo history',
                    variant: TuiButtonVariant.secondary,
                    onPressed: _openHistory,
                  ),
                ),
              ),
              Expanded(
                child: OverlayPortal(
                  controller: _suggest,
                  overlayChildBuilder: (_) {
                    final narrow = MediaQuery.sizeOf(context).width < 600;
                    if (narrow) {
                      // On a phone the list takes the screen's width and
                      // stands on the field, above the keyboard.
                      final box =
                          _filterKey.currentContext?.findRenderObject()
                              as RenderBox?;
                      final top = box == null || !box.attached
                          ? 0.0
                          : box.localToGlobal(Offset.zero).dy;
                      return Positioned(
                        left: 12,
                        right: 12,
                        bottom: MediaQuery.sizeOf(context).height - top,
                        child: MongoSuggestionList(
                          items: _suggestions,
                          highlighted: _hi,
                          onPoint: _point,
                          onPick: _pick,
                          now: DateTime.now(),
                          preview: false,
                          maxWidth: double.infinity,
                        ),
                      );
                    }
                    return CompositedTransformFollower(
                      link: _filterLink,
                      showWhenUnlinked: false,
                      targetAnchor: Alignment.bottomLeft,
                      followerAnchor: Alignment.topLeft,
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: MongoSuggestionList(
                          items: _suggestions,
                          highlighted: _hi,
                          onPoint: _point,
                          onPick: _pick,
                          now: DateTime.now(),
                          maxWidth: _filterWidth,
                        ),
                      ),
                    );
                  },
                  child: LayoutBuilder(
                    builder: (context, box) {
                      _filterWidth = box.maxWidth;
                      return CompositedTransformTarget(
                        link: _filterLink,
                        child: KeyedSubtree(
                          key: _filterKey,
                          child: Focus(
                            canRequestFocus: false,
                            onKeyEvent: _suggestKey,
                            child: field(
                              'filter',
                              'Filter',
                              _filter,
                              '{ "status": "pending" }',
                              focus: _filterFocus,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 22),
                child: Row(
                  spacing: 6,
                  children: [
                    TuiButton(
                      key: const ValueKey('mongo-find'),
                      label: 'Find',
                      logName: 'Mongo find',
                      onPressed: _problems.isEmpty ? _findNow : null,
                    ),
                    TuiButton(
                      key: const ValueKey('mongo-options'),
                      label: 'Options',
                      variant: TuiButtonVariant.secondary,
                      onPressed: () => setState(() => _options = !_options),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_options) ...[
            const SizedBox(height: 8),
            field('project', 'Project', _project, '{ "name": 1 }'),
            const SizedBox(height: 8),
            field('sort', 'Sort', _sort, '{ "createdAt": -1 }'),
            const SizedBox(height: 8),
            field('skip', 'Skip', _skip, '0'),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  'Page size',
                  style: TextStyle(color: p.muted, fontSize: 12),
                ),
                const SizedBox(width: 8),
                TuiSelect<int>(
                  options: [for (final s in mongoPageSizes) (s, '$s')],
                  value: _size,
                  onChanged: (s) async {
                    if (!await mayDrop()) return;
                    setState(() => _size = s);
                    await _read(skip: 0);
                  },
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _body(TermulPalette p) {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(_error!, style: TextStyle(color: p.red)),
      );
    }
    final page = _page;
    if (page == null) {
      return _loading
          ? const Center(child: TuiSpinner())
          : Center(
              child: Text(
                _problems.isEmpty ? '' : 'Fix the query first',
                style: TextStyle(color: p.muted),
              ),
            );
    }
    final rows = _rows(page);
    if (rows.isEmpty) {
      return Center(
        child: Text('No documents', style: TextStyle(color: p.muted)),
      );
    }
    return switch (_view) {
      MongoView.list => ListView(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        children: [for (final r in rows) _card(r)],
      ),
      MongoView.json => ListView(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        children: [
          for (final r in rows)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                border: Border.all(
                  color: switch (r.state) {
                    DocState.plain => p.border,
                    DocState.edited => p.yellow,
                    DocState.deleted => p.red,
                    DocState.added => p.green,
                  },
                ),
              ),
              child: SelectableText(
                mongoJsonText(r.doc),
                style: TextStyle(
                  fontFamily: TermulFonts.mono,
                  fontSize: 12.5,
                  color: p.text,
                ),
              ),
            ),
        ],
      ),
      MongoView.table => _table(rows, p),
    };
  }

  List<_Row> _rows(MongoPage page) => [
    for (final (i, d) in _pending.inserts.indexed)
      _Row(d, DocState.added, insertAt: i),
    for (final d in page.documents) _rowFor(d),
  ];

  _Row _rowFor(Map<String, Object?> d) {
    final key = idKey(d['_id']);
    if (_pending.deletes.containsKey(key)) {
      return _Row(d, DocState.deleted, original: d);
    }
    final e = _pending.edits[key];
    if (e != null) {
      return _Row(e.now, DocState.edited, original: d, was: e.was);
    }
    return _Row(d, DocState.plain, original: d);
  }

  Widget _card(_Row r) => MongoDocCard(
    key: ValueKey(
      'mongo-card-${idKey(r.doc['_id'])}-${r.state.name}-${r.insertAt}',
    ),
    doc: r.doc,
    state: r.state,
    readOnly: _readOnly,
    changed: r.was == null
        ? const {}
        : {
            ...diffDocuments(r.was!, r.doc).set.keys,
            ...diffDocuments(r.was!, r.doc).unset,
          },
    onEdit: () => _edit(r.original ?? r.doc),
    onClone: () => _clone(r.doc),
    onDelete: () => setState(() => _pending.flagDelete(r.original!)),
    onUndo: () => setState(() {
      switch (r.state) {
        case DocState.edited:
          _pending.edits.remove(idKey(r.doc['_id']));
        case DocState.deleted:
          _pending.unflagDelete(r.original!);
        case DocState.added:
          _pending.inserts.removeAt(r.insertAt!);
        case DocState.plain:
          break;
      }
    }),
  );

  Widget _table(List<_Row> rows, TermulPalette p) {
    final cols = mongoColumns([for (final r in rows) r.doc]);
    final sel = _selected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: TuiDataGrid(
            readOnly: true,
            minColumnWidth: 90,
            columns: [
              for (final c in cols)
                TuiDataGridColumn(
                  id: c,
                  label: c,
                  width: c == '_id' ? 220 : 140,
                ),
            ],
            rows: [
              for (final (i, r) in rows.indexed)
                TuiDataGridRow(
                  id: '$i',
                  isNew: r.state == DocState.added,
                  deleted: r.state == DocState.deleted,
                  cells: [
                    for (final c in cols)
                      TuiDataGridCell(
                        value: mongoCellText(r.doc[c]),
                        dirty:
                            r.was != null &&
                            diffDocuments(r.was!, r.doc).set.containsKey(c),
                      ),
                  ],
                ),
            ],
            selectedRow: sel,
            onCellTap: (row, _) => setState(() => _selected = row),
          ),
        ),
        if (sel != null && sel < rows.length)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (rows[sel].state == DocState.plain && !_readOnly) ...[
                  TuiButton(
                    label: 'Edit',
                    variant: TuiButtonVariant.secondary,
                    onPressed: () => _edit(rows[sel].original!),
                  ),
                  TuiButton(
                    label: 'Clone',
                    variant: TuiButtonVariant.secondary,
                    onPressed: () => _clone(rows[sel].doc),
                  ),
                  TuiButton(
                    label: 'Delete',
                    variant: TuiButtonVariant.secondary,
                    onPressed: () => setState(
                      () => _pending.flagDelete(rows[sel].original!),
                    ),
                  ),
                ] else
                  _card(rows[sel]),
              ],
            ),
          ),
      ],
    );
  }

  Widget _pendingBar(TermulPalette p) => KeyedSubtree(
    key: const ValueKey('mongo-pending-bar'),
    child: TuiPendingBar(
      message: _pendingText(),
      previewLabel: 'Preview commands',
      busy: _saving,
      onPreview: _preview,
      onDiscard: _discard,
      onSave: _save,
    ),
  );

  String _pendingText() {
    final parts = [
      if (_pending.edits.isNotEmpty) '${_pending.edits.length} edited',
      if (_pending.deletes.isNotEmpty) '${_pending.deletes.length} to delete',
      if (_pending.inserts.isNotEmpty) '${_pending.inserts.length} new',
    ];
    return 'unsaved: ${parts.join(', ')}';
  }

  Widget _footer(TermulPalette p) {
    final page = _page;
    final style = TextStyle(color: p.muted, fontSize: 12);
    if (page == null) return const SizedBox(height: 8);
    final from = page.documents.isEmpty ? 0 : page.skip + 1;
    final to = page.skip + page.documents.length;
    final total = page.total;
    final range = total == null
        ? '$from–$to'
        : '$from–$to of ${page.totalIsExact ? '' : '~'}$total';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text(
            '$range · ${page.ms} ms',
            key: const ValueKey('mongo-range'),
            style: style,
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              TuiButton(
                key: const ValueKey('mongo-prev'),
                label: '‹ Prev',
                variant: TuiButtonVariant.secondary,
                onPressed: page.skip > 0 ? () => _go(page.skip - _size) : null,
              ),
              TuiButton(
                key: const ValueKey('mongo-next'),
                label: 'Next ›',
                variant: TuiButtonVariant.secondary,
                onPressed: page.hasMore ? () => _go(page.skip + _size) : null,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One document as shown: as read, with its pending edit, flagged, or new.
class _Row {
  const _Row(this.doc, this.state, {this.original, this.was, this.insertAt});

  final Map<String, Object?> doc;
  final DocState state;

  /// The document as read, the one an edit or a deletion is keyed by.
  final Map<String, Object?>? original;

  /// An edited document as it was loaded.
  final Map<String, Object?>? was;

  /// Which new document, for one waiting to be inserted.
  final int? insertAt;
}
