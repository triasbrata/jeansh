// Where Jeansh meets termul, its design system: TUI-Termul/termul at
// 27d94c6fc16502efd103ba217f9e0b52bb164dc5, whose components live in
// termul/ as they are upstream, under its MIT licence (termul/LICENSE).
//
// This file only feeds them: termul's palette tokens grown from each of
// Jeansh's themes, light and dark — termul's own Paper, Paper Dark and
// Phosphor as termul has them — the app's ThemeData built on termul's, and
// termul's licence and credit for the app to show.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../platform.dart';
import 'terminal_schemes.dart';
import 'termul/termul_palette.dart';
import 'termul/termul_theme.dart';
import 'termul/tui_chip.dart';
import 'termul/tui_dropdown.dart';
import 'termul/tui_menu.dart';
import 'termul/tui_on_colour.dart';
import 'termul/tui_text.dart';
import 'termul/tui_tooltip.dart';

export 'termul/components.dart';
export 'termul/termul_palette.dart';
export 'termul/termul_theme.dart';

/// Where Jeansh's look comes from, and who made it: what Settings › About
/// credits.
const termulUrl = 'https://github.com/TUI-Termul/termul';
const termulAuthorUrl = 'https://github.com/iyanqalbi';

/// termul's licence, as its repository states it.
const termulLicense = '''
MIT License

Copyright (c) 2026 TUI-Termul

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.''';

/// Puts [termulLicense] on the licences page beside every package's: the
/// licence asks for its notice in every copy, and a build is one. termul is
/// no package of the build, so nothing else would. Called once, by `main`.
void registerTermulLicense() => LicenseRegistry.addLicense(
  () =>
      Stream.value(const LicenseEntryWithLineBreaks(['termul'], termulLicense)),
);

