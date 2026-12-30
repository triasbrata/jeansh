// What a test holds a dialog to (#1161): the design's card, on the theme's
// scrim, its body scrolling in a short window.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_dialog.dart';

/// The two themes each dialog is checked in.
const dialogPalettes = {
  'dark': TermulPalette.mocha,
  'light': TermulPalette.paper,
};

Finder _frame() => find.byType(TuiDialogFrame).last;

/// The top dialog is the shared card, on the theme's scrim.
void expectDialogCard(WidgetTester tester, TermulPalette palette) {
  final card = tester.widget<Material>(
    find
        .descendant(
          of: find.descendant(of: _frame(), matching: find.byType(TuiRaised)),
          matching: find.byType(Material),
        )
        .first,
  );
  final shape = card.shape! as RoundedRectangleBorder;
  expect(shape.borderRadius, TermulCards.dialogRadius);
  expect(shape.side.color, palette.border);
  expect(card.color, palette.panel);
  expect(
    tester.widget<ModalBarrier>(find.byType(ModalBarrier).last).color,
    TermulCards.scrim(palette),
  );
}

/// The window is too short for the top dialog: its body scrolls to the end,
/// fading at an edge with more beyond it, and [stays] do not move.
Future<void> expectBodyScrolls(WidgetTester tester, List<Finder> stays) async {
  expect(tester.takeException(), isNull);
  final body = find.descendant(
    of: _frame(),
    matching: find.byType(TuiDialogScroll),
  );
  Finder more(String edge) => find.descendant(
    of: body,
    matching: find.byKey(ValueKey('dialog-more-$edge')),
  );
  final position = tester
      .state<ScrollableState>(
        find.descendant(of: body, matching: find.byType(Scrollable)).first,
      )
      .position;
  // A field that took the keyboard may have scrolled itself into view.
  position.jumpTo(0);
  await tester.pump();
  await tester.pump();
  expect(more('below'), findsOneWidget);
  expect(more('above'), findsNothing);
  final window = tester.view.physicalSize / tester.view.devicePixelRatio;
  List<Rect> where() => [for (final stay in stays) tester.getRect(stay)];
  final before = where();
  for (final rect in before) {
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(window.height));
  }
  position.jumpTo(position.maxScrollExtent);
  await tester.pump();
  await tester.pump();
  expect(more('below'), findsNothing);
  expect(more('above'), findsOneWidget);
  expect(where(), before);
}
