import 'package:flutter/material.dart';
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
}
