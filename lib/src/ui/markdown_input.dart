import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;

import 'code_languages.dart';
import 'markdown_live.dart';
import 'termul/termul_theme.dart';
import 'termul/tui_unseen.dart';

/// A line's marker as drawn: from, to, and whether it opens the line, as a
/// quote's `>` or a heading's `#` does.
typedef _Marker = (int, int, bool);

/// A piece of the text left unseen: from, to, and whether it opens its line.
typedef _Unseen = (int, int, bool);

/// How the caret is being moved: by ↑ ↓, or to the text's very start or end.
/// Null is any other way, a click among them.
enum _Move { upDown, exact }

/// A text field's controller that draws its Markdown as it is typed, the way
/// Discord's message box does: bold bold, code in the monospace on a panel,
/// a heading larger — and every character still there, its markers dimmed.
///
/// Only the drawing changes. [text] is what was typed, character for
/// character, so the caret, a selection, a paste, undo and what is sent all
/// work on exactly what they did; an IME's composing region keeps its
/// underline on top of whatever style is under it.
///
/// With [hidesMarkers], a line's markers show only while the caret or the
/// selection is on it, as the file editor's live preview does (and by its
/// reading, [MdLive]). They are hidden by drawing alone, so [text] and every
/// offset in it stay as typed.
class MarkdownEditingController extends TextEditingController {
  MarkdownEditingController({
    required this.mono,
    required this.dim,
    required this.accent,
    required this.panel,
    this.quoteInk,
    this.languageInk,
    this.codeBrightness,
    this.hidesMarkers = false,
  });

  final bool hidesMarkers;

  /// Set, the box draws [text] as it is, as while it is a search field.
  bool plain = false;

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

  /// The colours of a message box under [context]'s theme, its code in
  /// [font].
  void wear(BuildContext context, {required String font}) {
    final palette = TermulThemeData.of(context).palette;
    mono = font;
    dim = palette.dim;
    accent = palette.accent;
    // See-through, so a selection over code still shows.
    panel = palette.text.withValues(alpha: 0.08);
    quoteInk = palette.dim;
    languageInk = palette.green;
    codeBrightness = Theme.of(context).brightness;
  }

  /// Past this many characters the box is plain text: styling runs at every
  /// keystroke, and a paste this big is not being read as it is typed.
  static const plainPast = 20 * 1024;

  /// The text [_markers] were read from.
  String? _markersOf;
  List<_Marker> _markers = const [];

  /// [MdLive]'s reading of single lines, by the line.
  final _read = <String, List<MdRange>>{};

  /// While a pointer is at the box what is shown is kept as it was at the
  /// press: a marker showing under it would move the words being pointed at.
  bool _holding = false;
  (int, int)? _held;
  Timer? _release;

  /// Told as a hold ends, before the text is drawn anew.
  VoidCallback? _ending;

  _Move? _move;

  /// The x that ↑ ↓ set out from, and where the last of them put the caret,
  /// both kept while nothing else moves it.
  double? _goal;

  /// With its affinity: at a wrap one offset ends a row and starts the next,
  /// and a selection does not say which its moving end stands on.
  TextPosition? _reached;

  /// How many of [MdLive]'s hidden ranges [_unseen] has looked at.
  @visibleForTesting
  int rangesLooked = 0;

  void hold() {
    if (!hidesMarkers || plain) return;
    _goal = null;
    _release?.cancel();
    if (_holding) return;
    _held = _linesOn(value);
    _holding = true;
  }

  /// The pointer is up: held a double tap's time more, so that the second
  /// press lands on the words the first one did.
  void release([VoidCallback? ending]) {
    if (!_holding) return;
    _ending = ending;
    _release?.cancel();
    _release = Timer(kDoubleTapTimeout, _settle);
  }

  /// A key after a click acts on the caret's line as it is, markers shown.
  void keyPressed() {
    if (_release?.isActive ?? false) _settle();
  }

  void _settle() {
    _release?.cancel();
    if (!_holding) return;
    _ending?.call();
    _holding = false;
    notifyListeners();
  }

