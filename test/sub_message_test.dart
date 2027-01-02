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
    ChatSaid mine(String words, {Delivery? delivery, bool over = false}) =>
        ChatSaid(subMessageText('t1', 'Explore', words), mine: true)
          ..delivery = delivery
          ..turnOver = over;
    ChatToolRun send(
      String words, {
      String to = 't1',
      bool failed = false,
      String? result,
    }) =>
        ChatToolRun(
            id: words,
            name: 'SendMessage',
            input: {'to': to, 'message': words},
          )
          ..failed = failed
          ..result = result;
    List<SubRelayState> states(List<ChatEntry> entries) => [
      for (final r in subRelays(entries, taskId: 't1')) r.state,
    ];
    const waiting = SubRelayState.waiting,
        passed = SubRelayState.passed,
        lost = SubRelayState.notPassed;

    test('waits until its turn ends, and is passed by the SendMessage', () {
      expect(states([mine('a')]), [waiting]);
      expect(states([mine('a'), send('a')]), [passed]);
      expect(states([mine('a', over: true), send('a')]), [passed]);
    });

    test('is not passed on when its turn ends without one to that task', () {
      expect(states([mine('a', over: true), send('a', to: 't2')]), [lost]);
      expect(states([mine('a', over: true), send('a', failed: true)]), [lost]);
      expect(states([mine('a', delivery: Delivery.failed)]), [lost]);
    });

    test('a result that says it did not arrive is proof at once', () {
      const refused = '{"success":false,"message":"No agent named t1"}';
      expect(states([mine('a'), send('a', result: refused)]), [lost]);
      expect(states([mine('a'), send('a', failed: true)]), [lost]);
      // Unless it is passed on after all.
      expect(states([mine('a'), send('a', result: refused), send('a')]), [
        passed,
      ]);
      expect(states([mine('a'), send('a', result: '{"success":true}')]), [
        passed,
      ]);
      expect(states([mine('a'), send('a', result: '{ not json')]), [passed]);
    });

    test('only the end of a turn decides, not another message in it', () {
      expect(states([mine('a'), ChatSaid('On it.', mine: false), mine('b')]), [
        waiting,
        waiting,
      ]);
    });

    test('it says it waits only while someone is on it', () {
      SubRelay one(SubRelayState state, {Delivery? delivery}) =>
          SubRelay(ChatSaid('x', mine: true)..delivery = delivery, 'x')
            ..state = state;
      bool waits(SubRelay r, {bool working = false, bool running = false}) =>
          r.waits(working: working, running: running);
      expect(waits(one(waiting), running: true), isFalse);
      expect(waits(one(waiting), working: true), isTrue);
      expect(waits(one(waiting, delivery: Delivery.queued)), isTrue);
      expect(waits(one(waiting)..current = false, working: true), isFalse);
      expect(waits(one(passed), working: true), isFalse);
      expect(waits(one(passed), running: true), isTrue);
      final settled = one(passed);
      subSettled[settled.entry] = true;
      expect(waits(settled, running: true), isFalse);
      expect(waits(one(lost), working: true, running: true), isFalse);
    });

    test('two at once are each passed by their own words', () {
      expect(states([mine('a'), mine('b'), send('b')]), [waiting, passed]);
      // Reworded, it covers the oldest of this turn.
      expect(states([mine('a'), mine('b'), send('other')]), [passed, waiting]);
      // Not one an ended turn already lost.
      expect(states([mine('a', over: true), mine('b'), send('other')]), [
        lost,
        passed,
      ]);
      // Read back, all over: the newest.
      expect(
        states([mine('a', over: true), mine('b', over: true), send('other')]),
        [lost, passed],
      );
    });

    test('a reworded one is found by what was really sent', () {
      final relays = subRelays([
        mine('plz  run\r\nthe tests\u0007'),
        send('Run the tests.\r\nNow'),
      ], taskId: 't1');
      expect(relays.single.sent, 'Run the tests.\r\nNow');
      final told = ChatSaid('Run the tests.\nNow', mine: true);
      expect(matchTold([told], relays), {told: relays.single});
    });

    test('line ends and control characters do not hide a message', () {
      final relays = subRelays([mine('one\r\ntwo\u0007')], taskId: 't1');
      final told = ChatSaid('one\ntwo', mine: true);
      expect(matchTold([told], relays), {told: relays.single});
    });

    test('what the sub-agent was told is matched once, whatever surrounds '
        'it', () {
      final relays = subRelays([
        mine('same'),
        send('same'),
        mine('same'),
        send('same'),
      ], taskId: 't1');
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

    test('agy subMessageText instructs send_message with Recipient and '
        'parseSubMessage reads it back', () {
      const words = 'check the ACP handler';
      final text = subMessageText(
        'sub-conv-1',
        'Codebase Researcher',
        words,
        backend: 'agy',
      );
      expect(text, contains('send_message'));
      expect(text, contains('`Recipient` set to "sub-conv-1"'));
      expect(text, contains('`Message`'));
      expect(text, isNot(contains('SendMessage')));
      expect(parseSubMessage(text), (
        taskId: 'sub-conv-1',
        name: 'Codebase Researcher',
        words: words,
      ));
    });

    test('subRelays matches agy send_message calls by Recipient', () {
      final relay = ChatSaid(
        subMessageText(
          'sub-conv-1',
          'Codebase Researcher',
          'dig deeper',
          backend: 'agy',
        ),
        mine: true,
      );
      final call = ChatToolRun(
        id: 'sm-1',
        name: 'send_message',
        input: {'Recipient': 'sub-conv-1', 'Message': 'dig deeper'},
      );
      final relays = subRelays([relay, call], taskId: 'sub-conv-1');
      expect(relays.single.state, SubRelayState.passed);
      expect(relays.single.sent, 'dig deeper');
    });
  });
}
