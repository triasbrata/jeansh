import 'package:flutter/material.dart';

/// Jeansh: a bolt, [filled] or in outline, sized and placed as an [Icon] is.
/// The icon font draws its outlined bolt filled too, so the outline here is the
/// glyph's own edge.
class TuiBolt extends StatelessWidget {
  const TuiBolt({
    super.key,
    required this.color,
    this.filled = true,
    this.size = 15,
    this.label,
  });

  final Color color;
  final bool filled;
  final double size;

  /// What a screen reader says for it.
  final String? label;

  @override
  Widget build(BuildContext context) {
    const bolt = Icons.bolt;
    if (filled) {
      return Icon(bolt, size: size, color: color, semanticLabel: label);
    }
    return Semantics(
      label: label,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          child: Center(
            child: RichText(
              textDirection: TextDirection.ltr,
              text: TextSpan(
                text: String.fromCharCode(bolt.codePoint),
                style: TextStyle(
                  inherit: false,
                  fontFamily: bolt.fontFamily,
                  fontSize: size,
                  height: 1,
                  leadingDistribution: TextLeadingDistribution.even,
                  foreground: Paint()
                    ..style = PaintingStyle.stroke
                    ..strokeJoin = StrokeJoin.round
                    ..strokeWidth = .8
                    ..color = color,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
