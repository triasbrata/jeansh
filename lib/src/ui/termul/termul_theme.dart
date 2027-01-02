// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/theme/termul_theme.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// TermulFonts reads the font picked in Jeansh's Settings, for mono and
// display alike, rather than naming bundled families: the user chose that
// fonts stay theirs to pick. TermulThemeData.of falls back to Jeansh's own
// theme where a page is shown without the app's, as in a widget test.
// TermulButtons holds the shapes and colours of the v2 design's buttons,
// TermulCards those of its dialogs, sheets, toasts and tooltips,
// TermulInputs those of its fields, controls and menus, and TermulDiff those
// of a diff.

import 'package:flutter/material.dart';

import '../../platform.dart';
import '../settings_page.dart' show UiFont, terminalSettings, uiFont;
import '../tui.dart' show termulPaletteOf, tuiContrast;
import 'termul_palette.dart';
import 'tui_on_colour.dart';

/// The font families. Code is in the one the user picked for the terminal in
/// Settings, a bundled font or one installed on the machine; the app around
/// it in [ui], which Settings' UI font picks.
///
/// - Display: termul's Space Grotesk
/// - Mono: termul's JetBrains Mono
abstract final class TermulFonts {
  static String get mono => terminalSettings.value.fontFamily;

  /// Menus, tabs, buttons, labels and chat's words: Inter, or the terminal's
  /// font as Jeansh had it.
  static String get ui => uiFont.value == UiFont.inter ? 'Inter' : mono;

  static String get display => ui;

  /// termul's tracking is a monospace's; Inter wants none.
  static double tracking(double mono) =>
      uiFont.value == UiFont.inter ? 0 : mono;
}

/// The colours of one kind of button, at rest, under the pointer and held
/// down.
typedef TermulButtonColors = ({
  Color fill,
  Color hover,
  Color pressed,
  Color ink,
  Color hoverInk,
  Color border,
});

/// The design's buttons ("Spaces · Components", Buttons): sizes, corner and
/// colours. Every colour is grown from the theme's own palette, so another
/// theme keeps its colours in the same shapes.
abstract final class TermulButtons {
  static const radius = BorderRadius.all(Radius.circular(8));
  static const weight = FontWeight.w600;
  static const gap = 6.0;
  static const icon = 16.0;
  static const disabled = 0.4;

  /// The square of an icon alone, and the one a phone keeps for a finger: the
  /// board draws none for it, so it is the size it was.
  static const square = 32.0;
  static const phoneSquare = 36.0;

  static const small = (height: 28.0, padding: 12.0, font: 12.0);
  static const medium = (height: 32.0, padding: 16.0, font: 13.0);
  static const large = (height: 40.0, padding: 20.0, font: 14.0);

  /// Every button on a phone, whatever its size on a desktop.
  static const phone = (height: 44.0, padding: 20.0, font: 16.0);

  static TermulButtonColors primary(TermulPalette p) => _filled(p, p.accent);

  static TermulButtonColors danger(TermulPalette p) => _filled(p, p.red);

  static TermulButtonColors secondary(TermulPalette p) {
    // A theme's hairline is often see-through: laid on the button's own fill.
    final hover = Color.alphaBlend(p.border, p.panel);
    return (
      fill: p.panel,
      hover: hover,
      pressed: Color.alphaBlend(p.text.withValues(alpha: .07), hover),
      ink: p.text,
      hoverInk: p.text,
      border: p.border,
    );
  }

  static TermulButtonColors ghost(TermulPalette p) => (
    fill: Colors.transparent,
    hover: p.selection,
    pressed: Color.alphaBlend(p.border, p.panel),
    ink: p.muted,
    hoverInk: p.text,
    border: Colors.transparent,
  );

  /// The accent's wash under the accent's ink: the design's "Soft" button,
  /// such as the panel tab showing.
  static TermulButtonColors soft(TermulPalette p) {
    final hover = Color.alphaBlend(
      p.accent.withValues(alpha: .08),
      p.selection,
    );
    return (
      fill: p.selection,
      hover: hover,
      pressed: Color.alphaBlend(p.accent.withValues(alpha: .08), hover),
      ink: p.accent,
      hoverInk: p.accent,
      border: Colors.transparent,
    );
  }

