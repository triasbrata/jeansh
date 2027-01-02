import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/dictation.dart';
import 'package:sshbox/src/ui/agent/agent_composer_extras.dart';
import 'package:sshbox/src/ui/dictation_ui.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_menu.dart';
import 'package:sshbox/src/ui/termul/tui_tooltip.dart';

import 'fake_dictation.dart';

Widget _host(Widget child) => MaterialApp(
  theme: TermulTheme.of(TermulPalette.paper),
  home: Scaffold(body: Center(child: child)),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dictationEngine.value = 'device';
    final device = FakeEngine(onDevice: true);
    final system = FakeEngine(onDevice: false);
    dictationEnginesOverride = [device, system];
  });

  tearDown(() {
    dictationEnginesOverride = null;
    dictationEngine.value = null;
  });

  testWidgets('DictationButton uses TuiIconButton at 16, TuiMenuList for '
      'menu, and a distinct stop button while recording', (tester) async {
    final text = TextEditingController();
    final dictation = Dictation(text, onProblem: (_) {});
    addTearDown(() {
      dictation.dispose();
      text.dispose();
    });

    await tester.pumpWidget(_host(DictationButton(dictation)));
    await tester.pumpAndSettle();

    final button = tester.widget<TuiIconButton>(
      find.byKey(const ValueKey('mic-button')),
    );
    expect(button.iconSize, TermulButtons.icon);
    expect(button.iconSize, 16);

    await tester.longPress(find.byKey(const ValueKey('mic-button')));
    await tester.pumpAndSettle();
    expect(find.byType(TuiMenuList<String>), findsOneWidget);
    expect(find.byKey(const ValueKey('dictation-menu')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('dictation-use-device')),
        matching: find.text('✓'),
      ),
      findsOneWidget,
    );
    expect(find.text('may leave device'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('dictation-use-system')));
    await tester.pumpAndSettle();
    expect(dictationEngine.value, 'system');

    await tester.tap(find.byKey(const ValueKey('mic-button')));
    await tester.pump();
    expect(find.byKey(const ValueKey('mic-button')), findsNothing);
    expect(find.byKey(const ValueKey('dictation-stop')), findsOneWidget);
    dictation.cancel();
    await tester.pump();
  });

  testWidgets('AttachStrip uses one radius (8) for tiles, chips, and +N more', (
    tester,
  ) async {
    List<AttachItem> makeItems() => [
      for (var i = 1; i <= 4; i++)
        AttachItem(
          name: 'f$i.txt',
          subtitle: '1 KB',
          onOpen: () {},
          onRemove: () {},
        ),
    ];

    for (final tiles in [false, true]) {
      await tester.pumpWidget(
        _host(AttachStrip(items: makeItems, tiles: tiles)),
      );
      await tester.pumpAndSettle();

      final itemShape =
          tester
                  .widget<Material>(find.byKey(const ValueKey('attach-f1.txt')))
                  .shape!
              as RoundedRectangleBorder;
      expect(itemShape.borderRadius, TermulInputs.radius);
      expect(itemShape.borderRadius, BorderRadius.circular(8));

      final moreMaterial = find.ancestor(
        of: find.byKey(const ValueKey('attach-more')),
        matching: find.byType(Material),
      );
      final moreShape =
          tester.widget<Material>(moreMaterial.first).shape!
              as RoundedRectangleBorder;
      expect(moreShape.borderRadius, TermulInputs.radius);
      expect(moreShape.borderRadius, BorderRadius.circular(8));

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('attach-f1.txt')),
          matching: find.byType(TuiIconButton),
        ),
        findsOneWidget,
      );
    }
  });
}