  /// The lines whose markers show, as the offsets they start and end at.
  (int, int)? get _shown => _holding ? _held : _linesOn(value);

  /// The lines the selection stands on; what an input method composes is at
  /// the caret, so on one of them.
  static (int, int)? _linesOn(TextEditingValue value) {
    final text = value.text;
    final selection = value.selection;
    if (!selection.isValid) return null;
    final from = selection.start.clamp(0, text.length);
    final to = selection.end.clamp(0, text.length);
    final end = text.indexOf('\n', to);
    return (
      from == 0 ? 0 : text.lastIndexOf('\n', from - 1) + 1,
      end < 0 ? text.length : end,
    );
  }

  static bool _hidden(_Marker marker, (int, int)? shown) =>
      shown == null || marker.$2 <= shown.$1 || marker.$1 > shown.$2;

  @override
  set value(TextEditingValue next) {
    if (hidesMarkers) {
      if (_move != _Move.upDown &&
          (next.text != value.text ||
              next.selection.baseOffset != value.selection.baseOffset ||
              next.selection.extentOffset != value.selection.extentOffset)) {
        _goal = null;
      }
      if (next.text != value.text) {
        _release?.cancel();
        _holding = false;
      } else {
        next = _intoWords(next);
      }
    }
    super.value = next;
  }

  /// A caret put by a click or ↑ ↓ before the words of a line whose `>` or
  /// `#` is hidden goes to the words: left there, it would look the same and
  /// the next ⌫ would take the line break. One put by a click inside another
  /// hidden marker, or a link's address, goes to its nearer end, so that what
  /// is typed next does not go in unseen. ⌘↑ and ⌘↓ go where they say, and ↑ ↓
  /// read the line as it will be drawn (see [moveVertically]).
  TextEditingValue _intoWords(TextEditingValue next) {
    final selection = next.selection;
    if (plain ||
        _move == _Move.exact ||
        !selection.isValid ||
        !selection.isCollapsed ||
        selection == value.selection ||
        next.text.length > plainPast) {
      return next;
    }
    final shown = _shown;
    var at = selection.baseOffset;
    for (final marker in _markersIn(next.text)) {
      final (start, end, opens) = marker;
      if (opens && at >= start && at < end && _hidden(marker, shown)) at = end;
    }
    if (_move == null) {
      final inline = _unseen(next.text, shown).where((piece) => !piece.$3);
      for (final (from, to) in _joined(inline)) {
        if (at > from && at < to) at = at - from <= to - at ? from : to;
      }
    }
    return at == selection.baseOffset
        ? next
        : next.copyWith(selection: TextSelection.collapsed(offset: at));
  }

  /// [move] made with the caret going just where it is put.
  void _moving(_Move move, VoidCallback make) {
    _move = move;
    try {
      make();
    } finally {
      _move = null;
    }
  }

