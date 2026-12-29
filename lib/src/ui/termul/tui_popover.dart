// Jeansh's own, in termul's style: termul has no popover.

import 'dart:math';

import 'package:flutter/material.dart';

import 'termul_theme.dart';

/// A small card over the page, its bottom left corner just above [at] (global
/// coordinates), or, for an [at] in the top half, its top left corner just
/// below it. Esc or a tap beside it closes it with null. Without [framed],
/// [builder] draws its own card, which starts at [at] and is moved as far as
/// it takes to stay on screen, scrolling where the screen is too small.
Future<T?> showTuiPopover<T>(
  BuildContext context, {
  required Offset at,
  required WidgetBuilder builder,
  double width = 240,
  bool framed = true,
}) => showDialog<T>(
  context: context,
  barrierColor: Colors.transparent,
  useSafeArea: false,
  builder: (context) {
    if (!framed) {
      return CustomSingleChildLayout(
        delegate: _OnScreen(
          at,
          width,
          MediaQuery.paddingOf(context) + MediaQuery.viewInsetsOf(context),
        ),
        child: SingleChildScrollView(
          child: Material(
            type: MaterialType.transparency,
            child: builder(context),
          ),
        ),
      );
    }
    final p = TermulThemeData.of(context).palette;
    final screen = MediaQuery.sizeOf(context);
    // Above the top half there is no room for a card to stand on.
    final below = at.dy < screen.height / 2;
    return Stack(
      children: [
        Positioned(
          left: at.dx.clamp(8, screen.width - width - 8),
          top: below ? at.dy + 8 : null,
          // Never under the keyboard.
          bottom: below
              ? null
              : (screen.height - at.dy + 8).clamp(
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

/// A card [width] wide with its top left corner at [at], moved to stay 8 px
/// inside what [taken] leaves of the screen.
class _OnScreen extends SingleChildLayoutDelegate {
  const _OnScreen(this.at, this.width, this.taken);

  final Offset at;
  final double width;
  final EdgeInsets taken;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints screen) {
    final room = taken.add(const EdgeInsets.all(8)).deflateSize(screen.biggest);
    return BoxConstraints(
      minWidth: min(width, room.width),
      maxWidth: min(width, room.width),
      maxHeight: room.height,
    );
  }

  @override
  Offset getPositionForChild(Size screen, Size child) => Offset(
    max(
      taken.left + 8,
      min(at.dx, screen.width - taken.right - 8 - child.width),
    ),
    max(
      taken.top + 8,
      min(at.dy, screen.height - taken.bottom - 8 - child.height),
    ),
  );

  @override
  bool shouldRelayout(_OnScreen old) =>
      old.at != at || old.width != width || old.taken != taken;
}