  /// A bare button in the accent, as the changes bar draws Discard and
  /// Preview.
  static TermulButtonColors link(TermulPalette p) => (
    fill: Colors.transparent,
    hover: p.selection,
    pressed: Color.alphaBlend(p.border, p.panel),
    ink: p.accent,
    hoverInk: p.accent,
    border: Colors.transparent,
  );

  /// A quiet card row button (as a shortcut or recent link on Home):
  /// [TermulPalette.surface] at rest, lifted on hover and pressed.
  static TermulButtonColors surface(TermulPalette p) {
    final hover = Color.alphaBlend(p.text.withValues(alpha: .04), p.surface);
    return (
      fill: p.surface,
      hover: hover,
      pressed: Color.alphaBlend(p.text.withValues(alpha: .08), p.surface),
      ink: p.text,
      hoverInk: p.text,
      border: Colors.transparent,
    );
  }

  /// A button in a profile's own [fill]: black or white on it, whichever
  /// reads better, which is 4.5:1 or more on any colour. Under the pointer the
  /// fill moves away from the ink, so the label never reads worse.
  static TermulButtonColors profile(Color fill) {
    const white = Color(0xFFFFFFFF), black = Color(0xFF000000);
    final ink = tuiContrast(white, fill) >= tuiContrast(black, fill)
        ? white
        : black;
    final away = ink == white ? black : white;
    return (
      fill: fill,
      hover: Color.lerp(fill, away, .08)!,
      pressed: Color.lerp(fill, away, .16)!,
      ink: ink,
      hoverInk: ink,
      border: Colors.transparent,
    );
  }

  /// What an icon alone is washed with under the pointer and held down.
  static Color iconHover(TermulPalette p) =>
      p.text.withValues(alpha: p.isLight ? .05 : .08);

  static Color iconPressed(TermulPalette p) =>
      p.text.withValues(alpha: p.isLight ? .10 : .14);

  static TermulButtonColors _filled(TermulPalette p, Color fill) {
    // Under the pointer a dark theme's button lights up and a light one's
    // deepens; held down, both sink.
    Color shade(double by) {
      final hsl = HSLColor.fromColor(fill);
      return hsl.withLightness((hsl.lightness + by).clamp(0, 1)).toColor();
    }

    final ink = p.onFill ?? (p.isLight ? p.panel : p.bg);
    return (
      fill: fill,
      hover: shade(p.isLight ? -.07 : .06),
      pressed: shade(p.isLight ? -.14 : -.07),
      ink: ink,
      hoverInk: ink,
      border: Colors.transparent,
    );
  }
}

/// The design's raised cards ("Spaces · Components", Dialogs, toasts &
/// feedback): the dialog, the phone's sheet, the toast and the tooltip. Their
/// shapes and spacing are the design's, their colours the theme's own.
abstract final class TermulCards {
  static const shadow = [
    BoxShadow(offset: Offset(0, 12), blurRadius: 32, color: Color(0x29000000)),
  ];

  static const dialogRadius = BorderRadius.all(Radius.circular(12));

  /// The first start's glass panel ([TuiGlass]).
  static const setupRadius = BorderRadius.all(Radius.circular(20));
  static const dialogWidth = 440.0;
  static const dialogPadding = EdgeInsets.fromLTRB(24, 22, 24, 24);
  static const dialogInset = EdgeInsets.all(24);

  /// Under a title, above a dialog's buttons and a sheet's, and between two
  /// buttons.
  static const titleGap = 9.0;
  static const actionsGap = 44.0;
  static const sheetActionsGap = 24.0;
  static const buttonGap = 10.0;

  static const sheetRadius = BorderRadius.vertical(top: Radius.circular(24));

  /// A choice's row in a sheet, and the square of its icon.
  static const optionHeight = 42.0;
  static const optionIcon = 20.0;
  static const optionRadius = BorderRadius.all(Radius.circular(10));
  static const sheetPadding = EdgeInsets.fromLTRB(20, 13, 20, 20);

