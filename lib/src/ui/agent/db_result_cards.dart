/// An agent's query and what came of it, in the chat (#548, ADBrp): a compact
/// card, a sheet with the rows, and the card that asks before a write. They
/// take their data and say what was tapped.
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
import 'db_access_cards.dart';

/// The rows a device shows of what Claude got.
const dbShownRows = 50;

/// `PostgreSQL` for `postgres`.
String _engineLabel(String engine) =>
    DbKind.values.where((k) => engineName(k) == engine).firstOrNull?.label ??
    engine;

class _Badges extends StatelessWidget {
  const _Badges(this.engine, this.env);

  final String engine;
  final DbEnvironment env;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Wrap(
      spacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          color: p.panel,
          child: Text(
            _engineLabel(engine),
            style: TextStyle(color: p.muted, fontSize: 10),
          ),
        ),
        DbEnvTag(env),
      ],
    );
  }
}

/// The card's frame, with whose query it is.
class _Card extends StatelessWidget {
  const _Card({
    required this.name,
    required this.engine,
    required this.env,
    required this.children,
    this.warn = false,
  });

  final String name;
  final String engine;
  final DbEnvironment env;
  final List<Widget> children;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border.all(color: warn ? p.yellow : p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.storage_outlined, size: 16, color: p.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$name · $engine',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.text,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _Badges(engine, env),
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
    final base = TextStyle(
      fontFamily: TermulFonts.mono,
      fontSize: 11,
      color: p.text,
      height: 1.6,
    );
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      color: p.bg,
      child: oneLine
          ? Text.rich(span, maxLines: 1, overflow: TextOverflow.ellipsis)
          : SelectableText.rich(span),
    );
  }
}

Widget _wide(String label, String logName, VoidCallback onPressed) => SizedBox(
  height: 48,
  child: TuiButton(
    label: label,
    logName: logName,
    variant: TuiButtonVariant.ghost,
    onPressed: onPressed,
  ),
);

/// A read, small enough for the chat; [onShow] opens its rows.
class DbResultCard extends StatelessWidget {
  const DbResultCard({super.key, required this.result, required this.onShow});

  final DbAiResult result;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return _Card(
      name: result.name,
      engine: result.engine,
      env: result.env,
      children: [
        DbStatement(
          statement: result.statement,
          engine: result.engine,
          oneLine: true,
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                '${dbSize(result)} · ${took(result.ms)}',
                style: TextStyle(color: p.muted, fontSize: 11),
              ),
            ),
            TextButton(
              onPressed: onShow,
              child: Text(
                'Show result ›',
                style: TextStyle(color: p.accent, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ],
    );
  }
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
  });

  final String name;
  final String engine;
  final DbEnvironment env;
  final String statement;
  final String error;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => _Card(
    name: name,
    engine: engine,
    env: env,
    children: [
      DbStatement(statement: statement, engine: engine),
      const SizedBox(height: 8),
      _Error(error),
      const SizedBox(height: 8),
      _wide('Open in Database tab', 'Open database result', onOpen),
    ],
  );
}

class _Error extends StatelessWidget {
  const _Error(this.error);

  final String error;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      padding: const EdgeInsets.all(10),
      color: p.red.withValues(alpha: 0.14),
      child: SelectableText(
        error,
        style: TextStyle(
          fontFamily: TermulFonts.mono,
          fontSize: 11,
          color: p.red,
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

/// The whole of a read: the query, the first rows, and the way to the
/// Database tab. It fills the height it is given.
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

  Widget _body(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final r = result;
    if (r.docs case final docs?) {
      return SingleChildScrollView(
        child: TuiJsonTree(
          value: docs.take(dbShownRows).toList(),
          foldStrings: true,
        ),
      );
    }
    if (r.columns case final columns?) {
      return _grid([
        for (final (name, _) in columns) name,
      ], r.rows.take(dbShownRows).toList());
    }
    return switch (r.schema ?? r.value) {
      final Map map when r.schema == null => _grid(
        ['field', 'value'],
        [
          for (final e in map.entries.take(dbShownRows)) ['${e.key}', e.value],
        ],
      ),
      final List list when r.schema == null => _grid(
        ['#', 'value'],
        [
          for (var i = 0; i < list.length && i < dbShownRows; i++) [i, list[i]],
        ],
      ),
      final Object? other => SingleChildScrollView(
        child: other is Map || other is List
            ? TuiJsonTree(value: other, foldStrings: true)
            : SelectableText(
                _cell(other) ?? '(nil)',
                style: TextStyle(
                  fontFamily: TermulFonts.mono,
                  fontSize: 12,
                  color: p.text,
                ),
              ),
      ),
    };
  }

  /// How much of the answer is on show, when not all of it.
  String? get _partly {
    final total = result.rowCount;
    final got = result.docs?.length ?? result.rows.length;
    final shown = got < dbShownRows ? got : dbShownRows;
    if (total <= shown) return null;
    return 'First $shown of ${thousands(total)} rows · Claude got '
        '${got < total ? 'the first ${thousands(got)}' : 'them all'}';
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final muted = TextStyle(color: p.muted, fontSize: 11, height: 1.5);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            result.label,
            style: TextStyle(
              color: p.text,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(child: _Badges(result.engine, result.env)),
              Text('${dbSize(result)} · ${took(result.ms)}', style: muted),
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
          Expanded(child: _body(context)),
          const SizedBox(height: 8),
          if (_partly case final partly?) Text(partly, style: muted),
          if (result.ranOn.isNotEmpty && result.ranOn != device)
            Text('Ran on another connected device', style: muted),
          const SizedBox(height: 8),
          _wide('Open in Database tab', 'Open database result', onOpen),
          const SizedBox(height: 8),
          Text(
            'Results are sent to Anthropic with this conversation.',
            style: muted,
          ),
        ],
      ),
    );
  }
}

