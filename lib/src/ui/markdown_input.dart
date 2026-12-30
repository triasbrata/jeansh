import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:markdown/markdown.dart' as md;

import 'code_languages.dart';

/// A text field's controller that draws its Markdown as it is typed, the way
/// Discord's message box does: bold bold, code in the monospace on a panel,
/// a heading larger — and every character still there, its markers dimmed.
///
/// Only the drawing changes. [text] is what was typed, character for
/// character, so the caret, a selection, a paste, undo and what is sent all
/// work on exactly what they did; an IME's composing region keeps its
/// underline on top of whatever style is under it.
class MarkdownEditingController extends TextEditingController {
  MarkdownEditingController({
    required this.mono,
    required this.dim,
    required this.accent,
    required this.panel,
    this.quoteInk,
    this.languageInk,
    this.codeBrightness,
  });

  /// The monospace family code is drawn in, and the colours of a marker, of
  /// a list's bullet and a link, and behind code.
  String mono;
  Color dim;
  Color accent;
  Color panel;

  /// The colour of a quoted line, drawn upright; null draws it dim italic.
  Color? quoteInk;

  /// A fence's language word, where [codeBrightness] is set.
  Color? languageInk;

  /// Set, a fenced block stands on no panel and one naming its language is
  /// coloured in that brightness's code colours.
  Brightness? codeBrightness;

  /// The numbers of the pictures the message carries: each `[Image #N]` of
  /// one is drawn as a chip, and any other is text.
  Set<int> pictures = const {};

  /// Past this many characters the box is plain text: styling runs at every
  /// keystroke, and a paste this big is not being read as it is typed.
  static const plainPast = 20 * 1024;

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (text.length > plainPast || text.isEmpty) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final runs = markdownRuns(text, this);
    final composing = withComposing && value.isComposingRangeValid
        ? value.composing
        : null;
    return TextSpan(
      style: style,
      children: [
        for (final (start, end, runStyle) in _split(runs, composing))
          TextSpan(text: text.substring(start, end), style: runStyle),
      ],
    );
  }

  /// [runs] cut at the composing region's two ends, the part inside it
  /// underlined as Flutter underlines it in a plain field.
  static Iterable<(int, int, TextStyle?)> _split(
    List<(int, int, TextStyle?)> runs,
    TextRange? composing,
  ) sync* {
    for (final (start, end, style) in runs) {
      if (composing == null ||
          composing.end <= start ||
          composing.start >= end) {
        yield (start, end, style);
        continue;
      }
      final from = composing.start.clamp(start, end);
      final to = composing.end.clamp(start, end);
      if (from > start) yield (start, from, style);
      yield (
        from,
        to,
        (style ?? const TextStyle()).merge(
          const TextStyle(decoration: TextDecoration.underline),
        ),
      );
      if (to < end) yield (to, end, style);
    }
  }
}

/// Past this many characters a line outside a fence is drawn plain: see
/// [_line].
const plainLinePast = 1024;

final _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})');
final _heading = RegExp(r'^ {0,3}(#{1,6})( +|$)');
final _quote = RegExp(r'^ {0,3}(>+ ?)');
final _bullet = RegExp(r'^( *)([-*+]|\d{1,9}[.)]) +');

/// Inline Markdown, earliest match first: code spans before anything, since
/// nothing inside one is Markdown; then links, bold, strike and italic. An
/// opener must be followed, and a closer preceded, by something not a space,
/// and `_` must not sit inside a word, so `2 * 3 * 4` and `snake_case` read
/// as written, as CommonMark reads them.
final _inline = RegExp(
  r'(`+)(.+?)\1' // 1, 2: code
  r'|\[([^\]\n]+)\]\(([^)\s]*)\)' // 3, 4: link
  r'|(\*\*|__)(?=\S)(.+?)(?<=\S)\5' // 5, 6: bold
  r'|~~(?=\S)(.+?)(?<=\S)~~' // 7: strike
  r'|\*(?=[^\s*])(.+?)(?<=[^\s*])\*' // 8: italic
  r'|(?<![\w_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\w_])' // 9: italic
  r'|\[Image #(\d{1,9})\]', // 10: a picture, as pictureToken bounds one
);

