import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/terminal_schemes.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_button.dart';
import 'package:sshbox/src/ui/termul/tui_tooltip.dart';
import 'package:sshbox/src/ui/tui.dart' show jeanshTheme, termulPaletteOf;

void main() {
  Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
    MaterialApp(
      theme: TermulTheme.of(TermulPalette.paper),
      home: Scaffold(body: Center(child: child)),
    ),
  );

  BoxDecoration shape(WidgetTester tester, Finder button) =>
      tester
              .widget<AnimatedContainer>(
                find.descendant(
                  of: button,
                  matching: find.byType(AnimatedContainer),
                ),
              )
              .decoration!
          as BoxDecoration;

  testWidgets('a label is drawn as written', (tester) async {
    await pump(tester, TuiButton(label: 'Add host', onPressed: () {}));

    expect(find.text('Add host'), findsOneWidget);
    expect(find.text('ADD HOST'), findsNothing);
    expect(find.bySemanticsLabel('Add host'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('Add host')).style!.fontWeight,
      FontWeight.w600,
    );
  });

  testWidgets('the corner is 8 in every variant', (tester) async {
    await pump(
      tester,
      Column(
        children: [
          for (final variant in TuiButtonVariant.values)
            TuiButton(label: variant.name, variant: variant, onPressed: () {}),
          TuiButton(label: 'icon', icon: Icons.add, onPressed: () {}),
        ],
      ),
    );

    for (final label in [
      for (final variant in TuiButtonVariant.values) variant.name,
      'icon',
    ]) {
      final button = find.byWidgetPredicate(
        (w) => w is TuiButton && w.label == label,
      );
      expect(
        shape(tester, button).borderRadius,
        const BorderRadius.all(Radius.circular(8)),
        reason: label,
      );
    }
  });

  testWidgets('each kind takes its colours from the theme', (tester) async {
    const p = TermulPalette.paper;
    await pump(
      tester,
      Column(
        children: [
          for (final variant in TuiButtonVariant.values)
            TuiButton(label: variant.name, variant: variant, onPressed: () {}),
          const TuiButton(label: 'off'),
        ],
      ),
    );
    BoxDecoration of(String label) => shape(
      tester,
      find.byWidgetPredicate((w) => w is TuiButton && w.label == label),
    );

    expect(of('primary').color, p.accent);
    expect(of('secondary').color, p.panel);
    expect((of('secondary').border! as Border).top.color, p.border);
    expect(of('ghost').color, Colors.transparent);
    expect((of('ghost').border! as Border).top.color, Colors.transparent);
    expect(of('danger').color, p.red);
    // Disabled: the same button, faded.
    final faded = tester.widgetList<Opacity>(
      find.ancestor(of: find.text('off'), matching: find.byType(Opacity)),
    );
    expect(faded.map((o) => o.opacity), contains(0.4));
  });

  testWidgets('Spaces dark writes dark ink on its filled buttons', (
    tester,
  ) async {
    TermulPalette dark(String id) => termulPaletteOf(
      terminalSchemes.firstWhere((s) => s.id == id),
      Brightness.dark,
    );
    Future<void> inTheme(TermulPalette p) => tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(p),
        // A new one each time, so the theme does not fade from the last.
        key: ValueKey(p),
        home: Scaffold(
          body: Column(
            children: [
              for (final variant in TuiButtonVariant.values)
                TuiButton(
                  label: variant.name,
                  variant: variant,
                  onPressed: () {},
                ),
              TuiButton(label: 'icon', icon: Icons.add, onPressed: () {}),
            ],
          ),
        ),
      ),
    );
    Color ink(String label) =>
        tester.widget<Text>(find.text(label)).style!.color!;

    const onFill = Color(0xFF16151C);
    final spaces = dark('follow');
    await inTheme(spaces);
    expect(ink('primary'), onFill);
    expect(ink('danger'), onFill);
    expect(tester.widget<Icon>(find.byIcon(Icons.add)).color, onFill);
    expect(ink('secondary'), spaces.text);
    expect(ink('ghost'), spaces.muted);

    // A theme that names no ink keeps the page's colour on its fill.
    final green = dark('clode');
    await inTheme(green);
    expect(ink('primary'), green.bg);
    expect(ink('danger'), green.bg);
  });

  testWidgets(
    'a phone keeps 44 px of height',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester, TuiButton(label: 'Save', onPressed: () {}));

      expect(tester.getSize(find.byType(TuiButton)).height, 44);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('a tablet is not a phone', (tester) async {
    // The test's own window: 800 by 600, on Android.
    await pump(tester, TuiButton(label: 'Save', onPressed: () {}));

    expect(tester.getSize(find.byType(TuiButton)).height, 32);
  });

  testWidgets('a desktop draws the three sizes', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await pump(
      tester,
      Column(
        children: [
          for (final size in TuiButtonSize.values)
            TuiButton(label: size.name, size: size, onPressed: () {}),
          TuiIconButton(icon: '×', tooltip: 'Close', onPressed: () {}),
        ],
      ),
    );

    double height(String label) => tester
        .getSize(
          find.byWidgetPredicate((w) => w is TuiButton && w.label == label),
        )
        .height;
    expect([height('small'), height('medium'), height('large')], [28, 32, 40]);
    expect(tester.getSize(find.byType(TuiIconButton)), const Size(32, 32));
    debugDefaultTargetPlatformOverride = null;
  });
}
