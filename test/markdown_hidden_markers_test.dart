/// The message box's markers away from the caret (#1290): hidden by drawing
/// alone, the typed text and every offset in it unchanged.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/markdown_input.dart';

import 'support/seen_text.dart';

const _dim = Color(0xFF777777);

MarkdownEditingController _controller({bool hides = true}) {
  final c = MarkdownEditingController(
    mono: 'Mono',
    dim: _dim,
    accent: const Color(0xFF00AAFF),
    panel: const Color(0xFF222222),
    quoteInk: _dim,
    hidesMarkers: hides,
  );
  addTearDown(c.dispose);
  return c;
}

final _field = find.byType(EditableText);

RenderEditable _editable(WidgetTester tester) =>
    tester.state<EditableTextState>(_field).renderEditable;

/// The field's spans as (text, style).
List<(String, TextStyle?)> _spans(WidgetTester tester) {
  final out = <(String, TextStyle?)>[];
  _editable(tester).text!.visitChildren((span) {
    if (span is TextSpan && span.text != null) {
      out.add((span.text!, span.style));
    }
    return true;
  });
  return out;
}

/// What can be read in the box.
String _seen(WidgetTester tester) => seenText(tester, _field);

/// Where the caret would stand before [offset], as drawn now.
Offset _at(WidgetTester tester, int offset) {
  final editable = _editable(tester);
  return editable.localToGlobal(
    editable.getLocalRectForCaret(TextPosition(offset: offset)).center,
  );
}

Future<MarkdownEditingController> _pump(
  WidgetTester tester,
  String text, {
  int? caret,
  MarkdownEditingController? controller,
  UndoHistoryController? undo,
  int? maxLines,
  double? width,
  double tracking = 0,
}) async {
  final c = controller ?? _controller();
  c.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: caret ?? text.length),
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(30),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: QuoteBars(
                controller: c,
                color: _dim,
                child: TextField(
                  controller: c,
                  undoController: undo,
                  maxLines: maxLines,
                  autofocus: true,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.3,
                    letterSpacing: tracking,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return c;
}

Future<void> _key(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool meta = false,
}) async {
  if (meta) await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(key);
  if (meta) await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pump();
}

Future<void> _click(WidgetTester tester, Offset at) async {
  await tester.tapAt(at, kind: PointerDeviceKind.mouse);
  await tester.pump();
}