/// WCAG's contrast ratio between two colours, a translucent one taken over
/// [over] as it would be drawn.
double tuiContrast(Color a, Color b, {Color? over}) {
  if (over != null) {
    a = Color.alphaBlend(a, over);
    b = Color.alphaBlend(b, over);
  }
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

/// [color], lightened on a dark [ground] or darkened on a light one, hue and
/// saturation kept, just until it reads at [ratio] on it. [lighten] names the
/// way instead, and then it ends up on that side of [ground] too.
Color tuiContrasted(Color color, Color ground, double ratio, {bool? lighten}) {
  final up = lighten ?? ground.computeLuminance() < .5;
  bool short(Color c) =>
      tuiContrast(c, ground) < ratio ||
      lighten != null &&
          (c.computeLuminance() > ground.computeLuminance()) != lighten;
  var hsl = HSLColor.fromColor(color);
  while (short(hsl.toColor())) {
    final l = hsl.lightness + (up ? .01 : -.01);
    if (l < 0 || l > 1) break;
    hsl = hsl.withLightness(l);
  }
  return hsl.toColor();
}

/// The v2 design's app colours, as its tokens name them: the card, the
/// raised panels on it, the sidebar behind it and its borders, in lavender.
const spacesDark = TermulPalette(
  bg: Color(0xFF1F1E26),
  panel: Color(0xFF26252F),
  sidebar: Color(0xFF1B1A22),
  surface: Color(0xFF2E2D38),
  border: Color(0xFF2E2D38),
  text: Color(0xFFEDECF4),
  muted: Color(0xFFB3B1C4),
  dim: Color(0xFF8D8BA0),
  accent: Color(0xFF9D90FF),
  deep: Color(0xFFB3A9FF),
  green: Color(0xFF4FD1A0),
  yellow: Color(0xFFF2C14E),
  red: Color(0xFFFF7A93),
  blue: Color(0xFF7AB0FF),
  cyan: Color(0xFF6FDDE0),
  magenta: Color(0xFFC4A7FF),
  selection: Color(0x299D90FF),
  // The window's colour, surface.window: the board's text.on-fill.
  onFill: spacesDarkWindow,
  sunkenFill: spacesDarkWindow,
);

const spacesLight = TermulPalette(
  bg: Color(0xFFFFFFFF),
  panel: Color(0xFFFFFFFF),
  sidebar: Color(0xFFECEAF4),
  surface: spacesLightSunken,
  sunkenFill: spacesLightSunken,
  border: Color(0xFFE6E4EE),
  text: Color(0xFF1B1A22),
  muted: Color(0xFF55536A),
  dim: Color(0xFF6E6C82),
  accent: Color(0xFF6C5CE7),
  deep: Color(0xFF3B2FA0),
  green: Color(0xFF1F9D6B),
  yellow: Color(0xFFC98A12),
  red: Color(0xFFD64561),
  blue: Color(0xFF3B82F6),
  cyan: Color(0xFF0B7478),
  magenta: Color(0xFF7A3FC4),
  selection: Color(0x1F6C5CE7),
);

/// The design's `surface.window`: the ink on the Spaces accent.
const spacesDarkWindow = Color(0xFF16151C);

/// termul's palette for [scheme] in [brightness]. The app's own, whatever
/// terminal theme is picked, is the one for a null [scheme].
///
/// Paper and Phosphor are termul's own palettes, as termul has them. The
/// rest are grown in termul's shape from the theme's terminal colours: the
/// page is the terminal's background, and so are the bars; a light theme's
/// boxes are paper-white over it and a dark one's a step up; hairlines are
/// the ink at 15% or 20%. Every colour that is read as text — the ink's
/// muted and dim greys, the accent, the deep accent and the ANSI colours —
/// is moved away from the page, hue kept, until it reads at 4.5:1 on every
/// layer it can sit on.
TermulPalette termulPaletteOf(TerminalScheme? scheme, Brightness brightness) {
  scheme ??= terminalSchemes.first;
  final light = brightness == Brightness.light;
  final own = switch ((scheme.id, light)) {
    ('follow', true) => spacesLight,
    ('follow', false) => spacesDark,
    ('paper', true) => TermulPalette.paper,
    ('paper', false) => TermulPalette.paperDark,
    ('phosphor', false) => TermulPalette.phosphor,
    _ => null,
  };
  if (own != null) return _readable(own);

  final t = scheme.terminal(brightness);
  final bg = t.background;
  final fg = t.foreground;
  Color mix(double f) => Color.lerp(bg, fg, f)!;
  final panel = light ? Color.lerp(bg, Colors.white, .8)! : mix(.05);
  final accent = scheme.accent;
  return _readable(
    TermulPalette(
      bg: bg,
      panel: panel,
      sidebar: bg,
      surface: light ? panel : mix(.1),
      border: fg.withValues(alpha: light ? .15 : .2),
      text: fg,
      muted: Color.lerp(fg, bg, .2)!,
      dim: Color.lerp(fg, bg, .45)!,
      accent: accent,
      deep: light ? tuiContrasted(accent, bg, 9) : fg,
      green: t.green,
      yellow: t.yellow,
      red: t.red,
      blue: t.blue,
      cyan: t.cyan,
      magenta: t.magenta,
      selection: accent.withValues(alpha: light ? .1 : .2),
    ),
  );
}

/// [p] with every colour read as text pushed to 4.5:1 on each layer.
TermulPalette _readable(TermulPalette p) {
  final grounds = [
    p.bg,
    p.panel,
    p.sidebar,
    p.surface,
    p.sunken,
    Color.alphaBlend(p.selection, p.panel),
    Color.alphaBlend(p.selection, p.bg),
    // The sidebar's selected row: darker than either where the sidebar is not
    // the page's colour, as in Spaces light.
    Color.alphaBlend(p.selection, p.sidebar),
  ];
  Color ink(Color c) {
    for (var i = 0; i < 2; i++) {
      for (final ground in grounds) {
        c = tuiContrasted(c, ground, 4.5);
      }
    }
    return c;
  }

  return TermulPalette(
    bg: p.bg,
    panel: p.panel,
    sidebar: p.sidebar,
    surface: p.surface,
    border: p.border,
    text: ink(p.text),
    muted: ink(p.muted),
    dim: ink(p.dim),
    accent: ink(p.accent),
    deep: ink(p.deep),
    green: ink(p.green),
    yellow: ink(p.yellow),
    red: ink(p.red),
    blue: ink(p.blue),
    cyan: ink(p.cyan),
    magenta: ink(p.magenta),
    selection: p.selection,
    onFill: p.onFill,
    sunkenFill: p.sunkenFill,
  );
}

/// Material's roles filled from [p], for the widgets termul has no
/// component for yet (see the `TODO(termul)` comments), so they sit in the
/// same colours.
ColorScheme termulColorScheme(TermulPalette p) {
  final brightness = p.isLight ? Brightness.light : Brightness.dark;
  Color wash(Color c) => Color.lerp(p.panel, c, .2)!;
  // The ink on a wash, kept at 4.5:1 on it as every ink is on the layers.
  Color on(Color c) => tuiContrasted(p.text, wash(c), 4.5);
  final onAccent = p.isLight ? p.panel : p.bg;
  return ColorScheme(
    brightness: brightness,
    primary: p.accent,
    onPrimary: onAccent,
    primaryContainer: wash(p.accent),
    onPrimaryContainer: on(p.accent),
    secondary: p.deep,
    onSecondary: p.isLight ? p.panel : p.bg,
    secondaryContainer: Color.alphaBlend(p.selection, p.panel),
    onSecondaryContainer: p.text,
    tertiary: p.magenta,
    onTertiary: onAccent,
    tertiaryContainer: wash(p.magenta),
    onTertiaryContainer: on(p.magenta),
    error: p.red,
    onError: onAccent,
    errorContainer: wash(p.red),
    onErrorContainer: on(p.red),
    surface: p.bg,
    onSurface: p.text,
    surfaceDim: p.bg,
    surfaceBright: p.panel,
    surfaceContainerLowest: p.bg,
    surfaceContainerLow: p.sidebar,
    surfaceContainer: p.panel,
    surfaceContainerHigh: p.surface,
    surfaceContainerHighest: p.surface,
    onSurfaceVariant: p.muted,
    outline: p.border,
    outlineVariant: p.border,
    shadow: Colors.black,
    scrim: Colors.black,
    inverseSurface: p.text,
    onInverseSurface: p.bg,
    inversePrimary: Color.lerp(p.accent, p.bg, .5)!,
    surfaceTint: Colors.transparent,
  );
}

/// The app's theme: termul's own ([TermulTheme.of]), with Material's
/// widgets that termul has no component for yet drawn flat, in its colours
/// and with the design's corners.
ThemeData jeanshTheme(TermulPalette p) {
  final base = TermulTheme.of(p);
  final text = base.textTheme;
  final hair = BorderSide(color: p.border);
  // The design's corners ("Spaces · Components"): a button's, a row's or a
  // menu's, and a card's or a dialog's.
  const button = RoundedRectangleBorder(borderRadius: TermulButtons.radius);
  const row = RoundedRectangleBorder(borderRadius: TermulInputs.radius);
  final card = RoundedRectangleBorder(
    borderRadius: TermulCards.dialogRadius,
    side: hair,
  );
  // An icon alone lights up as one square, the same whatever the button's
  // density, padding or constraints; a phone's finger keeps the tap target
  // round it.
  final icon = Size.square(
    isDesktop ? TermulButtons.square : TermulButtons.phoneSquare,
  );
  OutlineInputBorder hairline([Color? color]) => OutlineInputBorder(
    borderRadius: TermulInputs.radius,
    borderSide: BorderSide(color: color ?? p.border),
  );
  final label = text.labelSmall!.copyWith(
    fontWeight: FontWeight.w500,
    letterSpacing: 0.4,
  );
  const buttonPadding = EdgeInsets.symmetric(horizontal: 12, vertical: 6);

  return base.copyWith(
    colorScheme: termulColorScheme(p),
    canvasColor: p.bg,
    highlightColor: p.selection,
    appBarTheme: AppBarTheme(
      backgroundColor: p.bg,
      foregroundColor: p.accent,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      titleTextStyle: text.titleMedium!.copyWith(color: p.accent),
      // Material's own bar hands these to its buttons over iconButtonTheme,
      // so they say what that one does.
      iconTheme: IconThemeData(color: p.muted, size: TermulButtons.icon),
      actionsIconTheme: IconThemeData(color: p.muted, size: TermulButtons.icon),
      shape: Border(bottom: BorderSide(color: p.border)),
    ),
    iconTheme: IconThemeData(color: p.accent),
    cardTheme: CardThemeData(
      color: p.panel,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: card,
    ),
    // TODO(termul): dialogs termul has no TuiDialog shape for yet keep
    // Material's, in TuiDialog's colours.
    dialogTheme: DialogThemeData(
      backgroundColor: p.panel,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(
        borderRadius: TermulCards.dialogRadius,
      ),
      titleTextStyle: text.labelSmall!.copyWith(
        color: p.accent,
        letterSpacing: 0.4,
      ),
      contentTextStyle: text.bodyMedium,
      // TuiDialog is shown with a plain showDialog too.
      barrierColor: TermulCards.scrim(p),
    ),
    // What termul's showTuiSheet leaves to the theme.
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.panel,
      modalBackgroundColor: p.panel,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      modalElevation: 0,
      modalBarrierColor: TermulCards.scrim(p),
      shape: RoundedRectangleBorder(
        borderRadius: TermulCards.sheetRadius,
        side: hair,
      ),
      dragHandleColor: p.dim,
      dragHandleSize: const Size(28, 3),
    ),
    drawerTheme: DrawerThemeData(
      backgroundColor: p.sidebar,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      // Rounded on the side that lies over the page.
      shape: RoundedRectangleBorder(borderRadius: TuiFloat.drawer.radius),
      endShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(
          left: TuiFloat.drawer.radius.topRight,
        ),
        side: hair,
      ),
    ),
    // termul's menu look, for any Material popup left.
    popupMenuTheme: tuiPopupMenuTheme(p),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(p.panel),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: TermulInputs.radius, side: hair),
        ),
      ),
    ),
    // termul's own tooltip, for every Tooltip Material draws too.
    tooltipTheme: tuiTooltipTheme(p),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: button,
        padding: buttonPadding,
        textStyle: label,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: button,
        padding: buttonPadding,
        textStyle: label,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: button,
        side: hair,
        padding: buttonPadding,
        textStyle: label,
      ),
    ),
    // As TuiIconButton beside it: small and grey, and in the accent while the
    // button says it is on (isSelected).
    iconButtonTheme: IconButtonThemeData(
      style:
          IconButton.styleFrom(
            shape: button,
            // The hover and pressed washes are made from this one.
            foregroundColor: p.muted,
            iconSize: TermulButtons.icon,
            fixedSize: icon,
            minimumSize: icon,
            padding: EdgeInsets.zero,
          ).copyWith(
            foregroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.disabled)
                  ? null
                  : states.contains(WidgetState.selected)
                  ? p.accent
                  : p.muted,
            ),
          ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: p.accent,
      foregroundColor: p.isLight ? p.panel : p.bg,
      elevation: 0,
      shape: button,
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: TermulInputs.badgeRadius,
        side: hair,
      ),
      side: hair,
      backgroundColor: p.surface,
      selectedColor: Color.alphaBlend(p.selection, p.panel),
      labelStyle: text.bodySmall,
    ),
    // TuiField's box, for the fields not yet moved to it.
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: p.panel,
      border: hairline(),
      enabledBorder: hairline(),
      focusedBorder: hairline(p.accent),
      errorBorder: hairline(p.deep),
      focusedErrorBorder: hairline(p.deep),
      disabledBorder: hairline(),
      labelStyle: TextStyle(color: p.muted),
      floatingLabelStyle: TextStyle(color: p.accent),
      hintStyle: TextStyle(color: p.dim),
      helperStyle: text.bodySmall!.copyWith(color: p.muted),
      errorStyle: text.bodySmall!.copyWith(color: p.deep),
    ),
    listTileTheme: ListTileThemeData(
      shape: row,
      selectedColor: p.accent,
      selectedTileColor: p.selection,
      iconColor: p.accent,
      titleTextStyle: text.bodyLarge,
      subtitleTextStyle: text.bodySmall!.copyWith(color: p.muted),
    ),
    expansionTileTheme: const ExpansionTileThemeData(
      shape: row,
      collapsedShape: row,
    ),
    checkboxTheme: CheckboxThemeData(
      shape: const RoundedRectangleBorder(
        borderRadius: TermulInputs.checkRadius,
      ),
      side: BorderSide(color: p.dim, width: 1.5),
    ),
    dividerTheme: DividerThemeData(color: p.border, thickness: 1, space: 1),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: p.accent,
      linearTrackColor: p.border,
      circularTrackColor: Colors.transparent,
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: p.accent,
      unselectedLabelColor: p.muted,
      indicatorColor: p.accent,
      dividerColor: p.border,
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.accent,
      selectionColor: p.accent.withValues(alpha: .3),
      selectionHandleColor: p.accent,
    ),
  );
}