  static const toastRadius = BorderRadius.all(Radius.circular(8));
  static const phoneToastRadius = BorderRadius.all(Radius.circular(16));

  /// A toast is this wide, and wider only for words that need it; a phone's
  /// keeps [phoneToastInset] clear at each side and takes the rest.
  static const toastWidth = 380.0;
  static const phoneToastInset = 16.0;

  static const tooltipWait = Duration(milliseconds: 500);

  /// A tooltip at its child's side: how wide before it wraps, and how far off
  /// besides the card's own margin.
  static const tooltipSideWidth = 320.0;
  static const tooltipSideGap = 4.0;
  static const tooltipPadding = EdgeInsets.symmetric(
    horizontal: 10,
    vertical: 6,
  );

  /// A touch screen narrower than a tablet, either way up.
  static bool phone(BuildContext context) =>
      !isDesktop && MediaQuery.sizeOf(context).shortestSide < 600;

  /// What dims the page under a dialog or a sheet.
  static Color scrim(TermulPalette p) => p.isLight
      ? p.text.withValues(alpha: .4)
      : Colors.black.withValues(alpha: .64);

  /// Under a card that leaves the page behind it to be read.
  static Color lightScrim(TermulPalette p) => p.isLight
      ? p.text.withValues(alpha: .12)
      : Colors.black.withValues(alpha: .32);

  static TextStyle title(TermulPalette p) => TextStyle(
    fontFamily: TermulFonts.ui,
    fontSize: 17,
    fontWeight: FontWeight.w600,
    height: 1.35,
    color: p.text,
  );

  static TextStyle body(TermulPalette p) => TextStyle(
    fontFamily: TermulFonts.ui,
    fontSize: 14,
    height: 1.5,
    color: p.muted,
  );

  static BoxDecoration tooltip(TermulPalette p) => BoxDecoration(
    color: p.text,
    borderRadius: const BorderRadius.all(Radius.circular(6)),
  );

  static TextStyle tooltipText(TermulPalette p) => TextStyle(
    fontFamily: TermulFonts.ui,
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 1.25,
    color: p.bg,
  );
}

/// The design's fields, controls and menus ("Spaces · Components"): their
/// shapes and type are the design's, their colours the theme's own.
abstract final class TermulInputs {
  static const radius = BorderRadius.all(Radius.circular(8));
  static const phoneRadius = BorderRadius.all(Radius.circular(10));
  static const height = 36.0;
  static const phoneHeight = 44.0;

  /// The corners of a field and of what stands among fields: [radius], or
  /// [phoneRadius] on a phone.
  static BorderRadius fieldRadius(BuildContext context) =>
      TermulCards.phone(context) ? phoneRadius : radius;

  /// What a control that is off is seen through.
  static const disabled = .4;

  /// A shade up from the hairline: a box under the pointer, a checkbox's
  /// edge, and the track of a switch or slider that is off.
  static Color strong(TermulPalette p) => Color.alphaBlend(
    p.text.withValues(alpha: .07),
    Color.alphaBlend(p.border, p.panel),
  );

  /// A menu's and a dropdown's open list: the panel's corner, a row's height,
  /// and how far in from its edges the highlight is drawn.
  static const rowHeight = 32.0;
  static const rowInset = 4.0;
  static const rowRadius = BorderRadius.all(Radius.circular(6));
  static const menuWidth = 240.0;

  /// A checkbox's corners.
  static const checkRadius = BorderRadius.all(Radius.circular(4));

  /// A badge's corners: round ends, whatever its height.
  static const badgeRadius = BorderRadius.all(Radius.circular(999));

  /// A row of a menu or of a dropdown's list.
  static TextStyle row(TermulPalette p, [Color? color]) =>
      _words(13, color ?? p.text, weight: FontWeight.w500);

  /// The wash behind a menu row under the pointer or the keyboard.
  static Color lit(TermulPalette p, {bool danger = false}) => danger
      ? p.red.withValues(alpha: .14)
      : p.accent.withValues(alpha: p.isLight ? .12 : .16);

