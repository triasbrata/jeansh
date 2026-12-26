import 'dart:async';

import 'package:flutter/material.dart';

import '../../db/mongo_engine.dart';
import '../../db/mongo_schema.dart';
import '../db_states.dart';
import '../termul/components.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';

/// The Schema tab: a random sample of the collection read into one bar per
/// field, its slices the types (or, for a field taking few values, the values)
/// with their share, and how often the field is missing. A slice or the
/// missing mark fills the Documents tab's filter through [onFilter].
class MongoSchema extends StatefulWidget {
  const MongoSchema({
    super.key,
    required this.engine,
    required this.db,
    required this.collection,
    required this.onFilter,
    this.sampleSize = 1000,
  });

  final MongoEngine engine;
  final String db;
  final String collection;

  /// Given a Find filter as JSON text.
  final void Function(Map<String, Object?> filter) onFilter;
  final int sampleSize;

  @override
  State<MongoSchema> createState() => _MongoSchemaState();
}

class _MongoSchemaState extends State<MongoSchema> {
  SchemaReport? _report;
  String? _error;
  var _loading = true;
  var _cancelled = false;
  var _ms = 0;
  var _attempt = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _attempt++;
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_attempt;
    setState(() {
      _loading = true;
      _cancelled = false;
      _error = null;
    });
    final watch = Stopwatch()..start();
    try {
      final docs = await widget.engine.sample(
        widget.db,
        widget.collection,
        size: widget.sampleSize,
      );
      if (!mounted || mine != _attempt) return;
      setState(() {
        _report = analyzeSchema(docs);
        _ms = watch.elapsedMilliseconds;
      });
    } catch (e) {
      if (!mounted || mine != _attempt) return;
      setState(() => _error = '$e');
    }
    if (mounted && mine == _attempt) setState(() => _loading = false);
  }

  /// Gives up on the sample being read; what comes back is ignored.
  void _cancel() {
    _attempt++;
    setState(() {
      _loading = false;
      _cancelled = true;
    });
  }

  static String _thousands(int n) => n.toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+$)'),
    (m) => '${m[1]},',
  );

  Widget _analyze() => TuiButton(
    key: const ValueKey('schema-retry'),
    label: 'Analyze',
    logName: 'Mongo schema analyze',
    onPressed: _load,
  );

  static const _slice = [
    Color(0xFF8AA8F2),
    Color(0xFFA6E3A1),
    Color(0xFFCBA6F7),
    Color(0xFF94E2D5),
    Color(0xFFF9E2AF),
    Color(0xFFF38BA8),
  ];

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final mono = TextStyle(
      fontFamily: TermulFonts.mono,
      fontSize: 12.5,
      color: p.text,
    );
    if (_loading) {
      return KeyedSubtree(
        key: const ValueKey('schema-sampling'),
        child: DbSkeleton(
          caption:
              'Sampling ${_thousands(widget.sampleSize)} documents (\$sample)',
          trailing: TuiButton(
            key: const ValueKey('schema-cancel'),
            label: 'Cancel',
            logName: 'Mongo schema cancel',
            variant: TuiButtonVariant.secondary,
            onPressed: _cancel,
          ),
          rows: 5,
        ),
      );
    }
    if (_cancelled) {
      return DbStateMessage(
        key: const ValueKey('schema-cancelled'),
        icon: Icons.block,
        title: 'Sampling cancelled',
        text: 'Nothing was read from ${widget.collection}.',
        action: _analyze(),
      );
    }
    if (_error != null) {
      final denied = _error!.toLowerCase().contains('not authorized');
      return Column(
        key: const ValueKey('schema-error'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DbErrorBanner(message: _error!),
          Expanded(
            child: DbStateMessage(
              icon: Icons.close,
              error: true,
              title: 'No schema shown',
              text: denied
                  ? 'Your user can read documents one by one but not run '
                        'aggregate on ${widget.collection}.'
                  : 'The sample could not be read. Check the message above, '
                        'then analyze again.',
              action: _analyze(),
            ),
          ),
        ],
      );
    }
    final r = _report!;
    final narrow = dbNarrow(context);
    if (r.sampled == 0) {
      return DbStateMessage(
        key: const ValueKey('schema-empty'),
        icon: Icons.data_object,
        title: '${widget.collection} has no documents',
        text: 'Schema analysis needs at least one document.',
      );
    }
    return ListView(
      key: const ValueKey('schema-report'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Sample of ${r.sampled} random document'
                '${r.sampled == 1 ? '' : 's'} · ${(_ms / 1000).toStringAsFixed(1)} s',
                key: const ValueKey('schema-note'),
                style: TextStyle(color: p.muted, fontSize: 12),
              ),
            ),
            TuiButton(
              key: const ValueKey('schema-resample'),
              label: 'Sample again',
              logName: 'Mongo schema resample',
              variant: TuiButtonVariant.secondary,
              onPressed: _load,
            ),
          ],
        ),
        for (final f in r.fields) ...[
          const SizedBox(height: 14),
          Text(f.path, style: mono.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          _field(f, p, narrow),
        ],
      ],
    );
  }

  /// One field's bar and the slices that name it. On a phone the bar takes
  /// the width and the slices read as one line under it.
  Widget _field(SchemaField f, TermulPalette p, bool narrow) {
    final bar = SizedBox(
      key: ValueKey('schema-bar-${f.path}'),
      width: narrow ? null : 320,
      height: 14,
      child: ClipRect(
        child: Row(
          children: [
            for (final (i, s) in f.segments.indexed)
              Expanded(
                flex: s.count,
                child: ColoredBox(
                  color: _slice[i % _slice.length],
                  child: const SizedBox.expand(),
                ),
              ),
            if (f.missing > 0)
              Expanded(
                flex: f.missing,
                child: ColoredBox(
                  color: p.red.withValues(alpha: .7),
                  child: const SizedBox.expand(),
                ),
              ),
          ],
        ),
      ),
    );
    final legend = Wrap(
      spacing: narrow ? 0 : 12,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (i, s) in f.segments.indexed) ...[
          if (narrow && i > 0) _dot(p),
          _chip(
            key: ValueKey('schema-${f.path}-slice-$i'),
            text: '${s.label} ${_pct(f.share(s.count))}',
            color: _slice[i % _slice.length],
            onTap: () => widget.onFilter(s.filter),
            p: p,
          ),
        ],
        if (f.missing > 0) ...[
          if (narrow && f.segments.isNotEmpty) _dot(p),
          _chip(
            key: ValueKey('schema-${f.path}-missing'),
            text: 'missing ${_pct(f.share(f.missing))}',
            color: p.red,
            onTap: () => widget.onFilter(f.missingFilter),
            p: p,
          ),
        ],
      ],
    );
    return narrow
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [bar, legend],
          )
        : Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [bar, legend],
          );
  }

  Widget _dot(TermulPalette p) =>
      Text(' · ', style: TextStyle(color: p.dim, fontSize: 12.5));

  static String _pct(double share) {
    final v = share * 100;
    if (v > 0 && v < 1) return '<1%';
    return '${v.round()}%';
  }

  Widget _chip({
    required Key key,
    required String text,
    required Color color,
    required VoidCallback onTap,
    required TermulPalette p,
  }) => Tooltip(
    message: 'Filter the documents by this',
    child: InkWell(
      key: key,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Text(
          text,
          style: TextStyle(
            fontFamily: TermulFonts.mono,
            fontSize: 12.5,
            color: color,
          ),
        ),
      ),
    ),
  );
}