  /// ↑ or ↓ in [field], with ⇧ where not [collapse]; with [page], as many
  /// rows as the field is high. A line shows its markers once the caret is on
  /// it, which moves its words; so it is measured as it will be drawn, at the
  /// x the caret set out from, and not as it is drawn now. False leaves the
  /// key to the field, whose own move is right where no line changes.
  bool moveVertically(
    EditableTextState field, {
    required bool forward,
    required bool collapse,
    bool page = false,
  }) {
    final selection = value.selection;
    if (!hidesMarkers ||
        plain ||
        text.length > plainPast ||
        !selection.isValid) {
      return false;
    }
    final markers = <_Marker>[];
    final runs = markdownRuns(text, this, markers: markers);
    if (markers.isEmpty) return false;

    final box = field.renderEditable;
    // As RenderEditable lays it out: the caret and a pixel off the width.
    final width = math.max(0.0, box.size.width - box.cursorWidth - 1);
    // One line, its markers shown, as it is once the selection reaches it. A
    // line wraps the same alone as among the others, where its line break
    // comes with it: a caret after a space that ends it stands elsewhere
    // without one. The rows are the line's, the one the break opens left out.
    (int, int, TextPainter, List<LineMetrics>) lineOf(int offset) {
      final (from, until) = _linesOn(
        value.copyWith(selection: TextSelection.collapsed(offset: offset)),
      )!;
      final end = math.min(until + 1, text.length);
      final painter = TextPainter(
        text: TextSpan(
          style: box.text?.style,
          children: [
            for (final (start, stop, style) in runs)
              if (start < end && stop > from)
                TextSpan(
                  text: text.substring(
                    math.max(start, from),
                    math.min(stop, end),
                  ),
                  style: style,
                ),
            // An empty last line is a row too.
            if (from == end) const TextSpan(text: ' '),
          ],
        ),
        textAlign: box.textAlign,
        textDirection: box.textDirection,
        textScaler: box.textScaler,
        strutStyle: box.strutStyle,
        locale: box.locale,
        textHeightBehavior: box.textHeightBehavior,
        textWidthBasis: box.textWidthBasis,
      )..layout(minWidth: width, maxWidth: width);
      final rows = painter.computeLineMetrics();
      if (end > until) rows.removeLast();
      return (from, until, painter, rows);
    }

    final goal = _goal;
    final at = goal != null && _reached?.offset == selection.extentOffset
        ? _reached!
        : selection.extent;
    var (from, until, painter, rows) = lineOf(at.offset);
    final caret = painter.getOffsetForCaret(
      TextPosition(offset: at.offset - from, affinity: at.affinity),
      Rect.zero,
    );
    final x = goal ?? caret.dx;
    var row = rows.indexWhere((row) => row.baseline > caret.dy);
    if (row < 0) row = rows.length - 1;

    final far = page ? box.size.height : 0.0;
    var gone = 0.0;
    var moved = false;
    do {
      var next = row + (forward ? 1 : -1);
      if (next >= 0 && next < rows.length) {
        gone += (rows[next].baseline - rows[row].baseline).abs();
      } else {
        if (forward ? until == text.length : from == 0) break;
        final left = forward
            ? rows.last.baseline + rows.last.descent - rows[row].baseline
            : rows[row].baseline;
        painter.dispose();
        (from, until, painter, rows) = lineOf(forward ? until + 1 : from - 1);
        next = forward ? 0 : rows.length - 1;
        gone +=
            left +
            (forward
                ? rows[next].baseline
                : rows.last.baseline + rows.last.descent - rows[next].baseline);
      }
      row = next;
      moved = true;
    } while (gone < far);

    final TextPosition position;
    if (moved) {
      final found = painter.getPositionForOffset(Offset(x, rows[row].baseline));
      position = TextPosition(
        offset: from + math.min(found.offset, until - from),
        affinity: found.affinity,
      );
    } else {
      position = TextPosition(offset: forward ? text.length : 0);
    }
    painter.dispose();
    _moving(
      _Move.upDown,
      () => field.userUpdateTextEditingValue(
        value.copyWith(
          selection: collapse
              ? TextSelection.fromPosition(position)
              : selection.extendTo(position),
        ),
        SelectionChangedCause.keyboard,
      ),
    );
    _goal = x;
    _reached = position;
    // The field scrolled to it as the text was drawn before the move.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (field.mounted) field.bringIntoView(value.selection.extent);
    });
    return true;
  }

  List<_Marker> _markersIn(String text) {
    if (_markersOf != text) {
      final markers = <_Marker>[];
      markdownRuns(text, this, markers: markers);
      _markersOf = text;
      _markers = markers;
    }
    return _markers;
  }

  /// What of [_markers] to leave unseen: those away from the [shown] lines.
  /// An inline one only as far as [MdLive] hides it too, so both readings
  /// agree it is a marker and no typed character goes unseen. One pass: the
  /// markers and a line's [_read] are both in order, and each line is read
  /// once however many markers it has.
  Iterable<_Unseen> _unseen(String text, (int, int)? shown) sync* {
    // The line read last, without its indent, and what [MdLive] hides of it.
    var base = 0;
    var eol = -1;
    var hides = const <MdRange>[];
    var passed = 0;
    for (final marker in _markers) {
      if (!_hidden(marker, shown)) continue;
      final (start, end, opens) = marker;
      // A quote's is the bar's own reading: [MdLive] has a fence inside a
      // quote as one block.
      if (opens && text.substring(start, end).trimLeft().startsWith('>')) {
        yield marker;
        continue;
      }
      if (start > eol) {
        final from = start == 0 ? 0 : text.lastIndexOf('\n', start - 1) + 1;
        final next = text.indexOf('\n', from);
        eol = next < 0 ? text.length : next;
        final line = text.substring(from, eol);
        // Without its indent, which alone would read it as a code block.
        final indent = line.length - line.trimLeft().length;
        base = from + indent;
        // More than a message of [plainPast] has lines with a marker.
        if (_read.length > 4096) _read.clear();
        hides = _read[line] ??= _merged(
          MdLive.parse(line.substring(indent)).hides,
        );
        passed = 0;
      }
      while (passed < hides.length && base + hides[passed].end <= start) {
        passed++;
        rangesLooked++;
      }
      for (var i = passed; i < hides.length; i++) {
        rangesLooked++;
        final a = math.max(start, base + hides[i].start);
        if (a >= end) break;
        final b = math.min(end, base + hides[i].end);
        if (b > a) yield (a, b, opens);
      }
    }
  }

  /// [pieces], in order, those that touch as one.
  static List<(int, int)> _joined(Iterable<_Unseen> pieces) {
    final out = <(int, int)>[];
    for (final (from, to, _) in pieces) {
      if (out.isNotEmpty && from <= out.last.$2) {
        out.last = (out.last.$1, math.max(out.last.$2, to));
      } else {
        out.add((from, to));
      }
    }
    return out;
  }

  /// The ranges of [hides] in order, those that overlap as one: a line of
  /// runs that never close has thousands of them over and over.
  static List<MdRange> _merged(List<MdHide> hides) {
    final out = <MdRange>[];
    for (final hide
        in hides.toList()
          ..sort((a, b) => a.range.start.compareTo(b.range.start))) {
      final range = hide.range;
      if (out.isEmpty || range.start >= out.last.end) {
        out.add(range);
      } else if (range.end > out.last.end) {
        out.last = MdRange(out.last.start, range.end);
      }
    }
    return out;
  }

  /// The text as spans in the styles of [runs], what is unseen away from the
  /// [shown] lines. Every offset stays where it was, and it takes no room: a
  /// marker beside a space or a line's end is drawn as zero width spaces,
  /// which a screen reader is given as the characters typed. Between two
  /// words' characters such a space would let the word break there, so there
  /// the marker's own characters are drawn in a font of next to no size; all
  /// of them drawn that way would have a long message shaped half again as
  /// slowly.
  List<InlineSpan> _drawn(
    List<(int, int, TextStyle?)> runs,
    (int, int)? shown,
    TextRange? composing,
  ) {
    final text = this.text;
    final hidden = hidesMarkers
        ? _joined(_unseen(text, shown))
        : const <(int, int)>[];
    bool space(int at) =>
        at < 0 || at >= text.length || ' \t\n'.contains(text[at]);
    final spans = <InlineSpan>[];
    var next = 0;
    for (final (start, end, style) in _split(runs, composing)) {
      var at = start;
      while (at < end) {
        while (next < hidden.length && hidden[next].$2 <= at) {
          next++;
        }
        final (from, to) = next < hidden.length ? hidden[next] : (end, end);
        if (from > at) {
          final until = math.min(from, end);
          spans.add(TextSpan(text: text.substring(at, until), style: style));
          at = until;
          continue;
        }
        final until = math.min(to, end);
        final typed = text.substring(at, until);
        spans.add(
          space(from - 1) || space(to)
              ? TextSpan(
                  text: '\u200B' * typed.length,
                  semanticsLabel: typed,
                  style: style?.merge(tuiUnspaced) ?? tuiUnspaced,
                )
              : TextSpan(
                  text: typed,
                  style: style?.merge(tuiUnseen) ?? tuiUnseen,
                ),
        );
        at = until;
      }
    }
    return spans;
  }

  @override
  void dispose() {
    _release?.cancel();
    // The pointer may still be down: its release then starts no timer.
    _holding = false;
    super.dispose();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (plain || text.length > plainPast || text.isEmpty) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final markers = <_Marker>[];
    final runs = markdownRuns(text, this, markers: markers);
    _markersOf = text;
    _markers = markers;
    final composing = withComposing && value.isComposingRangeValid
        ? value.composing
        : null;
    return TextSpan(style: style, children: _drawn(runs, _shown, composing));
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
/// The markers of its lines, a fence's apart, are added to [markers].
@visibleForTesting
List<(int, int, TextStyle?)> markdownRuns(
  String text,
  MarkdownEditingController c, {
  List<(int, int, bool)>? markers,
}) {
  final runs = <(int, int, TextStyle?)>[];
  final marker = TextStyle(color: c.dim);
  final code = TextStyle(fontFamily: c.mono, backgroundColor: c.panel);
  void add(int start, int end, TextStyle? style) {
    if (end > start) runs.add((start, end, style));
  }

  void mark(int start, int end, TextStyle style, {bool opens = false}) {
    markers?.add((start, end, opens));
    add(start, end, style);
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
        mark(at, at + m.end, marker, opens: true);
        add(at + m.end, end, TextStyle(fontFamily: c.mono, color: c.quoteInk));
        if (fenced) quotedFence = !quotedFence;
      } else {
        _line(line, at, c, marker, code, add, mark);
      }
    } else {
      quotedFence = false;
      _line(line, at, c, marker, code, add, mark);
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
/// the field's own left padding so that no word moves. Where [controller]
/// hides markers, it is also told of the pointer and the keys at the field.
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

  late final _keys = <Type, Action<Intent>>{
    ExtendSelectionVerticallyToAdjacentLineIntent: _UpDown(this),
    ExtendSelectionVerticallyToAdjacentPageIntent: _UpDown(this),
    ExtendSelectionToDocumentBoundaryIntent: _ToEnds(this),
  };

  /// A hold is ending, and markers shown again may wrap the lines anew: a
  /// caret in the field's view is kept in it.
  void _keepCaretSeen() {
    if (!mounted) return;
    EditableTextState? field;
    void find(Element element) {
      if (element case StatefulElement(:final EditableTextState state)) {
        field = state;
      } else if (field == null) {
        element.visitChildren(find);
      }
    }

    context.visitChildElements(find);
    final shown = field;
    final selection = widget.controller.selection;
    if (shown == null || !selection.isValid) return;
    final box = shown.renderEditable;
    final caret = box.getLocalRectForCaret(selection.extent).center.dy;
    // Scrolled away by hand, it is left there.
    if (caret < 0 || caret > box.size.height) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && shown.mounted) {
        shown.bringIntoView(widget.controller.selection.extent);
      }
    });
  }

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
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final bars = NotificationListener<ScrollMetricsNotification>(
      onNotification: _note,
      child: NotificationListener<ScrollNotification>(
        onNotification: _note,
        child: CustomPaint(
          foregroundPainter: QuoteBarsPainter._(
            context,
            controller,
            widget.color,
            Listenable.merge([controller, _moved]),
          ),
          child: widget.child,
        ),
      ),
    );
    if (controller is! MarkdownEditingController || !controller.hidesMarkers) {
      return bars;
    }
    return Actions(
      actions: _keys,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        onKeyEvent: (_, event) {
          if (event is! KeyUpEvent) controller.keyPressed();
          return KeyEventResult.ignored;
        },
        child: Listener(
          onPointerDown: (_) => controller.hold(),
          onPointerUp: (_) => controller.release(_keepCaretSeen),
          onPointerCancel: (_) => controller.release(_keepCaretSeen),
          child: bars,
        ),
      ),
    );
  }
}

