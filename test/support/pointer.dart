import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A mouse resting at [at], added there without a move; taken away again with
/// the test.
Future<TestGesture> mouseAt(WidgetTester tester, Offset at) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: at);
  addTearDown(mouse.removePointer);
  await tester.pump();
  return mouse;
}

/// How many fills of [colour] are painted by the Material around [within] and
/// what is in it: a picked row's ground, or a wash under the pointer. A
/// SidebarRow has a Material of its own, so look from inside it.
int fills(WidgetTester tester, Finder within, Color colour) {
  var n = 0;
  expect(
    Material.of(tester.element(within)) as RenderObject,
    paints..everything((method, args) {
      if ((method == #drawRect ||
              method == #drawRRect ||
              method == #drawPath) &&
          (args.last as Paint).color.toARGB32() == colour.toARGB32()) {
        n++;
      }
      return true;
    }),
  );
  return n;
}