  static Color ring(TermulPalette p) => p.accent.withValues(alpha: .4);

  static TextStyle label(TermulPalette p) =>
      _words(12, p.muted, weight: FontWeight.w600);

  static TextStyle text(TermulPalette p) => _words(14, p.text);

  static TextStyle note(TermulPalette p, [Color? color]) =>
      _words(12, color ?? p.dim);

  static TextStyle _words(
    double size,
    Color color, {
    FontWeight weight = FontWeight.w400,
  }) => TextStyle(
    fontFamily: TermulFonts.ui,
    fontSize: size,
    fontWeight: weight,
    height: 1.4,
    color: color,
  );

  /// A text field's edge in each of its states, the focused one in its ring.
  static InputBorder field(TermulPalette p, BorderRadius radius) =>
      WidgetStateInputBorder.resolveWith((states) {
        final focused = states.contains(WidgetState.focused);
        final side = BorderSide(
          color: states.contains(WidgetState.error)
              ? p.red
              : focused
              ? p.accent
              : states.contains(WidgetState.hovered)
              ? strong(p)
              : p.border,
        );
        return focused
            ? _RingedBorder(
                borderRadius: radius,
                borderSide: side,
                ring: ring(p),
              )
            : OutlineInputBorder(borderRadius: radius, borderSide: side);
      });
}

/// A diff's colours ("Spaces · Flow S6 · Git"), grown from the theme's own
/// palette as the rest are.
abstract final class TermulDiff {
  /// The wash under an added line, its number and its code alike.
  static Color added(TermulPalette p) =>
      p.green.withValues(alpha: p.isLight ? .12 : .14);

  /// The wash under a removed line.
  static Color removed(TermulPalette p) =>
      p.red.withValues(alpha: p.isLight ? .12 : .14);

  /// A split row's empty side, a faded wash of what the other side did.
  static Color filler(TermulPalette p, {required bool old}) =>
      (old ? removed(p) : added(p)).withValues(
        alpha: (p.isLight ? .12 : .21) * .35,
      );

  /// A hunk's `@@` header: quiet words, with no band behind them.
  static Color hunk(TermulPalette p) => p.dim;

  /// A changed line's tint is rounded on a wide screen; a phone's runs from
  /// edge to edge.
  static const radius = BorderRadius.all(Radius.circular(6));

  /// Behind a match of Find, and behind the one gone to: a highlighter's
  /// amber and orange in every theme.
  static final match = Colors.amber.withValues(alpha: .35);
  static final current = Colors.orange.withValues(alpha: .8);
}

/// A tool call in a conversation, as the agent boards draw it: a quiet row
/// set into the page ([TermulPalette.sunken]), with no edge.
abstract final class TermulToolRows {
  static const radius = BorderRadius.all(Radius.circular(8));
  static const phoneRadius = BorderRadius.all(Radius.circular(10));
  static const height = 32.0;
  static const phoneHeight = 40.0;
  static const font = 12.0;
  static const phoneFont = 13.0;

  /// Between one row and the next.
  static const between = 10.0;
  static const phoneBetween = 12.0;
  static const icon = 16.0;
  static const gap = 8.0;
}

/// The design's asks in a conversation ("Spaces · Components", Permission
/// card): the card that waits, and the rows it ends as.
abstract final class TermulAsk {
  static const radius = BorderRadius.all(Radius.circular(12));
  static const rowRadius = BorderRadius.all(Radius.circular(10));
  static const padding = EdgeInsets.fromLTRB(16, 14, 16, 16);
  static const rowPadding = EdgeInsets.symmetric(horizontal: 12, vertical: 10);

  /// A command or a call's input, before it scrolls.
  static const maxCommandHeight = 160.0;

  /// The ground of a card that waits: the theme's yellow, faint.
  static Color waiting(TermulPalette p) =>
      Color.alphaBlend(p.yellow.withValues(alpha: p.isLight ? .10 : .14), p.bg);
}

/// An outline with the design's focus ring, 2 wide, 1 clear of it.
class _RingedBorder extends OutlineInputBorder {
  const _RingedBorder({
    super.borderRadius,
    super.borderSide,
    required this.ring,
  });

