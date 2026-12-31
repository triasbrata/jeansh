// Jeansh's own: what stands on a profile's look, the frame and the sidebar.

import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../tui.dart' show tuiContrasted;
import 'termul_palette.dart';
import 'termul_theme.dart';
import 'tui_fill.dart';
import 'tui_look.dart';
import 'tui_tooltip.dart';

const _white = Color(0xFFFFFFFF);
const _darkInk = Color(0xFF16161D);

/// Marks what is drawn on a look, in [ink], its white or its dark one: under
/// it [TermulThemeData.of] answers the on-colour set. Not a theme, so what
/// floats over it, a menu or a dialog, keeps the page's colours.
class TuiOnColour extends InheritedWidget {
  const TuiOnColour({super.key, required this.ink, required super.child});

  final Color ink;

  static TuiOnColour? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TuiOnColour>();

  @override
  bool updateShouldNotify(TuiOnColour old) => old.ink != ink;
}

/// The colours of what stands on a look: the ink for words and icons, its
/// washes for rows, fields and wells, and status marks that show on it. It
/// hangs on the ink alone, so a drag over the look's colours changes nothing
/// here until the ink turns.
TermulPalette onColourPalette(Color ink) {
  final white = ink.computeLuminance() > .5;
  final secondary = ink.withValues(alpha: .72);
  return TermulPalette(
    // What says whether the palette is a light one, and the label of a button
    // filled with the ink.
    bg: white ? _darkInk : _white,
    onFill: white ? _darkInk : _white,
    // A field or a well: white glass, thin under white ink.
    panel: _white.withValues(alpha: white ? .12 : .45),
    sidebar: Colors.transparent,
    surface: ink.withValues(alpha: white ? .12 : .10),
    selection: ink.withValues(alpha: white ? .12 : .10),
    border: ink.withValues(alpha: white ? .18 : .09),
    text: ink,
    muted: secondary,
    dim: secondary,
    accent: ink,
    deep: ink,
    green: white ? const Color(0xFF4FD1A0) : const Color(0xFF08613E),
    yellow: white ? const Color(0xFFFFD36B) : const Color(0xFF7A4E00),
    red: white ? const Color(0xFFFFB3C0) : const Color(0xFF9B1031),
    blue: ink,
    cyan: ink,
    magenta: ink,
  );
}

/// The fill of a sidebar on [look] that a colour reads worst on: the point of
/// its gradient, under a grain speck of the ink's, whose picked row is the
/// lightest under white ink, or the darkest under dark ink.
Color tuiHardestFill(LookPaint look) {
  final stops = look.gradient.colors;
  final white = look.ink == _white;
  final wash = onColourPalette(look.ink).selection;
  double row(Color fill) =>
      Color.alphaBlend(wash, fill).computeLuminance() * (white ? 1 : -1);
  return [
    for (final stop in [...stops, ...lookBetween(stops)])
      Color.lerp(stop, look.ink, look.grain)!,
  ].reduce((a, b) => row(b) > row(a) ? b : a);
}

/// [picked] as it is drawn on a sidebar filled with [sidebar], whose words
/// are [ink]: hue and saturation kept, the lightness moved towards the ink's
/// just until it reads at 3:1 on the sidebar and on its picked [row]. That is
/// a look's own wash of the ink unless said: a flat sidebar has its theme's.
Color tuiReadableShade(
  Color picked, {
  required Color sidebar,
  required Color ink,
  Color? row,
}) {
  final lighten = ink.computeLuminance() > sidebar.computeLuminance();
  final on = Color.alphaBlend(row ?? onColourPalette(ink).selection, sidebar);
  return tuiContrasted(
    tuiContrasted(picked, sidebar, 3, lighten: lighten),
    on,
    3,
    lighten: lighten,
  );
}

/// The fill a colour reads worst on of the look [child] stands on, for what
/// has a colour of its own there. Apart from [TuiOnColour], so that a drag
/// over the look's colours builds only those again.
class TuiSidebarGround extends InheritedWidget {
  const TuiSidebarGround({super.key, required this.fill, required super.child});

  final Color fill;

  static Color? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TuiSidebarGround>()?.fill;

  @override
  bool updateShouldNotify(TuiSidebarGround old) => old.fill != fill;
}

