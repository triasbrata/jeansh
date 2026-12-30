// Jeansh's own: no upstream termul component says this.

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
