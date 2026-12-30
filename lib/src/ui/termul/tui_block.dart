// Jeansh's own, in termul's style: a block among a form's fields.

import 'package:flutter/material.dart';

import 'termul_theme.dart';

/// A block with a field's corners: tinted with [color], as a note or a
/// warning, or a hairline card without one. Under a field's [label] where it
/// has one.
class TuiBlock extends StatelessWidget {
  const TuiBlock({
    super.key,
    required this.child,
    this.label,
    this.color,
    this.padding = const EdgeInsets.all(12),
  });

  final Widget child;
  final String? label;
  final Color? color;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final block = Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? p.panel,
        borderRadius: TermulInputs.fieldRadius(context),
        border: color == null ? Border.all(color: p.border) : null,
      ),
      child: child,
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
