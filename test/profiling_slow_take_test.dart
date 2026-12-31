// When the last minute is taken without being asked (#1307).
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/profiling/slow_take.dart';

void main() {
  late int takes;
  late List<bool> hands;
  late SlowTake policy;
  Completer<void>? holding;

  SlowTake make(WidgetTester tester) {
    takes = 0;
    hands = [];
    holding = null;
    policy = SlowTake(({required byHand}) {
      takes++;
      hands.add(byHand);
      return holding?.future ?? Future.value();
    }, now: tester.binding.clock.now);
    addTearDown(policy.dispose);
    return policy;
  }

  Future<void> seconds(WidgetTester tester, int n, {bool busy = false}) async {
    for (var i = 0; i < n; i++) {
      if (busy) policy.input();
      await tester.pump(const Duration(seconds: 1));
    }
  }

  testWidgets('nothing slow, nothing taken', (tester) async {
    make(tester);
    for (var i = 0; i < 100; i++) {
      policy.frame();
    }
    await seconds(tester, 30);
    expect(takes, 0);
  });

  testWidgets('something slow is taken once, after three quiet seconds', (
    tester,
  ) async {
    make(tester);
    policy
      ..input()
      ..sawSlow();
    await seconds(tester, 2);
    expect(takes, 0);
    await seconds(tester, 2);
    expect(takes, 1);
    expect(hands, [false]);
    await seconds(tester, 30);
    expect(takes, 1);
  });

  testWidgets('one slow frame is enough', (tester) async {
    make(tester).frame(heavy: true, slow: true);
    await seconds(tester, 4);
    expect(takes, 1);
  });

  testWidgets('input or a heavy frame makes it wait', (tester) async {
    make(tester).sawSlow();
    await seconds(tester, 20, busy: true);
    for (var i = 0; i < 10; i++) {
      policy.frame(heavy: true);
      await seconds(tester, 1);
    }
    expect(takes, 0);
    await seconds(tester, 4);
    expect(takes, 1);
  });

  testWidgets('light frames, a caret say, are rest', (tester) async {
    make(tester).sawSlow();
    for (var i = 0; i < 8; i++) {
      policy.frame();
      await seconds(tester, 1);
    }
    expect(takes, 1);
  });

  testWidgets('dropped once the slow moment has left the samples', (
    tester,
  ) async {
    make(tester).sawSlow();
    await seconds(tester, 60, busy: true);
    await seconds(tester, 10);
    expect(takes, 0);
  });

  testWidgets('at most once in five minutes', (tester) async {
    make(tester).sawSlow();
    await seconds(tester, 4);
    policy.sawSlow();
    await seconds(tester, 120);
    expect(takes, 1);
    await seconds(tester, 200);
    expect(takes, 1, reason: 'the second slow moment is long gone');
    policy.sawSlow();
    await seconds(tester, 4);
    expect(takes, 2);
  });

  testWidgets('twenty heavy frames in a minute are slow', (tester) async {
    make(tester);
    for (var i = 0; i < 19; i++) {
      policy.frame(heavy: true);
    }
    await seconds(tester, 10);
    expect(takes, 0);
    policy.frame(heavy: true);
    await seconds(tester, 4);
    expect(takes, 1);
  });

  testWidgets('heavy frames of more than a minute ago do not count', (
    tester,
  ) async {
    make(tester);
    for (var i = 0; i < 19; i++) {
      policy.frame(heavy: true);
    }
    await seconds(tester, 61);
    policy.frame(heavy: true);
    await seconds(tester, 10);
    expect(takes, 0);
  });

  testWidgets('by hand at once, and its own frames are not slow', (
    tester,
  ) async {
    make(tester);
    holding = Completer<void>();
    unawaited(policy.byHand());
    unawaited(policy.byHand());
    expect(takes, 1, reason: 'one at a time');
    for (var i = 0; i < 40; i++) {
      policy.frame(heavy: true);
    }
    policy.sawSlow();
    holding!.complete();
    holding = null;
    await seconds(tester, 400);
    expect(takes, 1);
    await policy.byHand();
    await policy.byHand();
    expect(takes, 3, reason: 'by hand has no five minutes');
    expect(hands, [true, true, true]);
  });
}
