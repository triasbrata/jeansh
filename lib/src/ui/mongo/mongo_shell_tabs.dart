import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../db/mongo_engine.dart';
import '../../db/mongo_format.dart';
import '../../db/mongo_json.dart';
import '../../db/safety/safety_gate.dart';
import '../../db/wire.dart' show DbException;
import '../termul/components.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../toast.dart';
import 'mongo_doc_editor.dart' show MongoProblemSnippet;
import 'mongo_doc_views.dart';

/// A stage the Aggregate tab's Add stage offers, as JSON on one line: the
/// common ones, each arriving as a template to edit.
const mongoStageTemplates = <String>[
  r'{"$match": {}}',
  r'{"$group": {"_id": "$field", "count": {"$sum": 1}}}',
  r'{"$sort": {"field": -1}}',
  r'{"$project": {"field": 1}}',
  r'{"$limit": 20}',
  r'{"$lookup": {"from": "other", "localField": "id", '
      r'"foreignField": "_id", "as": "joined"}}',
  r'{"$unwind": "$field"}',
  r'{"$count": "count"}',
];

/// Sends [command] through the safety [gate] when there is one, then runs it,
/// and says why not when either refuses.
Future<MongoCommandResult?> _gatedRun(
  BuildContext context,
  MongoEngine engine,
  DbSafetyGate? gate,
  String db,
  Map<String, Object?> command, {
  VoidCallback? onChecked,
}) async {
  if (gate != null) {
    final r = await gate.check([PlannedCommand.mongo(jsonEncode(command))]);
    // Whatever the gate asked and however it was answered, the box that ran
    // the command is where the user goes on typing.
    onChecked?.call();
    if (!r.allowed) {
      if (context.mounted && r.message.isNotEmpty) {
        showToast(
          context,
          'Not sent\n${r.message}',
          type: TuiToastType.warning,
        );
      }
      return null;
    }
  }
  return engine.runCommand(db, command);
}

class _Result extends StatelessWidget {
  const _Result({required this.result, required this.error});
  final MongoCommandResult? result;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    if (error != null) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(error!, style: TextStyle(color: p.red)),
      );
    }
    final r = result;
    if (r == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
          child: Text(
            '${r.note} · ${r.ms} ms',
            key: const ValueKey('mongo-result-note'),
            style: TextStyle(color: p.muted, fontSize: 12),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            children: [
              for (final d in r.documents)
                MongoDocCard(doc: d, state: DocState.plain, readOnly: true),
            ],
          ),
        ),
      ],
    );
  }
}

/// The Aggregate tab: a pipeline built a stage at a time, each stage a JSON
/// object checked as it is typed, run on the open collection. A pipeline that
/// writes (`$out`, `$merge`) goes through the safety gate like any write.
class MongoAggregate extends StatefulWidget {
  const MongoAggregate({
    super.key,
    required this.engine,
    required this.gate,
    required this.db,
    required this.collection,
  });

  final MongoEngine engine;
  final DbSafetyGate? gate;
  final String db;
  final String collection;

  @override
  State<MongoAggregate> createState() => _MongoAggregateState();
}

class _MongoAggregateState extends State<MongoAggregate> {
  /// From this tab width the preview stands beside the stages: its 360 and
  /// 240 for the cards.
  static const _besideFrom = 600.0;

  final _stages = <TextEditingController>[];
  final _focuses = <FocusNode>[];

  /// Whether each stage is part of the pipeline; an off stage stays as typed.
  final _on = <bool>[];

  /// What each stage's output looks like, read a moment after any change.
  final _previews = <_Preview>[];
  int? _selected;
  Timer? _debounce;
  var _previewAttempt = 0;

