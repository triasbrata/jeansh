import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_button.dart';
import 'package:sshbox/src/ui/termul/tui_dialog.dart';
import 'package:sshbox/src/ui/termul/tui_sheet.dart';
import 'package:sshbox/src/ui/termul/tui_toast.dart';
import 'package:sshbox/src/ui/termul/tui_tooltip.dart';

void main() {
  const palette = TermulPalette.mocha;
  late BuildContext page;

  Future<void> pump(WidgetTester tester, {Size size = const Size(800, 600)}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    return tester.pumpWidget(
      MaterialApp(
        theme: TermulTheme.of(palette),
        builder: (context, child) => TuiToastHost(child: child!),
        home: Builder(
          builder: (context) {
            page = context;
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
  }

  /// The card drawn by [TuiRaised] around [text], with its shape.
  (Rect, RoundedRectangleBorder) card(WidgetTester tester, String text) {
    final material = find
        .descendant(
          of: find.ancestor(
            of: find.text(text),
            matching: find.byType(TuiRaised),
          ),
          matching: find.byType(Material),
        )
        .first;
    return (
      tester.getRect(material),
      tester.widget<Material>(material).shape! as RoundedRectangleBorder,
    );
  }

  Rect button(WidgetTester tester, String label) => tester.getRect(
    find.byWidgetPredicate((w) => w is TuiButton && w.label == label),
  );

  final desktop = TargetPlatformVariant.only(TargetPlatform.macOS);
  final phone = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets('a title is drawn as written', (tester) async {
    await pump(tester);

    showTuiConfirmDialog(page, title: 'Delete host', message: 'Delete box?');
    await tester.pumpAndSettle();
    expect(find.text('Delete host'), findsOneWidget);
    expect(find.text('DELETE HOST'), findsNothing);
    Navigator.pop(page);
    await tester.pumpAndSettle();

    showTuiConfirmSheet(page, title: 'Host key', message: 'Trust it?');
    await tester.pumpAndSettle();
    expect(find.text('Host key'), findsOneWidget);
    expect(find.text('HOST KEY'), findsNothing);
    Navigator.pop(page);
    await tester.pumpAndSettle();

    showTuiToast(
      page,
      title: 'Refused',
      type: TuiToastType.error,
      action: TuiToastAction(label: 'Show them', onPressed: () {}),
    );
    await tester.pump();
    expect(find.text('Show them'), findsOneWidget);
    expect(find.text('SHOW THEM'), findsNothing);
    await tester.pumpAndSettle(); // the toast runs out
  });

  testWidgets("a confirm dialog takes the design's card", (tester) async {
    await pump(tester);
    showTuiConfirmDialog(
      page,
      title: 'Delete host',
      message: 'First line.\nSecond line.',
      confirmLabel: 'Delete',
      cancelLabel: 'Cancel',
    );
    await tester.pumpAndSettle();

    final (rect, shape) = card(tester, 'Delete host');
    expect(rect.width, 440);
    expect(rect.height, closeTo(196, 1));
    expect(shape.borderRadius, BorderRadius.circular(12));
    expect(shape.side.color, palette.border);
    expect(
      tester.getTopLeft(find.text('Delete host')) - rect.topLeft,
      const Offset(24, 22),
    );

    // Both at the right, ten apart, 24 from the card's edges.
    final cancel = button(tester, 'Cancel');
    final confirm = button(tester, 'Delete');
    expect(confirm.right, rect.right - 24);
    expect(confirm.bottom, rect.bottom - 24);
    expect(confirm.left - cancel.right, 10);

    expect(
      tester.widget<ModalBarrier>(find.byType(ModalBarrier).last).color,
      TermulCards.scrim(palette),
    );
  }, variant: desktop);

  testWidgets("a short window scrolls the dialog's body", (tester) async {
    await pump(tester, size: const Size(600, 300));
    final answer = showTuiConfirmDialog(
      page,
      title: 'Delete host',
      message: List.generate(30, (i) => 'Line $i.').join('\n'),
      confirmLabel: 'Delete',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final (rect, _) = card(tester, 'Delete host');
    expect(rect.height, lessThanOrEqualTo(300 - 48));
    final line = find.textContaining('Line 0.');
    final before = tester.getTopLeft(line).dy;
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(line).dy, lessThan(before));

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(await answer, isTrue);
  }, variant: desktop);

  testWidgets("a toast's action is still tappable", (tester) async {
    var tapped = false;
    await pump(tester);
    showTuiToast(
      page,
      title: 'Deleted',
      action: TuiToastAction(label: 'Undo', onPressed: () => tapped = true),
    );
    await tester.pump();

    final (rect, shape) = card(tester, 'Deleted');
    expect(rect.size, const Size(380, 52));
    expect(shape.borderRadius, BorderRadius.circular(8));

    await tester.tap(find.text('Undo'));
    await tester.pump();
    await tester.pump(); // the action follows the frame that drops the card
    expect(tapped, isTrue);
    expect(find.text('Deleted'), findsNothing);
  }, variant: desktop);

  testWidgets('a toast grows for long words, to four fifths of the window', (
    tester,
  ) async {
    await pump(tester);
    showTuiToast(page, title: 'long ' * 60);
    await tester.pump();

    expect(card(tester, 'long ' * 60).$1.width, 640);
    await tester.pump(tuiToastDuration);
  }, variant: desktop);

  testWidgets("a phone's toast takes the width but 16 at each side", (
    tester,
  ) async {
    await pump(tester, size: const Size(393, 800));
    showTuiToast(page, title: 'Saved');
    await tester.pump();

    final (rect, shape) = card(tester, 'Saved');
    expect(rect.width, 361);
    expect(shape.borderRadius, BorderRadius.circular(16));
    await tester.pump(tuiToastDuration);
  }, variant: phone);

  testWidgets("a phone's sheet has the designed corner and handle", (
    tester,
  ) async {
    await pump(tester, size: const Size(393, 800));
    showTuiConfirmSheet(page, title: 'Host key', message: 'Trust it?');
    await tester.pumpAndSettle();

    final (rect, shape) = card(tester, 'Host key');
    expect(
      shape.borderRadius,
      const BorderRadius.vertical(top: Radius.circular(24)),
    );
    expect(rect.bottom, 800);
    // Nothing square is painted behind the card's corners.
    expect(
      tester
          .widget<Material>(
            find
                .descendant(
                  of: find.byType(BottomSheet),
                  matching: find.byType(Material),
                )
                .first,
          )
          .color,
      Colors.transparent,
    );
    final handle = tester.getRect(
      find.descendant(
        of: find.byType(TuiSheetHandle),
        matching: find.byType(Container),
      ),
    );
    expect(handle.size, const Size(36, 5));
    expect(handle.top - rect.top, 8);
    expect(
      tester.getTopLeft(find.text('Host key')),
      rect.topLeft + const Offset(20, 26),
    );
  }, variant: phone);

  testWidgets('a tooltip is a rounded card in the ink of the text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: TermulTheme.of(palette),
        home: const Scaffold(
          body: Center(
            child: TuiTooltip(message: 'Close tab', child: Text('x-btn')),
          ),
        ),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('x-btn')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Close tab'), findsNothing);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Close tab'), findsOneWidget);

    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    final decoration = tooltip.decoration! as BoxDecoration;
    expect(decoration.color, palette.text);
    expect(decoration.borderRadius, BorderRadius.circular(6));
    expect(decoration.border, isNull);
    expect(tooltip.textStyle!.color, palette.bg);
  }, variant: desktop);
}