  final Color ring;

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  }) {
    super.paint(
      canvas,
      rect,
      gapStart: gapStart,
      gapExtent: gapExtent,
      gapPercentage: gapPercentage,
      textDirection: textDirection,
    );
    canvas.drawRRect(
      borderRadius.toRRect(rect).inflate(2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = ring,
    );
  }
}

/// [builder], told whether the pointer is over it.
class TuiHover extends StatefulWidget {
  const TuiHover({super.key, required this.builder});

  final Widget Function(BuildContext context, bool hovered) builder;

  @override
  State<TuiHover> createState() => _TuiHoverState();
}

class _TuiHoverState extends State<TuiHover> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: widget.builder(context, _hovered),
  );
}

/// The rule of a list with one picked row: a pointer that moves over a row
/// picks it, as the keys do. A row that comes under a pointer at rest, as the
/// list opens, scrolls or fills, is not a move.
class TuiPointerPick extends StatelessWidget {
  const TuiPointerPick({super.key, required this.onPoint, required this.child});

  /// Null for a row that cannot be picked.
  final VoidCallback? onPoint;
  final Widget child;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onHover: onPoint == null
        ? null
        : (event) {
            if (event.delta != Offset.zero) onPoint!();
          },
    child: child,
  );
}

/// A row of such a list that is tapped. It has no wash of its own under the
/// pointer: [child] fills the picked row, the only one lit. While the list has
/// nothing picked and waits for the keys, [onPoint] is null: the pointer then
/// picks nothing, and the row under it has the light wash.
class TuiPickRow extends StatelessWidget {
  const TuiPickRow({
    super.key,
    required this.onPoint,
    required this.onTap,
    this.borderRadius,
    this.canRequestFocus = true,
    required this.child,
  });

  /// The light wash of a row under the pointer that is not picked.
  static Color wash(TermulPalette p) =>
      p.selection.withValues(alpha: p.selection.a / 2);

  final VoidCallback? onPoint;
  final VoidCallback onTap;
  final BorderRadius? borderRadius;
  final bool canRequestFocus;
  final Widget child;

  @override
  Widget build(BuildContext context) => TuiPointerPick(
    onPoint: onPoint,
    child: InkWell(
      onTap: onTap,
      borderRadius: borderRadius,
      canRequestFocus: canRequestFocus,
      hoverColor: onPoint == null
          ? wash(TermulThemeData.of(context).palette)
          : Colors.transparent,
      child: child,
    ),
  );
}

/// The ground of a row in a menu or a dropdown's list, lit inset from the
/// list's edges while the row is under the pointer, holds the keyboard or is
/// [selected]. It paints over the whole row, so the full-width wash of the
/// [InkWell] around it does not show.
class TuiRowLight extends StatelessWidget {
  const TuiRowLight({
    super.key,
    this.selected = false,
    this.enabled = true,
    this.danger = false,
    this.hover = true,
    required this.child,
  });

  /// False in a list the keys drive, which lights its one row: [selected].
  final bool hover;

  final bool selected;
  final bool enabled;
  final bool danger;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return TuiHover(
      builder: (context, hovered) {
        final lit =
            enabled &&
            (selected ||
                hover &&
                    (hovered ||
                        (Focus.maybeOf(context)?.hasPrimaryFocus ?? false)));
        return ColoredBox(
          color: p.panel,
          child: Stack(
            children: [
              if (lit)
                Positioned.fill(
                  left: TermulInputs.rowInset,
                  right: TermulInputs.rowInset,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: TermulInputs.lit(p, danger: danger),
                      borderRadius: TermulInputs.rowRadius,
                    ),
                  ),
                ),
              Opacity(
                opacity: enabled ? 1 : TermulInputs.disabled,
                child: child,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A raised card: the theme's panel in a hairline, over the design's shadow.
class TuiRaised extends StatelessWidget {
  const TuiRaised({
    super.key,
    required this.radius,
    this.base = false,
    required this.child,
  });

  final BorderRadius radius;

  /// In the page's own colour rather than a panel's: the card in the first
  /// start's picture of the app.
  final bool base;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: TermulCards.shadow,
      ),
      child: Material(
        color: base ? p.bg : p.panel,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: p.border),
        ),
        child: child,
      ),
    );
  }
}