/// Where a write stands.
enum DbWriteState { asking, running, done, denied, elsewhere, gone, failed }

/// A statement that changes data, which the user allows or not.
class DbWriteCard extends StatelessWidget {
  const DbWriteCard({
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
    this.impact = '',
    this.here = true,
    this.result,
    this.error = '',
  });

  final String name;
  final String engine;
  final DbEnvironment env;
  final String statement;
  final DbWriteState state;
  final VoidCallback onAllow;
  final VoidCallback onDeny;
  final VoidCallback onCancel;

  /// Fills the Database tab with the statement, without running it.
  final VoidCallback onOpen;

  /// This device's estimate, as `≈412 rows in orders`.
  final String impact;

  /// False where this device has no such connection: it can only deny.
  final bool here;
  final DbAiResult? result;
  final String error;

  List<Widget> _end(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final muted = TextStyle(color: p.muted, fontSize: 12);
    Widget button(
      String label,
      String logName,
      TuiButtonVariant variant,
      VoidCallback? onPressed,
    ) => SizedBox(
      height: 48,
      child: TuiButton(
        label: label,
        logName: logName,
        variant: variant,
        onPressed: onPressed,
      ),
    );
    return switch (state) {
      DbWriteState.asking => [
        if (impact.isNotEmpty)
          Container(
            padding: const EdgeInsets.all(10),
            margin: const EdgeInsets.only(bottom: 8),
            color: p.red.withValues(alpha: 0.14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  impact,
                  style: TextStyle(color: p.red, fontWeight: FontWeight.w700),
                ),
                Text('Estimated; the real count can differ.', style: muted),
              ],
            ),
          ),
        if (!here)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              "This database's settings aren't on this device. Answer on "
              'another device.',
              style: muted,
            ),
          ),
        Row(
          children: [
            Expanded(
              child: button(
                'Deny',
                'Database write deny',
                TuiButtonVariant.ghost,
                onDeny,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: button(
                'Allow',
                'Database write allow',
                TuiButtonVariant.danger,
                here ? onAllow : null,
              ),
            ),
          ],
        ),
      ],
      DbWriteState.running => [
        Text('Running…', style: muted),
        const SizedBox(height: 8),
        button(
          'Cancel',
          'Database write cancel',
          TuiButtonVariant.ghost,
          onCancel,
        ),
      ],
      DbWriteState.done => [
        if (result case final r?) ...[
          Row(
            children: [
              Icon(Icons.check, size: 16, color: p.green),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${dbAffected(r)} · ${took(r.ms)}',
                  style: TextStyle(color: p.text, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        _wide('Open in Database tab', 'Open database result', onOpen),
      ],
      DbWriteState.failed => [
        _Error(error),
        const SizedBox(height: 8),
        _wide('Open in Database tab', 'Open database result', onOpen),
      ],
      DbWriteState.denied => [Text('Denied. Nothing was run.', style: muted)],
      DbWriteState.elsewhere => [
        Text('Answered on another device.', style: muted),
      ],
      DbWriteState.gone => [Text('No longer needed.', style: muted)],
    };
  }

  @override
  Widget build(BuildContext context) => _Card(
    name: name,
    engine: engine,
    env: env,
    warn: state == DbWriteState.asking,
    children: [
      DbStatement(statement: statement, engine: engine),
      const SizedBox(height: 8),
      ..._end(context),
    ],
  );
}
