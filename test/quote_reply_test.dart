import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/agent/quote_reply.dart';
import 'package:sshbox/src/ui/selection_separators.dart';
import 'package:sshbox/src/ui/termul/tui_chat.dart';

void main() {
  const source =
      '## Plan\n\nThe **rate limit** lives in `limiter.go`; see '
      '[the docs](https://example.com) for more.\n\n'
      '- first item\n- second *item*\n\n'
      '1. one\n2. two\n\n'
      '```go\nctx := r.Context()\n\ndefer cancel()\n```\n\n'
      '| name | note |\n|---|---|\n| alpha | first |\n| beta | second |\n';

  test('a selection keeps its markers', () {
    String? of(String selected, {double near = 0}) =>
        quoteOf(source, selected, near: near);
    expect(of('Plan'), '## Plan');
    expect(
      of('rate limit lives in limiter.go'),
      '**rate limit** lives in `limiter.go`',
    );
    // Cut through a span: it is opened and closed again.
    expect(of('limit lives in limit'), '**limit** lives in `limit`');
    expect(of('the docs for'), '[the docs](https://example.com) for');
    // A list's bullet and number are drawn, and copied with the words.
    expect(of('• first item\n• second item'), '- first item\n- second *item*');
    expect(of('1. one\n2. two'), '1. one\n2. two');
    // Stopping a drag mid-marker (just `.` of `1.`) still quotes the item.
    expect(of('.\tone'), '1. one');
    expect(of('nowhere in it'), isNull);
  });

  test('code keeps its fence and language', () {
    expect(
      quoteOf(source, 'ctx := r.Context()\n\ndefer cancel()'),
      '```go\nctx := r.Context()\n\ndefer cancel()\n```',
    );
    expect(quoteOf(source, 'cancel()'), '```go\ncancel()\n```');
    expect(quoteOf(source, 'two\nctx :='), '2. two\n\n```go\nctx :=\n```');
  });

  test('a table gives a cell as words and rows under their head', () {
    expect(quoteOf(source, 'alpha'), 'alpha');
    expect(
      quoteOf(source, 'beta\tsecond'),
      '| name | note |\n|---|---|\n| beta | second |',
    );
    expect(quoteOf(source, 'name\tnote'), '| name | note |\n|---|---|');
  });

  test('a quote in the reply stays one', () {
    expect(
      quoteOf('> said **this**\n> and that', 'said this\nand that'),
      '> said **this**\n> and that',
    );
  });

  test('words said twice are told apart by where they were picked', () {
    const twice = 'run it\n\nthen `run` it';
    expect(quoteOf(twice, 'run it'), 'run it');
    expect(quoteOf(twice, 'run it', near: 0.7), '`run` it');
  });

  test('quote lines, and where they go in the box', () {
    expect(quoteLines('a\n\nb'), '> a\n>\n> b');
    expect(withQuote('', '> a'), '> a\n\n');
    expect(withQuote('> a\n\nwell\n', '> b'), '> a\n\nwell\n\n> b\n\n');
  });

  group('QuoteTarget with Markdown lists', () {
    const orderedMarkdown =
        '## Plan\n\n'
        '1. **Heading:** body text of the first item here.\n'
        '2. **Second:** another item on the next line.\n';

    const bulletMarkdown =
        '## Notes\n\n'
        '- **First:** bullet item body text here.\n'
        '- **Second:** another bullet item.\n';

    final quoteButton = find.byKey(const ValueKey('quote-button'));

    Future<List<(String, double)>> pumpAnswer(
      WidgetTester tester,
      String data,
    ) async {
      final quoted = <(String, double)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(40),
              child: TuiChatAnswer(
                child: QuoteTarget(
                  onQuote: (selected, near) => quoted.add((selected, near)),
                  child: SeparatedSelection(child: MarkdownBody(data: data)),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return quoted;
    }

    testWidgets(
      'dragging right-to-left across a numbered list item onto 1. keeps Quote '
      'visible and quotes cleanly',
      (tester) async {
        final quoted = await pumpAnswer(tester, orderedMarkdown);
        final marker = tester.getRect(find.text('1.', findRichText: true));
        final item = tester.getRect(
          find.textContaining('body text', findRichText: true),
        );

        final drag = await tester.startGesture(
          Offset(item.right - 2, item.center.dy),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        // Inside item body.
        await drag.moveTo(Offset(item.left + 2, item.center.dy));
        await tester.pumpAndSettle();
        expect(quoteButton, findsOneWidget);

        // Onto the `.` of `1.` (partial marker).
        await drag.moveTo(Offset(marker.right - 2, item.center.dy));
        await tester.pumpAndSettle();
        expect(quoteButton, findsOneWidget);

        // Across the full `1.` marker.
        await drag.moveTo(Offset(marker.left + 2, item.center.dy));
        await tester.pumpAndSettle();
        expect(quoteButton, findsOneWidget);

        await drag.up();
        await tester.pumpAndSettle();
        expect(quoteButton, findsOneWidget);
        expect(
          tester.getRect(quoteButton).bottom,
          moreOrLessEquals(item.top - 4, epsilon: 4),
        );

        await tester.tap(quoteButton);
        await tester.pumpAndSettle();
        expect(quoted, hasLength(1));
        expect(
          quoteOf(orderedMarkdown, quoted.single.$1, near: quoted.single.$2),
          '1. **Heading:** body text of the first item here.',
        );
      },
    );

    testWidgets(
      'dragging left-to-right starting at 1. marker keeps Quote visible',
      (tester) async {
        final quoted = await pumpAnswer(tester, orderedMarkdown);
        final marker = tester.getRect(find.text('1.', findRichText: true));
        final item = tester.getRect(
          find.textContaining('body text', findRichText: true),
        );

        final drag = await tester.startGesture(
          Offset(marker.left + 1, item.center.dy),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(Offset(item.right - 2, item.center.dy));
        await tester.pump();
        await drag.up();
        await tester.pumpAndSettle();

        expect(quoteButton, findsOneWidget);
        await tester.tap(quoteButton);
        await tester.pumpAndSettle();
        expect(quoted, hasLength(1));
        expect(
          quoteOf(orderedMarkdown, quoted.single.$1, near: quoted.single.$2),
          '1. **Heading:** body text of the first item here.',
        );
      },
    );

    testWidgets(
      'multi-line selection spanning heading + numbered list keeps Quote '
      'visible and inserts quoted Markdown on tap',
      (tester) async {
        final quoted = await pumpAnswer(tester, orderedMarkdown);
        final heading = tester.getRect(find.text('Plan', findRichText: true));
        final item = tester.getRect(
          find.textContaining('body text', findRichText: true),
        );

        // Drag bottom-to-top from item 1 up onto the heading.
        final drag = await tester.startGesture(
          Offset(item.right - 2, item.center.dy),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(Offset(heading.left + 2, heading.center.dy));
        await tester.pump();
        await drag.up();
        await tester.pumpAndSettle();

        expect(quoteButton, findsOneWidget);
        expect(
          tester.getRect(quoteButton).bottom,
          moreOrLessEquals(heading.top - 4, epsilon: 4),
        );

        await tester.tap(quoteButton);
        await tester.pumpAndSettle();
        expect(quoted, hasLength(1));
        expect(
          quoteOf(orderedMarkdown, quoted.single.$1, near: quoted.single.$2),
          '## Plan\n\n1. **Heading:** body text of the first item here.',
        );
      },
    );

    testWidgets(
      'dragging right-to-left across a bulleted list item onto bullet keeps '
      'Quote visible and quotes cleanly',
      (tester) async {
        final quoted = await pumpAnswer(tester, bulletMarkdown);
        final bullet = tester.getRect(find.text('•', findRichText: true).first);
        final item = tester.getRect(
          find.textContaining('bullet item body', findRichText: true),
        );

        final drag = await tester.startGesture(
          Offset(item.right - 2, item.center.dy),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(Offset(bullet.left + 1, item.center.dy));
        await tester.pump();
        await drag.up();
        await tester.pumpAndSettle();

        expect(quoteButton, findsOneWidget);
        await tester.tap(quoteButton);
        await tester.pumpAndSettle();
        expect(quoted, hasLength(1));
        expect(
          quoteOf(bulletMarkdown, quoted.single.$1, near: quoted.single.$2),
          '- **First:** bullet item body text here.',
        );
      },
    );

    testWidgets(
      'QuoteTarget directly wrapping multiple Text widgets keeps Quote visible '
      'on backwards selection',
      (tester) async {
        final quoted = <(String, double)>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(40),
                child: SelectionArea(
                  child: QuoteTarget(
                    onQuote: (selected, near) => quoted.add((selected, near)),
                    child: const Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('First line of plain text'),
                        Text('Second line of plain text'),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final first = tester.getRect(find.text('First line of plain text'));
        final second = tester.getRect(find.text('Second line of plain text'));
        final drag = await tester.startGesture(
          Offset(second.right - 2, second.center.dy),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await drag.moveTo(Offset(first.left + 2, first.center.dy));
        await tester.pump();
        await drag.up();
        await tester.pumpAndSettle();

        expect(quoteButton, findsOneWidget);
        await tester.tap(quoteButton);
        await tester.pumpAndSettle();
        expect(quoted, hasLength(1));
        expect(quoted.single.$1, contains('First line'));
        expect(quoted.single.$1, contains('Second line'));
      },
    );
  });
}
