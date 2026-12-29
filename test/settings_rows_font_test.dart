// The words of a Settings row, a segmented choice and a picker's box are the
// app's own, in the font Settings' UI font picks; only what names a terminal
// font is drawn in that font (#1099).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/settings_rows.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/tui.dart';

/// The fonts the pieces of the one text [finder] finds are drawn in.
Set<String?> _families(WidgetTester tester, Finder finder) {
  final found = <String?>{};
  void walk(InlineSpan span, String? inherited) {
    if (span is! TextSpan) return;
    final family = span.style?.fontFamily ?? inherited;
    if (span.text?.isNotEmpty ?? false) found.add(family);
    for (final child in span.children ?? const <InlineSpan>[]) {
      walk(child, family);
    }
  }

  walk(tester.widget<RichText>(finder).text, null);
  return found;
}

Finder _text(String text) => find.text(text, findRichText: true);

Finder _in(Type type, String text) =>
    find.descendant(of: find.byType(type), matching: _text(text));

/// [home] under the app's theme, rebuilt as the app is when the UI font
/// changes.
Future<void> _open(WidgetTester tester, Widget home) async {
  await tester.binding.setSurfaceSize(const Size(1000, 2400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ValueListenableBuilder(
      valueListenable: uiFont,
      builder: (context, _, _) =>
          MaterialApp(theme: jeanshTheme(TermulPalette.paper), home: home),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  const mono = 'Fira Code';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await terminalSettings.load();
    await terminalSettings.choose(family: mono);
  });
  tearDown(() async {
    SharedPreferences.setMockInitialValues({});
    await terminalSettings.load();
    await uiFont.load();
  });

  for (final (font, family) in [(UiFont.inter, 'Inter'), (UiFont.mono, mono)]) {
    testWidgets('with the UI font ${font.name}, a row\'s name and a segmented '
        'choice are in it', (tester) async {
      await uiFont.choose(font);
      await _open(tester, const SettingsPage(initialSection: 'tabs'));

      expect(_families(tester, _text('Tab layout')), {family});
      // The picked segment and the other.
      for (final label in ['Horizontal', 'Vertical']) {
        expect(_families(tester, _in(SegmentedChoice<TabLayout>, label)), {
          family,
        }, reason: label);
      }
    });

    testWidgets('with the UI font ${font.name}, a picker\'s box is in it', (
      tester,
    ) async {
      await uiFont.choose(font);
      await _open(tester, const SettingsPage(initialSection: 'terminal'));

      expect(_families(tester, _in(SelectBox, 'Block')), {family});
    });
  }

  testWidgets('a font picker still draws each font\'s name in that font', (
    tester,
  ) async {
    await uiFont.choose(UiFont.inter);
    await _open(tester, const SettingsPage(initialSection: 'terminal'));

    expect(_families(tester, _text('JetBrains Mono')), {'JetBrains Mono'});
    expect(_families(tester, _text('Cascadia Code')), {'Cascadia Code'});

    // A box that names a font takes it too.
    await _open(
      tester,
      const Scaffold(
        body: SelectBox(
          label: 'Font',
          value: 'JetBrains Mono',
          family: 'JetBrains Mono',
          onTap: null,
        ),
      ),
    );
    expect(_families(tester, _text('JetBrains Mono')), {'JetBrains Mono'});
  });
}
