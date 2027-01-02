import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/db_states.dart';
import 'package:sshbox/src/ui/termul/components.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';

void main() {
  group('DbStateMessage', () {
    testWidgets('uses theme text styles for empty and failed states', (
      t,
    ) async {
      for (final palette in [TermulPalette.paper, TermulPalette.mocha]) {
        final theme = TermulTheme.of(palette);
        for (final isError in [false, true]) {
          await t.pumpWidget(
            MaterialApp(
              key: ValueKey((palette, isError)),
              theme: theme,
              home: Scaffold(
                body: DbStateMessage(
                  icon: isError ? Icons.error_outline : Icons.inbox_outlined,
                  title: isError ? 'Failed to load' : 'Nothing here',
                  text: 'Check the connection and try again.',
                  error: isError,
                  action: TuiButton(label: 'Retry', onPressed: () {}),
                ),
              ),
            ),
          );

          final titleText = t.widget<Text>(
            find.text(isError ? 'Failed to load' : 'Nothing here'),
          );
          final bodyText = t.widget<Text>(
            find.text('Check the connection and try again.'),
          );
          final icon = t.widget<Icon>(
            find.byIcon(isError ? Icons.error_outline : Icons.inbox_outlined),
          );

          expect(
            titleText.style?.fontSize,
            theme.textTheme.bodyLarge?.fontSize,
          );
          expect(titleText.style?.color, palette.text);
          expect(
            bodyText.style?.fontSize,
            theme.textTheme.bodyMedium?.fontSize,
          );
          expect(bodyText.style?.fontSize, isNot(12.5));
          expect(bodyText.style?.color, palette.muted);
          expect(icon.color, isError ? palette.red : palette.dim);
          expect(find.widgetWithText(TuiButton, 'Retry'), findsOneWidget);
        }
      }
    });
  });

  group('DbSkeleton', () {
    testWidgets('renders caption, rows, and optional trailing', (t) async {
      await t.pumpWidget(
        MaterialApp(
          theme: TermulTheme.of(TermulPalette.mocha),
          home: Scaffold(
            body: DbSkeleton(
              caption: 'Loading tables…',
              rows: 3,
              trailing: TuiButton(label: 'Cancel', onPressed: () {}),
            ),
          ),
        ),
      );

      expect(find.text('○ Loading tables…'), findsOneWidget);
      expect(find.widgetWithText(TuiButton, 'Cancel'), findsOneWidget);
      expect(find.byType(FractionallySizedBox), findsNWidgets(3));
    });
  });

  group('DbErrorBanner', () {
    testWidgets('renders error message, optional action, and copies text', (
      t,
    ) async {
      String? copied;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await t.pumpWidget(
        MaterialApp(
          theme: TermulTheme.of(TermulPalette.mocha),
          home: Scaffold(
            body: DbErrorBanner(
              message: 'permission denied',
              action: TuiButton(label: 'Refresh', onPressed: () {}),
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('db-error-text')), findsOneWidget);
      expect(find.text('permission denied'), findsOneWidget);
      expect(find.widgetWithText(TuiButton, 'Refresh'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('db-error-copy')));
      await t.pump();
      expect(copied, 'permission denied');
    });
  });
}