/// A word along the top of termul's pages — ← BACK, SAVE — with the name a
/// finder or a screen reader knows it by, [label], as written.
class TermulTextAction extends StatelessWidget {
  const TermulTextAction({
    super.key,
    required this.label,
    required this.text,
    required this.onTap,
    this.color,
    this.mark,
  });

  /// The page's own back, as termul's pages have it.
  factory TermulTextAction.back(BuildContext context) => TermulTextAction(
    label: 'Back',
    text: '← BACK',
    color: TermulThemeData.of(context).palette.dim,
    onTap: () => Navigator.of(context).maybePop(),
  );

  final String label;
  final String text;
  final VoidCallback? onTap;

  /// The accent when left out.
  final Color? color;

  /// A state's dot after the words, which [label] then names.
  final Color? mark;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final words = Text(
      text,
      style: Theme.of(context).textTheme.labelSmall!.copyWith(
        color: onTap == null ? p.dim : color ?? p.accent,
        letterSpacing: 0.4,
      ),
    );
    return TuiTooltip(
      message: label,
      child: Semantics(
        container: true,
        button: true,
        label: label,
        onTap: onTap,
        excludeSemantics: true,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            // Without a dot the words stand alone, so at a large text size
            // they wrap; beside one they are Flexible, to wrap there too.
            child: switch (mark) {
              null => words,
              final mark => Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  Flexible(child: words),
                  TuiDot(color: mark),
                ],
              ),
            },
          ),
        ),
      ),
    );
  }
}

