/// An agent's query and what came of it, in the chat (#548): on a phone a
/// compact card and a sheet with the rows (ADBrp), on a desktop the rows in
/// the chat itself (ADBr), and the card that asks before a write. They take
/// their data and say what was tapped.
library;

import 'dart:convert';

import 'package:flutter/material.dart';

import '../../db/ai/db_identity.dart';
import '../../db/ai/db_result.dart';
import '../../db/db_session.dart' show DbKind;
import '../../db/safety/safety_gate.dart';
import '../code_languages.dart';
import '../termul/components.dart';
import '../termul/termul_theme.dart';
import 'permission_card.dart' show AskGate, AskGated;
import 'db_access_cards.dart';

/// The rows a device shows of what Claude got.
const dbShownRows = dbCardMaxRows;

/// And how many a desktop card shows before "Show all".
const dbFoldedRows = 9;

/// What a grid's header and each of its rows take.
const _headerHeight = 34.0, _rowHeight = 31.0;

const _sentNote = 'Results are sent to the model with this conversation.';

/// `PostgreSQL` for `postgres`.
String _engineLabel(String engine) =>
    DbKind.values.where((k) => engineName(k) == engine).firstOrNull?.label ??
    engine;

class _Badges extends StatelessWidget {
  const _Badges(this.engine, this.env);

  final String engine;
  final DbEnvironment env;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 6,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      if (engine.isNotEmpty) TuiBadge(label: _engineLabel(engine)),
      DbEnvTag(env),
    ],
  );
}

/// The card's frame, with whose query it is. A desktop's header is one line,
/// with [status] at its end.
class _Card extends StatelessWidget {
  const _Card({
    required this.name,
    required this.engine,
    required this.env,
    required this.children,
    this.wide = false,
    this.status = '',
    this.waiting = false,
  });

  final String name;
  final String engine;
  final DbEnvironment env;
  final List<Widget> children;
  final bool wide;
  final String status;
  final bool waiting;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final title = TuiText(
      engine.isEmpty ? name : '$name · $engine',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      bold: true,
    );
    return TuiAskFrame(
      waiting: waiting,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.storage_outlined, size: 16, color: p.accent),
              const SizedBox(width: 8),
              if (wide) ...[
                Flexible(child: title),
                const SizedBox(width: 10),
                _Badges(engine, env),
                const Spacer(),
                if (status.isNotEmpty)
                  TuiText(status, tone: TuiTextTone.muted, size: 11),
              ] else
                Expanded(child: title),
            ],
          ),
          if (!wide) ...[const SizedBox(height: 6), _Badges(engine, env)],
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }
}

/// The statement, coloured; on one line when [oneLine].
class DbStatement extends StatelessWidget {
  const DbStatement({
    super.key,
    required this.statement,
    required this.engine,
    this.oneLine = false,
  });

  final String statement;
  final String engine;
  final bool oneLine;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final base = TuiText.styleOf(context, size: 11, code: true);
    final text = oneLine
        ? statement.trim().replaceAll(RegExp(r'\s+'), ' ')
        : statement;
    final path = switch (engine) {
      'mongodb' => 'q.js',
      'redis' => 'q.sh',
      _ => 'q.sql',
    };
    final span =
        highlightCode(path, text, base, Theme.of(context).brightness) ??
        TextSpan(text: text, style: base);
    return TuiBlock(
      color: p.bg,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: oneLine
          ? Text.rich(span, maxLines: 1, overflow: TextOverflow.ellipsis)
          : SelectableText.rich(span),
    );
  }
}

Widget _secondary(String label, String logName, VoidCallback onPressed) =>
    TuiButton(
      label: label,
      logName: logName,
      variant: TuiButtonVariant.secondary,
      centered: true,
      onPressed: onPressed,
    );

/// A read, small enough for the chat; [onShow] opens its rows.
class DbResultCard extends StatelessWidget {
  const DbResultCard({super.key, required this.result, required this.onShow});

