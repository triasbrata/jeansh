import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/agent/quote_reply.dart';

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
}
