import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../db/sql_ddl.dart';
import '../tui.dart';

/// One text box of a [showDdlForm].
class DdlField {
  const DdlField(this.key, this.label, {this.initial = '', this.hint});
  final String key;
  final String label;
  final String initial;
  final String? hint;
}

/// One tick of a [showDdlForm].
class DdlTick {
  const DdlTick(this.key, this.label, {this.initial = false});
  final String key;
  final String label;
  final bool initial;
}

/// Asks for a few words and ticks: a column to add, a name to change. The
/// answer maps each field's key to its text, each tick's to `true` or
/// `false`; null on Cancel.
Future<Map<String, String>?> showDdlForm(
  BuildContext context, {
  required String title,
  required List<DdlField> fields,
  List<DdlTick> ticks = const [],
  String confirm = 'Add',
}) => showDialog<Map<String, String>>(
  context: context,
  builder: (context) =>
      _DdlForm(title: title, fields: fields, ticks: ticks, confirm: confirm),
);

class _DdlForm extends StatefulWidget {
  const _DdlForm({
    required this.title,
    required this.fields,
    required this.ticks,
    required this.confirm,
  });
  final String title;
  final List<DdlField> fields;
  final List<DdlTick> ticks;
  final String confirm;

  @override
  State<_DdlForm> createState() => _DdlFormState();
}

class _DdlFormState extends State<_DdlForm> {
  late final _text = {
    for (final f in widget.fields)
      f.key: TextEditingController(text: f.initial),
  };
  late final _on = {for (final t in widget.ticks) t.key: t.initial};

  @override
  void initState() {
    super.initState();
    // The buttons follow the text however it got there.
    for (final c in _text.values) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _done() => Navigator.of(context).pop({
    for (final e in _text.entries) e.key: e.value.text.trim(),
    for (final e in _on.entries) e.key: '${e.value}',
  });

  @override
  Widget build(BuildContext context) {
    final blank = widget.fields.first.key;
    return TuiDialog(
      title: widget.title,
      maxWidth: 480,
      actions: [
        TuiButton(
          label: 'Cancel',
          logName: 'Cancel',
          variant: TuiButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
        TuiButton(
          label: widget.confirm,
          logName: 'Confirm ${widget.title}',
          onPressed: _text[blank]!.text.trim().isEmpty ? null : _done,
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          for (final (i, f) in widget.fields.indexed)
            TextField(
              key: ValueKey('ddl-${f.key}'),
              controller: _text[f.key],
              autofocus: i == 0,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (_text[blank]!.text.trim().isNotEmpty) _done();
              },
              decoration: InputDecoration(
                labelText: f.label,
                hintText: f.hint,
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
          for (final t in widget.ticks)
            Row(
              children: [
                TuiCheckbox(
                  key: ValueKey('ddl-${t.key}'),
                  value: _on[t.key]!,
                  onChanged: (v) => setState(() => _on[t.key] = v ?? false),
                ),
                const SizedBox(width: 8),
                Flexible(child: Text(t.label)),
              ],
            ),
        ],
      ),
    );
  }
}

/// The exact SQL a plan sends, and what to know before it does: Apply or
/// Cancel.
Future<bool> showDdlReview(
  BuildContext context,
  DdlPlan plan, {
  required String table,
  bool preview = false,
}) async {
  final p = TermulThemeData.of(context).palette;
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => TuiDialog(
      key: const ValueKey('ddl-review'),
      title: preview
          ? 'DDL on $table'
          : 'Apply ${plan.statements.length} DDL statement'
                '${plan.statements.length == 1 ? '' : 's'} on $table?',
      maxWidth: 760,
      actions: [
        TuiButton(
          label: 'Copy',
          logName: 'Copy DDL',
          variant: TuiButtonVariant.secondary,
          onPressed: () => Clipboard.setData(ClipboardData(text: plan.preview)),
        ),
        if (preview)
          TuiButton(
            label: 'Close',
            logName: 'Close DDL',
            onPressed: () => Navigator.of(context).pop(false),
          )
        else ...[
          TuiButton(
            label: 'Cancel',
            logName: 'Cancel DDL',
            variant: TuiButtonVariant.secondary,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          TuiButton(
            label: 'Apply',
            logName: 'Apply DDL',
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Container(
            key: const ValueKey('ddl-review-sql'),
            padding: const EdgeInsets.all(10),
            constraints: const BoxConstraints(maxHeight: 260),
            decoration: BoxDecoration(
              border: Border.all(color: p.border),
              color: p.bg,
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                plan.preview,
                style: TextStyle(
                  fontFamily: TermulFonts.mono,
                  fontSize: 12,
                  color: p.text,
                ),
              ),
            ),
          ),
          for (final note in plan.notes)
            Container(
              key: const ValueKey('ddl-review-note'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(border: Border.all(color: p.yellow)),
              child: Text(
                note,
                style: TextStyle(fontSize: 12, color: p.yellow),
              ),
            ),
        ],
      ),
    ),
  );
  return go ?? false;
}

/// Says how a failed apply went: how far it got, and what the server said.
Future<void> showDdlFailure(BuildContext context, DdlOutcome outcome) {
  final p = TermulThemeData.of(context).palette;
  return showDialog<void>(
    context: context,
    builder: (context) => TuiDialog(
      key: const ValueKey('ddl-outcome'),
      title: 'Structure change failed',
      maxWidth: 640,
      actions: [
        TuiButton(
          label: 'Close',
          logName: 'Close',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: SelectableText(
        outcome.message,
        style: TextStyle(
          fontFamily: TermulFonts.mono,
          fontSize: 12,
          color: p.red,
        ),
      ),
    ),
  );
}
