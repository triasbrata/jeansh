import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_chat.dart';
import 'package:sshbox/src/ui/termul/tui_checkbox.dart';
import 'package:sshbox/src/ui/termul/tui_chrome.dart';
import 'package:sshbox/src/ui/termul/tui_dropdown.dart';
import 'package:sshbox/src/ui/termul/tui_field.dart';
import 'package:sshbox/src/ui/termul/tui_menu.dart';
import 'package:sshbox/src/ui/termul/tui_progress.dart';
import 'package:sshbox/src/ui/termul/tui_sheet.dart';
import 'package:sshbox/src/ui/termul/tui_switch.dart';

void main() {
  const p = TermulPalette.paper;

  Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
    MaterialApp(
      theme: TermulTheme.of(p),
      home: Scaffold(body: Center(child: child)),
    ),
  );

  testWidgets('a field label is drawn as written', (tester) async {
    await pump(
      tester,
      Column(
        children: [
          TuiField(label: 'Host name', controller: TextEditingController()),
          const TuiDropdown<int>(label: 'Jump host', value: null, options: []),
          const TuiProgress(label: 'Copying files'),
        ],
      ),
    );

    for (final label in ['Host name', 'Jump host', 'Copying files']) {
      expect(find.text(label), findsOneWidget);
      expect(find.text(label.toUpperCase()), findsNothing);
    }
  });

  testWidgets('a menu item is drawn as written', (tester) async {
    late BuildContext host;
    await pump(
      tester,
      Builder(
        builder: (context) {
          host = context;
          return const SizedBox.shrink();
        },
      ),
    );
    showTuiMenu<int>(
      host,
      at: const Offset(20, 20),
      entries: const [
        TuiMenuHeader('Branches'),
        TuiMenuItem(value: 1, label: 'Rename tab…'),
      ],
    );
    await tester.pumpAndSettle();

    expect(find.text('Rename tab…'), findsOneWidget);
    expect(find.text('RENAME TAB…'), findsNothing);
    // A menu's header is one of the design's small capitals.
    expect(find.text('BRANCHES'), findsOneWidget);
  });

  testWidgets('sidebar section headers stay as designed', (tester) async {
    await pump(
      tester,
      const Column(
        children: [
          Expanded(
            child: TuiChatSessionList(
              sessions: [
                TuiChatSession(
                  id: 'a',
                  title: 'One',
                  kind: TuiChatSessionKind.running,
                ),
              ],
            ),
          ),
          TuiSectionLabel('Recent sessions'),
        ],
      ),
    );

    // The sidebar's are small capitals; a page's header is as written.
    expect(find.text('RUNNING'), findsOneWidget);
    expect(find.text('Recent sessions'), findsOneWidget);
    expect(find.text('RECENT SESSIONS'), findsNothing);
  });

  testWidgets('a field is 36 high, ringed only while it is typed in', (
    tester,
  ) async {
    await pump(
      tester,
      TuiField(
        label: 'Password',
        controller: TextEditingController(),
        suffix: IconButton(
          icon: const Icon(Icons.visibility),
          onPressed: () {},
        ),
      ),
    );
    final box = find.byType(TextField);
    expect(tester.getSize(box).height, moreOrLessEquals(36, epsilon: .5));

    InputBorder edge() {
      final decoration = tester.widget<TextField>(box).decoration!;
      return (decoration.border! as WidgetStateInputBorder).resolve({});
    }

    expect((edge() as OutlineInputBorder).borderRadius, TermulInputs.radius);
    final ring = paints
      ..something(
        (method, arguments) =>
            method == #drawRRect &&
            (arguments[1] as Paint).color.toARGB32() ==
                TermulInputs.ring(p).toARGB32(),
      );
    expect(box, isNot(ring));
    await tester.tap(box);
    await tester.pumpAndSettle();
    expect(box, ring);
  });

  testWidgets('a switch is a pill with a finger-sized target', (tester) async {
    var on = false;
    await pump(
      tester,
      StatefulBuilder(
        builder: (context, setState) =>
            TuiSwitch(value: on, onChanged: (v) => setState(() => on = v)),
      ),
    );
    final target = tester.getRect(find.byType(TuiSwitch));
    expect(target.height, 28);
    // The pill is 36 wide at the right of it; a tap left of it counts.
    await tester.tapAt(target.centerLeft + const Offset(2, 0));
    expect(on, isTrue);
  });

  testWidgets('a checkbox has round corners', (tester) async {
    await pump(tester, TuiCheckbox(value: false, onChanged: (_) {}));
    final shape =
        tester
                .widget<AnimatedContainer>(find.byType(AnimatedContainer))
                .decoration!
            as BoxDecoration;
    expect(shape.borderRadius, BorderRadius.circular(4));
    expect(tester.getSize(find.byType(TuiCheckbox)), const Size(16, 16));
  });

  Future<TestGesture> mouse(WidgetTester tester) async {
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    return gesture;
  }

  /// The highlight behind [row], if it is lit.
  Finder light(Finder row) => find.descendant(
    of: find.ancestor(of: row, matching: find.byType(TuiRowLight)),
    matching: find.byType(DecoratedBox),
  );

  Color fillOf(WidgetTester tester, Finder box) =>
      (tester.widget<DecoratedBox>(box).decoration as BoxDecoration).color!;

  testWidgets('a closed dropdown is a rounded box, edged by its state', (
    tester,
  ) async {
    await pump(
      tester,
      TuiDropdown<int>(
        label: 'Jump host',
        value: 1,
        searchable: false,
        options: const [
          TuiDropdownOption(value: 1, label: 'bastion'),
          TuiDropdownOption(value: 2, label: 'edge-west'),
        ],
        onChanged: (_) {},
      ),
    );
    final box = find.byType(AnimatedContainer);
    BoxDecoration decoration() =>
        tester.widget<AnimatedContainer>(box).decoration! as BoxDecoration;
    Color edge() => (decoration().border! as Border).top.color;

    expect(tester.getSize(box).height, 36);
    expect(decoration().borderRadius, TermulInputs.radius);
    expect(edge(), p.border);
    expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);

    final pointer = await mouse(tester);
    await pointer.moveTo(tester.getCenter(box));
    await tester.pumpAndSettle();
    expect(edge(), TermulInputs.strong(p));
    await pointer.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(edge(), p.border);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(edge(), p.accent);
    await tester.tap(box);
    await tester.pumpAndSettle();
    expect(edge(), p.accent);
    expect(find.byIcon(Icons.keyboard_arrow_up), findsOneWidget);

    // The open list: rows 32 high, the picked one lit 4 in, its check at the
    // right.
    final row = find.ancestor(
      of: find.text('edge-west'),
      matching: find.byType(InkWell),
    );
    final picked = find.ancestor(
      of: find.text('bastion').last,
      matching: find.byType(InkWell),
    );
    expect(tester.getSize(row).height, 32);
    expect(light(find.text('edge-west')), findsNothing);
    final lit = tester.getRect(light(find.text('bastion').last));
    expect(lit.left, tester.getRect(picked).left + 4);
    expect(lit.right, tester.getRect(picked).right - 4);
    expect(
      tester.getCenter(find.text('✓')).dx,
      greaterThan(tester.getRect(find.text('bastion').last).right),
    );
  });

  testWidgets('a menu row is 32 high, lit inset, its check at the right', (
    tester,
  ) async {
    late BuildContext host;
    await pump(
      tester,
      Builder(
        builder: (context) {
          host = context;
          return const SizedBox.shrink();
        },
      ),
    );
    showTuiMenu<int>(
      host,
      at: const Offset(20, 20),
      entries: const [
        TuiMenuItem(value: 1, label: 'Word wrap', checked: true),
        TuiMenuItem(value: 2, label: 'Delete', destructive: true),
      ],
    );
    await tester.pumpAndSettle();

    Finder item(String label) => find.widgetWithText(PopupMenuItem<int>, label);
    final wrap = tester.getRect(item('Word wrap'));
    expect(wrap.height, 32);
    expect(wrap.width, greaterThanOrEqualTo(240));
    // With no icon in the menu, the words start at the icon's place.
    expect(tester.getRect(find.text('Word wrap')).left, wrap.left + 14);
    expect(tester.getRect(find.text('✓')).right, wrap.right - 14);
    expect(light(find.text('Word wrap')), findsNothing);

    final pointer = await mouse(tester);
    await pointer.moveTo(wrap.center);
    await tester.pumpAndSettle();
    final lit = light(find.text('Word wrap'));
    expect(
      tester.getRect(lit),
      Rect.fromLTRB(wrap.left + 4, wrap.top, wrap.right - 4, wrap.bottom),
    );
    expect(fillOf(tester, lit), TermulInputs.lit(p));
    await pointer.moveTo(tester.getCenter(item('Delete')));
    await tester.pumpAndSettle();
    expect(
      fillOf(tester, light(find.text('Delete'))),
      TermulInputs.lit(p, danger: true),
    );

    // The keyboard lights the row it is on.
    await pointer.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(light(find.text('Word wrap')), findsOneWidget);
    expect(light(find.text('Delete')), findsNothing);
  });

  testWidgets('a sheet option is 42 high, its icon 20 and its words 16', (
    tester,
  ) async {
    await pump(
      tester,
      const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TuiSheetOption(label: 'Rename', leading: Icon(Icons.edit)),
          TuiSheetOption(label: 'Wrap', selected: true),
        ],
      ),
    );
    final row = find.widgetWithText(TuiSheetOption, 'Rename');
    expect(tester.getSize(row).height, 42);
    expect(tester.getSize(find.byIcon(Icons.edit)), const Size(20, 20));
    final label = tester.widget<Text>(find.text('Rename'));
    expect(label.style!.fontSize, 16);
    expect(label.style!.fontWeight, FontWeight.w400);
    expect(
      tester.getRect(find.text('✓')).left,
      greaterThan(tester.getRect(find.text('Wrap')).right),
    );
  });
}
