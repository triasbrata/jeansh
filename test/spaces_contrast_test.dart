import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/terminal_schemes.dart';
import 'package:sshbox/src/ui/tui.dart';

/// The pairs of the Spaces theme that are too faint, as they are drawn: empty
/// when the theme meets the bars. 7:1 for terminal text, 4.5:1 for UI text
/// and the ANSI colours, 3:1 for dim text, icons and borders that carry
/// meaning. Black, white and the hairlines are left out: programs paint
/// backgrounds with the first two, and a hairline says nothing by itself.
List<String> _faint(Brightness brightness) {
  final scheme = terminalSchemes.firstWhere((s) => s.id == 'spaces');
  final faint = <String>[];
  void bar(String what, Color ink, Color ground, double least) {
    final ratio = tuiContrast(ink, ground, over: ground);
    if (ratio < least) {
      faint.add('$what ${ratio.toStringAsFixed(2)} < $least');
    }
  }

  final t = scheme.terminal(brightness);
  final selected = Color.alphaBlend(t.selection, t.background);
  bar('terminal text', t.foreground, t.background, 7);
  bar('selected terminal text', t.foreground, selected, 7);
  bar('terminal cursor', t.cursor, t.background, 3);
  bar('terminal bright black', t.brightBlack, t.background, 3);
  for (final (name, color) in [
    ('red', t.red),
    ('green', t.green),
    ('yellow', t.yellow),
    ('blue', t.blue),
    ('magenta', t.magenta),
    ('cyan', t.cyan),
    ('bright red', t.brightRed),
    ('bright green', t.brightGreen),
    ('bright yellow', t.brightYellow),
    ('bright blue', t.brightBlue),
    ('bright magenta', t.brightMagenta),
    ('bright cyan', t.brightCyan),
  ]) {
    bar('terminal $name', color, t.background, 4.5);
  }

  final p = scheme.palette(brightness);
  for (final (layer, ground) in [
    ('page', p.bg),
    ('card', p.panel),
    ('sidebar', p.sidebar),
    ('raised', p.surface),
    ('selected on page', Color.alphaBlend(p.selection, p.bg)),
    ('selected on card', Color.alphaBlend(p.selection, p.panel)),
    ('selected on sidebar', Color.alphaBlend(p.selection, p.sidebar)),
  ]) {
    for (final (name, ink) in [
      ('text', p.text),
      ('muted', p.muted),
      ('accent', p.accent),
      ('deep', p.deep),
      ('red', p.red),
      ('green', p.green),
      ('yellow', p.yellow),
      ('blue', p.blue),
      ('magenta', p.magenta),
      ('cyan', p.cyan),
    ]) {
      bar('$name on $layer', ink, ground, 4.5);
    }
    bar('dim on $layer', p.dim, ground, 3);
  }
  // On a raised surface only an icon is drawn selected: the editor's toolbar.
  bar(
    'selected icon on raised',
    p.accent,
    Color.alphaBlend(p.selection, p.surface),
    3,
  );

  // The borders that carry meaning, as the app's theme sets them.
  final theme = jeanshTheme(p);
  final field = theme.inputDecorationTheme;
  bar('focused field', field.focusedBorder!.borderSide.color, p.panel, 3);
  bar('field in error', field.errorBorder!.borderSide.color, p.panel, 3);
  bar('checkbox', theme.checkboxTheme.side!.color, p.panel, 3);
  // The focused pane of a split (tui_split.dart).
  bar('focused pane', p.accent.withValues(alpha: .75), t.background, 3);

  // A button's word on its fill, at rest, under the pointer and held down.
  for (final (name, button) in [
    // Spaces dark's filled buttons are left to their board (#935), which
    // draws white on them, under these bars.
    if (brightness == Brightness.light) ...[
      ('primary', TermulButtons.primary(p)),
      ('danger', TermulButtons.danger(p)),
    ],
    ('secondary', TermulButtons.secondary(p)),
    ('ghost', TermulButtons.ghost(p)),
  ]) {
    for (final (state, fill, ink) in [
      ('at rest', button.fill, button.ink),
      ('hovered', button.hover, button.hoverInk),
      ('pressed', button.pressed, button.hoverInk),
    ]) {
      bar('$name button $state', ink, Color.alphaBlend(fill, p.panel), 4.5);
    }
  }
  return faint;
}

void main() {
  test('Spaces light meets the contrast bars', () {
    expect(_faint(Brightness.light), isEmpty);
    // Darkened to read, the accent is still the token's lavender.
    final accent = terminalSchemes.first.palette(Brightness.light).accent;
    expect(
      HSLColor.fromColor(accent).hue,
      closeTo(HSLColor.fromColor(spacesLight.accent).hue, 2),
    );
  });

  test('Spaces dark meets them too', () {
    expect(_faint(Brightness.dark), isEmpty);
  });
}
