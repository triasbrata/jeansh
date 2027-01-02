import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../telemetry/tap_log.dart';
import '../markdown_live.dart';
import '../selection_separators.dart';
import '../termul/termul_theme.dart';

/// Quoting a reply: the Markdown of what was selected in it, and the Quote
/// control that stands above the selection.

final _space = RegExp(r'\s+');

/// The bullet or number drawn before a list's item, which is copied with it.
final _drawnMarker = RegExp(
  r'^[ \t]*(?:[•◦▪]|\d{1,9}[.)])[ \t]*',
  multiLine: true,
);

/// A partial list marker (for example, just `.` when a drag stops mid-`1.`).
final _partialDrawnMarker = RegExp(
  r'^[ \t]*(?:[•◦▪]|\d{1,9}[.)]?|[.)])[ \t]+',
  multiLine: true,
);
final _quoteMarkers = RegExp(r'( {0,3}> ?)+');
final _closingFence = RegExp(r'^(?: {0,3}> ?)* {0,3}(`{3,}|~{3,})[ \t]*$');
final _delimiterRow = RegExp(r'^[ \t>|:-]+$');

/// The Markdown of [selected], the plain text picked out of [source] as it is
/// drawn, with its markers, fences and line prefixes; null when it is not found
/// there. [near] is how far into the message it was picked, 0 to 1, which
/// tells apart words said more than once.
String? quoteOf(String source, String selected, {double near = 0}) {
  final md = MdLive.parse(source);
  int lineStart(int i) => i == 0 ? 0 : source.lastIndexOf('\n', i - 1) + 1;
  int lineEnd(int i) {
    final at = source.indexOf('\n', i);
    return at < 0 ? source.length : at;
  }

  // What is written and not drawn.
  final hidden = List.filled(source.length, false);
  void hide(int from, int to) => hidden.fillRange(from, to, true);
  for (final h in md.hides) {
    hide(h.range.start, h.range.end);
  }
  final fences = <MdRange>[];
  for (final MdSwap(:kind, :range) in md.swaps) {
    switch (kind) {
      case MdSwapKind.fence:
        fences.add(range);
        hide(range.start, lineEnd(range.start));
        final last = lineStart(range.end);
        if (_closingFence.hasMatch(source.substring(last, range.end))) {
          hide(last, range.end);
        }
      // A picture is drawn as its alt text.
      case MdSwapKind.image when source[range.start] == '!':
        hide(range.start, range.start + 2);
        hide(source.indexOf(']', range.start), range.end);
      case MdSwapKind.table:
        break;
      default:
        hide(range.start, range.end);
    }
  }
  for (final line in md.lines) {
    final written = source.substring(line.start, line.end);
    if (line.marker case final marker?) hide(marker.start, marker.end);
    if (line.quote != null) {
      final markers = _quoteMarkers.matchAsPrefix(written);
      if (markers != null) hide(line.start, line.start + markers.end);
    }
    switch (line.kind) {
      case MdLineKind.definition || MdLineKind.setextUnderline:
        hide(line.start, line.end);
      case MdLineKind.table when _delimiterRow.hasMatch(written):
        hide(line.start, line.end);
      case MdLineKind.table:
        for (var i = line.start; i < line.end; i++) {
          if (source[i] == '|' && (i == 0 || source[i - 1] != r'\')) {
            hidden[i] = true;
          }
        }
      default:
        break;
    }
  }

  // The selection is found by its letters alone: what is drawn breaks lines
  // and joins blocks otherwise than the source does.
  final shown = [
    for (var i = 0; i < source.length; i++)
      if (!hidden[i] && source[i].trim().isNotEmpty) i,
  ];
  final letters = String.fromCharCodes([
    for (final i in shown) source.codeUnitAt(i),
  ]);
  int? found;
  var length = 0;
  for (final wanted in [
    selected,
    selected.replaceAll(_drawnMarker, ''),
    selected.replaceAll(_partialDrawnMarker, ''),
  ]) {
    final w = wanted.replaceAll(_space, '');
    if (w.isEmpty) continue;
    double off(int at) => (at / letters.length - near).abs();
    for (var k = letters.indexOf(w); k >= 0; k = letters.indexOf(w, k + 1)) {
      if (found == null || off(k) < off(found)) found = k;
    }
    if (found != null) {
      length = w.length;
      break;
    }
  }
  if (found == null) return null;
  var from = shown[found];
  var to = shown[found + length - 1] + 1;

  bool bare(int a, int b) {
    for (var i = a; i < b; i++) {
      if (!hidden[i] && source[i].trim().isNotEmpty) return false;
    }
    return true;
  }

  // From the line's start or to its end where nothing drawn is left out, so
  // that a list's bullet, a heading's hashes and a closer come along. A table
  // gives its cell's words alone, or whole rows under its head.
  var head = '';
  bool isRow(int i) => md.lineAt(i).kind == MdLineKind.table;
  final rows = isRow(from) || isRow(to - 1);
  if (!rows || source.substring(from, to).contains(RegExp(r'[|\n]'))) {
    if (isRow(from) || bare(lineStart(from), from)) from = lineStart(from);
    if (isRow(to - 1) || bare(to, lineEnd(to - 1))) to = lineEnd(to - 1);
    if (isRow(from)) {
      var first = from;
      while (first > 0 && isRow(first - 1)) {
        first = lineStart(first - 1);
      }
      final delimiterEnd = lineEnd(lineEnd(first) + 1);
      if (from > delimiterEnd) {
        head = '${source.substring(first, delimiterEnd)}\n';
      } else if (to < delimiterEnd) {
        to = delimiterEnd;
      }
    }
  }
  if (from > 0 && hidden[from - 1] && source[from - 1] == r'\') from--;

  // A span cut through is opened and closed again with its own markers.
  final pairs = <MdRange, List<MdRange>>{};
  for (final h in md.hides) {
    (pairs[h.reveal] ??= []).add(h.range);
  }
  final opened = <MdRange>[];
  final closed = <MdRange>[];
  for (final MapEntry(key: all, value: marks) in pairs.entries) {
    if (marks.length != 2) continue;
    final [a, b] = marks..sort((x, y) => x.start - y.start);
    if (a.start != all.start || b.end != all.end) continue;
    if (to <= a.end || from >= b.start) continue;
    if (from >= a.end) opened.add(a);
    if (to <= b.start) closed.add(b);
  }
  int byPlace(MdRange a, MdRange b) => a.start - b.start;
  String text(MdRange r) => source.substring(r.start, r.end);
  var before = (opened..sort(byPlace)).map(text).join();
  var after = (closed..sort(byPlace)).map(text).join();
  for (final fence in fences) {
    final opening = source.substring(fence.start, lineEnd(fence.start));
    final body = lineEnd(fence.start);
    final last = lineStart(fence.end);
    final end =
        last > body && _closingFence.hasMatch(source.substring(last, fence.end))
        ? last
        : fence.end;
    if (from > body && from < end) before = '$opening\n$before';
    if (to > body && to <= end) {
      after = '$after\n${RegExp(r'`{3,}|~{3,}').stringMatch(opening)}';
    }
  }
  return '$head$before${source.substring(from, to)}$after'.trimRight();
}

/// [markdown] as quote lines.
String quoteLines(String markdown) => [
  for (final line in markdown.split('\n'))
    line.trim().isEmpty ? '>' : '> $line',
].join('\n');

/// [draft] with [quoted] at its end after one blank line, and another under it
/// for the answer.
String withQuote(String draft, String quoted) {
  final before = draft.trimRight();
  return '${before.isEmpty ? '' : '$before\n\n'}$quoted\n\n';
}

/// Shows Quote just above what is selected in [child].
class QuoteTarget extends StatefulWidget {
  const QuoteTarget({super.key, required this.onQuote, required this.child});

  /// Given the selected words as drawn, and how far into [child]'s text they
  /// start, 0 to 1.
  final void Function(String selected, double near) onQuote;
  final Widget child;

  @override
  State<QuoteTarget> createState() => _QuoteTargetState();
}

class _QuoteSelectionDelegate extends StaticSelectionContainerDelegate
    with BackwardsSelectionRects {}

class _QuoteTargetState extends State<QuoteTarget> {
  final _selection = _QuoteSelectionDelegate();
  final _link = LayerLink();
  final _portal = OverlayPortalController();
  ScrollPosition? _scroll;
  bool _asked = false;

  /// The control's bottom right corner, in this widget's own coordinates.
  Offset? _corner;
  (String, double) _picked = ('', 0);

  static const _width = 86.0;

  @override
  void initState() {
    super.initState();
    _selection.addListener(_later);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scroll?.removeListener(_later);
    _scroll = Scrollable.maybeOf(context)?.position?..addListener(_later);
  }

  @override
  void dispose() {
    _scroll?.removeListener(_later);
    _selection
      ..removeListener(_later)
      ..dispose();
    super.dispose();
  }

  /// The selection tells of itself during layout: looked at after the frame.
  void _later() {
    if (_asked) return;
    _asked = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _asked = false;
        if (mounted) _place();
      })
      ..scheduleFrame();
  }

  void _place() {
    final corner = _find();
    if (corner == _corner) return;
    setState(() => _corner = corner);
    corner == null ? _portal.hide() : _portal.show();
  }

  Offset? _find() {
    final rects = _selection.value.selectionRects;
    if (rects.isEmpty) return null;
    final words = _selection.getSelectedContent()?.plainText ?? '';
    final range = _selection.getSelection();
    if (words.trim().isEmpty || range == null) return null;
    _picked = (
      words,
      math.min(range.startOffset, range.endOffset) /
          math.max(1, _selection.contentLength),
    );
    final top = rects.map((r) => r.top).reduce(math.min);
    final first = rects
        .where((r) => r.top - top < r.height / 2)
        .reduce((a, b) => a.expandToInclude(b));
    // Out of sight above or below, the control would lie over what is there.
    final view = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (view is RenderBox) {
      final box = context.findRenderObject()! as RenderBox;
      final y = box.localToGlobal(Offset(0, top), ancestor: view).dy;
      if (y < 0 || y > view.size.height) return null;
    }
    return Offset(math.max(first.right - 20, first.left + _width), top - 4);
  }

  @override
  Widget build(BuildContext context) => CompositedTransformTarget(
    link: _link,
    child: OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (context) => Positioned(
        left: 0,
        top: 0,
        child: CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          followerAnchor: Alignment.bottomRight,
          offset: _corner ?? Offset.zero,
          child: SelectionContainer.disabled(
            child: _QuoteControl(
              onTap: () {
                widget.onQuote(_picked.$1, _picked.$2);
                // Quoted: the selection goes, and the control with it.
                this.context
                    .findAncestorStateOfType<SelectableRegionState>()
                    ?.clearSelection();
              },
            ),
          ),
        ),
      ),
      child: SelectionContainer(delegate: _selection, child: widget.child),
    ),
  );
}

class _QuoteControl extends StatelessWidget {
  const _QuoteControl({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final radius = BorderRadius.circular(8);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: const [
          BoxShadow(
            color: Color(0x29000000),
            blurRadius: 32,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: Material(
        key: const ValueKey('quote-button'),
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: p.border),
        ),
        child: InkWell(
          // Focus stays with the selection until the quote is in the box.
          canRequestFocus: false,
          borderRadius: radius,
          onTap: () {
            logTap(context, 'Quote', 'button');
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CustomPaint(size: const Size(16, 16), painter: _Icon(p.muted)),
                const SizedBox(width: 8),
                Text(
                  'Quote',
                  style: TextStyle(
                    fontFamily: TermulFonts.display,
                    fontSize: 13,
                    height: 1.35,
                    fontWeight: FontWeight.w500,
                    color: p.text,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The board's "quote" glyph: a line, and two indented beside a bar.
class _Icon extends CustomPainter {
  const _Icon(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    for (final (from, to) in const [
      (Offset(2, 4), Offset(11.5, 4)),
      (Offset(5.5, 8), Offset(14, 8)),
      (Offset(5.5, 12), Offset(14, 12)),
      (Offset(2, 8), Offset(2, 12)),
    ]) {
      canvas.drawLine(from, to, pen);
    }
  }

  @override
  bool shouldRepaint(_Icon old) => old.color != color;
}
