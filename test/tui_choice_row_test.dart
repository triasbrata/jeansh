import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/tui.dart';

Future<void> _pump(WidgetTester tester, List<Widget> rows) => tester.pumpWidget(
  MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: Scaffold(
      body: Column(mainAxisSize: MainAxisSize.min, children: rows),
    ),
  ),
);

void main() {
  testWidgets('a radio row is as tall as a checkbox row, its words as far in', (
    tester,
  ) async {
    for (final touch in [false, true]) {
      await _pump(tester, [
        TuiCheckboxRow(
          value: false,
          onChanged: (_) {},
          label: 'box',
          touch: touch,
          child: const TuiRowWords(title: 'box'),
        ),
        TuiRadioRow(
          selected: false,
          onSelected: () {},
          label: 'radio',
          touch: touch,
        ),
      ]);
      final box = tester.getRect(find.byType(TuiCheckboxRow));
      final radio = tester.getRect(find.byType(TuiRadioRow));
      expect(radio.height, box.height, reason: 'touch: $touch');
      expect(box.height, touch ? 44 : 32);
      expect(
        tester.getTopLeft(find.text('radio')).dx,
        tester.getTopLeft(find.text('box')).dx,
      );
    }
  });

  testWidgets('a radio row is chosen by a tap anywhere and by the keyboard, '
      'and read as one of a group', (tester) async {
    final semantics = tester.ensureSemantics();
    var chosen = 0;
    await _pump(tester, [
      TuiRadioRow(
        selected: true,
        onSelected: () => chosen++,
        label: 'This agent',
        note: 'until it is revoked',
      ),
    ]);
    expect(
      tester.getSemantics(find.byType(TuiRadioRow)),
      isSemantics(
        label: 'This agent, until it is revoked',
        hasCheckedState: true,
        isChecked: true,
        isInMutuallyExclusiveGroup: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    final row = tester.getRect(find.byType(TuiRadioRow));
    await tester.tapAt(row.centerRight - const Offset(4, 0));
    expect(chosen, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(chosen, 2);
    semantics.dispose();
  });

  testWidgets('a row that cannot be chosen takes no tap', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, const [
      TuiRadioRow(selected: false, onSelected: null, label: 'Never'),
      TuiCheckboxRow(
        value: false,
        onChanged: null,
        label: 'Never box',
        child: TuiRowWords(title: 'Never box', muted: true),
      ),
    ]);
    for (final type in [TuiRadioRow, TuiCheckboxRow]) {
      expect(
        tester.getSemantics(find.byType(type)),
        isSemantics(
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
    }
    semantics.dispose();
  });

  testWidgets('a button row names itself by its label alone, keeping its '
      'note as a node inside it', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, [
      TuiRadioRow(
        selected: false,
        onSelected: () {},
        label: 'Small',
        note: 'Compact size.',
        button: true,
        below: const TuiText('Preview', size: 12),
      ),
      TuiCheckboxRow(
        value: true,
        onChanged: (_) {},
        label: 'Red',
        button: true,
        child: const TuiRowWords(
          title: 'Red',
          note: 'Warm colour.',
          separateNote: true,
          below: TuiText('Swatch', size: 12),
        ),
      ),
    ]);
    for (final (label, note) in [
      ('Small', 'Compact size.'),
      ('Red', 'Warm colour.'),
    ]) {
      final node = tester.getSemantics(find.bySemanticsLabel(label));
      expect(node.label, label);
      expect(node.hint, isEmpty);
      expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
      expect(find.bySemanticsLabel(note), findsOneWidget);
    }
    semantics.dispose();
  });
}