/// [text] as runs of (start, end, style) that cover it end to end, in order.
@visibleForTesting
List<(int, int, TextStyle?)> markdownRuns(
  String text,
  MarkdownEditingController c,
) {
  final runs = <(int, int, TextStyle?)>[];
  final marker = TextStyle(color: c.dim);
  final code = TextStyle(fontFamily: c.mono, backgroundColor: c.panel);
  void add(int start, int end, TextStyle? style) {
    if (end > start) runs.add((start, end, style));
  }

  final block = c.codeBrightness == null ? code : TextStyle(fontFamily: c.mono);

  String? fence;
  // The open block's code by colour, where it names its language.
  var coloured = const <(int, int, TextStyle?)>[];
  // A fence inside a quote: its lines are code, not Markdown.
  var quotedFence = false;
  var at = 0;
  for (final line in text.split('\n')) {
    final end = at + line.length;
    final open = _fence.firstMatch(line);
    if (fence != null) {
      // Inside a fenced block, every line is code; a fence like the one that
      // opened it closes it.
      final closes = _closes(line, fence);
      if (closes) {
        add(at, end, block.merge(marker));
        fence = null;
        coloured = const [];
      } else if (coloured.isEmpty) {
        add(at, end, block);
      } else {
        for (final (from, to, style) in coloured) {
          add(math.max(at, from), math.min(end, to), style);
        }
      }
    } else if (open != null) {
      fence = open[1];
      final brightness = c.codeBrightness;
      final rest = line.substring(open.end);
      final word = rest.trim().split(' ').first;
      if (brightness == null || word.isEmpty) {
        add(at, end, block.merge(marker));
      } else {
        final from = at + line.indexOf(word, open.end);
        add(at, from, block.merge(marker));
        add(
          from,
          from + word.length,
          block.copyWith(color: c.languageInk ?? c.accent),
        );
        add(from + word.length, end, block.merge(marker));
        coloured = _coloured(text, end + 1, fence!, word, block, brightness);
      }
    } else if (c.quoteInk != null && _quote.firstMatch(line) != null) {
      final m = _quote.firstMatch(line)!;
      final fenced = _fence.hasMatch(line.substring(m.end));
      if (fenced || quotedFence) {
        add(at, at + m.end, marker);
        add(at + m.end, end, TextStyle(fontFamily: c.mono, color: c.quoteInk));
        if (fenced) quotedFence = !quotedFence;
      } else {
        _line(line, at, c, marker, code, add);
      }
    } else {
      quotedFence = false;
      _line(line, at, c, marker, code, add);
    }
    // The line break belongs to no style.
    if (end < text.length) add(end, end + 1, null);
    at = end + 1;
  }
  return runs;
}

/// Whether [line] closes the block [fence] opened.
bool _closes(String line, String fence) {
  final m = _fence.firstMatch(line);
  return m != null &&
      m[1]![0] == fence[0] &&
      m[1]!.length >= fence.length &&
      line.substring(m.end).trim().isEmpty;
}

/// Language words that are not a file's extension.
const _extensions = {
  'python': 'py',
  'javascript': 'js',
  'typescript': 'ts',
  'golang': 'go',
  'rust': 'rs',
  'shell': 'sh',
  'kotlin': 'kt',
  'c++': 'cpp',
};

/// The code of the block opened at [from] in [text], up to its closing
/// [fence], as runs in the colours of the language [word]; empty for a
/// language not known.
List<(int, int, TextStyle?)> _coloured(
  String text,
  int from,
  String fence,
  String word,
  TextStyle base,
  Brightness brightness,
) {
  if (from >= text.length) return const [];
  var to = from;
  for (final line in text.substring(from).split('\n')) {
    if (_closes(line, fence)) break;
    to += line.length + 1;
  }
  final name = word.toLowerCase();
  final body = text.substring(from, math.min(to, text.length));
  final span = highlightCode(
    codeModeFor(name) != null ? name : 'code.${_extensions[name] ?? name}',
    body,
    base,
    brightness,
  );
  final runs = <(int, int, TextStyle?)>[];
  var at = from;
  void walk(InlineSpan span, TextStyle? under) {
    if (span is! TextSpan) return;
    final style = under?.merge(span.style) ?? span.style;
    if (span.text case final piece?) {
      runs.add((at, at + piece.length, style));
      at += piece.length;
    }
    for (final child in span.children ?? const <InlineSpan>[]) {
      walk(child, style);
    }
  }

  if (span != null) walk(span, null);
  // A run missing would be a character missing from the box.
  return at == from + body.length ? runs : const [];
}

