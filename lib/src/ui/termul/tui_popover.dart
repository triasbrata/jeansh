// Jeansh's own, in termul's style: termul has no popover.

import 'package:flutter/material.dart';

import 'termul_theme.dart';

/// A small card over the page, its bottom left corner just above [at] (global
/// coordinates). Esc or a tap beside it closes it with null.
Future<T?> showTuiPopover<T>(
  BuildContext context, {
  required Offset at,
  required WidgetBuilder builder,
  double width = 240,
}) => showDialog<T>(
  context: context,
  barrierColor: Colors.transparent,
  useSafeArea: false,
  builder: (context) {
    final p = TermulThemeData.of(context).palette;
    final screen = MediaQuery.sizeOf(context);
    return Stack(
      children: [
        Positioned(
          left: at.dx.clamp(8, screen.width - width - 8),
          // Never under the keyboard.
          bottom: (screen.height - at.dy + 8).clamp(
            MediaQuery.viewInsetsOf(context).bottom + 8,
            screen.height,
          ),
          width: width,
          child: Material(
            color: p.panel,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(color: p.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: builder(context),
            ),
          ),
        ),
      ],
    );
  },
);
