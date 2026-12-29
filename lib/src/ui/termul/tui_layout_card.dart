// Jeansh's own, in termul's style: a choice between two window layouts, each
// card a small picture of the window with its name and a line under it, as the
// v2 design draws Settings › Tabs.

import 'package:flutter/material.dart';

import '../../telemetry/tap_log.dart';
import 'termul_palette.dart';
import 'termul_theme.dart';
import 'tui_text.dart';

class TuiLayoutCard extends StatelessWidget {
  const TuiLayoutCard({
    super.key,
    required this.title,
    required this.detail,
    required this.sideList,
    required this.selected,
    required this.onTap,
  });

  /// A fixed word from code: a tap is logged under it.
  final String title;
  final String detail;

  /// The picture lists the tabs down the side, not along the top.
  final bool sideList;
  final bool selected;
  final VoidCallback onTap;

  static const _radius = BorderRadius.all(Radius.circular(12));

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: Material(
        color: p.panel,
        shape: RoundedRectangleBorder(
          borderRadius: _radius,
          side: selected
              ? BorderSide(color: p.accent, width: 2)
              : BorderSide(color: p.border),
        ),
        child: InkWell(
          borderRadius: _radius,
          onTap: () {
            logTap(context, title, 'card');
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(
                  aspectRatio: _Window.size.aspectRatio,
                  child: CustomPaint(painter: _Window(p, sideList)),
                ),
                const SizedBox(height: 10),
                TuiText(title, bold: true),
                TuiText(detail, tone: TuiTextTone.dim, size: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The window in the board's own measures, scaled to the card.
class _Window extends CustomPainter {
  const _Window(this.p, this.sideList);

  final TermulPalette p;
  final bool sideList;

  static const size = Size(620, 320);

  @override
  void paint(Canvas canvas, Size room) {
    canvas.scale(room.width / size.width);
    void box(
      double left,
      double top,
      double width,
      double height,
      Color color, [
      double radius = 6,
    ]) => canvas.drawRRect(
      RRect.fromLTRBR(
        left,
        top,
        left + width,
        top + height,
        Radius.circular(radius),
      ),
      Paint()..color = color,
    );
    final bar = p.text.withValues(alpha: .2);
    box(0, 0, size.width, size.height, p.sidebar, 10);
    for (final (i, dot) in [p.red, p.yellow, p.green].indexed) {
      canvas.drawCircle(Offset(15 + i * 16, 18), 5, Paint()..color = dot);
    }
    box(154, 10, 456, 299, p.bg, 8);
    box(168, 23, 16, 16, bar, 3);
    for (final (i, width) in const [302.0, 352.0, 234.0].indexed) {
      box(219, 94 + i * 34, width, 14, bar);
    }
    if (sideList) {
      box(10, 44, 134, 27, p.accent.withValues(alpha: .35));
      box(20, 50, 87, 14, p.text.withValues(alpha: .7));
      for (final (i, width) in const [107.0, 74.0, 94.0].indexed) {
        box(20, 84 + i * 34, width, 14, bar);
      }
      box(18, 188, 119, 1.5, bar, 0);
      for (final (i, width) in const [81.0, 101.0, 67.0].indexed) {
        box(20, 208 + i * 30, width, 14, bar);
      }
    } else {
      for (final (i, width) in const [94.0, 114.0, 81.0, 101.0, 67.0].indexed) {
        box(20, 57 + i * 34, width, 14, bar);
      }
      for (var i = 0; i < 4; i++) {
        box(
          195 + i * 84,
          20,
          74,
          24,
          i == 0 ? p.accent.withValues(alpha: .5) : bar,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Window old) => old.p != p || old.sideList != sideList;
}