  final DbAiResult result;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) => _Card(
    name: result.name,
    engine: result.engine,
    env: result.env,
    children: [
      DbStatement(
        statement: result.statement,
        engine: result.engine,
        oneLine: true,
      ),
      const SizedBox(height: 6),
      Row(
        children: [
          Expanded(
            child: TuiText(
              '${dbSize(result)} · ${took(result.ms)}',
              tone: TuiTextTone.muted,
              size: 11,
            ),
          ),
          TuiButton(
            label: 'Show result ›',
            logName: 'Show database result',
            variant: TuiButtonVariant.link,
            onPressed: onShow,
          ),
        ],
      ),
    ],
  );
}

/// A query the database refused: its words as they came.
class DbFailedCard extends StatelessWidget {
  const DbFailedCard({
    super.key,
    required this.name,
    required this.engine,
    required this.env,
    required this.statement,
    required this.error,
    required this.onOpen,
    this.ms,
    this.wide = false,
  });

  final bool wide;
  final String name;
  final String engine;
  final DbEnvironment env;
  final String statement;
  final String error;

  /// How long the query ran before failing, when known.
  final int? ms;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final status = ms != null ? 'failed in ${took(ms!)}' : 'failed';
    final open = _secondary(
      'Open in Database tab',
      'Open database result',
      onOpen,
    );
    return _Card(
      name: name,
      engine: engine,
      env: env,
      wide: wide,
      status: status,
      children: [
        DbStatement(statement: statement, engine: engine),
        const SizedBox(height: 8),
        if (!wide) ...[
          TuiText(status, tone: TuiTextTone.muted, size: 11),
          const SizedBox(height: 6),
        ],
        _Error(error),
        const SizedBox(height: 8),
        if (wide) Align(alignment: Alignment.centerLeft, child: open) else open,
      ],
    );
  }
}

class _Error extends StatelessWidget {
  const _Error(this.error);

  final String error;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return TuiBlock(
      color: TermulInputs.lit(p, danger: true),
      child: SelectableText(
        error,
        style: TuiText.styleOf(
          context,
          tone: TuiTextTone.red,
          size: 11,
          code: true,
        ),
      ),
    );
  }
}

/// A cell's words; null stays null, to be drawn as NULL.
String? _cell(Object? v) => switch (v) {
  null => null,
  final String s => s,
  Map() || List() => jsonEncode(v),
  _ => '$v',
};

/// [rows] under [columns] as a grid to scroll, its columns as wide as their
/// words, up to a limit.
Widget _grid(List<String> columns, List<List<Object?>> rows) {
  final cells = [
    for (final r in rows)
      [for (var i = 0; i < columns.length; i++) _cell(i < r.length ? r[i] : 0)],
  ];
  double width(int i) {
    var longest = columns[i].length;
    for (final r in cells) {
      final n = r[i]?.length ?? 4;
      if (n > longest) longest = n;
    }
    return (longest.clamp(4, 22) * 7.5) + 20;
  }

  return TuiDataGrid(
    readOnly: true,
    minColumnWidth: 50,
    columns: [
      for (var i = 0; i < columns.length; i++)
        TuiDataGridColumn(id: '$i', label: columns[i], width: width(i)),
    ],
    rows: [
      for (var r = 0; r < cells.length; r++)
        TuiDataGridRow(
          id: '$r',
          cells: [for (final v in cells[r]) TuiDataGridCell(value: v)],
        ),
    ],
  );
}

