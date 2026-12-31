// Jeansh's own: the one way a box is filled with a gradient or a tiled picture.

import 'package:flutter/widgets.dart';

/// [paint] over [box], and nothing outside it.
///
/// Never `drawRect`, nor a [BoxDecoration], for a shader: on the desktops
/// Impeller first draws an anti-aliased shape with a shader into pictures the
/// size of the box, and keeps them. The look behind the window cost six of
/// them, some 25 MB each at 1680 × 960 on a Retina screen (#1293). `drawPaint`
/// draws straight into the window.
void paintBox(Canvas canvas, Rect box, Paint paint) {
  canvas.save();
  canvas.clipRect(box);
  canvas.drawPaint(paint);
  canvas.restore();
}

/// A box of [color] or [gradient], where a [BoxDecoration] would draw them
/// with no shape, border or shadow; neither draws nothing.
@immutable
class TuiFillDecoration extends Decoration {
  const TuiFillDecoration({this.color, this.gradient, this.gradientBox});

  final Color? color;
  final Gradient? gradient;

  /// The box [gradient] is made for, from the painted box's own corner, which
  /// then shows the piece of it that it covers; null for its own.
  final Rect? gradientBox;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _FillPainter(this);

  @override
  bool operator ==(Object other) =>
      other is TuiFillDecoration &&
      other.color == color &&
      other.gradient == gradient &&
      other.gradientBox == gradientBox;

  @override
  int get hashCode => Object.hash(color, gradient, gradientBox);
}

class _FillPainter extends BoxPainter {
  _FillPainter(this.fill);

  final TuiFillDecoration fill;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final TuiFillDecoration(:color, :gradient, :gradientBox) = fill;
    if (color == null && gradient == null) return;
    final box = offset & configuration.size!;
    final paint = Paint();
    if (color != null) paint.color = color;
    if (gradient != null) {
      paint.shader = gradient.createShader(
        gradientBox?.shift(offset) ?? box,
        textDirection: configuration.textDirection,
      );
    }
    paintBox(canvas, box, paint);
  }
}
