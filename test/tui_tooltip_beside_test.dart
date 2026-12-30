import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/tui.dart';

const _child = ValueKey('child');

Future<Rect> _hover(
  WidgetTester tester, {
  required Alignment at,
  String message = 'build',
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(600, 400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Align(
          alignment: at,
          child: TuiTooltip(
            message: message,
            beside: true,
            child: const SizedBox(key: _child, width: 40, height: 30),
          ),
        ),
      ),
    ),
  );
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(300, 399));
  addTearDown(mouse.removePointer);
  await mouse.moveTo(tester.getCenter(find.byKey(_child)));
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 300));
  expect(tester.takeException(), isNull);
  return tester.getRect(
    find
        .ancestor(of: find.text(message), matching: find.byType(DecoratedBox))
        .first,
  );
}

void _inside(Rect card) {
  expect(card.left, greaterThanOrEqualTo(0));
  expect(card.top, greaterThanOrEqualTo(0));
  expect(card.right, lessThanOrEqualTo(600));
  expect(card.bottom, lessThanOrEqualTo(400));
}

void main() {
  final long = 'a' * 200;

  testWidgets('it opens to the right, level with the middle', (tester) async {
    final card = await _hover(tester, at: Alignment.centerLeft);
    final child = tester.getRect(find.byKey(_child));
    expect(card.left, greaterThan(child.right));
    expect((card.center.dy - child.center.dy).abs(), lessThanOrEqualTo(.5));
  });

  testWidgets('with no room on the right it opens to the left', (tester) async {
    final card = await _hover(tester, at: Alignment.centerRight);
    final child = tester.getRect(find.byKey(_child));
    expect(card.right, lessThan(child.left));
    _inside(card);
  });

  for (final at in [Alignment.topLeft, Alignment.bottomRight]) {
    testWidgets('a 200-letter name at text size 2 stays in the window, $at', (
      tester,
    ) async {
      final card = await _hover(tester, at: at, message: long, scale: 2);
      final child = tester.getRect(find.byKey(_child));
      _inside(card);
      expect(card.width, lessThan(TermulCards.tooltipSideWidth));
      expect(card.height, greaterThan(child.height), reason: 'it wraps');
      expect(card.overlaps(child), isFalse);
    });
  }
}
