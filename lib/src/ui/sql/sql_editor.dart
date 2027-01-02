import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../db/history/favorite_queries.dart';
import '../../db/history/query_history.dart';
import '../../db/row_json.dart';
import '../../db/safety/risk.dart' as risk show SqlDialect;
import '../../db/safety/safety_gate.dart' hide SqlDialect;
import '../../db/sql_complete.dart';
import '../../db/sql_engine.dart';
import '../../db/sql_script.dart';
import '../../db/wire.dart' show DbException;
import '../../telemetry/app_log.dart';
import 'sql_export_dialog.dart';
import '../text_size.dart';
import '../toast.dart';
import '../tui.dart';
import '../v2/home_mode.dart' show forFinger;
import '../v2/shell_scope.dart';
import '../v2/sidebar_row.dart' show SidebarRow, SidebarSpinner;

/// One statement's outcome, shown as a result tab.
class _Ran {
  _Ran(this.sql, {this.set, this.error, this.ms = 0, this.range});
  final String sql;
  final SqlResultSet? set;
  final String? error;
  final int ms;

  /// Where the error points in [sql].
  final ({int start, int end})? range;
}

/// The SQL box: type, complete, run the statement at the cursor, the
/// selection or the whole script, read each result in a tab of its own, and
/// see where an error points. What is run passes the safety [gate] first and
/// is written to the [history] after.
class SqlEditor extends StatefulWidget {
  const SqlEditor({
    super.key,
    required this.engine,
    required this.connectionId,
    required this.connectionName,
    this.gate,
    this.history,
    this.favorites,
    this.initialText = '',
    this.page = false,
    this.onText,
  });

  final SqlEngine engine;
  final String connectionId;
  final String connectionName;
  final DbSafetyGate? gate;
  final QueryHistory? history;

  /// Named queries, kept on this device for the connection.
  final FavoriteQueries? favorites;
  final String initialText;

  /// A query tab's layout: numbered lines and Run alone, the result under
  /// them. What else the box can do, the tab asks of [SqlEditorState].
  final bool page;

  /// Told the box's text each time it changes.
  final ValueChanged<String>? onText;

  @override
  State<SqlEditor> createState() => SqlEditorState();
}

class SqlEditorState extends State<SqlEditor> {
  late final TextEditingController _text = TextEditingController(
    text: widget.initialText,
  );
  final _focus = FocusNode();
  var _ran = <_Ran>[];
  var _tab = 0;
  var _running = false;

  /// What the last run sent, from what text: run again by the refresh.
  var _sent = (texts: const <String>[], script: '');

  /// The line of the box an error points at, until the text changes, and
  /// what the card says of it, which stays with the result.
  int? _errorLine;
  String? _errorAt;

  late var _seen = widget.initialText;

  String get text => _text.text;

  /// Table name → its schema, and the columns read so far for each.
  final _schemaOf = <String, String>{};
  final _columns = <String, List<String>>{};
  final _loading = <String>{};
  var _hints = <String>[];

  risk.SqlDialect get _riskDialect => switch (widget.engine.dialect) {
    SqlDialect.postgres => risk.SqlDialect.postgres,
    SqlDialect.sqlite => risk.SqlDialect.sqlite,
    _ => risk.SqlDialect.mysql,
  };

