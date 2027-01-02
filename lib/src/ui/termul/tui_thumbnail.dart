// Jeansh's own, in termul's style: a picture small, among what is read.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_progress.dart';

/// A picture in a hairline frame with a field's corners, at the left, no wider
/// than [maxWidth] nor taller than [maxHeight]. A press opens it, and [label]
/// is what a screen reader calls it then. With no [child] it is still on its
/// way.
class TuiThumbnail extends StatelessWidget {
  const TuiThumbnail({super.key, this.child, this.label, this.onPressed});

  static const maxWidth = 320.0;
  static const maxHeight = 240.0;

  final Widget? child;
  final String? label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final radius = TermulInputs.fieldRadius(context);
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      heightFactor: 1,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Semantics(
          button: onPressed != null,
          image: child != null,
          label: label,
          child: InkWell(
            onTap: onPressed,
            borderRadius: radius,
            child: Container(
              // Over the picture, which would hide a line under it.
              foregroundDecoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(color: p.border),
              ),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(borderRadius: radius, color: p.panel),
              constraints: const BoxConstraints(
                maxWidth: maxWidth,
                maxHeight: maxHeight,
              ),
              child:
                  child ??
                  const SizedBox(
                    width: 96,
                    height: 72,
                    child: Center(child: TuiSpinner()),
                  ),
            ),
          ),
        ),
      ),
    );
  }
}
