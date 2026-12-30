import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/double_click.dart';

PointerDownEvent _press(int ms) =>
    PointerDownEvent(timeStamp: Duration(milliseconds: ms));

/// Whether a second press [ms] after the first one is a double-click.
bool _after(int ms) => isDoubleClick(_press(1000), _press(1000 + ms));

void main() {
  // Presses 310 ms apart were two single clicks: a touch's 300 ms, on a Mac.
  testWidgets('a mouse has longer than a finger for its second click', (
    tester,
  ) async {
    expect(_after(310), isTrue);
    expect(_after(501), isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Linux waits its own time', (tester) async {
    expect(_after(310), isTrue);
    expect(_after(401), isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a phone keeps the touch time', (tester) async {
    expect(_after(300), isTrue);
    expect(_after(310), isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