/// [picked], a project's colour, as it reads where [context] stands: on the
/// sidebar, or on the surface [on] of a menu, a strip or a page.
Color tuiProjectInk(BuildContext context, Color picked, {Color? on}) {
  final p = TermulThemeData.of(context).palette;
  final ground = on == null ? TuiSidebarGround.maybeOf(context) : null;
  return ground != null
      // A look's picked row is its own wash of the ink.
      ? tuiReadableShade(picked, sidebar: ground, ink: p.text)
      : tuiReadableShade(
          picked,
          sidebar: on ?? p.sidebar,
          ink: p.text,
          row: p.selection,
        );
}

/// A project's icon in its colour [picked], on a menu or another surface that
/// floats over the page; with none it is left as the icons about it are.
class TuiProjectIcon extends StatelessWidget {
  const TuiProjectIcon(this.picked, {super.key, this.size = 14});

  final Color? picked;
  final double size;

  @override
  Widget build(BuildContext context) => Icon(
    Icons.folder_outlined,
    size: size,
    color: switch (picked) {
      final colour? => tuiProjectInk(
        context,
        colour,
        on: TermulThemeData.of(context).palette.panel,
      ),
      null => null,
    },
  );
}

/// The fill of a field or a well on the sidebar: glass on a look, and else the
/// panel of a light page or the surface of a dark one, at [alpha].
Color tuiGlass(BuildContext context, double alpha) {
  final p = TermulThemeData.of(context).palette;
  if (TuiOnColour.maybeOf(context) != null) return p.panel;
  return (p.isLight ? p.panel : p.surface).withValues(alpha: alpha);
}

/// A large panel of glass on a look, as the first start's picture stands in.
class TuiGlass extends StatelessWidget {
  const TuiGlass({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: tuiGlass(context, .5),
      borderRadius: TermulCards.setupRadius,
    ),
    child: child,
  );
}

/// How a colour will stand on the sidebar, under its caption: [child], a row
/// of the sidebar's, on the look there, or flat where there is none.
class TuiSidebarPreview extends StatelessWidget {
  const TuiSidebarPreview({
    super.key,
    required this.look,
    this.solid = false,
    required this.at,
    required this.child,
  });

  final LookPaint? look;
  final bool solid;

  /// Where the row's corner stands in the window: the preview shows the piece
  /// of the window's look that lies under it there.
  final Offset at;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    const inset = 6.0;
    final p = TermulThemeData.of(context).palette;
    final look = this.look;
    var row = child;
    if (look != null) {
      row = TuiOnColour(
        ink: look.ink,
        child: TuiSidebarGround(fill: tuiHardestFill(look), child: row),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'PREVIEW IN THE SIDEBAR',
          style: Theme.of(context).textTheme.bodySmall!.copyWith(
            color: p.muted,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: ColoredBox(
            color: look == null ? p.sidebar : Colors.transparent,
            child: TuiLookSurface(
              look: look,
              solid: solid,
              window:
                  (const Offset(inset, inset) - at) &
                  MediaQuery.sizeOf(context),
              child: Padding(padding: const EdgeInsets.all(inset), child: row),
            ),
          ),
        ),
      ],
    );
  }
}

/// How a look stands over the page: a card at the window's edge, as under a
/// pointer, or a tablet's drawer. Both are rounded and cast a shadow.
enum TuiFloat {
  card(BorderRadius.all(Radius.circular(10))),
  drawer(BorderRadius.horizontal(right: Radius.circular(14)));

  const TuiFloat(this.radius);

  final BorderRadius radius;
}

/// A look under [child]: its gradient, with the grain over it, one speck to a
/// device pixel however the window is scaled. [solid] is one flat colour of
/// it, the one the ink reads on; a null [look] draws nothing. The child is
/// not built again as the look changes.
class TuiLookSurface extends StatelessWidget {
  const TuiLookSurface({
    super.key,
    this.paintKey,
    required this.look,
    this.solid = false,
    this.float,
    this.window,
    required this.child,
  });

  /// On the box that holds the colours.
  final Key? paintKey;

  final LookPaint? look;
  final bool solid;

  /// Over the page, and how; null for the window's own.
  final TuiFloat? float;