/// A row of an actions menu, for `showActionsAt` and [TuiMenuButton]; one
/// that ends or deletes something is [destructive], in termul's deep ink.
TuiMenuItem<VoidCallback> menuAction(
  String label,
  VoidCallback onTap, {
  bool destructive = false,
  bool enabled = true,
  bool? checked,
  String? shortcut,
  String? tooltip,
  String? line,
}) => TuiMenuItem(
  value: onTap,
  label: label,
  destructive: destructive,
  enabled: enabled,
  checked: checked,
  shortcut: shortcut,
  tooltip: tooltip,
  line: line,
);

/// A page's bar as termul's terminal screen heads itself: an ← in the
/// accent, the title in the ink at body size, the page's own buttons on the
/// right, and a hairline under it. For the pages termul has no screen of
/// its own for; takes what Material's AppBar did, so each page keeps its
/// title, buttons and anything under the bar.
class TuiAppBar extends StatelessWidget implements PreferredSizeWidget {
  const TuiAppBar({
    super.key,
    this.title,
    this.actions = const [],
    this.leading,
    this.automaticallyImplyLeading = true,
    this.toolbarHeight,
    this.bottom,
    this.titleSpacing,
  });

  final Widget? title;
  final List<Widget> actions;
  final Widget? leading;
  final bool automaticallyImplyLeading;
  final double? toolbarHeight;
  final PreferredSizeWidget? bottom;
  final double? titleSpacing;

