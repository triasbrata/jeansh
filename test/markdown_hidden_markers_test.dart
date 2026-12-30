/// The message box's markers away from the caret (#1290): hidden by drawing
/// alone, the typed text and every offset in it unchanged.
library;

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
          child: QuoteBars(
            controller: c,
            color: _dim,
            child: TextField(
              controller: c,
              undoController: undo,
              maxLines: null,
              autofocus: true,
              style: const TextStyle(fontSize: 14, height: 1.3),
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
}
