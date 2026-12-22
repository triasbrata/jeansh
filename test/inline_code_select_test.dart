import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/chat_page.dart';

/// What every conversation entry that draws Markdown is selected and copied
/// with: Agent mode and Chat mode both go through [drawAgentEntry].
const _reply =
    'Before `code span` after and [a link](https://example.test/x) end.\n\n'
    'Second line with `other_code` here.\n\n'
    '```dart\nfinal x = 1;\nvar y = 2;\n```\n';

String? _copied;
final _taps = <String>[];

Future<void> _pump(WidgetTester tester, {bool mine = false}) async {
  _copied = null;
  _taps.clear();
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        _copied = (call.arguments as Map)['text'] as String?;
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
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600,
            child: drawAgentEntry(
              ChatSaid(_reply, mine: mine),
              onTapLink: (text, href, title) => _taps.add('$href'),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Where [word] sits on screen, left edge plus an inset and its middle.
Offset _at(WidgetTester tester, String word, {bool end = false}) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find
        .byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains(word),
        )
        .first,
  );
  final at = paragraph.text.toPlainText().indexOf(word);
  final box = paragraph
      .getBoxesForSelection(
        TextSelection(baseOffset: at, extentOffset: at + word.length),
      )
      .first
      .toRect();
  return paragraph.localToGlobal(
    Offset(end ? box.right - 1 : box.left + 1, box.center.dy),
  );
}

/// A mouse drag as a hand makes it: a press, a pause, then several moves.
Future<void> _drag(WidgetTester tester, Offset from, Offset to) async {
  final gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump(const Duration(milliseconds: 100));
  for (var i = 1; i <= 5; i++) {
    await gesture.moveTo(Offset.lerp(from, to, i / 5)!);
    await tester.pump(const Duration(milliseconds: 20));
  }
  await gesture.up();
  await tester.pump();
}

Future<void> _copyChord(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pump();
}

void main() {
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

  testWidgets('an answer is one selection area, not two nested: the inner took '
      'the click and the outer, with nothing in it, the copy chord', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.byType(SelectableRegion), findsOneWidget);
  }, variant: mac);

  testWidgets('a drag that starts inside inline code copies just that, with '
      'the chord', (tester) async {
    await _pump(tester);
    await _drag(
      tester,
      _at(tester, 'code span'),
      _at(tester, 'code span', end: true),
    );
    await _copyChord(tester);
    expect(_copied, 'code span');
  }, variant: mac);

  testWidgets('a selection from plain text through code to plain text copies '
      'the exact text: no backticks, the spaces kept', (tester) async {
    await _pump(tester);
    await _drag(tester, _at(tester, 'Before'), _at(tester, 'after', end: true));
    await _copyChord(tester);
    expect(_copied, 'Before code span after');
    expect(_copied, isNot(contains('`')));
  }, variant: mac);

  testWidgets('a selection from inside code to plain text after it copies '
      'from the code', (tester) async {
    await _pump(tester);
    await _drag(tester, _at(tester, 'span'), _at(tester, 'after', end: true));
    await _copyChord(tester);
    expect(_copied, 'span after');
  }, variant: mac);

  testWidgets('a double-click on a word of inline code selects that word and '
      'copies it', (tester) async {
    await _pump(tester);
    final at = _at(tester, 'other_code') + const Offset(10, 0);
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await _copyChord(tester);
    expect(_copied, 'other_code');
  }, variant: mac);

  testWidgets('a fenced block keeps its Copy button and can also be selected '
      'with the mouse', (tester) async {
    await _pump(tester);
    expect(find.byTooltip('Copy code'), findsOneWidget);
    await tester.tap(find.byTooltip('Copy code'));
    await tester.pump();
    expect(_copied, 'final x = 1;\nvar y = 2;');
    _copied = null;
    await _drag(
      tester,
      _at(tester, 'final x'),
      _at(tester, 'final x', end: true),
    );
    await _copyChord(tester);
    expect(_copied, 'final x');
  }, variant: mac);

  testWidgets('a tap on a link still opens it, and a selection started beside '
      'it does not', (tester) async {
    await _pump(tester);
    await tester.tapAt(_at(tester, 'a link') + const Offset(8, 0));
    await tester.pump(const Duration(milliseconds: 400));
    expect(_taps, ['https://example.test/x']);
  }, variant: mac);

  testWidgets('a plain click on inline code selects nothing, and the chord '
      'then copies nothing', (tester) async {
    await _pump(tester);
    await tester.tapAt(
      _at(tester, 'code span') + const Offset(8, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 400));
    await _copyChord(tester);
    expect(_copied, isNull);
    expect(_taps, isEmpty);
    final paragraph = tester.renderObject<RenderParagraph>(
      find
          .byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().contains('code span'),
          )
          .first,
    );
    expect(
      paragraph.selections.every((s) => s.isCollapsed),
      isTrue,
      reason: 'a click leaves no highlighted text',
    );
  }, variant: mac);

  testWidgets('the user\'s own message is selected the same way: a drag inside '
      'its inline code copies it', (tester) async {
    await _pump(tester, mine: true);
    expect(find.byType(SelectableRegion), findsOneWidget);
    await _drag(
      tester,
      _at(tester, 'code span'),
      _at(tester, 'code span', end: true),
    );
    await _copyChord(tester);
    expect(_copied, 'code span');
  }, variant: mac);

  testWidgets('on a phone a long press on inline code selects its word and the '
      'toolbar copies it', (tester) async {
    await _pump(tester);
    final at = _at(tester, 'other_code') + const Offset(10, 0);
    final press = await tester.startGesture(at);
    for (var i = 0; i < 7; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await press.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Copy'), findsOneWidget);
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(_copied, 'other_code');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