/// What the grid of [r] shows, `(columns, rows)`; null where the answer is a
/// tree or one value.
(List<String>, List<List<Object?>>)? _table(DbAiResult r) {
  if (r.docs != null || r.schema != null) return null;
  if (r.columns case final columns?) {
    return ([for (final (name, _) in columns) name], r.rows);
  }
  final value = r.value;
  if (value is Map) {
    return (
      ['field', 'value'],
      [
        for (final e in value.entries) ['${e.key}', e.value],
      ],
    );
  }
  if (value is! List) return null;
  // One reply a line: a hash's fields, and the other replies by their command.
  final lines = [
    for (final line in r.statement.split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];
  if (lines.length > 1 && lines.length == value.length) {
    return (
      ['field', 'value'],
      [
        for (var i = 0; i < lines.length; i++)
          if (value[i] case final Map map)
            for (final e in map.entries) ['${e.key}', e.value]
          else
            [
              lines[i].toUpperCase().startsWith('TTL ')
                  ? 'ttl (seconds)'
                  : lines[i],
              value[i],
            ],
      ],
    );
  }
  return (
    ['#', 'value'],
    [
      for (var i = 0; i < value.length; i++) [i, value[i]],
    ],
  );
}

/// The answer that is not a grid: documents, a schema, or one value.
Widget _other(BuildContext context, DbAiResult r) {
  final Object? value =
      r.docs?.take(dbShownRows).toList() ?? r.schema ?? r.value;
  return SingleChildScrollView(
    child: value is Map || value is List
        ? TuiJsonTree(value: value, foldStrings: true)
        : SelectableText(
            _cell(value) ?? '(nil)',
            style: TuiText.styleOf(context, size: 12, code: true),
          ),
  );
}

/// How much of the answer is on show, when not all of it.
String? _partly(DbAiResult r) {
  final got = r.got;
  final total = r.rowCount > got ? r.rowCount : got;
  final kept = r.docs?.length ?? r.rows.length;
  final shown = kept < dbShownRows ? kept : dbShownRows;
  if (total > shown) {
    return 'First $shown of ${thousands(total)} rows · Claude got '
        '${got < total ? 'the first ${thousands(got)}' : 'them all'}, long '
        'values cut';
  }
  if (r.truncated || r.hasPartialValue) {
    return 'Only part of the result is shown';
  }
  return null;
}

bool _ranElsewhere(DbAiResult r, String device) =>
    r.ranOn.isNotEmpty && r.ranOn != device;

/// The whole of a read on a phone: the query, the first rows, and the way to
/// the Database tab. It fills the height it is given.
class DbResultSheet extends StatelessWidget {
  const DbResultSheet({
    super.key,
    required this.result,
    required this.device,
    required this.onOpen,
  });

  final DbAiResult result;

  /// This device's id, to say when another one ran it.
  final String device;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    Widget muted(String words) =>
        TuiText(words, tone: TuiTextTone.muted, size: 11);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TuiText(result.label, size: 15, bold: true),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(child: _Badges(result.engine, result.env)),
              muted('${dbSize(result)} · ${took(result.ms)}'),
            ],
          ),
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 120),
            child: SingleChildScrollView(
              child: DbStatement(
                statement: result.statement,
                engine: result.engine,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: switch (_table(result)) {
              (final columns, final rows) => _grid(
                columns,
                rows.take(dbShownRows).toList(),
              ),
              null => _other(context, result),
            },
          ),
          const SizedBox(height: 8),
          if (_partly(result) case final partly?) muted(partly),
          if (_ranElsewhere(result, device))
            muted('Ran on another connected device'),
          const SizedBox(height: 8),
          _secondary('Open in Database tab', 'Open database result', onOpen),
          const SizedBox(height: 8),
          muted(_sentNote),
        ],
      ),
    );
  }
}

/// The way to the Database tab and where the rows go, as a desktop card ends.
class _OpenLine extends StatelessWidget {
  const _OpenLine(this.onOpen);

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Row(
      children: [
        _secondary('Open in Database tab', 'Open database result', onOpen),
        const SizedBox(width: 14),
        Icon(Icons.shield_outlined, size: 13, color: p.muted),
        const SizedBox(width: 6),
        const Expanded(
          child: TuiText(_sentNote, tone: TuiTextTone.muted, size: 11),
        ),
      ],
    );
  }
}

/// A read on a desktop, in the chat itself: the first few rows, and the rest
/// of what a device shows at a press.
class DbResultPanel extends StatefulWidget {
  const DbResultPanel({
    super.key,
    required this.result,
    required this.device,
    required this.onOpen,
  });

  final DbAiResult result;

  /// This device's id, to say when another one ran it.
  final String device;
  final VoidCallback onOpen;

  @override
  State<DbResultPanel> createState() => _DbResultPanelState();
}

