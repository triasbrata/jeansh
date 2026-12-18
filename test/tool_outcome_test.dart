import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/chat/claude_chat.dart';

void main() {
  const skipped =
      '<tool_use_error>This call has not run, because a message for you came '
      'first. Please address it and call again if it is still needed.'
      '</tool_use_error>';

  test(
    'a call that was not run because a message came first is no failure',
    () {
      final o = ToolOutcome.read(skipped, isError: true);
      expect(o.skipped, isTrue);
      expect(o.failed, isFalse);
      expect(o.text, startsWith('This call has not run'));
      expect(o.text, isNot(contains('<tool_use_error>')));
    },
  );

  test('an interruption by the user is the same', () {
    final o = ToolOutcome.read(
      '<tool_use_error>The tool call was not run: it was interrupted by the '
      'user.</tool_use_error>',
      isError: true,
    );
    expect(o.skipped, isTrue);
    expect(o.failed, isFalse);
  });

  test('a real error stays one, its tags taken off', () {
    final o = ToolOutcome.read(
      '<tool_use_error>File does not exist.</tool_use_error>',
      isError: true,
    );
    expect(o.failed, isTrue);
    expect(o.skipped, isFalse);
    expect(o.text, 'File does not exist.');
  });

  test('a result that is no error is left as it is, even with such words', () {
    final o = ToolOutcome.read(skipped, isError: false);
    expect(o.failed, isFalse);
    expect(o.skipped, isFalse);
    final plain = ToolOutcome.read('ok\ndone', isError: false);
    expect(plain.text, 'ok\ndone');
    expect(plain.failed, isFalse);
  });

  test('an error with no wrapper is still an error', () {
    final o = ToolOutcome.read('boom', isError: true);
    expect(o.failed, isTrue);
    expect(o.text, 'boom');
  });
}
