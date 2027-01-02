// Jeansh's own: no upstream termul component says this.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'termul_theme.dart';

/// Over what takes a file dragged onto it: a wash and a border of the accent.
/// It lets the pointer through.
class TuiDropHighlight extends StatelessWidget {
  const TuiDropHighlight({super.key});

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return IgnorePointer(
      child: DecoratedBox(
        key: const ValueKey('drop-highlight'),
        decoration: BoxDecoration(
          color: p.accent.withValues(alpha: 0.08),
          border: Border.all(color: p.accent, width: 2),
        ),
      ),
    );
  }
}

/// Which half of a pane a dragged tab would split into.
enum TuiSplitDropSide {
  left('Split left'),
  right('Split right'),
  top('Split top'),
  bottom('Split bottom');

  const TuiSplitDropSide(this.label);

  final String label;
}

/// Shades the target half of a pane while a tab is dragged over it, with a
/// dashed accent edge and a centered label ("Split right", etc.).
/// It lets the pointer through.
class TuiSplitDropZone extends StatelessWidget {
  const TuiSplitDropZone({super.key, required this.side, this.label});

  final TuiSplitDropSide side;

  /// Overrides [side]'s default label when non-null.
  final String? label;

  static const _radius = BorderRadius.all(Radius.circular(8));
  static const _pillRadius = BorderRadius.all(Radius.circular(6));

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = label ?? side.label;
    return IgnorePointer(
      child: FractionallySizedBox(
        alignment: switch (side) {
          TuiSplitDropSide.left => Alignment.centerLeft,
          TuiSplitDropSide.right => Alignment.centerRight,
          TuiSplitDropSide.top => Alignment.topCenter,
          TuiSplitDropSide.bottom => Alignment.bottomCenter,
        },
        widthFactor: switch (side) {
          TuiSplitDropSide.left || TuiSplitDropSide.right => 0.5,
          TuiSplitDropSide.top || TuiSplitDropSide.bottom => 1,
        },
        heightFactor: switch (side) {
          TuiSplitDropSide.top || TuiSplitDropSide.bottom => 0.5,
          TuiSplitDropSide.left || TuiSplitDropSide.right => 1,
        },
        child: Padding(
          key: const ValueKey('split drop zone'),
          padding: const EdgeInsets.all(6),
          child: CustomPaint(
            painter: _DashedRectPainter(
              color: p.accent,
              radius: _radius,
              strokeWidth: 2,
              dash: 7,
              gap: 5,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: p.accent.withValues(alpha: 0.14),
                borderRadius: _radius,
              ),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: p.panel.withValues(alpha: 0.92),
                    borderRadius: _pillRadius,
                    border: Border.all(color: p.accent.withValues(alpha: 0.6)),
                  ),
                  child: Text(
                    text,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontFamily: TermulFonts.ui,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: p.accent,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The dragged tab's chip shown under the pointer while dragging a tab onto a
/// pane to split it.
class TuiTabDragChip extends StatelessWidget {
  const TuiTabDragChip({
    super.key,
    required this.label,
    this.icon = Icons.terminal,
    this.colour,
  });

  final String label;
  final IconData icon;
  final Color? colour;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return IgnorePointer(
      child: Material(
        type: MaterialType.transparency,
        child: Container(
          key: const ValueKey('tab drag chip'),
          constraints: const BoxConstraints(maxWidth: 220),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: p.panel,
            borderRadius: TermulButtons.radius,
            border: Border.all(color: p.accent),
            boxShadow: [
              BoxShadow(
                color: p.bg.withValues(alpha: 0.45),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: colour ?? p.accent),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: TermulFonts.ui,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: p.text,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A rounded rectangle's outline, in dashes.
class _DashedRectPainter extends CustomPainter {
  const _DashedRectPainter({
    required this.color,
    required this.radius,
    this.strokeWidth = 1.5,
    this.dash = 8,
    this.gap = 6,
  });

  final Color color;
  final BorderRadius radius;
  final double strokeWidth;
  final double dash;
  final double gap;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    final outline = Path()
      ..addRRect(radius.toRRect(Offset.zero & size).deflate(strokeWidth / 2));
    final step = dash + gap;
    for (final metric in outline.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += step) {
        canvas.drawPath(
          metric.extractPath(at, math.min(at + dash, metric.length)),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_DashedRectPainter old) =>
      old.color != color ||
      old.radius != radius ||
      old.strokeWidth != strokeWidth ||
      old.dash != dash ||
      old.gap != gap;
}