  @override
  void initState() {
    super.initState();
    _text.addListener(_onChange);
    unawaited(_loadTables());
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _loadTables() async {
    try {
      final all = await widget.engine.relations();
      if (!mounted) return;
      setState(() {
        for (final r in all) {
          _schemaOf.putIfAbsent(r.name, () => r.schema);
        }
      });
    } on Object {
      // Without the list, completion offers keywords alone.
    }
  }

  /// The columns of [table], read once when a statement names it.
  void _need(String table) {
    final schema = _schemaOf[table];
    if (schema == null || _columns.containsKey(table) || !_loading.add(table)) {
      return;
    }
    unawaited(
      widget.engine
          .describe(schema, table)
          .then((info) {
            if (mounted) {
              setState(() {
                _columns[table] = [for (final c in info.columns) c.name];
                _hints = _suggest();
              });
            }
          })
          .catchError((Object _) {
            if (mounted) setState(() => _columns[table] = const []);
          }),
    );
  }

  List<String> _suggest() {
    final sel = _text.selection;
    if (!sel.isValid || !sel.isCollapsed) return const [];
    final at = sel.baseOffset;
    final statement = statementAt(_text.text, at)?.text ?? '';
    for (final t in aliasesIn(statement).values) {
      _need(t);
    }
    return suggest(
      _text.text,
      at,
      tables: _schemaOf.keys.toList(),
      columnsOf: (t) => _columns[t] ?? const [],
    );
  }

  void _onChange() {
    if (_text.text != _seen) {
      _seen = _text.text;
      // The numbers beside the box follow its lines.
      if (widget.page) setState(() => _errorLine = null);
      widget.onText?.call(_seen);
    }
    final next = _suggest();
    if (next.join('\n') != _hints.join('\n')) setState(() => _hints = next);
  }

  /// Puts [word] in place of what is being typed.
  void accept(String word) {
    final at = _text.selection.baseOffset;
    final w = wordAt(_text.text, at);
    final next = _text.text.replaceRange(w.start, at, word);
    _text.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: w.start + word.length),
    );
    _focus.requestFocus();
  }

  /// Runs the selection, the statement at the cursor or, with [all], the
  /// whole script.
  Future<void> run({bool all = false}) async {
    if (_running) return;
    final sel = _text.selection;
    final script = _text.text;
    final List<String> texts;
    if (all) {
      texts = splitSqlStatements(script);
    } else if (sel.isValid && !sel.isCollapsed) {
      texts = splitSqlStatements(script.substring(sel.start, sel.end));
    } else {
      final one = statementAt(script, sel.isValid ? sel.baseOffset : 0);
      texts = one == null ? const [] : [one.text];
    }
    if (texts.isEmpty) {
      showToast(context, 'Nothing to run', type: TuiToastType.warning);
      return;
    }
    await _execute(texts, script);
  }

  /// Sends the last run's statements again.
  Future<void> rerun() async {
    if (_running || _sent.texts.isEmpty) return;
    await _execute(_sent.texts, _sent.script);
  }

  Future<void> _execute(List<String> texts, String script) async {
    appLog.add('action database run ${widget.engine.dialect.name}');
    final gate = widget.gate;
    // MySQL and MariaDB commit each DDL statement by themselves. Where the
    // gate is not going to ask anyway (level 1, 3 or 5, or a trust), say so.
    if (!widget.engine.dialect.transactionalDdl &&
        texts.any(
          (t) =>
              classifyCommand(PlannedCommand.sql(t, dialect: _riskDialect))
                  .risk
                  .index >=
              CommandRisk.ddl.index,
        ) &&
        (gate == null || gate.level.isOdd || gate.trusted.isNotEmpty)) {
      final go = await showTuiConfirmDialog(
        context,
        title: 'Structure change',
        message: "DDL can't be rolled back on MySQL/MariaDB",
        detail: 'Each CREATE, ALTER or DROP is committed as soon as it runs.',
        confirmLabel: 'Run anyway',
        cancelLabel: 'Cancel',
      );
      if (mounted) _focus.requestFocus();
      if (!go || !mounted) return;
    }
    if (gate != null) {
      final result = await gate.check([
        for (final t in texts) PlannedCommand.sql(t, dialect: _riskDialect),
      ]);
      if (!mounted) return;
      // Whatever the gate asked, the user goes on typing in the box.
      _focus.requestFocus();
      if (!result.allowed) {
        if (result.message.isNotEmpty) {
          showToast(context, result.message, type: TuiToastType.warning);
        }
        return;
      }
    }
    _sent = (texts: texts, script: script);
    setState(() {
      _running = true;
      _ran = [];
      _tab = 0;
      _errorLine = null;
      _errorAt = null;
    });
    final done = <_Ran>[];
    for (final t in texts) {
      final watch = Stopwatch()..start();
      _Ran ran;
      try {
        final sets = await widget.engine.run(t);
        ran = _Ran(
          t,
          set: sets.isEmpty ? const SqlResultSet(note: 'OK') : sets.last,
          ms: watch.elapsedMilliseconds,
        );
      } on DbException catch (e) {
        ran = _Ran(
          t,
          error: e.message,
          ms: watch.elapsedMilliseconds,
          range: errorRange(e.message, t),
        );
      }
      done.add(ran);
      unawaited(_record(ran));
      if (!mounted) return;
      setState(() => _ran = [...done]);
      if (ran.error != null) {
        _markError(script, texts, t, ran);
        break;
      }
    }
    if (mounted) setState(() => _running = false);
  }

  /// Selects the text an error points at, as the marker.
  void _markError(String script, List<String> texts, String t, _Ran ran) {
    final range = ran.range;
    final at = script.indexOf(t);
    if (range == null || at < 0) return;
    if (script != _text.text) return;
    final line =
        '\n'.allMatches(script.substring(0, at + range.start)).length + 1;
    setState(() {
      _errorLine = line;
      _errorAt = 'LINE $line: ${script.split('\n')[line - 1]}';
    });
    _text.selection = TextSelection(
      baseOffset: at + range.start,
      extentOffset: at + range.end,
    );
  }

  Future<void> _record(_Ran ran) async {
    final h = widget.history;
    if (h == null) return;
    final c = classifyCommand(
      PlannedCommand.sql(ran.sql, dialect: _riskDialect),
    );
    await h.record(
      HistoryEntry(
        at: DateTime.now(),
        connectionId: widget.connectionId,
        connectionName: widget.connectionName,
        command: ran.sql,
        risk: c.risk,
        ms: ran.ms,
        ok: ran.error == null,
        error: ran.error ?? '',
      ),
    );
  }

  Future<void> cancel() async {
    if (widget.engine.canCancel) await widget.engine.cancel();
  }

  Future<void> history() async {
    final h = widget.history;
    if (h == null) return;
    final picked = await showQueryHistory(
      context,
      history: h,
      connectionId: widget.connectionId,
      favorites: widget.favorites,
    );
    if (picked != null) load(picked);
  }

  /// Puts [sql] in the box in place of what it holds.
  void load(String sql) {
    _text.text = sql;
    _focus.requestFocus();
  }

  /// The selection, else the statement at the cursor, else the whole box:
  /// what a favorite keeps.
  String _current() {
    final sel = _text.selection;
    final script = _text.text;
    if (sel.isValid && !sel.isCollapsed) {
      return script.substring(sel.start, sel.end).trim();
    }
    final one = statementAt(script, sel.isValid ? sel.baseOffset : 0);
    return (one?.text ?? script).trim();
  }

  /// Asks a name for what the box holds and keeps it.
  Future<void> _saveFavorite() async {
    final store = widget.favorites;
    if (store == null) return;
    await keepFavorite(context, store, widget.connectionId, _current());
  }

  /// Keeps what the box holds, asking for a name; the page layout's menu.
  Future<void> saveFavorite() => _saveFavorite();

  /// The connection's favorites, to run one; the page layout's menu.
  Future<void> showFavorites() => _favorites();

  Future<void> _favorites() async {
    final store = widget.favorites;
    if (store == null) return;
    final picked = await showFavoriteQueries(
      context,
      store,
      widget.connectionId,
    );
    if (picked == null || !mounted) return;
    load(picked);
    await run(all: true);
  }

  /// Writes out the result on screen, when it has rows.
  Future<void> export() async {
    final ran = _ran.isEmpty ? null : _ran[_tab.clamp(0, _ran.length - 1)];
    final set = ran?.set;
    if (ran == null || set == null || set.columns.isEmpty) {
      showToast(context, 'No result to export', type: TuiToastType.warning);
      return;
    }
    await exportResult(
      context,
      widget.engine.dialect,
      set,
      table: singleTableOf(ran.sql),
    );
  }

  /// A result row whole, one `column: value` a line, with Copy.
  void _showRow(SqlResultSet set, int index) {
    final text = [
      for (var c = 0; c < set.columns.length; c++)
        '${set.columns[c]}: ${set.rows[index][c] ?? 'NULL'}',
    ].join('\n');
    unawaited(
      showDialog<void>(
        context: context,
        builder: (context) => TuiDialog(
          key: const ValueKey('row-dialog'),
          title: 'Row ${index + 1}',
          maxWidth: 520,
          actions: [
            TuiButton(
              label: 'Copy',
              logName: 'Copy',
              variant: TuiButtonVariant.secondary,
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: text)));
                showToast(context, 'Copied');
              },
            ),
            TuiButton(
              label: 'Close',
              logName: 'Close',
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
          child: SingleChildScrollView(
            child: SelectableText(
              text,
              style: TextStyle(fontFamily: TermulFonts.mono, fontSize: 13),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final mono = TextStyle(
      fontFamily: TermulFonts.mono,
      fontSize: 13,
      color: p.text,
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true): run,
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): run,
        const SingleActivator(
          LogicalKeyboardKey.enter,
          control: true,
          shift: true,
        ): () =>
            run(all: true),
        const SingleActivator(
          LogicalKeyboardKey.enter,
          meta: true,
          shift: true,
        ): () =>
            run(all: true),
        const SingleActivator(LogicalKeyboardKey.tab): () {
          if (_hints.isNotEmpty) accept(_hints.first);
        },
      },
      child: widget.page
          ? _pageLayout(p, mono)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                  child: TextField(
                    key: const ValueKey('sql-box'),
                    controller: _text,
                    focusNode: _focus,
                    style: mono,
                    minLines: 4,
                    maxLines: 10,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.multiline,
                    decoration: const InputDecoration(
                      hintText: 'SELECT …',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                if (_hints.isNotEmpty) _hintRow(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TuiButton(
                        label: 'Run',
                        prefix: '▶',
                        logName: 'Run',
                        onPressed: _running ? null : run,
                      ),
                      TuiButton(
                        label: 'Run all',
                        logName: 'Run all',
                        variant: TuiButtonVariant.secondary,
                        onPressed: _running ? null : () => run(all: true),
                      ),
                      if (_running && widget.engine.canCancel)
                        TuiButton(
                          label: 'Cancel',
                          logName: 'Cancel run',
                          variant: TuiButtonVariant.secondary,
                          onPressed: cancel,
                        ),
                      if (widget.favorites != null) ...[
                        TuiButton(
                          label: 'Save',
                          prefix: '★',
                          logName: 'Save favorite',
                          variant: TuiButtonVariant.secondary,
                          onPressed: _saveFavorite,
                        ),
                        TuiButton(
                          label: 'Favorites',
                          logName: 'Favorites',
                          variant: TuiButtonVariant.secondary,
                          onPressed: _favorites,
                        ),
                      ],
                      if (widget.history != null)
                        TuiButton(
                          label: 'History',
                          logName: 'History',
                          variant: TuiButtonVariant.secondary,
                          onPressed: history,
                        ),
                    ],
                  ),
                ),
                Expanded(child: _results(p, mono)),
              ],
            ),
    );
  }

  /// The server's refusal, with the line of the box it names.
  Widget _errorCard(_Ran r, String error, TermulPalette p, TextStyle mono) {
    final [first, ...rest] = error.split('\n');
    final more = [
      ?_errorAt,
      for (final l in rest)
        if (!l.startsWith('Position: ')) l,
    ];
    return Align(
      alignment: Alignment.topCenter,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
        child: Container(
          key: const ValueKey('sql-error'),
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: p.red.withValues(alpha: 0.14),
            border: Border.all(color: p.red),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, size: 16, color: p.red),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      first.startsWith(RegExp('[A-Z]{5,}:'))
                          ? first
                          : 'ERROR: $first',
                      style: mono.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (more.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      SelectableText(
                        more.join('\n'),
                        style: mono.copyWith(fontSize: 12, color: p.muted),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _hintRow() => SizedBox(
    height: 36,
    child: ListView(
      key: const ValueKey('hints'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      children: [
        for (final h in _hints)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: TuiButton(
              key: ValueKey('hint-$h'),
              label: h,
              logName: 'Complete',
              variant: TuiButtonVariant.secondary,
              onPressed: () => accept(h),
            ),
          ),
      ],
    ),
  );

  Widget _pageLayout(TermulPalette p, TextStyle mono) => LayoutBuilder(
    builder: (context, box) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: box.maxHeight * 0.45),
          child: _numbered(context, p, mono),
        ),
        if (_hints.isNotEmpty) _hintRow(),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: 96,
                  // A finger's height on a phone.
                  minHeight: ShellScope.phone(context)
                      ? SidebarRow.touchHeight
                      : 0,
                ),
                child: TuiButton(
                  label: _running ? 'Running…' : 'Run',
                  logName: 'Run',
                  leading: _running
                      ? SidebarSpinner(size: 13, color: p.bg)
                      : null,
                  // Filled while it runs, and a second press does nothing.
                  onPressed: run,
                ),
              ),
              if (_running && widget.engine.canCancel)
                forFinger(
                  TuiButton(
                    label: 'Cancel',
                    logName: 'Cancel run',
                    variant: TuiButtonVariant.secondary,
                    onPressed: cancel,
                  ),
                  touch: ShellScope.phone(context),
                ),
            ],
          ),
        ),
        Expanded(child: _results(p, mono)),
      ],
    ),
  );

  /// The box with its lines numbered, none of them wrapped, and the one an
  /// error points at marked.
  Widget _numbered(BuildContext context, TermulPalette p, TextStyle mono) {
    const tall = 2.0;
    final strut = StrutStyle.fromTextStyle(
      mono,
      height: tall,
      forceStrutHeight: true,
    );
    final line = MediaQuery.textScalerOf(context).scale(mono.fontSize!) * tall;
    final lines = '\n'.allMatches(_text.text).length + 1;
    final wrong = _errorLine;
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Stack(
        children: [
          if (wrong != null)
            Positioned(
              key: const ValueKey('sql-error-line'),
              top: (wrong - 1) * line,
              left: 4,
              right: 4,
              height: line,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: p.red.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 64,
                child: Padding(
                  padding: const EdgeInsets.only(left: 24),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        for (var n = 1; n <= lines; n++)
                          TextSpan(
                            text: n == lines ? '$n' : '$n\n',
                            style: n == wrong ? TextStyle(color: p.red) : null,
                          ),
                      ],
                    ),
                    key: const ValueKey('sql-lines'),
                    style: mono.copyWith(color: p.dim, height: tall),
                    strutStyle: strut,
                  ),
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, room) => SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(right: 24),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: math.max(0, room.maxWidth - 24),
                      ),
                      child: IntrinsicWidth(
                        child: TextField(
                          key: const ValueKey('sql-box'),
                          controller: _text,
                          focusNode: _focus,
                          style: mono.copyWith(height: tall),
                          strutStyle: strut,
                          maxLines: null,
                          autocorrect: false,
                          enableSuggestions: false,
                          keyboardType: TextInputType.multiline,
                          decoration: const InputDecoration.collapsed(
                            hintText: 'SELECT …',
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _results(TermulPalette p, TextStyle mono) {
    if (_ran.isEmpty) return const SizedBox();
    final labels = [
      for (final (i, r) in _ran.indexed)
        '${r.error != null ? '✕' : '✓'} ${i + 1}',
    ];
    final r = _ran[_tab.clamp(0, _ran.length - 1)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_ran.length > 1)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TuiTabs(
                tabs: labels,
                index: _tab.clamp(0, _ran.length - 1),
                onChanged: (i) => setState(() => _tab = i),
              ),
            ),
          ),
        Expanded(child: _one(r, p, mono)),
      ],
    );
  }

  Widget _one(_Ran r, TermulPalette p, TextStyle mono) {
    final error = r.error;
    if (error != null && widget.page) return _errorCard(r, error, p, mono);
    if (error != null) {
      final range = r.range;
      final line = range == null
          ? null
          : 'line ${'\n'.allMatches(r.sql.substring(0, range.start)).length + 1}, '
                'column ${range.start - r.sql.lastIndexOf('\n', range.start == 0 ? 0 : range.start - 1)}';
      return Padding(
        padding: const EdgeInsets.all(12),
        child: SelectableText(
          '${line == null ? '' : 'Error at $line\n'}$error',
          key: const ValueKey('sql-error'),
          style: mono.copyWith(color: p.red),
        ),
      );
    }
    final set = r.set!;
    // The tab's page writes its count in the design's own type.
    final note = TextStyle(
      fontFamily: widget.page ? TermulFonts.ui : TermulFonts.mono,
      fontSize: 12,
      color: p.muted,
    );
    final rows =
        '${set.columns.isEmpty ? set.note : '${set.rows.length} row${set.rows.length == 1 ? '' : 's'}'}'
        '${set.truncated ? ' (first ${set.rows.length} shown)' : ''}'
        ' · ${r.ms} ms';
    final head = widget.page
        ? Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 6),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    rows,
                    key: const ValueKey('sql-note'),
                    style: note,
                  ),
                ),
                const SizedBox(width: 24),
                TuiIconButton(
                  icon: '↻',
                  data: Icons.refresh,
                  tooltip: 'Run again',
                  size: ShellScope.phone(context)
                      ? SidebarRow.touchHeight
                      : null,
                  iconSize: 15,
                  color: p.muted,
                  onPressed: _running ? null : rerun,
                ),
              ],
            ),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    rows,
                    key: const ValueKey('sql-note'),
                    style: note,
                  ),
                ),
                if (set.columns.isNotEmpty)
                  TuiButton(
                    label: 'Export',
                    logName: 'Export',
                    variant: TuiButtonVariant.secondary,
                    onPressed: () => unawaited(
                      exportResult(
                        context,
                        widget.engine.dialect,
                        set,
                        table: singleTableOf(r.sql),
                      ),
                    ),
                  ),
              ],
            ),
          );
    if (set.columns.isEmpty) {
      return Align(alignment: Alignment.topLeft, child: head);
    }
    final widths = [
      for (var c = 0; c < set.columns.length; c++)
        (set.rows
                        .take(50)
                        .fold<int>(
                          set.columns[c].length,
                          (m, row) => (row[c]?.length ?? 4) > m
                              ? (row[c]?.length ?? 4)
                              : m,
                        ) *
                    8.0 +
                24)
            .clamp(72.0, 360.0),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head,
        Expanded(
          child: ContentText(
            child: TuiDataGrid(
              readOnly: true,
              minColumnWidth: 64,
              onSelect: (at) => _showRow(set, at.$1),
              onRowMenu: (d, at) async {
                final copy = await showTuiMenu<VoidCallback>(
                  context,
                  at: at,
                  entries: [menuAction('Copy row as JSON', () {})],
                );
                if (copy == null || !mounted) return;
                unawaited(
                  Clipboard.setData(
                    ClipboardData(text: rowJson(set.columns, set.rows[d])),
                  ),
                );
                showToast(context, 'Copied');
              },
              columns: [
                for (var c = 0; c < set.columns.length; c++)
                  TuiDataGridColumn(
                    id: '$c',
                    label: set.columns[c],
                    width: widths[c],
                    numeric: TuiDataGridColumn.holdsNumbers(
                      c < set.columnTypes.length ? set.columnTypes[c] : '',
                      [for (final r in set.rows.take(100)) r[c]],
                    ),
                  ),
              ],
              rows: [
                for (final (i, row) in set.rows.indexed)
                  TuiDataGridRow(
                    id: '$i',
                    cells: [for (final v in row) TuiDataGridCell(value: v)],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A name for [sql], asked before it is kept: null when the user gave up.
/// [taken] are the names the connection has.
Future<String?> askFavoriteName(
  BuildContext context, {
  required String sql,
  required List<String> taken,
}) => showDialog<String>(
  context: context,
  builder: (context) =>
      _FavoriteNameDialog(title: 'Save query', sql: sql, taken: taken),
);

/// The connection's history: the command picked, or null. A star on an entry
/// keeps it in [favorites].
Future<String?> showQueryHistory(
  BuildContext context, {
  required QueryHistory history,
  required String connectionId,
  FavoriteQueries? favorites,
}) async {
  final all = await history.entries(connectionId: connectionId);
  if (!context.mounted) return null;
  return showDialog<String>(
    context: context,
    builder: (context) =>
        _HistoryDialog(all, connectionId: connectionId, favorites: favorites),
  );
}

/// The connection's favorites: the query of the one to run, or null.
Future<String?> showFavoriteQueries(
  BuildContext context,
  FavoriteQueries store,
  String connectionId,
) => showDialog<String>(
  context: context,
  builder: (context) =>
      _FavoritesDialog(store: store, connectionId: connectionId),
);

/// Asks a name for [sql] and keeps it. Nothing of the name or the query goes
/// to the app log.
Future<void> keepFavorite(
  BuildContext context,
  FavoriteQueries store,
  String connectionId,
  String sql,
) async {
  final text = sql.trim();
  if (text.isEmpty) {
    showToast(context, 'Nothing to keep', type: TuiToastType.warning);
    return;
  }
  final taken = [for (final f in await store.list(connectionId)) f.name];
  if (!context.mounted) return;
  final name = await showDialog<String>(
    context: context,
    builder: (context) => _FavoriteNameDialog(
      title: 'Save to favorites',
      sql: text,
      taken: taken,
    ),
  );
  if (name == null || !context.mounted) return;
  try {
    await store.add(connectionId, name, text);
  } on DbException catch (e) {
    if (context.mounted) {
      showToast(context, e.message, type: TuiToastType.warning);
    }
    return;
  }
  appLog.add('action database favorite save');
  if (context.mounted) {
    showToast(context, 'Saved to favorites', type: TuiToastType.success);
  }
}

class _HistoryDialog extends StatefulWidget {
  const _HistoryDialog(
    this.entries, {
    required this.connectionId,
    this.favorites,
  });
  final List<HistoryEntry> entries;
  final String connectionId;

  /// Where a star keeps a command; null where favorites are off.
  final FavoriteQueries? favorites;

  @override
  State<_HistoryDialog> createState() => _HistoryDialogState();
}

class _HistoryDialogState extends State<_HistoryDialog> {
  final _q = TextEditingController();
  final _qFocus = FocusNode();

  /// The queries kept already, whose entries wear a filled star.
  var _kept = const <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final all = await widget.favorites?.list(widget.connectionId);
    if (all != null && mounted) {
      setState(() => _kept = {for (final f in all) f.sql});
    }
  }

  Future<void> _keep(String sql) async {
    await keepFavorite(context, widget.favorites!, widget.connectionId, sql);
    if (mounted) await _load();
  }

  /// Filled for a command already kept, which a press then leaves be: a
  /// disabled button would let the press through to the row under it.
  Widget _star(HistoryEntry e, TermulPalette p) {
    final kept = _kept.contains(e.command.trim());
    return TuiIconButton(
      key: ValueKey(
        'favorite-${e.at.microsecondsSinceEpoch}-${e.command.hashCode}',
      ),
      icon: kept ? '★' : '☆',
      data: kept ? Icons.star : Icons.star_border,
      tooltip: kept ? 'In favorites' : 'Save to favorites',
      size: TermulCards.phone(context) ? SidebarRow.touchHeight : null,
      color: kept ? p.accent : null,
      onPressed: () {
        if (!kept) unawaited(_keep(e.command));
      },
    );
  }

  @override
  void dispose() {
    _q.dispose();
    _qFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final q = _q.text.toLowerCase();
    final shown = [
      for (final e in widget.entries)
        if (q.isEmpty || e.command.toLowerCase().contains(q)) e,
    ];
    return TuiDialog(
      title: 'History',
      maxWidth: 640,
      actions: [
        TuiButton(
          label: 'Close',
          logName: 'Close',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: SizedBox(
        height: 360,
        child: Column(
          spacing: 6,
          children: [
            TuiSearchBox(
              fieldKey: const ValueKey('history-search'),
              controller: _q,
              focusNode: _qFocus,
              hint: 'Search',
              autocorrect: false,
              touch: TermulCards.phone(context),
              onChanged: (_) => setState(() {}),
              onClear: () => setState(() => _q.clear()),
            ),
            Expanded(
              child: shown.isEmpty
                  ? const Center(
                      child: TuiText('Nothing here yet', tone: TuiTextTone.dim),
                    )
                  : ListView(
                      children: [
                        for (final e in shown)
                          SidebarRow(
                            key: ValueKey(
                              'history-${e.at.microsecondsSinceEpoch}-${e.command.hashCode}',
                            ),
                            label: e.command,
                            lines: 2,
                            title: TuiText(
                              e.command,
                              code: true,
                              size: 12,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              tone: e.ok ? TuiTextTone.normal : TuiTextTone.red,
                            ),
                            subtitle: TuiText(
                              '${e.at.toLocal().toString().split('.').first} · ${e.ms} ms'
                              '${e.ok ? '' : ' · ${e.error}'}',
                              tone: TuiTextTone.muted,
                              size: 11,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: widget.favorites == null
                                ? null
                                : _star(e, p),
                            touch: TermulCards.phone(context),
                            onTap: () => Navigator.of(context).pop(e.command),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A name for a favorite, with the query it keeps shown below.
class _FavoriteNameDialog extends StatefulWidget {
  const _FavoriteNameDialog({
    required this.title,
    required this.sql,
    this.initial = '',
    this.taken = const [],
  });
  final String title;
  final String sql;
  final String initial;

  /// Names this connection has, to say a clash before it is sent.
  final List<String> taken;

  @override
  State<_FavoriteNameDialog> createState() => _FavoriteNameDialogState();
}

class _FavoriteNameDialogState extends State<_FavoriteNameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final name = _name.text.trim();
    final clash = widget.taken.any(
      (t) => t.toLowerCase() == name.toLowerCase() && t != widget.initial,
    );
    return TuiDialog(
      title: widget.title,
      maxWidth: 520,
      actions: [
        TuiButton(
          label: 'Cancel',
          logName: 'Cancel',
          variant: TuiButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
        TuiButton(
          label: 'Save',
          logName: 'Save favorite name',
          onPressed: name.isEmpty || clash
              ? null
              : () => Navigator.of(context).pop(name),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          TuiField(
            key: const ValueKey('favorite-name'),
            label: 'Name',
            controller: _name,
            autofocus: true,
            inputFormatters: [
              LengthLimitingTextInputFormatter(maxFavoriteName),
            ],
            errorText: clash ? 'A favorite has that name' : null,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              if (name.isNotEmpty && !clash) Navigator.of(context).pop(name);
            },
          ),
          TuiBlock(
            key: const ValueKey('favorite-sql'),
            color: p.bg,
            edge: p.border,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 120),
              child: SingleChildScrollView(
                child: TuiText(widget.sql, code: true, size: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The connection's favorites: Run one, rename it, delete it.
class _FavoritesDialog extends StatefulWidget {
  const _FavoritesDialog({required this.store, required this.connectionId});
  final FavoriteQueries store;
  final String connectionId;

  @override
  State<_FavoritesDialog> createState() => _FavoritesDialogState();
}

class _FavoritesDialogState extends State<_FavoritesDialog> {
  final _q = TextEditingController();
  final _qFocus = FocusNode();
  List<FavoriteQuery>? _all;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _q.dispose();
    _qFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final all = await widget.store.list(widget.connectionId);
    if (mounted) setState(() => _all = all);
  }

  Future<void> _rename(FavoriteQuery f) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => _FavoriteNameDialog(
        title: 'Rename favorite',
        sql: f.sql,
        initial: f.name,
        taken: [for (final x in _all ?? const <FavoriteQuery>[]) x.name],
      ),
    );
    if (name == null || name == f.name || !mounted) return;
    try {
      await widget.store.rename(widget.connectionId, f.id, name);
    } on DbException catch (e) {
      if (mounted) showToast(context, e.message, type: TuiToastType.warning);
    }
    appLog.add('action database favorite rename');
    await _load();
  }

  Future<void> _delete(FavoriteQuery f) async {
    final go = await showTuiConfirmDialog(
      context,
      title: 'Delete favorite',
      message: 'Delete "${f.name}"?',
      confirmLabel: 'Delete',
      cancelLabel: 'Cancel',
    );
    if (!go || !mounted) return;
    await widget.store.remove(widget.connectionId, f.id);
    appLog.add('action database favorite delete');
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final all = _all;
    final q = _q.text.toLowerCase();
    final shown = all == null
        ? const <FavoriteQuery>[]
        : [
            for (final f in all)
              if (q.isEmpty ||
                  f.name.toLowerCase().contains(q) ||
                  f.sql.toLowerCase().contains(q))
                f,
          ];
    final phone = TermulCards.phone(context);
    return TuiDialog(
      title: 'Favorites',
      maxWidth: 640,
      actions: [
        TuiButton(
          label: 'Close',
          logName: 'Close',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: SizedBox(
        height: 360,
        child: Column(
          spacing: 6,
          children: [
            TuiSearchBox(
              fieldKey: const ValueKey('favorites-search'),
              controller: _q,
              focusNode: _qFocus,
              hint: 'Search',
              autocorrect: false,
              touch: phone,
              onChanged: (_) => setState(() {}),
              onClear: () => setState(() => _q.clear()),
            ),
            Expanded(
              child: all == null
                  ? const SizedBox()
                  : all.isEmpty
                  ? const Center(
                      child: TuiText(
                        'No favorites yet. Save a query with ★ Save.',
                        key: ValueKey('favorites-empty'),
                        tone: TuiTextTone.dim,
                      ),
                    )
                  : shown.isEmpty
                  ? const Center(
                      child: TuiText('Nothing here yet', tone: TuiTextTone.dim),
                    )
                  : ListView(
                      key: const ValueKey('favorites'),
                      children: [
                        for (final f in shown)
                          SidebarRow(
                            key: ValueKey('favorite-${f.id}'),
                            label: f.name,
                            title: TuiText(
                              f.name,
                              tone: TuiTextTone.accent,
                              bold: true,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 6,
                              children: [
                                TuiText(
                                  f.sql,
                                  code: true,
                                  size: 12,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    TuiButton(
                                      label: 'Run',
                                      logName: 'Run favorite',
                                      onPressed: () =>
                                          Navigator.of(context).pop(f.sql),
                                    ),
                                    TuiButton(
                                      label: 'Rename',
                                      logName: 'Rename favorite',
                                      variant: TuiButtonVariant.secondary,
                                      onPressed: () => _rename(f),
                                    ),
                                    TuiButton(
                                      label: 'Delete',
                                      logName: 'Delete favorite',
                                      variant: TuiButtonVariant.secondary,
                                      onPressed: () => _delete(f),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            touch: phone,
                            onTap: () => Navigator.of(context).pop(f.sql),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