/// ↑ ↓ and Page Up Page Down, ⇧ with them, where lines hide their markers.
///
/// Of the field's own action's type, which [callingAction] is read as.
class _UpDown extends ContextAction<DirectionalCaretMovementIntent> {
  _UpDown(this.bars);

  final _QuoteBarsState bars;

  @override
  bool get isActionEnabled => callingAction?.isActionEnabled ?? false;

  @override
  void invoke(DirectionalCaretMovementIntent intent, [BuildContext? context]) {
    final field = context?.findAncestorStateOfType<EditableTextState>();
    final controller = bars.widget.controller;
    if (field == null ||
        controller is! MarkdownEditingController ||
        !controller.moveVertically(
          field,
          forward: intent.forward,
          collapse: intent.collapseSelection,
          page: intent is ExtendSelectionVerticallyToAdjacentPageIntent,
        )) {
      callingAction?.invoke(intent);
    }
  }
}

/// ⌘↑ ⌘↓, which go to the text's very start and end, before a quote's `>`.
class _ToEnds extends ContextAction<ExtendSelectionToDocumentBoundaryIntent> {
  _ToEnds(this.bars);

  final _QuoteBarsState bars;

  @override
  bool get isActionEnabled => callingAction?.isActionEnabled ?? false;

  @override
  void invoke(
    ExtendSelectionToDocumentBoundaryIntent intent, [
    BuildContext? context,
  ]) {
    void go() => callingAction?.invoke(intent);
    if (bars.widget.controller case final MarkdownEditingController c) {
      c._moving(_Move.exact, go);
    } else {
      go();
    }
  }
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

typedef _Add = void Function(int, int, TextStyle?);
typedef _Mark = void Function(int, int, TextStyle, {bool opens});

void _line(
  String line,
  int at,
  MarkdownEditingController c,
  TextStyle marker,
  TextStyle code,
  _Add add,
  _Mark mark,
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
    mark(at, at + m.end, marker, opens: true);
    from = m.end;
    base = const TextStyle(fontWeight: FontWeight.bold);
  } else if (_quote.firstMatch(line) case final m?) {
    mark(at, at + m.end, marker, opens: true);
    from = m.end;
    base = c.quoteInk == null
        ? TextStyle(color: c.dim, fontStyle: FontStyle.italic)
        : TextStyle(color: c.quoteInk);
    // A quoted heading's `#`s are a marker too.
    if (_heading.matchAsPrefix(line.substring(from)) case final h?) {
      mark(at + from, at + from + h.end, marker, opens: true);
      from += h.end;
      base = base.copyWith(fontWeight: FontWeight.bold);
    }
  } else if (_bullet.firstMatch(line) case final m?) {
    final indent = m[1]!.length;
    add(at, at + indent, null);
    add(at + indent, at + m.end, TextStyle(color: c.accent));
    from = m.end;
  }
  _spans(line, from, line.length, at, base, c, marker, code, add, mark);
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
  _Add add,
  _Mark mark,
) {
  TextStyle over(TextStyle style) => (base ?? const TextStyle()).merge(style);
  var i = from;
  for (final m in _inline.allMatches(line.substring(0, to), from)) {
    add(at + i, at + m.start, base);
    final s = at + m.start;
    final e = at + m.end;
    if (m[1] != null) {
      final n = m[1]!.length;
      mark(s, s + n, over(code).merge(marker));
      add(s + n, e - n, over(code));
      mark(e - n, e, over(code).merge(marker));
    } else if (m[3] != null) {
      // Drawn as a link and not tappable: it is being typed, not read.
      final label = s + 1 + m[3]!.length;
      mark(s, s + 1, over(marker));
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
      mark(label, e, over(marker));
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
      mark(s, s + n, over(marker));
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
        mark,
      );
      mark(e - n, e, over(marker));
    }
    i = m.end;
  }
  add(at + i, at + to, base);
}
