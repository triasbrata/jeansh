// Jeansh's own, in termul's style: a block among a form's fields.

import 'package:flutter/material.dart';

import 'termul_theme.dart';

/// A block with a field's corners: tinted with [color], as a note or a
/// warning, or a hairline card without one. Under a field's [label] where it
/// has one. With [onTap] it is a row to open: washed under the pointer, and
/// at least a finger high.
class TuiBlock extends StatelessWidget {
  const TuiBlock({
    super.key,
    required this.child,
    this.label,
    this.color,
    this.padding = const EdgeInsets.all(12),
    this.edge,
    this.onTap,
  });

  final Widget child;
  final String? label;
  final Color? color;
  final EdgeInsets padding;

  /// The hairline's ink, as to mark a new row.
  final Color? edge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final radius = TermulInputs.fieldRadius(context);
    final tap = onTap;
    final block = Container(
      width: double.infinity,
      constraints: tap == null
          ? null
          : const BoxConstraints(minHeight: kMinInteractiveDimension),
      padding: tap == null ? padding : null,
      decoration: BoxDecoration(
        color: color ?? p.panel,
        borderRadius: radius,
        border: color == null || edge != null
            ? Border.all(color: edge ?? p.border)
            : null,
      ),
      // The ink's own surface, over the block's fill: under it the wash
      // would be hidden.
      child: tap == null
          ? child
          : Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: tap,
                borderRadius: radius,
                child: Padding(padding: padding, child: child),
              ),
            ),
    );
    final label = this.label;
    if (label == null) return block;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: TermulInputs.label(p)),
        const SizedBox(height: 6),
        block,
      ],
    );
  }
}
