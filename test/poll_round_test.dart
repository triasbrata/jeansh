import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/poll_round.dart';

void main() {
  const every = Duration(seconds: 5);

  /// What was asked of the host, each answered by hand.
  late List<Completer<String>> asked;
  Future<String> ask() {
    asked.add(Completer<String>());
    return asked.last.future;
  }

  setUp(() => asked = []);

  /// A poll that reads `list` of [host] at each tick, what it got in [got].
  void Function() poll(List<String> got, {String? host = 'h'}) =>
      PollRound.every(every, (_) async {
        try {
          got.add(await PollRound.shared(host, 'list', ask, over: got));
        } catch (_) {
          got.add('failed');
        }
      });

  testWidgets('polls of one period tick together and ask a host once', (
    tester,
  ) async {
    final a = <String>[], b = <String>[], other = <String>[];
    final ends = [poll(a)];
    // Started later, and still in the same round.
    await tester.pump(const Duration(seconds: 2));
    ends.add(poll(b));
    ends.add(poll(other, host: 'another'));
    await tester.pump(const Duration(seconds: 3));
    expect(asked, hasLength(2));
    asked[0].complete('one');
    asked[1].complete('two');
    await tester.pump();
    expect(
      [a, b, other],
      [
        ['one'],
        ['one'],
        ['two'],
      ],
    );

    // The next round asks anew.
    await tester.pump(every);
    expect(asked, hasLength(4));
    asked[2].complete('one');
    asked[3].complete('two');
    for (final end in ends) {
      end();
    }
    await tester.pump(every);
    expect(asked, hasLength(4));
  });

  testWidgets('one asked outside a round is what the round gets after', (
    tester,
  ) async {
    final got = <String>[];
    var tick = 0;
    Future<void> later() async =>
        got.add(await PollRound.shared('h', 'list', ask, over: got));
    Future<void> Function()? chained;
    final end = PollRound.every(every, (_) {
      tick++;
      unawaited(later());
      // A read the same tick makes further on, after an await of its own.
      final gate = Completer<void>();
      final next = gate.future.then((_) => later());
      chained = () {
        gate.complete();
        return next;
      };
    });
    await tester.pump(every);
    asked[0].complete('old');
    await tester.pump();
    // Asked by hand, after a change.
    unawaited(PollRound.shared('h', 'list', ask, over: Object()));
    asked[1].complete('new');
    unawaited(chained!());
    await tester.pump();
    expect(asked, hasLength(2));
    expect(got, ['old', 'new']);
    expect(tick, 1);
    end();
  });

  testWidgets('one that fails or hangs is asked again by the other', (
    tester,
  ) async {
    final a = <String>[], b = <String>[];
    final ends = [poll(a), poll(b)];
    await tester.pump(every);
    asked.single.completeError(StateError('gone'));
    await tester.pump();
    expect(asked, hasLength(2));
    asked[1].complete('own');
    await tester.pump();
    expect(
      [a, b],
      [
        ['failed'],
        ['own'],
      ],
    );

    // Each asks once by itself, and once it has answered it asks for both.
    await tester.pump(every);
    expect(asked, hasLength(4));
    asked[2].complete('back');
    asked[3].complete('own');
    await tester.pump();
    await tester.pump(every);
    expect(asked, hasLength(5));
    // Never answered: past the patience the other asks for itself.
    await tester.pump(const Duration(seconds: 1));
    expect(asked, hasLength(6));
    for (final end in ends) {
      end();
    }
    for (final one in asked) {
      if (!one.isCompleted) one.complete('late');
    }
    await tester.pump();
  });

  testWidgets('a connection that did not answer asks for no other until it '
      'does, and asks itself once', (tester) async {
    final a = <String>[], b = <String>[], c = <String>[];
    // [a] is the first of a round.
    final ends = [poll(a), poll(b)];
    await tester.pump(every);
    expect(asked, hasLength(1));
    await tester.pump(const Duration(seconds: 1));
    expect(asked, hasLength(2));
    asked[1].complete('own');
    await tester.pump();
    expect(b, ['own']);

    // The next round: [a] asks for itself alone, and [b] asks, and at once
    // answers a third.
    ends.add(poll(c));
    await tester.pump(const Duration(seconds: 4));
    expect(asked, hasLength(4));
    asked[3].complete('two');
    await tester.pump();
    expect(
      [b, c],
      [
        ['own', 'two'],
        ['two'],
      ],
    );

    // Answered at last, however late: it asks for the others again.
    asked[2].complete('late');
    asked[0].complete('later');
    await tester.pump();
    await tester.pump(every);
    expect(asked, hasLength(5));
    asked[4].complete('one for all');
    await tester.pump();
    expect([a.last, b.last, c.last], everyElement('one for all'));
    for (final end in ends) {
      end();
    }
  });

  for (final first in [true, false]) {
    testWidgets('a slow answer is asked again once, and the '
        '${first ? 'first' : 'second'} to answer is taken', (tester) async {
      final a = <String>[], b = <String>[], c = <String>[];
      final ends = [
        poll(a),
        poll(b),
        poll(c),
        // Comes after the question was asked again, and joins it.
        PollRound.every(every, (_) async {
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          a.add(await PollRound.shared('h', 'list', ask, over: 'late'));
        }),
      ];
      await tester.pump(every);
      expect(asked, hasLength(1));
      await tester.pump(const Duration(seconds: 1));
      expect(asked, hasLength(2));
      await tester.pump(const Duration(milliseconds: 700));
      expect(asked, hasLength(2));
      asked[first ? 0 : 1].complete('one');
      await tester.pump();
      expect([b, c], everyElement(['one']));
      expect(a, first ? ['one', 'one'] : ['one']);
      for (final end in ends) {
        end();
      }
      asked[first ? 1 : 0].complete('other');
      await tester.pump();
    });
  }

  testWidgets('where the one asked again is quiet too, the next asks', (
    tester,
  ) async {
    final a = <String>[], b = <String>[], c = <String>[];
    final ends = [poll(a), poll(b), poll(c)];
    await tester.pump(every);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(asked, hasLength(3));
    asked[2].complete('one');
    await tester.pump();
    expect(c, ['one']);
    for (final end in ends) {
      end();
    }
    asked[0].complete('late');
    asked[1].complete('late');
    await tester.pump();
  });

  testWidgets('a failure of its own question is told, and of the other\'s is '
      'not', (tester) async {
    final a = <String>[], b = <String>[];
    final ends = [poll(a), poll(b)];
    await tester.pump(every);
    await tester.pump(const Duration(seconds: 1));
    asked[0].completeError(StateError('theirs'));
    await tester.pump();
    expect(b, isEmpty);
    asked[1].complete('own');
    await tester.pump();
    expect(b, ['own']);

    // The next round: the other's never comes, and its own fails.
    await tester.pump(every);
    await tester.pump(const Duration(seconds: 1));
    asked.last.completeError(StateError('own'));
    await tester.pump();
    expect(b.last, 'failed');
    for (final end in ends) {
      end();
    }
    for (final one in asked) {
      if (!one.isCompleted) one.complete('late');
    }
    await tester.pump();
  });

  testWidgets('the same connection asked twice in a round asks once, however '
      'long it takes', (tester) async {
    final got = <String>[];
    final one = Object();
    final end = PollRound.every(every, (_) async {
      got.add(await PollRound.shared('h', 'list', ask, over: one));
    });
    final other = PollRound.every(every, (_) async {
      got.add(await PollRound.shared('h', 'list', ask, over: one));
    });
    await tester.pump(every);
    await tester.pump(const Duration(seconds: 3));
    expect(asked, hasLength(1));
    asked.single.complete('slow');
    await tester.pump();
    expect(got, ['slow', 'slow']);
    end();
    other();
  });

  testWidgets('what goes ahead is asked first and what is not on screen last', (
    tester,
  ) async {
    final order = <String>[];
    final ends = [
      PollRound.every(every, (_) => order.add('hidden'), onScreen: () => false),
      PollRound.every(every, (_) => order.add('shown'), onScreen: () => true),
      PollRound.every(every, (_) => order.add('ahead'), ahead: true),
    ];
    await tester.pump(every);
    expect(order, ['ahead', 'shown', 'hidden']);
    for (final end in ends) {
      end();
    }
  });

  testWidgets('a poll that throws does not end the round for the others', (
    tester,
  ) async {
    final errors = <Object>[];
    var others = 0;
    late final List<void Function()> ends;
    // The timer is made here, so what it lets through is caught here.
    runZonedGuarded(() {
      ends = [
        PollRound.every(every, (_) => throw StateError('one')),
        PollRound.every(every, (_) => others++),
      ];
    }, (error, _) => errors.add(error));
    await tester.pump(every);
    await tester.pump(every);
    expect(others, 2);
    expect(errors, hasLength(2));
    for (final end in ends) {
      end();
    }
  });
}
