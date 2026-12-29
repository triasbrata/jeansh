import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/text_size.dart';
import 'package:sshbox/src/ui/termul/tui_scroll_strip.dart';

/// Ten tabs of 100 in a strip of 300.
Future<ScrollController> _open(
  WidgetTester tester, {
  int? shown,
  bool mouseDrag = true,
  int count = 10,
  ScrollController? controller,
  ValueChanged<int>? onTap,
}) async {
  final scroll = controller ?? ScrollController();
  await tester.pumpWidget(
    MaterialApp(
      scrollBehavior: const ZoomScrollBehavior(),
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          height: 32,
          child: TuiScrollStrip(
            controller: scroll,
            mouseDrag: mouseDrag,
            shown: shown == null ? null : ValueKey(shown),
            child: Row(
              children: [
                for (var i = 0; i < count; i++)
                  GestureDetector(
                    key: ValueKey(i),
                    onTap: () => onTap?.call(i),
                    child: Container(
                      width: 100,
                      height: 32,
                      color: Colors.black,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return scroll;
}

const _at = Offset(150, 16);

Future<void> _wheel(WidgetTester tester, Offset by) async {
  final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(_at);
  await tester.sendEventToBinding(mouse.scroll(by));
  await tester.pump();
}

void main() {
  testWidgets('a wheel turned either way scrolls it, to its ends', (
    tester,
  ) async {
    final scroll = await _open(tester);
    await _wheel(tester, const Offset(0, 120));
    expect(scroll.offset, 120);
    await _wheel(tester, const Offset(50, 0));
    expect(scroll.offset, 170);
    await _wheel(tester, const Offset(0, -500));
    expect(scroll.offset, 0);
    await _wheel(tester, const Offset(0, 5000));
    expect(scroll.offset, 700);
  });

  testWidgets('with Ctrl or ⌘ held the wheel is the zoom\'s', (tester) async {
    final scroll = await _open(tester);
    for (final key in [
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.metaLeft,
    ]) {
      await tester.sendKeyDownEvent(key);
      await _wheel(tester, const Offset(0, 120));
      await tester.sendKeyUpEvent(key);
      expect(scroll.offset, 0);
    }
  });

  testWidgets('two fingers up or sideways on a trackpad scroll it', (
    tester,
  ) async {
    final scroll = await _open(tester);
    for (final by in const [Offset(0, -10), Offset(-10, 0)]) {
      final before = scroll.offset;
      final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
      await pad.panZoomStart(_at);
      for (var i = 1; i <= 10; i++) {
        await pad.panZoomUpdate(_at, pan: by * i.toDouble());
        await tester.pump();
      }
      await pad.panZoomEnd();
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(before + 50), reason: '$by');
    }
  });

  testWidgets('a mouse drags it and still clicks a tab, unless a drag is the '
      'tabs\' own', (tester) async {
    int? tapped;
    var scroll = await _open(tester, onTap: (i) => tapped = i);
    await tester.dragFrom(
      _at,
      const Offset(-120, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(50));
    expect(tapped, isNull);
    await tester.tap(
      find.byKey(const ValueKey(2)),
      kind: PointerDeviceKind.mouse,
    );
    expect(tapped, 2);

    await tester.pumpWidget(const SizedBox());
    scroll = await _open(tester, mouseDrag: false);
    await tester.dragFrom(
      _at,
      const Offset(-120, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
  });

  testWidgets('the one shown is brought in whole, and no further', (
    tester,
  ) async {
    final scroll = ScrollController();
    await _open(tester, controller: scroll, shown: 0);
    expect(scroll.offset, 0);
    await _open(tester, controller: scroll, shown: 5);
    expect(scroll.offset, 300);
    await _open(tester, controller: scroll, shown: 4);
    expect(scroll.offset, 300);
    await _open(tester, controller: scroll, shown: 1);
    expect(scroll.offset, 100);
    // One added at the end in the same build.
    await _open(tester, controller: scroll, shown: 10, count: 11);
    expect(scroll.offset, 800);
  });

  testWidgets('one step up or down does not end a sideways swipe', (
    tester,
  ) async {
    final scroll = await _open(tester);
    final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await pad.panZoomStart(_at);
    var pan = Offset.zero;
    for (var i = 0; i < 40; i++) {
      pan += i == 10 ? const Offset(-1, -2) : const Offset(-10, 0);
      await pad.panZoomUpdate(_at, pan: pan);
      await tester.pump();
    }
    await pad.panZoomEnd();
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(350));
  });

  testWidgets('the one shown is scrolled to once it is there', (tester) async {
    final scroll = ScrollController();
    await _open(tester, controller: scroll, shown: 19);
    expect(scroll.offset, 0);
    await _open(tester, controller: scroll, shown: 19, count: 20);
    expect(scroll.offset, 1700);
    // Once: a reader who scrolls away is left alone.
    scroll.jumpTo(0);
    await _open(tester, controller: scroll, shown: 19, count: 21);
    expect(scroll.offset, 0);
  });
}
