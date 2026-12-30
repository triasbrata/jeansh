import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/chat_page.dart' show drawAgentEntry;
import 'package:sshbox/src/ui/markdown_input.dart' show quoteRuns;
import 'package:sshbox/src/ui/terminal_schemes.dart';
import 'package:sshbox/src/ui/tui.dart';

/// The user's own bubble shows what the message box showed (#1153): a quote
/// ends at the first line without its `>`, and each typed line break is one.
/// Each example: what was typed, the bubble's lines, and those in its quote.
const _examples = <String, (String, List<String>, List<String>)>{
  'a question under a quote': (
    '> The label still says "blocked".\nwhy is it blocked?',
    ['The label still says "blocked".', 'why is it blocked?'],
    ['The label still says "blocked".'],
  ),
  'a quote of two lines': ('> one\n> two', ['one', 'two'], ['one', 'two']),
  'a quote, a blank line, text': (
    '> quoted\n\nafter',
    ['quoted', 'after'],
    ['quoted'],
  ),
  'text, then a quote': ('before\n> quoted', ['before', 'quoted'], ['quoted']),
  'two quotes with text between': (
    '> first\nmiddle\n> second\nlast',
    ['first', 'middle', 'second', 'last'],
    ['first', 'second'],
  ),
  'a nested quote': (
    '> outer\n> > inner\n> outer again\nmine',
    ['outer', 'inner', 'outer again', 'mine'],
    ['outer', 'inner', 'outer again'],
  ),
  'a > inside a fence is code': (
    '```\n> code\n```\n> real\nmine',
    ['> code', 'real', 'mine'],
    ['real'],
  ),
  'a list with a continuation line': (
    '- item\n  goes on\n> quoted\nmine',
    ['•', 'item', 'goes on', 'quoted', 'mine'],
    ['quoted'],
  ),
  'what GitHub reads as an alert is a quote': (
    '> [!NOTE]\nmine',
    ['[!NOTE]', 'mine'],
    ['[!NOTE]'],
  ),
  'a plain message of three lines': (
    'one\ntwo  \nthree',
    ['one', 'two', 'three'],
    [],
  ),
};

Future<void> _pump(
  WidgetTester tester,
  String text, {
  bool mine = true,
  Delivery? delivery,
}) => tester.pumpWidget(
  MaterialApp(
    theme: jeanshTheme(terminalSchemes.first.palette(Brightness.dark)),
    home: Scaffold(
      body: SingleChildScrollView(
        child: drawAgentEntry(
          ChatSaid(text, mine: mine)..delivery = delivery,
          onTapLink: (_, _, _) {},
        ),
      ),
    ),
  ),
);

/// The quotes on screen, the outer ones before those inside them.
final _quotes = find.byWidgetPredicate((w) {
  if (w is! DecoratedBox) return false;
  final decoration = w.decoration;
  if (decoration is! BoxDecoration) return false;
  final border = decoration.border;
  return border is Border && border.left.width == 3 && border.top.width == 0;
});

/// The lines of the Markdown under [root], as drawn.
List<String> _lines(WidgetTester tester, Finder root) => [
  for (final text in tester.widgetList<Text>(
    find.descendant(of: root, matching: find.byType(Text)),
  ))
    for (final line in (text.data ?? text.textSpan!.toPlainText()).split('\n'))
      // Not the code block's copy button.
      if (line.trim().isNotEmpty && line != '⎘') line.trim(),
];

/// The lines the message box marks as a quote, without their `>`.
List<String> _boxQuote(String typed) => [
  for (final (start, end) in quoteRuns(typed))
    for (final line in typed.substring(start, end).split('\n'))
      line.replaceFirst(RegExp(r'^(?: {0,3}> ?)+'), ''),
];

void main() {
  for (final MapEntry(key: name, value: (typed, lines, quoted))
      in _examples.entries) {
    testWidgets('$name: the bubble quotes what the box quoted', (tester) async {
      await _pump(tester, typed);

      expect(_lines(tester, find.byType(TuiChatBubble)), lines);
      final inQuote = [
        for (var i = 0; i < _quotes.evaluate().length; i++)
          // A nested quote's lines are already its outer quote's.
          if (find
              .ancestor(of: _quotes.at(i), matching: _quotes)
              .evaluate()
              .isEmpty)
            ..._lines(tester, _quotes.at(i)),
      ];
      expect(inQuote, quoted);
      expect(_boxQuote(typed), quoted);
    });
  }

  testWidgets('a line with fewer > ends the inner quote alone', (tester) async {
    await _pump(tester, '> > inner\n> outer');

    expect(_quotes, findsNWidgets(2));
    expect(_lines(tester, _quotes.at(0)), ['inner', 'outer']);
    expect(_lines(tester, _quotes.at(1)), ['inner']);
  });

  testWidgets('a message still queued is drawn the same', (tester) async {
    await _pump(tester, '> quoted\nmine', delivery: Delivery.queued);

    expect(_lines(tester, _quotes), ['quoted']);
    expect(find.text('mine'), findsOneWidget);
  });

  testWidgets('a reply of Claude keeps Markdown\'s rules', (tester) async {
    await _pump(tester, '> quoted\nunder it\n\none\ntwo', mine: false);

    expect(find.text('quoted under it'), findsOneWidget);
    expect(find.text('one two'), findsOneWidget);
  });
}