/// Past the time a press is held for a second one.
Future<void> _rest(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

final _mac = TargetPlatformVariant.only(TargetPlatform.macOS);

void main() {
  const marked =
      '# Title\n'
      '> **1c.** *lean* _also_ `code` ~~gone~~ [docs](https://x.dev/a)\n'
      'answer';
  const read =
      'Title\n'
      '1c. lean also code gone docs\n'
      'answer';

  testWidgets('away from the caret a line shows its words and no marker, the '
      'styles kept and the text as typed', (tester) async {
    final c = await _pump(tester, marked);

    expect(_seen(tester), read);
    expect(c.text, marked);
    // Every offset is where it was: the drawing is as long as the text.
    expect(_editable(tester).text!.toPlainText(), hasLength(marked.length));
    final spans = _spans(tester);
    TextStyle of(String text) => spans.firstWhere((s) => s.$1 == text).$2!;
    expect(of('1c.').fontWeight, FontWeight.bold);
    expect(of('lean').fontStyle, FontStyle.italic);
    expect(of('code').backgroundColor, isNotNull);
    expect(of('gone').decoration, TextDecoration.lineThrough);
    expect(of('docs').decoration, TextDecoration.underline);
    expect(of('Title').fontWeight, FontWeight.bold);
  });

  testWidgets('the line with the caret shows its markers, dimmed', (
    tester,
  ) async {
    final c = await _pump(tester, marked);
    c.selection = TextSelection.collapsed(offset: marked.indexOf('lean'));
    await tester.pump();

    expect(
      _seen(tester),
      'Title\n'
      '${marked.split('\n')[1]}\n'
      'answer',
    );
    for (final (text, style) in _spans(tester)) {
      if (text == '**' || text == '~~' || text == '> ') {
        expect(style!.color, _dim, reason: text);
      }
    }
  });

  testWidgets('a quote of several lines shows its marker on the caret\'s line '
      'only, and a selection on every line it is on', (tester) async {
    const typed = '> one\n> two\n> three\n';
    final c = await _pump(tester, typed, caret: typed.indexOf('two'));
    expect(_seen(tester), 'one\n> two\nthree\n');

    c.selection = TextSelection(
      baseOffset: typed.indexOf('one'),
      extentOffset: typed.indexOf('two'),
    );
    await tester.pump();
    expect(_seen(tester), '> one\n> two\nthree\n');
  });

  testWidgets('a fence stays as it is; in a quote its `>` hides', (
    tester,
  ) async {
    const typed = '```go\nx **y**\n```\n> ```\n> a **b**\n> ```\nz';
    await _pump(tester, typed);
    expect(_seen(tester), '```go\nx **y**\n```\n```\na **b**\n```\nz');
  });

  testWidgets('a marker the file editor\'s reading would not hide stays', (
    tester,
  ) async {
    // Four stars are no emphasis to MdLive, and are to the box's styling.
    const typed = '****x****\n    **indented** stays read\n';
    await _pump(tester, typed);
    expect(_seen(tester), '****x****\n    indented stays read\n');
  });

  testWidgets('a box that does not hide them shows every marker', (
    tester,
  ) async {
    await _pump(tester, marked, controller: _controller(hides: false));
    expect(_seen(tester), marked);
  });

  testWidgets('a quote line with nothing but its marker keeps its bar, and '
      'the history\'s ↑ finds the first line', (tester) async {
    const typed = '> \nanswer';
    await _pump(tester, typed);
    expect(_seen(tester), '\nanswer');
    final painter =
        tester
                .widget<CustomPaint>(
                  find.descendant(
                    of: find.byType(QuoteBars),
                    matching: find.byWidgetPredicate(
                      (w) =>
                          w is CustomPaint &&
                          w.foregroundPainter is QuoteBarsPainter,
                    ),
                  ),
                )
                .foregroundPainter!
            as QuoteBarsPainter;
    final editable = _editable(tester);
    final line = editable.preferredLineHeight;
    expect(
      painter.bars().single.height,
      moreOrLessEquals(line - 2, epsilon: 3),
    );
    // The caret's row by offset, on a hidden line as on a shown one.
    final first = editable.getLocalRectForCaret(const TextPosition(offset: 0));
    final last = editable.getLocalRectForCaret(
      const TextPosition(offset: typed.length),
    );
    expect(last.top - first.top, moreOrLessEquals(line, epsilon: 1));
  });

  testWidgets('a quoted heading hides its # as well as its >', (tester) async {
    await _pump(tester, '> ## Second\nanswer');
    expect(_seen(tester), 'Second\nanswer');
  });

  testWidgets('lines keep their height when their markers hide', (
    tester,
  ) async {
    const typed = '> \n> **two**\n# h\nlast';
    final c = await _pump(tester, typed);
    List<double> tops() => [
      for (final line in ['> \n', '**two**', 'h\n', 'last'])
        _at(tester, typed.indexOf(line)).dy,
    ];
    final height = _editable(tester).size.height;
    final hidden = tops();
    QuoteBarsPainter painter() =>
        tester
                .widget<CustomPaint>(
                  find.descendant(
                    of: find.byType(QuoteBars),
                    matching: find.byWidgetPredicate(
                      (w) =>
                          w is CustomPaint &&
                          w.foregroundPainter is QuoteBarsPainter,
                    ),
                  ),
                )
                .foregroundPainter!
            as QuoteBarsPainter;
    final bar = painter().bars().single;

    c.selection = const TextSelection(
      baseOffset: 0,
      extentOffset: typed.length,
    );
    await tester.pump();
    expect(_editable(tester).size.height, height);
    expect(tops(), hidden);
    expect(painter().bars().single.top, moreOrLessEquals(bar.top));
    expect(painter().bars().single.bottom, moreOrLessEquals(bar.bottom));
  });

  testWidgets('a click before a quote\'s words goes to the words, and the '
      'first ⌫ takes the marker, which shows', (tester) async {
    const typed = 'top\n> quoted\nend';
    final c = await _pump(tester, typed);
    final words = typed.indexOf('quoted');

    // At the line's very left edge, where `>` stands unseen.
    final left = _editable(tester).localToGlobal(Offset.zero).dx;
    await _click(tester, Offset(left, _at(tester, 4).dy));
    expect(c.selection, TextSelection.collapsed(offset: words));
    await _rest(tester);
    expect(_seen(tester), typed);

    await _key(tester, LogicalKeyboardKey.backspace);
    expect(c.text, 'top\n>quoted\nend');
    expect(_seen(tester), 'top\n>quoted\nend');
  }, variant: _mac);

  testWidgets('↓ ↑ and → reach a quote at its words; ← goes back through the '
      'marker, shown; Home and End are the line\'s ends', (tester) async {
    const typed = 'top\n> quoted\nend';
    final words = typed.indexOf('quoted');
    final c = await _pump(tester, typed, caret: 0);

    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(c.selection.baseOffset, words);
    expect(_seen(tester), typed);

    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(c.selection.baseOffset, words - 1);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(c.selection.baseOffset, 3);
    expect(_seen(tester), 'top\nquoted\nend');

    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(c.selection.baseOffset, words);

    c.selection = const TextSelection.collapsed(offset: typed.length - 3);
    await tester.pump();
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(c.selection.baseOffset, words);

    await _key(tester, LogicalKeyboardKey.arrowLeft, meta: true);
    expect(c.selection.baseOffset, 4);
    await _key(tester, LogicalKeyboardKey.arrowRight, meta: true);
    expect(c.selection.baseOffset, typed.indexOf('\nend'));
  }, variant: _mac);

  testWidgets('a double-click takes the word seen, the markers showing only '
      'after it', (tester) async {
    const typed = '> hello brave world\nend';
    final c = await _pump(tester, typed);
    final at = _at(tester, typed.indexOf('brave') + 2);

    await _click(tester, at);
    await tester.pump(const Duration(milliseconds: 100));
    // Not yet: the second press must find the word where the first did.
    expect(_seen(tester), 'hello brave world\nend');
    await _click(tester, at);
    expect(c.selection.textInside(c.text), 'brave');
    await _rest(tester);
    expect(_seen(tester), typed);
    expect(c.selection.textInside(c.text), 'brave');
  }, variant: _mac);

  testWidgets('a drag selects from and to what it was over', (tester) async {
    const typed = '> hello brave world\nend';
    final c = await _pump(tester, typed);
    final from = _at(tester, typed.indexOf('hello'));
    final to = _at(tester, typed.indexOf(' world'));

    final drag = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await drag.moveTo(Offset((from.dx + to.dx) / 2, from.dy));
    await tester.pump();
    await drag.moveTo(to);
    await tester.pump();
    expect(_seen(tester), 'hello brave world\nend');
    await drag.up();
    await _rest(tester);
    expect(c.selection.textInside(c.text), 'hello brave');
    expect(_seen(tester), typed);
  }, variant: _mac);

  testWidgets('a key straight after a click shows the caret\'s line at once', (
    tester,
  ) async {
    const typed = '> quoted\nend';
    final c = await _pump(tester, typed);
    await _click(tester, _at(tester, 4));
    expect(_seen(tester), 'quoted\nend');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_seen(tester), typed);
    expect(c.text, typed);
  }, variant: _mac);

  testWidgets('copy, cut and undo take the typed text', (tester) async {
    String? clip;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clip = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final undo = UndoHistoryController();
    addTearDown(undo.dispose);
    final c = await _pump(tester, '', undo: undo);
    await tester.enterText(_field, marked);
    // Past the time undo takes to note a change.
    await tester.pump(const Duration(seconds: 1));

    await _key(tester, LogicalKeyboardKey.keyA, meta: true);
    await _key(tester, LogicalKeyboardKey.keyC, meta: true);
    expect(clip, marked);
    await _key(tester, LogicalKeyboardKey.keyX, meta: true);
    expect(c.text, '');
    await tester.pump(const Duration(seconds: 1));
    undo.undo();
    await tester.pump();
    expect(c.text, marked);
  }, variant: _mac);

  testWidgets('what an input method composes is on a shown line, underlined, '
      'and dictated words leave the others hidden', (tester) async {
    final c = await _pump(tester, '> one\n');
    await tester.showKeyboard(_field);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '> one\n**ni',
        selection: TextSelection.collapsed(offset: 10),
        composing: TextRange(start: 8, end: 10),
      ),
    );
    await tester.pump();
    expect(_seen(tester), 'one\n**ni');
    expect(
      _spans(tester).singleWhere((s) => s.$1 == 'ni').$2!.decoration,
      TextDecoration.underline,
    );

    // As Dictation puts words in: the value set, the caret after them.
    c.value = const TextEditingValue(
      text: '> one\nsaid aloud',
      selection: TextSelection.collapsed(offset: 16),
    );
    await tester.pump();
    expect(_seen(tester), 'one\nsaid aloud');
  }, variant: _mac);

  /// The line and column the selection's extent is at, as typed.
  String column(MarkdownEditingController c) {
    final lines = c.text.substring(0, c.selection.extentOffset).split('\n');
    return '${lines.length - 1}:${lines.last.length}';
  }

  testWidgets('↑ ↓ and ⇧↓ keep their column over lines that show their markers '
      'as the caret gets there', (tester) async {
    final typed = [for (var i = 0; i < 5; i++) '> abcdefghijklmnop'].join('\n');
    final c = await _pump(tester, typed, caret: 6);

    final seen = <String>[];
    for (var i = 0; i < 4; i++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
      seen.add(column(c));
    }
    for (var i = 0; i < 4; i++) {
      await _key(tester, LogicalKeyboardKey.arrowUp);
      seen.add(column(c));
    }
    expect(seen, ['1:6', '2:6', '3:6', '4:6', '3:6', '2:6', '1:6', '0:6']);

    seen.clear();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    for (var i = 0; i < 4; i++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
      seen.add(column(c));
    }
    for (var i = 0; i < 2; i++) {
      await _key(tester, LogicalKeyboardKey.arrowUp);
      seen.add(column(c));
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(seen, ['1:6', '2:6', '3:6', '4:6', '3:6', '2:6']);
    expect(c.selection.baseOffset, 6);
  }, variant: _mac);

  testWidgets('the column set out from outlasts a short line, and a move or a '
      'click of another kind sets a new one', (tester) async {
    const long = 'abcdefghijklmnop';
    const typed = '$long\n> ab\n**cd**\n$long\n$long';
    final c = await _pump(tester, typed, caret: 10);

    final seen = <String>[];
    Future<void> press(LogicalKeyboardKey key, int times) async {
      for (var i = 0; i < times; i++) {
        await _key(tester, key);
        seen.add(column(c));
      }
    }

    await press(LogicalKeyboardKey.arrowDown, 4);
    expect(seen, ['1:4', '2:6', '3:10', '4:10']);
    seen.clear();
    await press(LogicalKeyboardKey.arrowUp, 4);
    expect(seen, ['3:10', '2:6', '1:4', '0:10']);
    // ↓ past the last line goes to its end, and ↑ comes back to the column.
    seen.clear();
    await press(LogicalKeyboardKey.arrowDown, 5);
    await press(LogicalKeyboardKey.arrowUp, 1);
    expect(seen.sublist(3), ['4:10', '4:16', '3:10']);

    seen.clear();
    await press(LogicalKeyboardKey.arrowLeft, 1);
    await press(LogicalKeyboardKey.arrowDown, 1);
    expect(seen, ['3:9', '4:9']);
  }, variant: _mac);

  testWidgets('↑ from below comes to the last row of a line as it will wrap, '
      'and goes up its rows', (tester) async {
    final url = 'https://x.dev/${'a' * 120}';
    final typed = 'see [docs]($url) z\nend of it';
    final c = await _pump(tester, typed, caret: typed.length - 7);
    final editable = _editable(tester);
    double top(int offset) =>
        editable.getLocalRectForCaret(TextPosition(offset: offset)).top;
    // Hidden, the first line is one row.
    expect(top(typed.indexOf(' z')), top(0));

    await _key(tester, LogicalKeyboardKey.arrowUp);
    final z = typed.indexOf(' z');
    expect(top(z), greaterThan(top(0)));
    expect(top(c.selection.baseOffset), top(z));
    final row = editable.preferredLineHeight;
    final last = top(z);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(top(c.selection.baseOffset), moreOrLessEquals(last - row));
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(top(c.selection.baseOffset), moreOrLessEquals(last));
  }, variant: _mac);

  /// Where the moving end of the selection is after each of [keys], typed
  /// into [typed] from [caret] in a box [width] wide: `u` `d` are ↑ ↓, `p`
  /// `n` Page Up and Page Down, each in capitals with ⇧, and `e` is ⌘→, the
  /// end of the caret's row.
  Future<List<int>> walk(
    WidgetTester tester,
    String typed,
    String keys, {
    required bool hides,
    int caret = 0,
    double width = 300,
    int? maxLines,
  }) async {
    await tester.pumpWidget(const SizedBox());
    final c = await _pump(
      tester,
      typed,
      caret: caret,
      controller: _controller(hides: hides),
      width: width,
      maxLines: maxLines,
    );
    final seen = <int>[];
    for (final key in keys.split('')) {
      final shift = key != key.toLowerCase();
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await _key(tester, switch (key.toLowerCase()) {
        'u' => LogicalKeyboardKey.arrowUp,
        'd' => LogicalKeyboardKey.arrowDown,
        'p' => LogicalKeyboardKey.pageUp,
        'n' => LogicalKeyboardKey.pageDown,
        _ => LogicalKeyboardKey.arrowRight,
      }, meta: key == 'e');
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      seen.add(c.selection.extentOffset);
    }
    return seen;
  }

  const para =
      'one two three four five six seven eight nine ten eleven twelve '
      'thirteen fourteen fifteen sixteen seventeen eighteen';

  testWidgets('↑ ↓ and ⇧↑ ⇧↓ go row by row through lines that wrap, as in a '
      'field that hides nothing', (tester) async {
    // The `**b**` is a marker to hide, without which the field's own move is
    // left in charge.
    const plain = '$para\n**b**';
    const quote = '> $para\nend';
    const quotes = '> $para\n> $para\nend';
    for (final (typed, caret, keys) in [
      (para, 0, 'DDDDDD'),
      (plain, 0, 'DDDDDD'),
      (plain, 0, 'DDDUUU'),
      (plain, 0, 'DDddduu'),
      (plain, para.length, 'UUUUUU'),
      (plain, 30, 'eDDDDD'),
      (plain, 60, 'eUUUUU'),
      (plain, 30, 'edddd'),
      (plain, 100, 'euuuu'),
      (quote, 0, 'DDDDDD'),
      (quote, 0, 'DDDUUU'),
      (quote, 0, 'DDddd'),
      (quote, 30, 'eDDDDD'),
      (quote, 80, 'eUUUUU'),
      (quotes, 0, 'DDDDDDDDDDDDUUUUUUUUUUUU'),
      // A space that ends a line, and a quote with no words yet.
      ('abcdefgh\nab \n**c**', 12, 'uudd'),
      ('**abcdefgh** ij\n> \nx', 18, 'uDDUU'),
      // Empty lines are rows too.
      ('ab\n\n**c**\nab\n', 1, 'dddduuuu'),
      ('ab\n\n**c**\nab\n', 1, 'DDDDUUUU'),
    ]) {
      expect(
        await walk(tester, typed, keys, caret: caret, hides: true),
        await walk(tester, typed, keys, caret: caret, hides: false),
        reason: '$keys from $caret of "$typed"',
      );
    }
    // And they do get somewhere.
    final down = await walk(tester, plain, 'DDDDD', hides: true);
    expect(down.toSet(), hasLength(5));
  }, variant: _mac);

  testWidgets(
    'Page Up and Page Down keep the column over lines that hide markers',
    (tester) async {
      // A row each but for `para`, and the same markers at the same place.
      final typed = [
        for (var i = 10; i < 40; i++) '> **$i** quote line',
        para,
        for (var i = 40; i < 46; i++) '> **$i** quote line',
      ].join('\n');
      int column(int at) => at - typed.lastIndexOf('\n', at - 1) - 1;
      // With ⇧, the one way a Mac moves the caret by a page.
      final keys = defaultTargetPlatform == TargetPlatform.macOS
          ? 'NNNNNNPPPPPP'
          : 'nnnnnnppppppNNPP';
      final seen = await walk(
        tester,
        typed,
        keys,
        caret: 12,
        maxLines: 8,
        hides: true,
      );
      for (final at in seen) {
        final line = typed.substring(typed.lastIndexOf('\n', at - 1) + 1);
        if (line.startsWith('>')) expect(column(at), 12, reason: '$seen');
      }
      // A page at a time, and back to where it set out from.
      final row = '> **10** quote line\n'.length;
      expect(seen.first - 12, inInclusiveRange(7 * row, 9 * row));
      expect(seen.last, 12);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );

  testWidgets('a click beside a hidden marker or a link puts the caret at the '
      'marker\'s nearer end, never inside it or the address', (tester) async {
    const typed =
        'see [docs](https://x.dev/a) a **bold** b _it_ c `code` d\nend';
    // What is hidden, from and to.
    final hidden = [
      for (final marker in [
        '[',
        '](https://x.dev/a)',
        '**',
        '** b',
        '_it',
        '_ c',
        '`code',
        '` d',
      ])
        (
          typed.indexOf(marker),
          typed.indexOf(marker) +
              (marker.startsWith(']')
                  ? marker.length
                  : marker
                        .split(' ')[0]
                        .replaceAll(RegExp('[a-z]'), '')
                        .length),
        ),
    ];
    final c = await _pump(tester, typed);
    for (final word in ['docs', 'bold', 'it', 'code']) {
      for (final edge in [0, word.length]) {
        for (final dx in [-2.0, 2.0]) {
          c.selection = const TextSelection.collapsed(offset: typed.length);
          await tester.pump();
          await _click(
            tester,
            _at(tester, typed.indexOf(word) + edge) + Offset(dx, 0),
          );
          final at = c.selection.baseOffset;
          for (final (from, to) in hidden) {
            expect(
              at > from && at < to,
              isFalse,
              reason: '$word+$edge $dx: $at is inside $from..$to',
            );
          }
          await _rest(tester);
        }
      }
    }

    // Put inside one by an input method, or by a move from another line.
    for (final (from, to) in hidden) {
      for (var inside = from + 1; inside < to; inside++) {
        c.selection = const TextSelection.collapsed(offset: typed.length);
        c.selection = TextSelection.collapsed(offset: inside);
        expect(
          c.selection.baseOffset,
          inside - from <= to - inside ? from : to,
          reason: 'put at $inside of $from..$to',
        );
      }
    }
    await tester.pump();

    // Right of the link's words, typing goes on in its words.
    c.selection = const TextSelection.collapsed(offset: typed.length);
    await tester.pump();
    await _click(
      tester,
      _at(tester, typed.indexOf('docs') + 4) + const Offset(2, 0),
    );
    expect(
      c.selection.baseOffset,
      anyOf(typed.indexOf(']('), typed.indexOf(' a **')),
    );
    await _rest(tester);
  }, variant: _mac);

  testWidgets('a caret the shown markers push out of the box is brought into '
      'view as the hold ends, one scrolled away is left', (tester) async {
    final url = 'https://e.dev/${'ab/' * 120}';
    final typed = 'l0\nl1\nl2\nl3\n[x]($url) tail${'\nend' * 12}';
    final c = await _pump(tester, typed, caret: 0, maxLines: 6);
    final editable = _editable(tester);
    Rect caret() => editable.getLocalRectForCaret(c.selection.extent);

    ScrollPosition scroll() => tester
        .state<ScrollableState>(
          find.descendant(of: _field, matching: find.byType(Scrollable)),
        )
        .position;
    Future<void> clickTail() async {
      c.selection = const TextSelection.collapsed(offset: 0);
      await tester.pumpAndSettle();
      scroll().jumpTo(0);
      await tester.pump();
      await _click(tester, _at(tester, typed.indexOf('tail') + 2));
      expect(c.selection.baseOffset, typed.indexOf('tail') + 2);
    }

    await clickTail();
    await _rest(tester);
    await tester.pumpAndSettle();
    expect(caret().top, greaterThanOrEqualTo(-1));
    expect(caret().bottom, lessThanOrEqualTo(editable.size.height + 1));

    // Scrolled away by the wheel before the hold ends.
    await clickTail();
    // Past the field's own scroll to the click.
    await tester.pump(const Duration(milliseconds: 150));
    scroll().jumpTo(scroll().maxScrollExtent);
    await tester.pump();
    final at = scroll().pixels;
    expect(caret().bottom, lessThan(0));
    await _rest(tester);
    await tester.pumpAndSettle();
    expect(scroll().pixels, greaterThanOrEqualTo(at));
  }, variant: _mac);

  testWidgets('a hidden marker inside a word breaks no line there, one beside '
      'a space still does', (tester) async {
    // Every character of the test's font is 14 wide: 30 to a row.
    const typed =
        'aaaaaaaaaaaaaaaaaaaaaaa foo**bar**baz\n'
        'aaaaaaaaaaaaaaaaaaaaaaaaaa **bold**\n'
        'aaaaaaaaaaaaaaaaaaaaaaaaaa **bar**, x\n'
        'end';
    await _pump(tester, typed, width: 30 * 14 + 3);
    final editable = _editable(tester);
    double top(String word) => editable
        .getLocalRectForCaret(TextPosition(offset: typed.indexOf(word) + 1))
        .top;

    expect(top('bar'), top('foo'));
    expect(top('baz'), top('foo'));
    expect(top('foo'), greaterThan(top('aaa')));
    // The space before it is still a place to wrap, the comma after none.
    expect(top('bold'), greaterThan(top('aaaaaaaaaaaaaaaaaaaaaaaaaa **bold')));
    expect(top('bar**,'), top(', x'));
    expect(
      _seen(tester),
      'aaaaaaaaaaaaaaaaaaaaaaa foobarbaz\n'
      'aaaaaaaaaaaaaaaaaaaaaaaaaa bold\n'
      'aaaaaaaaaaaaaaaaaaaaaaaaaa bar, x\n'
      'end',
    );
  });

  testWidgets(
    'a hidden marker takes no room in a font that spaces its letters',
    (tester) async {
      Future<double> at(
        String typed,
        String word, {
        required bool hides,
      }) async {
        final c = _controller(hides: hides);
        await _pump(tester, typed, controller: c, tracking: 2);
        final x = _editable(tester)
            .getLocalRectForCaret(TextPosition(offset: typed.indexOf(word)))
            .left;
        await tester.pumpWidget(const SizedBox());
        return x;
      }

      expect(
        await at('[a](https://x.dev/a) z\nend', ' z', hides: true),
        // Half a letter's spacing is Skia's, at the run's end.
        moreOrLessEquals(
          await at('a z\nend', ' z', hides: false),
          epsilon: 1.5,
        ),
      );
    },
  );

  testWidgets('a screen reader is given the words as typed, no character they '
      'did not type', (tester) async {
    final handle = tester.ensureSemantics();
    const typed = '> **one** a*b*c [d](https://x.dev/a)\nend';
    await _pump(tester, typed);
    expect(_seen(tester), 'one abc d\nend');
    expect(tester.getSemantics(_field).value, typed);
    handle.dispose();
  });

  testWidgets('⌘↑ in a message that starts with a quote goes before its >, '
      '⇧⌘↑ selects from there', (tester) async {
    const typed = '> quoted\nend';
    final c = await _pump(tester, typed);
    expect(_seen(tester), 'quoted\nend');

    await _key(tester, LogicalKeyboardKey.arrowUp, meta: true);
    expect(c.selection, const TextSelection.collapsed(offset: 0));
    expect(_seen(tester), typed);

    await _key(tester, LogicalKeyboardKey.arrowDown, meta: true);
    expect(c.selection.baseOffset, typed.length);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await _key(tester, LogicalKeyboardKey.arrowUp, meta: true);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(c.selection.textInside(c.text), typed);
  }, variant: _mac);

  testWidgets('a controller disposed while the pointer is down starts no timer '
      'at the release', (tester) async {
    final c = MarkdownEditingController(
      mono: 'Mono',
      dim: _dim,
      accent: _dim,
      panel: _dim,
      hidesMarkers: true,
    );
    await _pump(tester, '> a\nend', controller: c);
    final press = await tester.startGesture(
      _at(tester, 5),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await press.up();
    // A timer left running fails the test as it ends.
  });

  test('a long message dense with markers looks at each hidden range about '
      'once to be drawn', () {
    final typed = '${'**a** _b_ ' * 100}\n' * 20;
    final c = _controller();
    c.value = TextEditingValue(
      text: typed,
      selection: TextSelection.collapsed(offset: typed.length),
    );
    c.buildTextSpan(context: _Context(), withComposing: false);
    // Each `**a** _b_ ` has four markers and four ranges to hide.
    const markers = 20 * 100 * 4;
    const ranges = 20 * 100 * 4;
    expect(c.rangesLooked, inInclusiveRange(ranges, 2 * (markers + ranges)));
  });
}

class _Context extends Fake implements BuildContext {}
