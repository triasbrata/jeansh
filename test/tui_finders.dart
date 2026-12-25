import 'package:flutter/material.dart' show AnimatedContainer, TextField;
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/tui.dart';

/// The termul button whose label is [label] as written, not in the capitals
/// it is drawn in: for a test that reads the button itself, as whether it is
/// enabled. A tap finds it by `find.bySemanticsLabel(label)`, as a screen
/// reader and the e2e flows do.
Finder findTuiButton(String label) => find.byWidgetPredicate(
  (widget) => widget is TuiButton && widget.label == label,
  description: 'TuiButton "$label"',
);

/// The termul switch labelled [label].
Finder findTuiSwitch(String label) => find.byWidgetPredicate(
  (widget) => widget is TuiSwitch && widget.label == label,
  description: 'TuiSwitch "$label"',
);

/// The text field inside the termul field captioned [label].
Finder findTuiField(String label) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => widget is TuiField && widget.label == label,
    description: 'TuiField "$label"',
  ),
  matching: find.byType(TextField),
);

/// What a tap on the termul switch labelled [label] lands on: its track,
/// the only part of it that toggles.
Finder findTuiSwitchTrack(String label) => find.descendant(
  of: findTuiSwitch(label),
  matching: find.byType(AnimatedContainer),
);

/// Turns the host editor's dialog to the tab [title].
Future<void> openHostTab(WidgetTester tester, String title) async {
  final tab = find.bySemanticsLabel('$title tab');
  // The test font is wider than a real one: the last tabs may be scrolled
  // out of the row.
  await tester.ensureVisible(tab);
  await tester.pumpAndSettle();
  await tester.tap(tab);
  await tester.pumpAndSettle();
}

/// The termul button labelled [label], whatever its capitals: for a test that
/// names buttons as it did when they were all drawn in capitals.
Finder findTuiButtonAnyCase(String label) => find.byWidgetPredicate(
  (widget) =>
      widget is TuiButton && widget.label.toLowerCase() == label.toLowerCase(),
  description: 'TuiButton "$label" in any case',
);
