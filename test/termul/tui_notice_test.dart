import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/tui.dart';

Widget _wrap(TermulPalette palette, Widget child) => MaterialApp(
  theme: jeanshTheme(palette),
  home: Scaffold(
    body: Padding(
      padding: const EdgeInsets.all(16),
      child: SizedBox(width: 280, child: child),
    ),
  ),
);

void main() {
  group('TuiNotice', () {
    for (final palette in [TermulPalette.paper, TermulPalette.paperDark]) {
      final mode = palette.isLight ? 'light' : 'dark';

      testWidgets('builds on TuiBlock with tone colours ($mode)', (
        tester,
      ) async {
        for (final tone in TuiNoticeTone.values) {
          await tester.pumpWidget(
            _wrap(
              palette,
              TuiNotice(
                icon: Icons.warning_amber_rounded,
                title: 'Notice ${tone.name}',
                detail: 'Some detail',
                tone: tone,
              ),
            ),
          );
          final p = TermulThemeData.of(
            tester.element(find.byType(TuiNotice)),
          ).palette;
          final block = tester.widget<TuiBlock>(find.byType(TuiBlock));
          final icon = tester.widget<Icon>(
            find.byIcon(Icons.warning_amber_rounded),
          );
          final (expectedBorder, expectedIcon) = switch (tone) {
            TuiNoticeTone.neutral => (p.border, p.dim),
            TuiNoticeTone.warning => (p.yellow, p.yellow),
            TuiNoticeTone.danger => (p.red, p.red),
          };
          expect(block.edge, expectedBorder, reason: 'border for $tone ($mode)');
          expect(icon.color, expectedIcon, reason: 'icon for $tone ($mode)');
        }
      });
    }

    testWidgets('renders leading widget, optional detail, and actions', (
      tester,
    ) async {
      var first = 0;
      var second = 0;
      await tester.pumpWidget(
        _wrap(
          TermulPalette.mocha,
          TuiNotice(
            leading: const SizedBox.square(
              dimension: 16,
              child: TuiSpinner(size: 14),
            ),
            title: 'Waiting',
            actions: [
              TuiButton(label: 'Retry', onPressed: () => first++),
              TuiButton(
                label: 'Pick folder',
                variant: TuiButtonVariant.secondary,
                onPressed: () => second++,
              ),
            ],
          ),
        ),
      );
      expect(find.byType(TuiSpinner), findsOneWidget);
      expect(find.text('Waiting'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.tap(find.text('Pick folder'));
      expect(first, 1);
      expect(second, 1);
    });
  });

  group('TuiInput dense', () {
    testWidgets('fits in a 30px row on desktop and 44px on touch', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'main.dart');
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrap(
          TermulPalette.mocha,
          TuiInput(
            controller: controller,
            prompt: '',
            dense: true,
            leading: const Icon(Icons.insert_drive_file_outlined, size: 15),
          ),
        ),
      );
      expect(
        tester.getSize(find.byType(TuiInput)).height,
        lessThanOrEqualTo(30),
      );

      await tester.pumpWidget(
        _wrap(
          TermulPalette.mocha,
          TuiInput(
            controller: controller,
            prompt: '',
            dense: true,
            touch: true,
            leading: const Icon(Icons.insert_drive_file_outlined, size: 15),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(TuiInput)).height,
        greaterThanOrEqualTo(44),
      );
    });
  });
}