/// The runs of quote lines in [text], as (start, end), none inside a fenced
/// block.
@visibleForTesting
List<(int, int)> quoteRuns(String text) {
  if (text.length > MarkdownEditingController.plainPast) return const [];
  final out = <(int, int)>[];
  String? fence;
  var quoted = false;
  var at = 0;
  for (final line in text.split('\n')) {
    final was = quoted;
    quoted = false;
    if (fence != null) {
      if (_closes(line, fence)) fence = null;
    } else if (_fence.firstMatch(line) case final open?) {
      fence = open[1];
    } else {
      quoted = _quote.hasMatch(line);
    }
    if (quoted) {
      if (was) {
        out.last = (out.last.$1, at + line.length);
      } else {
        out.add((at, at + line.length));
      }
    }
    at += line.length + 1;
  }
  return out;
}

/// The quote of a sent message, as the box marked it (see [quoteRuns]): a
/// line is in it only where it starts with `>`. Markdown would also take the
/// unmarked lines under it, and an answer would read as quoted.
class TypedQuoteSyntax extends md.BlockquoteSyntax {
  const TypedQuoteSyntax();

  static final _mark = RegExp(r'^ {0,3}>[ \t]?');

  @override
  md.Node parse(md.BlockParser parser) {
    final lines = <md.Line>[];
    while (!parser.isDone && pattern.hasMatch(parser.current.content)) {
      lines.add(md.Line(parser.current.content.replaceFirst(_mark, '')));
      parser.advance();
    }
    final inside = md.BlockParser(lines, parser.document);
    return md.Element('blockquote', inside.parseLines(parentSyntax: this));
  }
}

/// A bar beside each run of quote lines in the field [child] holds, drawn in
/// the field's own left padding so that no word moves.
class QuoteBars extends StatefulWidget {
  const QuoteBars({
    super.key,
    required this.controller,
    required this.color,
    required this.child,
  });

  final TextEditingController controller;
  final Color color;
  final Widget child;

  @override
  State<QuoteBars> createState() => _QuoteBarsState();
}

class _QuoteBarsState extends State<QuoteBars> {
  /// Told when the field scrolls or changes size under the bars.
  final _moved = ValueNotifier(0);

  @override
  void dispose() {
    _moved.dispose();
    super.dispose();
  }

  bool _note(Notification _) {
    _moved.value++;
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: _note,
        child: NotificationListener<ScrollNotification>(
          onNotification: _note,
          child: CustomPaint(
            foregroundPainter: QuoteBarsPainter._(
              context,
              widget.controller,
              widget.color,
              Listenable.merge([widget.controller, _moved]),
            ),
            child: widget.child,
          ),
        ),
      );
}

@visibleForTesting
class QuoteBarsPainter extends CustomPainter {
  QuoteBarsPainter._(
    this._context,
    this._controller,
    this.color,
    Listenable repaint,
  ) : super(repaint: repaint);

  final BuildContext _context;
  final TextEditingController _controller;
  final Color color;

  static RenderEditable? _editable(RenderObject object) {
    if (object is RenderEditable) return object;
    RenderEditable? found;
    object.visitChildren((child) => found ??= _editable(child));
    return found;
  }

