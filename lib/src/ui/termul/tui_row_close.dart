// Jeansh's own: the end of a tab's row in a list of tabs. A name that fades
// out rather than being cut, and the ✕ that comes and goes over that end.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'termul_theme.dart';

/// Fades [child] out at its right end where it is too wide to end [clearAt]
/// from there, in place of cutting it with "…". It is a mask on what is drawn,
/// so any ground under it shows through.
///
/// [child] is laid out over the whole width whatever [clearAt] is: a moved
/// fade paints it again and moves nothing. A text under it takes [overflowOf].
class TuiFadeOut extends StatelessWidget {
  const TuiFadeOut({super.key, required this.clearAt, required this.child});

  /// How far in from the right edge nothing of [child] is left to see.
  final double clearAt;
  final Widget child;

  /// How long the fade is.
  static const double width = 20;

  /// Cut bare where a fade ends the words, with "…" anywhere else.
  static TextOverflow overflowOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Fading>() == null
      ? TextOverflow.ellipsis
      : TextOverflow.clip;

  @override
  Widget build(BuildContext context) => _Fading(
    child: _FadeMask(clearAt: clearAt, child: child),
  );
}

class _Fading extends InheritedWidget {
  const _Fading({required super.child});

  @override
  bool updateShouldNotify(_Fading old) => false;
}

class _FadeMask extends SingleChildRenderObjectWidget {
  const _FadeMask({required this.clearAt, required super.child});

  final double clearAt;

  @override
  RenderTuiFadeOut createRenderObject(BuildContext context) =>
      RenderTuiFadeOut(clearAt);

  @override
  void updateRenderObject(BuildContext context, RenderTuiFadeOut object) =>
      object.clearAt = clearAt;
}

/// What [TuiFadeOut] paints through.
class RenderTuiFadeOut extends RenderProxyBox {
  RenderTuiFadeOut(this._clearAt);

  double _clearAt;
  set clearAt(double value) {
    if (value == _clearAt) return;
    _clearAt = value;
    markNeedsPaint();
  }

  /// How wide the child would be with all the room it likes.
  double _natural = 0;

  /// Where along the width nothing is left to see; null where the child ends
  /// short of it, and no fade is drawn.
  double? get fadeEnd {
    final end = math.max(0.0, size.width - _clearAt);
    // A rounding's worth over is no overflow.
    return _natural > end + .5 ? end : null;
  }

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  void performLayout() {
    child!.layout(
      constraints.hasBoundedWidth
          ? constraints.tighten(width: constraints.maxWidth)
          : constraints,
      parentUsesSize: true,
    );
    size = child!.size;
    _natural = child!.getMaxIntrinsicWidth(double.infinity);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final end = fadeEnd;
    if (end == null) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final mask = (layer as ShaderMaskLayer?) ?? ShaderMaskLayer();
    mask
      ..shader = ui.Gradient.linear(
        Offset(end - TuiFadeOut.width, 0),
        Offset(end, 0),
        const [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
      )
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn;
    layer = mask;
    context.pushLayer(mask, super.paint, offset);
  }
}

/// The ✕ of a tab's row: [size] square, with a slightly darker rounded ground
/// only while the pointer is on it. It paints that ground on the row's own
/// [Material].
class TuiRowClose extends StatelessWidget {
  const TuiRowClose({super.key, required this.onTap});

  final VoidCallback? onTap;

  static const double size = 22;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    // Black on both, so darker than what it stands on; a dark ground needs
    // more of it to show.
    final dark = p.bg.computeLuminance() < .5;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(5),
      hoverColor: Colors.black.withValues(alpha: dark ? .35 : .10),
      child: SizedBox.square(
        dimension: size,
        child: Icon(
          Icons.close,
          size: 14,
          color: onTap == null ? p.dim.withValues(alpha: .4) : p.dim,
        ),
      ),
    );
  }
}

/// The room a row's ✕ has, empty while [child] is null: what stands beside it
/// stays put as the ✕ comes and goes, which it does in a short fade, or at
/// once where the platform has animations off.
class TuiRowCloseSlot extends StatelessWidget {
  const TuiRowCloseSlot({super.key, this.child});

  final Widget? child;

  static const fade = Duration(milliseconds: 120);

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: TuiRowClose.size,
    child: AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : fade,
      // Keyed, or the switcher takes the one going for the one coming and
      // drops it at once.
      child: child == null
          ? const SizedBox.shrink(key: ValueKey(false))
          : KeyedSubtree(key: const ValueKey(true), child: child!),
    ),
  );
}