  /// The stage typed in last: where focus goes back to after a run.
  var _lastEdited = 0;
  MongoCommandResult? _result;
  String? _error;
  var _running = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _previewAttempt++;
    for (final c in _stages) {
      c.dispose();
    }
    for (final f in _focuses) {
      f.dispose();
    }
    super.dispose();
  }

  /// Each stage's problem, or null where it reads; the command when all do.
  ({List<JsonProblem?> problems, Map<String, Object?>? command}) _read() {
    final problems = <JsonProblem?>[];
    final pipeline = <Map<String, Object?>>[];
    for (final (i, c) in _stages.indexed) {
      if (!_on[i]) {
        problems.add(null);
        continue;
      }
      if (c.text.trim().isEmpty) {
        problems.add(const JsonProblem('This stage is empty', 0, 1, 1));
        continue;
      }
      try {
        pipeline.add(parseJsonObject(c.text));
        problems.add(null);
      } on JsonProblem catch (e) {
        problems.add(e);
      }
    }
    final ok = pipeline.isNotEmpty && problems.every((p) => p == null);
    return (
      problems: problems,
      command: ok
          ? {
              'aggregate': widget.collection,
              'pipeline': pipeline,
              // A cursor is how aggregate answers; without one the server
              // refuses.
              'cursor': <String, Object?>{},
              r'$db': widget.db,
            }
          : null,
    );
  }

  void _changed() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), _preview);
    setState(() {
      for (var i = 0; i < _previews.length; i++) {
        _previews[i] = const _Preview.waiting();
      }
    });
  }

  /// Each enabled stage's first documents, read through the pipeline up to
  /// and including it, with a `$limit` on the end. Stops at the first stage
  /// that fails: the ones after it say they were not run. A pipeline that
  /// writes is never previewed past its `$out` or `$merge`.
  Future<void> _preview() async {
    final mine = ++_previewAttempt;
    final parsed = <Map<String, Object?>?>[];
    final bad = <int>{};
    for (final (i, c) in _stages.indexed) {
      if (!_on[i]) {
        parsed.add(null);
        continue;
      }
      try {
        parsed.add(parseJsonObject(c.text));
      } on JsonProblem {
        parsed.add(null);
        bad.add(i);
      }
    }
    final prefix = <Map<String, Object?>>[];
    var stopped = false;
    void put(int i, _Preview v) {
      if (!mounted || mine != _previewAttempt || i >= _previews.length) return;
      setState(() => _previews[i] = v);
    }

    for (var i = 0; i < parsed.length; i++) {
      if (!_on[i]) {
        put(i, const _Preview.off());
        continue;
      }
      if (stopped) {
        put(i, const _Preview.notRun());
        continue;
      }
      if (bad.contains(i)) {
        put(i, const _Preview.notRun('this stage does not read yet'));
        stopped = true;
        continue;
      }
      final stage = parsed[i]!;
      prefix.add(stage);
      if (stage.containsKey(r'$out') || stage.containsKey(r'$merge')) {
        put(i, const _Preview.writes());
        stopped = true;
        continue;
      }
      put(i, const _Preview.running());
      try {
        final r = await widget.engine.runCommand(widget.db, {
          'aggregate': widget.collection,
          'pipeline': [
            ...prefix,
            {r'$limit': mongoPreviewLimit},
          ],
          'cursor': <String, Object?>{},
          'maxTimeMS': 10000,
          r'$db': widget.db,
        });
        if (!mounted || mine != _previewAttempt) return;
        put(i, _Preview.ok(r.documents));
      } on DbException catch (e) {
        if (!mounted || mine != _previewAttempt) return;
        put(i, _Preview.error(e.message));
        stopped = true;
      }
    }
  }

  int? get _shownStage {
    if (_stages.isEmpty) return null;
    final s = _selected;
    if (s != null && s < _stages.length) return s;
    for (var i = _stages.length - 1; i >= 0; i--) {
      if (_on[i]) return i;
    }
    return null;
  }

  /// What the header says of a stage: its size, or why it has none.
  (String, Color) _headline(int i, TermulPalette p) {
    final v = _previews[i];
    return switch (v.kind) {
      _PreviewKind.waiting || _PreviewKind.running => ('→ …', p.muted),
      _PreviewKind.ok => (
        v.docs.length >= mongoPreviewLimit
            ? '→ $mongoPreviewLimit+ docs'
            : '→ ${v.docs.length} doc${v.docs.length == 1 ? '' : 's'}',
        p.muted,
      ),
      _PreviewKind.error => ('error', p.red),
      _PreviewKind.off => ('off', p.dim),
      _PreviewKind.notRun => ('not run', p.dim),
      _PreviewKind.writes => ('writes', p.yellow),
    };
  }

  static String _operator(String text) =>
      RegExp(r'\$[A-Za-z]+').firstMatch(text)?.group(0) ?? '';

  /// One stage as a card: its number, operator and size, the on/off switch,
  /// the JSON to edit and, under it, why it failed or did not run.
  Widget _card(
    int i,
    TextEditingController c,
    ({List<JsonProblem?> problems, Map<String, Object?>? command}) read,
    TermulPalette p,
  ) {
    final v = _previews[i];
    final (head, headColor) = _headline(i, p);
    final failed = v.kind == _PreviewKind.error;
    final why = switch (v.kind) {
      _PreviewKind.error => v.message,
      _PreviewKind.notRun => v.message,
      _PreviewKind.writes => 'Writes: not previewed, it only runs with Run.',
      _PreviewKind.off => 'Off: left out of the pipeline.',
      _ => null,
    };
    return Container(
      key: ValueKey('stage-$i'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: _on[i] ? null : p.panel,
        border: Border.all(color: failed ? p.red : p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  key: ValueKey('stage-status-$i'),
                  onTap: () => setState(() => _selected = i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '${i + 1}  ',
                            style: TextStyle(color: p.muted),
                          ),
                          TextSpan(
                            text: _operator(c.text),
                            style: TextStyle(color: p.magenta),
                          ),
                          TextSpan(
                            text: '   $head',
                            style: TextStyle(color: headColor, fontSize: 12),
                          ),
                        ],
                      ),
                      style: TextStyle(
                        fontFamily: TermulFonts.mono,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
              ),
              Tooltip(
                message: _on[i]
                    ? 'Stage ${i + 1} is on: tap to leave it out'
                    : 'Stage ${i + 1} is off: tap to put it back',
                child: TuiSwitch(
                  key: ValueKey('stage-on-$i'),
                  value: _on[i],
                  logName: 'Mongo stage on or off',
                  onChanged: (v) {
                    _on[i] = v;
                    _changed();
                  },
                ),
              ),
              const SizedBox(width: 4),
              TuiButton(
                label: '✕',
                logName: 'Remove stage',
                variant: TuiButtonVariant.secondary,
                onPressed: () {
                  _stages.removeAt(i).dispose();
                  _focuses.removeAt(i).dispose();
                  _on.removeAt(i);
                  _previews.removeAt(i);
                  _selected = null;
                  _changed();
                },
              ),
            ],
          ),
          TuiField(
            label: 'Stage ${i + 1}',
            controller: c,
            focusNode: _focuses[i],
            hint: r'{"$match": {}}',
            minLines: 2,
            maxLines: 5,
            autocorrect: false,
            enableSuggestions: false,
            errorText: read.problems[i]?.toString(),
            onChanged: (_) {
              _lastEdited = i;
              _changed();
            },
          ),
          if (read.problems[i] != null && c.text.trim().isNotEmpty)
            MongoProblemSnippet(text: c.text, problem: read.problems[i]!),
          if (why != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                why,
                key: ValueKey('stage-why-$i'),
                style: TextStyle(
                  color: failed ? p.red : p.muted,
                  fontSize: 12,
                  fontFamily: TermulFonts.mono,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// The nearest stage before [i] that gave documents.
  int? _lastGood(int i) {
    for (var j = i - 1; j >= 0; j--) {
      if (_previews[j].kind == _PreviewKind.ok) return j;
    }
    return null;
  }

  Widget _panel(TermulPalette p, bool narrow) {
    final i = _shownStage;
    final mono = TextStyle(
      fontFamily: TermulFonts.mono,
      fontSize: 12.5,
      color: p.text,
    );
    return Container(
      key: const ValueKey('stage-preview'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.deep,
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Text(
            i == null
                ? 'STAGE RESULT'
                : narrow && _previews[i].kind == _PreviewKind.ok
                ? 'OUTPUT · SAMPLE ${_previews[i].docs.length}'
                : 'STAGE ${i + 1} RESULT',
            key: const ValueKey('stage-preview-title'),
            style: TextStyle(color: p.green, fontSize: 11, letterSpacing: 1),
          ),
          if (i == null)
            Text('Add a stage to see what it produces.', style: mono)
          else
            switch (_previews[i].kind) {
              _PreviewKind.ok =>
                _previews[i].docs.isEmpty
                    ? Text('No documents.', style: mono)
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final d in _previews[i].docs.take(8))
                            Text(
                              mongoValueText(d, max: 120),
                              style: mono,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          if (_previews[i].docs.length > 8)
                            Text('…', style: mono),
                        ],
                      ),
              _PreviewKind.error => Column(
                key: const ValueKey('stage-failed'),
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Text(
                    'Stage ${i + 1} failed',
                    style: mono.copyWith(color: p.red),
                  ),
                  Text(
                    'Stages after it did not run. Fix the stage'
                    '${_lastGood(i) == null ? '' : '; the output of stage ${_lastGood(i)! + 1} is still shown in its card (${_headline(_lastGood(i)!, p).$1.replaceFirst('→ ', '')})'}.',
                    style: TextStyle(color: p.muted, fontSize: 12.5),
                  ),
                ],
              ),
              _ => Text('Nothing to show for this stage.', style: mono),
            },
        ],
      ),
    );
  }

  Future<void> _run(Map<String, Object?> command) async {
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      final r = await _gatedRun(
        context,
        widget.engine,
        widget.gate,
        widget.db,
        command,
        onChecked: _refocus,
      );
      if (mounted) setState(() => _result = r ?? _result);
    } on DbException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _running = false);
      _refocus();
    }
  }

  void _refocus() {
    if (!mounted || _focuses.isEmpty) return;
    _focuses[_lastEdited.clamp(0, _focuses.length - 1)].requestFocus();
  }

  /// The stage cards, with what the chosen stage produces beside them on a
  /// wide tab and under them on a narrow one.
  Widget _split(bool wide, TermulPalette p, Widget list) {
    if (!wide) {
      return Flexible(
        flex: 0,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(child: list),
            if (_stages.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: _panel(p, true),
              ),
          ],
        ),
      );
    }
    return Flexible(
      flex: 0,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: list),
          SizedBox(
            width: 360,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, 20, 12, 8),
              child: _panel(p, false),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    // By the tab's own width: in the v2 card it is much less than the window.
    builder: (context, c) => _pipeline(context, c.maxWidth >= _besideFrom),
  );

  Widget _pipeline(BuildContext context, bool wide) {
    final p = TermulThemeData.of(context).palette;
    final read = _read();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _split(
          wide,
          p,
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.45,
            ),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              children: [
                Text(
                  '${widget.db}.${widget.collection}',
                  style: TextStyle(color: p.muted, fontSize: 12),
                ),
                if (_stages.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'No stages yet: add one below.',
                      style: TextStyle(color: p.muted, fontSize: 12),
                    ),
                  ),
                for (final (i, c) in _stages.indexed) _card(i, c, read, p),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Row(
            spacing: 8,
            children: [
              Builder(
                builder: (anchor) => TuiButton(
                  key: const ValueKey('mongo-add-stage'),
                  label: 'Add stage',
                  logName: 'Add stage',
                  prefix: '+',
                  variant: TuiButtonVariant.secondary,
                  onPressed: () async {
                    final template = await showTuiMenu<String>(
                      context,
                      anchor: anchor,
                      entries: [
                        for (final t in mongoStageTemplates)
                          TuiMenuItem(
                            value: t,
                            // The operator alone: the template is what it
                            // fills in.
                            label: t.substring(2, t.indexOf('"', 2)),
                          ),
                      ],
                    );
                    if (template != null) {
                      _stages.add(TextEditingController(text: template));
                      _focuses.add(FocusNode());
                      _on.add(true);
                      _previews.add(const _Preview.waiting());
                      _selected = null;
                      _lastEdited = _stages.length - 1;
                      _changed();
                    }
                  },
                ),
              ),
              TuiButton(
                key: const ValueKey('mongo-run-pipeline'),
                label: 'Run',
                logName: 'Mongo run pipeline',
                onPressed: read.command == null || _running
                    ? null
                    : () => _run(read.command!),
              ),
            ],
          ),
        ),
        Expanded(
          child: _Result(result: _result, error: _error),
        ),
      ],
    );
  }
}

