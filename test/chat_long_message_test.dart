import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/chat_page.dart';
import 'package:sshbox/src/ui/tui.dart';

/// [length] characters of lines, then one that says where the message ends.
String _long(int length) {
  const line = 'The **limit** is not read here.\n';
  final body = (line * (length ~/ line.length + 1)).substring(0, length);
  return '$body\nthe very end';
}

Future<void> _show(WidgetTester tester, ChatSaid said) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(800, 600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(
        body: ListView(
          children: [drawAgentEntry(said, onTapLink: (_, _, _) {})],
        ),
      ),
    ),
  );
}

Finder get _showAll => find.byKey(const ValueKey('show-all'));

void main() {
  for (final mine in [false, true]) {
    testWidgets(
      'a very long ${mine ? 'message' : 'answer'} is plain text, its start '
      'shown and the rest at a tap',
      (tester) async {
        final text = _long(markdownLimit);
        await _show(tester, ChatSaid(text, mine: mine));
        expect(find.byType(MarkdownBody), findsNothing);
        // As it was written, not read as Markdown.
        expect(find.textContaining('**limit**'), findsOneWidget);
        expect(find.textContaining('the very end'), findsNothing);
        expect(
          find.text('Show all (${text.length} characters)'),
          findsOneWidget,
        );

        await tester.ensureVisible(_showAll);
        await tester.pump();
        await tester.tap(_showAll);
        await tester.pump();
        expect(_showAll, findsNothing);
        expect(
          find.textContaining('the very end', skipOffstage: false),
          findsOneWidget,
        );
      },
    );
  }

  testWidgets('shown whole, it stays so when it is scrolled away and back', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: ListView.builder(
            controller: scroll,
            itemCount: 200,
            itemBuilder: (_, i) => i == 0
                ? drawAgentEntry(
                    ChatSaid(_long(markdownLimit), mine: false),
                    onTapLink: (_, _, _) {},
                  )
                : const SizedBox(height: 100, child: Text('row')),
          ),
        ),
      ),
    );
    await tester.ensureVisible(_showAll);
    await tester.pump();
    await tester.tap(_showAll);
    await tester.pump();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(_showAll, findsNothing);
  });

  testWidgets('one of the limit’s length is still Markdown', (tester) async {
    final text = _long(markdownLimit).substring(0, markdownLimit);
    await _show(tester, ChatSaid(text, mine: false));
    expect(find.byType(MarkdownBody), findsOneWidget);
    expect(_showAll, findsNothing);
  });

  // Read as Markdown, the first of these takes many seconds: the parser reads
  // a run of letters again from each of them.
  for (final (what, text) in [
    ('letters', 'a' * 20000),
    ('minified JSON', '[${'{"id":1},' * 2000}{}]'),
    ('base64 after a line of prose', 'The key:\n${'QUJD+REVG/' * 2000}'),
  ]) {
    testWidgets('a run of $what with no space is plain text, drawn at once', (
      tester,
    ) async {
      final watch = Stopwatch()..start();
      await _show(tester, ChatSaid(text, mine: false));
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(find.byType(MarkdownBody), findsNothing);
      expect(_showAll, findsOneWidget);
    });
  }

  for (final (what, text) in [
    ('the limit’s length', 'see\t${'a' * markdownRunLimit}\r\nand on'),
    ('words', 'one two\n' * 1000),
    ('a code block', 'Run:\n```sh\n${'a' * 3000}\n```\ndone'),
    ('a code block still open', '~~~~\n```\n${'a' * 3000}'),
  ]) {
    testWidgets('a run of $what is still Markdown', (tester) async {
      await _show(tester, ChatSaid(text, mine: false));
      expect(find.byType(MarkdownBody), findsOneWidget);
      expect(_showAll, findsNothing);
    });
  }

  test('a long run after a code block, or after a line that only looks like '
      'a fence, is found', () {
    final run = 'a' * (markdownRunLimit + 1);
    expect(drawnPlain(run), isTrue);
    expect(drawnPlain('```\ncode\n```\n$run'), isTrue);
    // A backtick in the info makes it no fence, and a shorter or another mark
    // does not close one.
    expect(drawnPlain('``` a`b\n$run'), isTrue);
    expect(drawnPlain('````\n```\n~~~~\n$run'), isFalse);
    expect(drawnPlain('````\n````\n$run'), isTrue);
  });

  for (final (what, text) in [
    ('its lines', _long(markdownLimit)),
    // A blank line at a cut, and a line longer than a piece.
    (
      'a long line',
      'start\n\n${'a' * 3999}😀${'b' * markdownLimit}\nthe very end',
    ),
  ]) {
    testWidgets('copied whole, $what kept as written', (tester) async {
      final copied = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      // The bubble holds a selection area of its own.
      await _show(tester, ChatSaid(text, mine: true));
      await tester.ensureVisible(_showAll);
      await tester.pump();
      await tester.tap(_showAll);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.textContaining('the very end'));
      await tester.pump();
      // At its top: the last piece can be taller than the view.
      await tester.tapAt(
        tester.getTopLeft(find.textContaining('the very end')) +
            const Offset(4, 4),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(copied, [text]);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  }
}