  double get _height => toolbarHeight ?? 52;

  @override
  Size get preferredSize =>
      Size.fromHeight(_height + 1 + (bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final back =
        leading ??
        (automaticallyImplyLeading && (ModalRoute.of(context)?.canPop ?? false)
            ? TermulTextAction(
                label: 'Back',
                text: '←',
                onTap: () => Navigator.of(context).maybePop(),
              )
            : null);
    return Material(
      color: p.bg,
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: _height,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    if (back != null) ...[
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: back,
                      ),
                      SizedBox(width: titleSpacing ?? 12),
                    ] else
                      SizedBox(width: titleSpacing ?? 8),
                    Expanded(
                      child: DefaultTextStyle.merge(
                        style: text.bodyMedium!.copyWith(
                          color: p.text,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        child: title ?? const SizedBox(),
                      ),
                    ),
                    ...actions,
                  ],
                ),
              ),
            ),
            ?bottom,
            Divider(height: 1, thickness: 1, color: p.border),
          ],
        ),
      ),
    );
  }
}

/// termul's [TuiDropdown] in a form: its [validator] runs with the form's,
/// its message drawn as termul draws a field's error, and [helper] under it
/// while there is none, which termul's own has no place for.
class DropdownField<T> extends FormField<T> {
  DropdownField({
    super.key,
    required String label,
    required List<TuiDropdownOption<T>> options,
    super.initialValue,
    super.validator,
    ValueChanged<T?>? onChanged,
    String? helper,
    String hint = 'Select…',
    bool allowClear = false,
    String emptyLabel = 'None',
    String? tag,
    String? clearLabel,
    bool enabled = true,
  }) : super(
         builder: (state) => Column(
           mainAxisSize: MainAxisSize.min,
           crossAxisAlignment: CrossAxisAlignment.stretch,
           children: [
             TuiDropdown<T>(
               label: label,
               options: options,
               value: state.value,
               hint: hint,
               allowClear: allowClear,
               emptyLabel: emptyLabel,
               errorText: state.errorText,
               tag: tag,
               enabled: enabled,
               clearLabel: clearLabel,
               onClear: clearLabel == null || state.value == null
                   ? null
                   : () {
                       state.didChange(null);
                       onChanged?.call(null);
                     },
               onChanged: (value) {
                 state.didChange(value);
                 onChanged?.call(value);
               },
             ),
             if (helper != null && state.errorText == null)
               Padding(
                 padding: const EdgeInsets.only(top: 6),
                 child: TuiText(helper, tone: TuiTextTone.muted, size: 11),
               ),
           ],
         ),
       );
}

/// termul's [TuiMenuButton] with its word on hover as well, as every icon
/// button in Jeansh has: termul's own speaks it to a screen reader only.
class MenuButton<T> extends StatelessWidget {
  const MenuButton({
    super.key,
    required this.entries,
    this.onSelected,
    this.tooltip = 'Menu',
    this.icon = '⋮',
    this.enabled = true,
  });

  final List<TuiMenuEntry<T>> entries;
  final ValueChanged<T>? onSelected;
  final String tooltip;
  final String icon;
  final bool enabled;

  @override
  Widget build(BuildContext context) => TuiTooltip(
    message: tooltip,
    excludeFromSemantics: true,
    child: TuiMenuButton<T>(
      entries: entries,
      onSelected: onSelected,
      tooltip: tooltip,
      icon: icon,
      enabled: enabled,
    ),
  );
}
