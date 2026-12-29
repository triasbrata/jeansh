import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

/// The mouse pressed at [at] and still down, the press stamped [ms] on the
/// events' clock, as a real one is: a double-click is told from these times,
/// and `tester.tap` gives none.
Future<TestGesture> pressAt(WidgetTester tester, Offset at, int ms) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.down(at, timeStamp: Duration(milliseconds: ms));
  return mouse;
}

/// A click at [at] whose press is stamped [ms].
Future<void> clickAt(WidgetTester tester, Offset at, int ms) async {
  final mouse = await pressAt(tester, at, ms);
  await mouse.up(timeStamp: Duration(milliseconds: ms + 20));
}