  /// The window's box, from this surface's own corner: the gradient and the
  /// grain are laid over that, and this shows the piece of them under it, as a
  /// sidebar that stands on the window does. Null for over its own box.
  final Rect? window;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final look = this.look;
    Widget surface = DecoratedBox(
      key: paintKey,
      decoration: TuiFillDecoration(
        color: look != null && solid ? look.gradient.colors.first : null,
        gradient: solid ? null : look?.gradient,
        gradientBox: solid ? null : window,
      ),
      child: look == null || solid
          ? const SizedBox.expand()
          : CustomPaint(
              painter: TuiGrainPainter(
                ink: look.ink,
                opacity: look.grain,
                pixelRatio: MediaQuery.devicePixelRatioOf(context),
                origin: window?.topLeft ?? Offset.zero,
              ),
              child: const SizedBox.expand(),
            ),
    );
    if (float case final float?) {
      // A hairline of the ink's, which tells it from a frame of its colours.
      final line = look == null
          ? null
          : Border.all(color: onColourPalette(look.ink).border);
      surface = DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: float.radius,
          boxShadow: TermulCards.shadow,
        ),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(borderRadius: float.radius, border: line),
          child: ClipRRect(borderRadius: float.radius, child: surface),
        ),
      );
    }
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(child: RepaintBoundary(child: surface)),
        // Its own, so a row's wash is drawn over the colours, not under them.
        Material(type: MaterialType.transparency, child: child),
      ],
    );
  }
}

/// Fine grain over a look: specks of the ink's shade, the strongest at
/// [opacity] and the rest evenly under it, tiled a noise pixel to a device
/// pixel and never scaled. It is what [lookPaint] holds the words readable
/// over, the same on every platform.
///
/// The ink is in the tile, so there is no colour filter: a filter drew a
/// picture the size of the window and kept it (#1293), and on the desktops
/// laid the grain at [opacity] squared, hardly to be seen.
class TuiGrainPainter extends CustomPainter {
  const TuiGrainPainter({
    required this.ink,
    required this.opacity,
    required this.pixelRatio,
    this.origin = Offset.zero,
  });

  final Color ink;
  final double opacity;
  final double pixelRatio;

  /// Where the tiles start, from the painted box's corner.
  final Offset origin;

  /// The tile's side, in noise pixels.
  static const side = 128;

  static final _tiles = <Color, ui.Image>{};

  /// The specks of [ink], every strength, the same places every run. Kept for
  /// the run: a look's ink is its white or its dark one, so there are two
  /// tiles at most, whatever colours are picked.
  static ui.Image tileOf(Color ink) => _tiles[ink] ??= () {
    final random = Random(1074);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final speck = Paint()..isAntiAlias = false;
    for (var y = 0; y < side; y++) {
      for (var x = 0; x < side; x++) {
        speck.color = ink.withAlpha(random.nextInt(256));
        canvas.drawRect(Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1), speck);
      }
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(side, side);
    picture.dispose();
    return image;
  }();

  /// The tile laid from [origin] so that a noise pixel is a device pixel.
  Matrix4 get transform =>
      Matrix4.diagonal3Values(1 / pixelRatio, 1 / pixelRatio, 1)
        ..setTranslationRaw(origin.dx, origin.dy, 0);

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0) return;
    final shader = ImageShader(
      tileOf(ink),
      TileMode.repeated,
      TileMode.repeated,
      transform.storage,
      filterQuality: FilterQuality.none,
    );
    paintBox(
      canvas,
      Offset.zero & size,
      Paint()
        ..color = _white.withValues(alpha: opacity)
        ..shader = shader,
    );
    shader.dispose();
  }

  @override
  bool shouldRepaint(TuiGrainPainter old) =>
      old.ink != ink ||
      old.opacity != opacity ||
      old.pixelRatio != pixelRatio ||
      old.origin != origin;
}

/// An icon of the sidebar's own, on its wash while [on]: search, the toggle,
/// updates and the gear.
class TuiSidebarSpot extends StatelessWidget {
  const TuiSidebarSpot({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.on = false,
    this.mirrored = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool on;
  final bool mirrored;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      selected: on,
      child: Container(
        decoration: BoxDecoration(
          color: on ? p.selection : null,
          borderRadius: BorderRadius.circular(8),
        ),
        child: TuiIconButton(
          icon: '·',
          data: icon,
          mirrored: mirrored,
          color: on ? p.accent : p.dim,
          size: 32,
          tooltip: tooltip,
          onPressed: onPressed,
        ),
      ),
    );
  }
}

/// The row at the sidebar's foot, on the sidebar itself: no box of its own.
class TuiSidebarFoot extends StatelessWidget {
  const TuiSidebarFoot({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
    child: child,
  );
}

/// The tab strip's bar: the sidebar's colour, over a hairline.
BoxDecoration tuiBarDecoration(TermulPalette p) => BoxDecoration(
  color: p.sidebar,
  border: Border(bottom: BorderSide(color: p.border)),
);