class _DbResultPanelState extends State<DbResultPanel> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    Widget muted(String words) =>
        TuiText(words, tone: TuiTextTone.muted, size: 11);
    final result = widget.result;
    final table = _table(result);
    final most = table == null ? 0 : table.$2.length.clamp(0, dbShownRows);
    final on = _all || most < dbFoldedRows ? most : dbFoldedRows;
    final partly = _partly(result);
    return _Card(
      name: result.name,
      engine: result.engine,
      env: result.env,
      wide: true,
      status: '${dbSize(result)} · ${took(result.ms)}',
      children: [
        DbStatement(statement: result.statement, engine: result.engine),
        const SizedBox(height: 10),
        if (table case (final columns, final rows))
          SizedBox(
            height: _headerHeight + on * _rowHeight,
            child: _grid(columns, rows.take(on).toList()),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: _other(context, result),
          ),
        if (partly != null || most > on)
          Row(
            children: [
              Expanded(child: muted(partly ?? '')),
              if (most > on)
                TuiButton(
                  label: 'Show all $most',
                  logName: 'Show all database rows',
                  variant: TuiButtonVariant.link,
                  size: TuiButtonSize.small,
                  onPressed: () => setState(() => _all = true),
                ),
            ],
          ),
        if (_ranElsewhere(result, widget.device))
          muted('Ran on another connected device'),
        const SizedBox(height: 10),
        _OpenLine(widget.onOpen),
      ],
    );
  }
}

/// A statement that waits for the user: a write, which is asked every time, or
/// with [read] the one question safe mode asks before an agent session reads.
class DbAskCard extends StatelessWidget {
  const DbAskCard({
    super.key,
    required this.name,
    required this.engine,
    required this.env,
    required this.statement,
    required this.state,
    required this.onAllow,
    required this.onDeny,
    required this.onCancel,
    required this.onOpen,
    this.read = false,
    this.wide = false,
    this.impact = '',
    this.blocked = '',
    this.result,
    this.outcome,
    this.error = '',
    this.asks,
  });

  final String name;
  final String engine;
  final DbEnvironment env;
  final String statement;
  final DbAskState state;
  final VoidCallback onAllow;
  final VoidCallback onDeny;
  final VoidCallback onCancel;

  /// Fills the Database tab with the statement, without running a write.
  final VoidCallback onOpen;
  final bool read;

  /// A desktop's layout.
  final bool wide;

  /// This device's estimate, as `About 412 rows in orders`.
  final String impact;

  /// Why this device cannot allow it, when it cannot; it can still deny.
  final String blocked;

  /// What the write did, once it has run, here or on another device.
  final DbAiResult? result;

  /// How it went on the device that was tapped.
  final DbOutcome? outcome;
  final String error;

  /// See [AskGate.asks].
  final String Function()? asks;

  String get _status => switch (state) {
    DbAskState.asking => 'waiting for you',
    DbAskState.allowed => 'sending',
    DbAskState.running => 'running',
    DbAskState.done => switch (result) {
      final result? => 'done · ${took(result.ms)}',
      null => 'done',
    },
    DbAskState.denied => 'denied',
    DbAskState.elsewhere => 'answered',
    DbAskState.gone => '',
    DbAskState.failed => 'failed',
  };

