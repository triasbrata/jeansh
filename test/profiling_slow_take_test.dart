// When the last minute is taken without being asked (#1307).
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/profiling/slow_take.dart';

const _fast = Duration(milliseconds: 4), _late = Duration(milliseconds: 40);

void main() {
  late int takes;
  late SlowTake policy;
  Completer<void>? holding;

  SlowTake make(WidgetTester tester) {
    takes = 0;
    holding = null;
    policy = SlowTake(() {
      takes++;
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
      policy.frameTook(_fast, _fast);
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
      ..slow();
    await seconds(tester, 2);
    expect(takes, 0);
    await seconds(tester, 2);
    expect(takes, 1);
    await seconds(tester, 30);
    expect(takes, 1);
  });

  testWidgets('input or a frame makes it wait', (tester) async {
    make(tester).slow();
    await seconds(tester, 20, busy: true);
    for (var i = 0; i < 20; i++) {
      policy.frameTook(_fast, _fast);
      await seconds(tester, 1);
    }
    expect(takes, 0);
    await seconds(tester, 4);
    expect(takes, 1);
  });

  testWidgets('dropped once the slow moment has left the samples', (
    tester,
  ) async {
    make(tester).slow();
    await seconds(tester, 60, busy: true);
    await seconds(tester, 10);
    expect(takes, 0);
  });

  testWidgets('at most once in five minutes', (tester) async {
    make(tester).slow();
    await seconds(tester, 4);
    policy.slow();
    await seconds(tester, 120);
    expect(takes, 1);
    await seconds(tester, 200);
    expect(takes, 1, reason: 'the second slow moment is long gone');
    policy.slow();
    await seconds(tester, 4);
    expect(takes, 2);
  });

  testWidgets('twenty missed frames in a minute are slow', (tester) async {
    make(tester);
    for (var i = 0; i < 19; i++) {
      policy.frameTook(_late, _fast);
    }
    await seconds(tester, 10);
    expect(takes, 0);
    policy.frameTook(_fast, _late);
    await seconds(tester, 4);
    expect(takes, 1);
  });

  testWidgets('missed frames of more than a minute ago do not count', (
    tester,
  ) async {
    make(tester);
    for (var i = 0; i < 19; i++) {
      policy.frameTook(_late, _fast);
    }
    await seconds(tester, 61);
    policy.frameTook(_late, _fast);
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
      policy.frameTook(_late, _late);
    }
    policy.slow();
    holding!.complete();
    holding = null;
    await seconds(tester, 400);
    expect(takes, 1);
    await policy.byHand();
    await policy.byHand();
    expect(takes, 3, reason: 'by hand has no five minutes');
  });
}