class TermulTheme {
  TermulTheme._();

  static ThemeData of(TermulPalette palette) {
    final brightness = palette.isLight ? Brightness.light : Brightness.dark;

    TextStyle mono({
      double size = 13,
      FontWeight weight = FontWeight.w400,
      double height = 1.45,
      double tracking = 0.2,
      Color? color,
    }) => TextStyle(
      fontFamily: TermulFonts.ui,
      fontSize: size,
      fontWeight: weight,
      height: height,
      letterSpacing: TermulFonts.tracking(tracking),
      color: color ?? palette.text,
    );

    TextStyle display({
      double size = 16,
      FontWeight weight = FontWeight.w400,
      double height = 1.5,
      double tracking = 0,
      Color? color,
    }) => TextStyle(
      fontFamily: TermulFonts.display,
      fontSize: size,
      fontWeight: weight,
      height: height,
      letterSpacing: tracking,
      color: color ?? palette.text,
    );

    final textTheme = TextTheme(
      displayLarge: display(size: 160, height: 0.94, tracking: -0.8),
      displayMedium: display(size: 46, height: 0.94, tracking: -0.8),
      displaySmall: display(size: 36, height: 1.1),
      headlineMedium: display(size: 24, height: 1.3, weight: FontWeight.w500),
      titleMedium: display(size: 18, height: 1.5),
      bodyLarge: mono(size: 14, tracking: 0.3),
      bodyMedium: mono(size: 13),
      bodySmall: mono(size: 11, tracking: 0.4),
      labelSmall: mono(size: 10, tracking: -0.3, height: 1.3),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: palette.bg,
      fontFamily: TermulFonts.ui,
      colorScheme: ColorScheme(
        brightness: brightness,
        primary: palette.accent,
        onPrimary: palette.isLight ? palette.panel : palette.bg,
        secondary: palette.deep,
        onSecondary: palette.panel,
        error: palette.red,
        onError: palette.panel,
        surface: palette.panel,
        onSurface: palette.text,
      ),
      textTheme: textTheme,
      primaryTextTheme: textTheme,
      dividerColor: palette.border,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: palette.selection,
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.all(palette.dim),
        thickness: WidgetStateProperty.all(6),
        radius: Radius.zero,
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: TermulCards.tooltipWait,
        showDuration: const Duration(seconds: 2),
        padding: TermulCards.tooltipPadding,
        margin: const EdgeInsets.symmetric(horizontal: 8),
        verticalOffset: 12,
        triggerMode: TooltipTriggerMode.longPress,
        decoration: TermulCards.tooltip(palette),
        textStyle: TermulCards.tooltipText(palette),
      ),
      extensions: [TermulThemeData(palette: palette)],
    );
  }

  static ThemeData dark([TermulPalette palette = TermulPalette.mocha]) =>
      of(palette);
}

@immutable
class TermulThemeData extends ThemeExtension<TermulThemeData> {
  const TermulThemeData({required this.palette});

  final TermulPalette palette;

  /// The colours to draw with here: the on-colour set on a profile's look
  /// ([TuiOnColour]), else the page's.
  static TermulThemeData of(BuildContext context) {
    final on = TuiOnColour.maybeOf(context);
    if (on == null) return page(context);
    return TermulThemeData(palette: onColourPalette(on.ink));
  }

  /// The page's colours, for what floats over a look: a menu, a tooltip, a
  /// sheet.
  static TermulThemeData page(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<TermulThemeData>() ??
        TermulThemeData(palette: termulPaletteOf(null, theme.brightness));
  }

  @override
  TermulThemeData copyWith({TermulPalette? palette}) {
    return TermulThemeData(palette: palette ?? this.palette);
  }

  @override
  TermulThemeData lerp(ThemeExtension<TermulThemeData>? other, double t) {
    if (other is! TermulThemeData) return this;
    return t < 0.5 ? this : other;
  }
}
