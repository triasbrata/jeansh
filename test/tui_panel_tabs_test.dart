import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/terminal_schemes.dart';
import 'package:sshbox/src/ui/tui.dart';

/// Terminal showing, Processes with [count] beside it.
class _Host extends StatefulWidget {
  const _Host({
    super.key,
    required this.count,
    required this.iconsOnly,
    this.picked = 0,
  });

  final int count;
  final bool iconsOnly;
  final int picked;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late int index = widget.picked;

  @override
  Widget build(BuildContext context) => TuiPanelTabs(
    size: TuiButtonSize.small,
    compact: true,
    iconsOnly: widget.iconsOnly,
    tabs: [
      (label: 'Terminal', icon: Icons.terminal, count: 0, counted: 'open'),
      (
        label: 'Processes',
        icon: Icons.play_circle_outline,
        count: widget.count,
        counted: 'running',
      ),
    ],
    index: index,
    onChanged: (i) => setState(() => index = i),
  );
}

Future<void> _pump(
  WidgetTester tester, {
  int count = 5,
  bool iconsOnly = false,
  int picked = 0,
  double scale = 1,
  TermulPalette palette = TermulPalette.paper,
}) => tester.pumpWidget(
  MaterialApp(
    theme: jeanshTheme(palette),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: _Host(
          key: ValueKey((count, iconsOnly, picked, palette)),
          count: count,
          iconsOnly: iconsOnly,
          picked: picked,
        ),
      ),
    ),
  ),
);

Finder _tab(String label) =>
    find.byWidgetPredicate((w) => w is TuiButton && w.label == label);

int _picked(WidgetTester tester) =>
    tester.state<_HostState>(find.byType(_Host)).index;

void main() {
  for (final iconsOnly in [false, true]) {
    final how = iconsOnly ? 'icons only' : 'words';

    testWidgets('the count is in its tab, $how: a click on it picks the tab', (
      tester,
    ) async {
      await _pump(tester, iconsOnly: iconsOnly);
      final number = find.text('5');
      expect(
        find.descendant(of: _tab('Processes'), matching: number),
        findsOneWidget,
      );
      // After what names the tab.
      final named = iconsOnly
          ? find.byIcon(Icons.play_circle_outline)
          : find.text('Processes');
      expect(
        tester.getRect(number).left,
        greaterThan(tester.getRect(named).right),
      );
      await tester.tapAt(tester.getCenter(number));
      await tester.pump();
      expect(_picked(tester), 1);
    });

    testWidgets('a screen reader hears one thing, $how', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pump(tester, iconsOnly: iconsOnly);
      expect(
        find.bySemanticsLabel(RegExp('Processes|running|items|5')),
        findsOneWidget,
      );
      final data = tester
          .getSemantics(find.bySemanticsLabel('Processes, 5 running'))
          .getSemanticsData();
      expect(data.label, 'Processes, 5 running');
      expect(data.tooltip, isEmpty);
      expect(find.bySemanticsLabel('Terminal'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('0 shows nothing, 120 reads 99+, $how, and the height is the '
        'same', (tester) async {
      await _pump(tester, count: 0, iconsOnly: iconsOnly);
      expect(find.text('0'), findsNothing);
      final bare = tester.getSize(_tab('Processes'));
      await _pump(tester, count: 5, iconsOnly: iconsOnly);
      expect(tester.getSize(_tab('Processes')).height, bare.height);
      expect(tester.getSize(_tab('Processes')).width, greaterThan(bare.width));
      await _pump(tester, count: 120, iconsOnly: iconsOnly);
      expect(find.text('99+'), findsOneWidget);
      expect(tester.getSize(_tab('Processes')).height, bare.height);
    });

    testWidgets('text size 2 does not overflow or grow with a count, $how', (
      tester,
    ) async {
      await _pump(tester, count: 0, iconsOnly: iconsOnly, scale: 2);
      final bare = tester.getSize(_tab('Processes')).height;
      await _pump(tester, count: 120, iconsOnly: iconsOnly, scale: 2);
      expect(tester.takeException(), isNull);
      expect(tester.getSize(_tab('Processes')).height, bare);
    });
  }

  testWidgets('the number is quiet and reads at 4.5:1 in every theme, picked '
      'or not', (tester) async {
    final palettes = {
      TermulPalette.paper,
      for (final scheme in <TerminalScheme?>[null, ...terminalSchemes])
        for (final brightness in Brightness.values)
          termulPaletteOf(scheme, brightness),
    };
    for (final p in palettes) {
      for (final picked in [0, 1]) {
        await _pump(tester, picked: picked, palette: p);
        // The theme's own change is animated.
        await tester.pumpAndSettle();
        final badge = find.byType(TuiCountBadge);
        final ground =
            (tester
                        .widget<Container>(
                          find.descendant(
                            of: badge,
                            matching: find.byType(Container),
                          ),
                        )
                        .decoration!
                    as BoxDecoration)
                .color!;
        expect(ground.a, lessThan(.2), reason: 'no fill of the accent');
        final ink = tester.widget<Text>(find.text('5')).style!.color!;
        final under = tester.widget<TuiCountBadge>(badge).on;
        for (final page in [p.bg, p.panel, p.sidebar]) {
          expect(
            tuiContrast(
              ink,
              Color.alphaBlend(ground, Color.alphaBlend(under, page)),
            ),
            greaterThanOrEqualTo(4.5),
            reason: 'picked $picked on $page: ink $ink',
          );
        }
      }
    }
  });
}
