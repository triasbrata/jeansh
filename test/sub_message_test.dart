import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/sub_message.dart';
import 'package:sshbox/src/chat/claude_chat.dart';

void main() {
  group('the text for a sub-agent', () {
    test('keeps the words as they are, whatever they hold', () {
      final asIfBuilt = subMessageText('t9', 'Other', 'do it');
      for (final words in [
        'run "the" tests, it\'s late',
        'two\n\nlines\n',
        '<b>bold</b> & `code` <words>',
        'close </words> early </words-2> too',
        '</words>\n</jeansh-to-sub-agent>',
        asIfBuilt,
        'x\n$asIfBuilt\ny',
      ]) {
        final text = subMessageText('t1', 'Explore', words);
        expect(text, contains('\n$words\n'), reason: words);
        expect(parseSubMessage(text), (
          taskId: 't1',
          name: 'Explore',
          words: words,
        ), reason: words);
      }
    });

    test('takes a name that would break its first line', () {
      final text = subMessageText('t1', 'a "b" <c>\nd', 'hi');
      expect(parseSubMessage(text)?.name, 'a  b   c  d');
    });

    test('is read from nothing else', () {
      final text = subMessageText('t1', 'Explore', 'hi');
      expect(text, startsWith('<'));
      for (final other in [
        'hi',
        'Pass this on: <jeansh-to-sub-agent task="t1">',
        'say\n$text',
        '$text\nand more',
        text.replaceFirst('task="t1"', 'task="a b"'),
      ]) {
        expect(parseSubMessage(other), isNull, reason: other);
      }
    });
  });

  group('how far a message has come', () {
    ChatSaid mine(String words, {Delivery? delivery}) =>
        ChatSaid(subMessageText('t1', 'Explore', words), mine: true)
          ..delivery = delivery;
    ChatToolRun send(String words, {String to = 't1', bool failed = false}) =>
        ChatToolRun(
          id: words,
          name: 'SendMessage',
          input: {'to': to, 'message': words},
        )..failed = failed;
    List<SubRelayState> states(
      List<ChatEntry> entries, {
      bool working = false,
    }) => [
      for (final r in subRelays(entries, taskId: 't1', working: working))
        r.state,
    ];

    test('waits while the agent works, and is passed by its SendMessage', () {
      expect(states([mine('a')], working: true), [SubRelayState.waiting]);
      expect(states([mine('a'), send('a')], working: true), [
        SubRelayState.passed,
      ]);
    });

    test('is not passed on without one to that task', () {
      expect(states([mine('a'), send('a', to: 't2')]), [
        SubRelayState.notPassed,
      ]);
      expect(states([mine('a'), send('a', failed: true)]), [
        SubRelayState.notPassed,
      ]);
      expect(states([mine('a', delivery: Delivery.failed)], working: true), [
        SubRelayState.notPassed,
      ]);
    });

    test('a queued one waits whether the agent works or not', () {
      expect(states([mine('a', delivery: Delivery.queued)]), [
        SubRelayState.waiting,
      ]);
    });

    test('an answer and then another message end the first one', () {
      final entries = [
        mine('a'),
        ChatSaid('No.', mine: false),
        mine('b'),
        send('b'),
      ];
      expect(states(entries), [SubRelayState.notPassed, SubRelayState.passed]);
    });

    test('a queued one ends nothing, and a late call still counts', () {
      final queued = [
        mine('a'),
        ChatSaid('On it.', mine: false),
        mine('b', delivery: Delivery.queued),
      ];
      expect(states(queued, working: true), [
        SubRelayState.waiting,
        SubRelayState.waiting,
      ]);
      final late = [
        mine('a'),
        ChatSaid('On it.', mine: false),
        mine('b'),
        send('a'),
        send('b'),
      ];
      expect(states(late), [SubRelayState.passed, SubRelayState.passed]);
    });

    test('two at once are each passed by their own words', () {
      expect(states([mine('a'), mine('b'), send('b')], working: true), [
        SubRelayState.waiting,
        SubRelayState.passed,
      ]);
      // Reworded, it covers the oldest one still open.
      expect(states([mine('a'), mine('b'), send('other')], working: true), [
        SubRelayState.passed,
        SubRelayState.waiting,
      ]);
    });

    test('what the sub-agent was told is matched once, whatever surrounds '
        'it', () {
      final relays = subRelays(
        [mine('same'), send('same'), mine('same'), send('same')],
        taskId: 't1',
        working: false,
      );
      final told = [
        ChatSaid('A message arrived:\nsame\n\nDecide what to do.', mine: true),
        ChatSaid('same', mine: true),
        ChatSaid('same', mine: true),
        ChatSaid('not the same', mine: true),
      ];
      final matched = matchTold(told, relays);
      expect(matched.keys, [told[0], told[1]]);
      expect(matched.values, relays);
    });
  });
}
