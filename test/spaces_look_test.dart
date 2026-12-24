import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/settings_index.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/terminal_schemes.dart';
import 'package:sshbox/src/ui/tui.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => uiFont.value = UiFont.inter);

  test('with nothing chosen the app is the v2 design\'s: lavender on navy, '
      'words in Inter, code in the terminal\'s font', () async {
    final look = AppTheme.defaults;
    expect(look.scheme.id, 'spaces');
    final p = look.scheme.palette(Brightness.dark);
    // The accent is the token's, lifted a hair to read on every layer.
    expect(look.scheme.accent, const Color(0xFF9D90FF));
    expect(spacesDark.accent, const Color(0xFF9D90FF));
    expect(p.accent.b, 1);
    expect(p.bg, const Color(0xFF1F1E26));
    expect(p.sidebar, const Color(0xFF1B1A22));
    expect(
      look.scheme.terminal(Brightness.dark).background,
      const Color(0xFF121118),
    );

    await uiFont.load();
    final text = jeanshTheme(p).textTheme;
    expect(text.bodyMedium!.fontFamily, 'Inter');
    expect(text.bodyMedium!.letterSpacing, 0);
    expect(text.titleMedium!.fontFamily, 'Inter');
    expect(TermulFonts.mono, terminalSettings.value.fontFamily);
  });

  test('the green theme and the monospace UI font are still there to pick, '
      'and are kept', () async {
    final green = terminalSchemes.firstWhere((s) => s.id == 'clode');
    expect(green.name, 'Jeansh');
    expect(green.accent, const Color(0xFF4CC38A));

    await uiFont.choose(UiFont.mono);
    final again = UiFontSetting();
    await again.load();
    expect(again.value, UiFont.mono);
    final text = jeanshTheme(green.palette(Brightness.dark)).textTheme;
    expect(text.bodyMedium!.fontFamily, terminalSettings.value.fontFamily);
    expect(text.bodyMedium!.letterSpacing, isNot(0));

    expect(settingsIndex.map((e) => e.id), contains('theme.uiFont'));
  });

  test('a theme chosen before stays chosen', () async {
    SharedPreferences.setMockInitialValues({'sshbox.theme.scheme': 'clode'});
    final theme = AppTheme();
    await theme.load();
    expect(theme.value.scheme.id, 'clode');
  });
}