  /// A mark and a sentence: how it ended.
  Widget _said(BuildContext context, bool? good, String words) {
    final p = TermulThemeData.of(context).palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          if (good != null) ...[
            Icon(
              good ? Icons.check : Icons.close,
              size: 16,
              color: good ? p.green : p.red,
            ),
            const SizedBox(width: 8),
          ],
          Expanded(child: TuiText(words, bold: true)),
        ],
      ),
    );
  }

  List<Widget> _asking(BuildContext context, AskGate gate) {
    final p = TermulThemeData.of(context).palette;
    Widget muted(String words) =>
        TuiText(words, tone: TuiTextTone.muted, size: 12);
    final question = read
        ? 'Safe mode: allow reading for this agent session?'
        : 'Writes always ask, even in Auto or Bypass.';
    final allow = read ? TuiButtonVariant.primary : TuiButtonVariant.danger;
    final title = wide
        ? [
            'Changes data',
            if (impact.isNotEmpty)
              '${impact[0].toLowerCase()}${impact.substring(1)}',
          ].join(' · ')
        : impact;
    final deny = TuiButton(
      label: 'Deny',
      logName: 'Database deny',
      variant: TuiButtonVariant.secondary,
      centered: !wide,
      onPressed: onDeny,
    );
    final yes = gate.marked(
      TuiButton(
        label: 'Allow',
        logName: 'Database allow',
        variant: allow,
        centered: !wide,
        unready: gate.early,
        onPressed: blocked.isEmpty ? () => gate.allowing(onAllow) : null,
      ),
    );
    return [
      if (!read && title.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: TuiBlock(
            color: TermulInputs.lit(p, danger: true),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TuiText(title, tone: TuiTextTone.red, bold: true),
                if (impact.isNotEmpty)
                  muted(
                    wide
                        ? 'Estimated by the database before running; the real '
                              'count can differ.'
                        : 'Estimated; the real count can differ.',
                  ),
              ],
            ),
          ),
        ),
      if (blocked.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: muted(blocked),
        ),
      if (wide)
        Row(
          children: [
            Expanded(child: muted(question)),
            const SizedBox(width: 8),
            deny,
            const SizedBox(width: 8),
            yes,
          ],
        )
      else ...[
        muted(question),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: deny),
            const SizedBox(width: 8),
            Expanded(child: yes),
          ],
        ),
      ],
      if (read) ...[const SizedBox(height: 8), muted(_sentNote)],
    ];
  }

  Widget get _open {
    final button = _secondary(
      'Open in Database tab',
      'Open database result',
      onOpen,
    );
    return wide
        ? Align(alignment: Alignment.centerLeft, child: button)
        : button;
  }

  List<Widget> _elsewhere(BuildContext context) {
    final how = outcome;
    if (how == null) {
      return [_said(context, null, 'Answered on another device.')];
    }
    if (!how.allowed) {
      return [_said(context, false, 'Answered on another device: denied')];
    }
    // A read's rows are in the conversation; only a write says what it did.
    final did = switch (how.affected) {
      final n? when !read => dbChanged(engine, statement, n),
      _ => '',
    };
    const allowed = 'Answered on another device: allowed';
    return [
      _said(
        context,
        how.error.isEmpty ? true : null,
        wide && did.isNotEmpty ? '$allowed · $did' : allowed,
      ),
      if (!wide && did.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(left: 24),
          child: TuiText(did, tone: TuiTextTone.muted, size: 12),
        ),
      if (how.error.isNotEmpty) _Error(how.error),
    ];
  }

  /// [gate] is there while the card is asking.
  List<Widget> _end(BuildContext context, AskGate? gate) {
    Widget muted(String words) =>
        TuiText(words, tone: TuiTextTone.muted, size: 12);
    final done = switch (result) {
      final result? => '${dbAffected(result)} · ${took(result.ms)}',
      null => 'Done',
    };
    return switch (state) {
      DbAskState.asking => _asking(context, gate!),
      DbAskState.allowed => [muted('Sending…')],
      DbAskState.running => [
        muted('Running…'),
        const SizedBox(height: 8),
        _secondary('Cancel', 'Database write cancel', onCancel),
      ],
      DbAskState.done => [
        _said(context, true, done),
        if (wide) _OpenLine(onOpen) else _open,
      ],
      DbAskState.failed => [_Error(error), const SizedBox(height: 8), _open],
      DbAskState.denied => [
        _said(
          context,
          false,
          read
              ? 'You denied reading. Nothing was sent.'
              : 'You denied this. Nothing was changed.',
        ),
        if (!read) _open,
      ],
      DbAskState.elsewhere => _elsewhere(context),
      DbAskState.gone => [muted('No longer needed.')],
    };
  }

  Widget _card(BuildContext context, AskGate? gate) => _Card(
    name: name,
    engine: engine,
    env: env,
    wide: wide,
    status: _status,
    waiting: state == DbAskState.asking,
    children: [
      DbStatement(statement: statement, engine: engine),
      const SizedBox(height: 8),
      ..._end(context, gate),
    ],
  );

  // Gated only while it asks, so that asked again it waits again.
  @override
  Widget build(BuildContext context) => state == DbAskState.asking
      ? AskGated(asks: asks, builder: (gate) => _card(context, gate))
      : _card(context, null);
}
