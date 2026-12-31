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
          got.add(await PollRound.shared(host, 'list', ask));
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
        got.add(await PollRound.shared('h', 'list', ask));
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
    unawaited(PollRound.shared('h', 'list', ask));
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

    await tester.pump(every);
    expect(asked, hasLength(3));
    // Never answered: past the patience the other asks for itself, in the
    // same moment as the next round does.
    await tester.pump(every);
    await tester.pump();
    expect(asked, hasLength(5));
    for (final end in ends) {
      end();
    }
    for (final one in asked) {
      if (!one.isCompleted) one.complete('late');
    }
    await tester.pump();
  });
}