/// The Command tab: a database command as JSON, for what the other tabs do
/// not cover (listIndexes, distinct, collStats, a write by hand). It runs on
/// the open collection's database unless the command names a `$db`. Every
/// command goes through the safety gate, which knows reads from writes.
class MongoCommand extends StatefulWidget {
  const MongoCommand({
    super.key,
    required this.engine,
    required this.gate,
    required this.db,
    required this.collection,
  });

  final MongoEngine engine;
  final DbSafetyGate? gate;
  final String db;
  final String collection;

  @override
  State<MongoCommand> createState() => _MongoCommandState();
}

class _MongoCommandState extends State<MongoCommand> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  MongoCommandResult? _result;
  String? _error;
  var _running = false;

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  ({JsonProblem? problem, Map<String, Object?>? command}) _read() {
    if (_text.text.trim().isEmpty) {
      return (problem: null, command: null);
    }
    try {
      final c = parseJsonObject(_text.text);
      if (c.isEmpty) {
        return (
          problem: const JsonProblem(
            'A command is a JSON object, like {"find": "users"}',
            0,
            1,
            1,
          ),
          command: null,
        );
      }
      return (problem: null, command: c);
    } on JsonProblem catch (e) {
      return (problem: e, command: null);
    }
  }

  Future<void> _run(Map<String, Object?> command) async {
    final full = {...command, r'$db': command[r'$db'] ?? widget.db};
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      final r = await _gatedRun(
        context,
        widget.engine,
        widget.gate,
        full[r'$db'] as String,
        full,
        onChecked: () {
          if (mounted) _focus.requestFocus();
        },
      );
      if (mounted) setState(() => _result = r ?? _result);
    } on DbException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) {
        setState(() => _running = false);
        _focus.requestFocus();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final read = _read();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TuiField(
                label: 'Command on ${widget.db}',
                controller: _text,
                focusNode: _focus,
                hint:
                    'A database command, as JSON: {"find": "users", '
                    '"filter": {}, "limit": 10}',
                minLines: 4,
                maxLines: 10,
                autocorrect: false,
                enableSuggestions: false,
                errorText: read.problem?.toString(),
                onChanged: (_) => setState(() {}),
              ),
              if (read.problem != null)
                MongoProblemSnippet(text: _text.text, problem: read.problem!),
              const SizedBox(height: 8),
              Row(
                children: [
                  TuiButton(
                    key: const ValueKey('mongo-run-command'),
                    label: 'Run',
                    logName: 'Mongo run command',
                    onPressed: read.command == null || _running
                        ? null
                        : () => _run(read.command!),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Writes and drops ask first, as everywhere.',
                      style: TextStyle(color: p.muted, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: _Result(result: _result, error: _error),
        ),
      ],
    );
  }
}

/// Documents a stage's preview reads at most; a stage that gives more says
/// "20+".
const mongoPreviewLimit = 20;

enum _PreviewKind { waiting, running, ok, error, off, notRun, writes }

/// What one stage of the pipeline gave when previewed.
class _Preview {
  const _Preview._(this.kind, this.docs, this.message);
  const _Preview.waiting() : this._(_PreviewKind.waiting, const [], null);
  const _Preview.running() : this._(_PreviewKind.running, const [], null);
  const _Preview.off() : this._(_PreviewKind.off, const [], null);
  const _Preview.writes() : this._(_PreviewKind.writes, const [], null);
  const _Preview.notRun([String? why])
    : this._(_PreviewKind.notRun, const [], why);
  const _Preview.error(String message)
    : this._(_PreviewKind.error, const [], message);
  const _Preview.ok(List<Map<String, Object?>> docs)
    : this._(_PreviewKind.ok, docs, null);

  final _PreviewKind kind;
  final List<Map<String, Object?>> docs;
  final String? message;
}