  /// Where the bars stand, in the field's coordinates.
  List<Rect> bars() {
    final root = _context.findRenderObject();
    final field = root == null ? null : _editable(root);
    if (field == null) return const [];
    final origin = field.localToGlobal(Offset.zero, ancestor: root);
    final out = <Rect>[];
    for (final (start, end) in quoteRuns(_controller.text)) {
      final boxes = field.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
      );
      if (boxes.isEmpty) continue;
      final top = boxes.map((b) => b.top).reduce(math.min) + 1;
      final bottom = boxes.map((b) => b.bottom).reduce(math.max) - 1;
      // Scrolled out of the field, a bar goes with its lines.
      final from = math.max(0.0, top);
      final to = math.min(field.size.height, bottom);
      if (to > from) {
        out.add(
          Rect.fromLTRB(
            origin.dx - 11,
            origin.dy + from,
            origin.dx - 8,
            origin.dy + to,
          ),
        );
      }
    }
    return out;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (final bar in bars()) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(bar, const Radius.circular(1.5)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(QuoteBarsPainter old) => true;
}

void _line(
  String line,
  int at,
  MarkdownEditingController c,
  TextStyle marker,
  TextStyle code,
  void Function(int, int, TextStyle?) add,
) {
  // An opener with no closer scans to the line's end, at every opener, on
  // every keystroke: on a long line, a pasted log's, that is seconds. Nobody
  // reads a line this long as Markdown being typed.
  if (line.length > plainLinePast) {
    add(at, at + line.length, null);
    return;
  }
  TextStyle? base;
  var from = 0;
  if (_heading.firstMatch(line) case final m?) {
    add(at, at + m.end, marker);
    from = m.end;
    base = const TextStyle(fontWeight: FontWeight.bold);
  } else if (_quote.firstMatch(line) case final m?) {
    add(at, at + m.end, marker);
    from = m.end;
    base = c.quoteInk == null
        ? TextStyle(color: c.dim, fontStyle: FontStyle.italic)
        : TextStyle(color: c.quoteInk);
  } else if (_bullet.firstMatch(line) case final m?) {
    final indent = m[1]!.length;
    add(at, at + indent, null);
    add(at + indent, at + m.end, TextStyle(color: c.accent));
    from = m.end;
  }
  _spans(line, from, line.length, at, base, c, marker, code, add);
}

/// The inline Markdown in [line] between [from] and [to], over [base]; bold,
/// strike and italic style what they hold, and what they hold may hold more.
void _spans(
  String line,
  int from,
  int to,
  int at,
  TextStyle? base,
  MarkdownEditingController c,
  TextStyle marker,
  TextStyle code,
  void Function(int, int, TextStyle?) add,
) {
  TextStyle over(TextStyle style) => (base ?? const TextStyle()).merge(style);
  var i = from;
  for (final m in _inline.allMatches(line.substring(0, to), from)) {
    add(at + i, at + m.start, base);
    final s = at + m.start;
    final e = at + m.end;
    if (m[1] != null) {
      final n = m[1]!.length;
      add(s, s + n, over(code).merge(marker));
      add(s + n, e - n, over(code));
      add(e - n, e, over(code).merge(marker));
    } else if (m[3] != null) {
      // Drawn as a link and not tappable: it is being typed, not read.
      final label = s + 1 + m[3]!.length;
      add(s, s + 1, over(marker));
      add(
        s + 1,
        label,
        over(
          TextStyle(
            color: c.accent,
            decoration: TextDecoration.underline,
            decorationColor: c.accent,
          ),
        ),
      );
      add(label, e, over(marker));
    } else if (m[10] != null) {
      add(
        s,
        e,
        c.pictures.contains(int.parse(m[10]!))
            ? over(
                TextStyle(
                  color: c.accent,
                  backgroundColor: c.accent.withValues(alpha: 0.18),
                  fontWeight: FontWeight.w600,
                ),
              )
            : base,
      );
    } else {
      final (n, style) = m[5] != null
          ? (2, const TextStyle(fontWeight: FontWeight.bold))
          : m[7] != null
          ? (2, const TextStyle(decoration: TextDecoration.lineThrough))
          : (1, const TextStyle(fontStyle: FontStyle.italic));
      add(s, s + n, over(marker));
      _spans(
        line,
        m.start + n,
        m.end - n,
        at,
        over(style),
        c,
        marker,
        code,
        add,
      );
      add(e - n, e, over(marker));
    }
    i = m.end;
  }
  add(at + i, at + to, base);
}
