// Jeansh's own, in termul's style: termul has no colour picker.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_tooltip.dart';

/// A colour to pick: a dot, ringed where it is the one chosen.
class TuiSwatch extends StatelessWidget {
  const TuiSwatch({
    super.key,
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
    this.size = 24,
    this.ownRing = false,
  });

  final Color color;

  /// The colour's name, for its tooltip and a screen reader.
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final double size;

  /// Ringed in its own colour rather than the text's, as the Theme panel's
  /// presets are.
  final bool ownRing;

  @override
  Widget build(BuildContext context) => TuiTooltip(
    message: label,
    child: Semantics(
      container: true,
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: size,
          height: size,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              width: 1.5,
              color: selected
                  ? (ownRing ? color : TermulThemeData.of(context).palette.text)
                  : Colors.transparent,
            ),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
      ),
    ),
  );
}
