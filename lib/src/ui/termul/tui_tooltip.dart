// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_tooltip.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// A control's Semantics is its own node (container: true), so its word is
// not merged into whatever is around it: a screen reader, an e2e flow and a
// finder can each reach it by that word.
// A TuiIconButton's glyph is not selectable, so a drag over the text beside
// it in a SelectionArea does not copy the glyph along.
// A TuiIconButton is drawn as the v2 design draws it (TermulButtons): a muted
// icon in a 32 square with rounded corners, washed under the pointer and held
// down, faded when disabled; a phone keeps the 36 it had inside a 48 tap area
// (kMinInteractiveDimension) unless the caller sets size or reach.
// A TuiIconButton can take the pointer from room round its square (`reach`),
// which is not washed; its tooltip then opens clear of that room.
// The tooltip is drawn as the v2 design draws it (TermulCards): the text's
// ink as its fill, rounded, with no outline. It opens below or above, or with
// `beside` at its child's side, for a column of icons.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../platform.dart';
import 'termul_palette.dart';
import 'termul_theme.dart';

/// Default wait before a hover tooltip appears.
const tuiTooltipWait = TermulCards.tooltipWait;

/// How long a touch long-press tooltip stays up.
const tuiTooltipShow = Duration(seconds: 2);

/// Termul-styled tooltip — a short mono label on a rounded dark card.
///
/// Desktop: appears on hover after [waitDuration].
/// Touch: appears on long-press ([TooltipTriggerMode.longPress]).
class TuiTooltip extends StatelessWidget {
  const TuiTooltip({
    super.key,
    required this.message,
    required this.child,
    this.waitDuration = tuiTooltipWait,
    this.showDuration = tuiTooltipShow,
    this.preferBelow,
    this.excludeFromSemantics = false,
    this.enabled = true,
    this.showOnTap = false,
    this.beside = false,
    this.verticalOffset,
  });

  /// Jeansh: from [child]'s middle to the near edge of a tooltip below or
  /// above it, where the usual 12 would lay it over what [child] stands in.
  final double? verticalOffset;

  /// Jeansh: to the right of [child], level with its middle, for one in a
  /// column of icons, where a tooltip below would lie over the ones under it;
  /// to the left where the right has no room. Never outside the window: a long
  /// message wraps.
  final bool beside;

  /// A tap shows it too, for a [child] with nothing of its own to tap.
  final bool showOnTap;

  final String message;
  final Widget child;
  final Duration waitDuration;
  final Duration showDuration;
  final bool? preferBelow;
  final bool excludeFromSemantics;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled || message.trim().isEmpty) return child;

    final p = TermulThemeData.page(context).palette;

    return Tooltip(
      message: message,
      waitDuration: waitDuration,
      showDuration: showDuration,
      preferBelow: preferBelow,
      positionDelegate: beside ? _beside : null,
      constraints: beside
          ? BoxConstraints(
              minHeight: isDesktop ? 24 : 32,
              maxWidth: TermulCards.tooltipSideWidth,
            )
          : null,
      excludeFromSemantics: excludeFromSemantics,
      triggerMode: TooltipTriggerMode.longPress,
      padding: TermulCards.tooltipPadding,
      margin: const EdgeInsets.symmetric(horizontal: 8),
      verticalOffset: beside ? null : verticalOffset ?? 12,
      decoration: TermulCards.tooltip(p),
      textStyle: TermulCards.tooltipText(p),
      child: showOnTap
          ? Builder(
              builder: (context) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                // A screen reader has the message already, and the child's
                // own words stay their own.
                excludeFromSemantics: true,
                onTap: () => context
                    .findAncestorStateOfType<TooltipState>()
                    ?.ensureTooltipVisible(),
                child: child,
              ),
            )
          : child,
    );
  }

  static Offset _beside(TooltipPositionContext c) {
    // The box holds the card's own margin, which is part of the gap seen.
    final reach = c.targetSize.width / 2 + TermulCards.tooltipSideGap;
    final right = c.target.dx + reach;
    final left = c.target.dx - reach - c.tooltipSize.width;
    final across = math.max(0.0, c.overlaySize.width - c.tooltipSize.width);
    final down = math.max(0.0, c.overlaySize.height - c.tooltipSize.height);
    return Offset(
      (right <= across || left < 0 ? right : left).clamp(0.0, across),
      (c.target.dy - c.tooltipSize.height / 2).clamp(0.0, down),
    );
  }
}

/// An icon button's wash, and its corners, on the box [wash] gives of the one
/// that takes the pointer, which may be larger: hovered, held and focused.
class TuiSpotInk extends InkWell {
  TuiSpotInk({
    super.key,
    required TermulPalette palette,
    required this.wash,
    super.onTap,
    super.onLongPress,
    super.onSecondaryTapUp,
    super.onHover,
    super.child,
  }) : super(
         hoverColor: TermulButtons.iconHover(palette),
         highlightColor: TermulButtons.iconPressed(palette),
         borderRadius: TermulButtons.radius,
       );

  /// Where to wash, in [referenceBox]'s own space.
  final Rect Function(RenderBox referenceBox) wash;

  @override
  RectCallback getRectCallback(RenderBox referenceBox) =>
      () => wash(referenceBox);
}

/// Icon-only chrome control with a built-in [TuiTooltip].
///
/// Use for app-bar actions, tab close, key-bar icons — anything that would
/// otherwise be a bare glyph with no visible label.
class TuiIconButton extends StatefulWidget {
  const TuiIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.onLongPress,
    this.size,
    this.iconSize = TermulButtons.icon,
    this.data,
    this.color,
    this.selected,
    this.mirrored = false,
    this.framed = false,
    this.reach = EdgeInsets.zero,
    this.spoken,
  });

  /// Jeansh: room round the square that takes the pointer with it and stays
  /// bare.
  final EdgeInsets reach;

  /// Jeansh: what a screen reader says in the [tooltip]'s place.
  final String? spoken;

  /// Jeansh: washed and outlined at rest, for one that lies over a page.
  final bool framed;

  /// Jeansh: [data] turned left to right, as for a panel on the other side.
  final bool mirrored;

  /// Jeansh: whether what the button opens is showing: washed and inked in
  /// the accent while it is. Null for a button that opens nothing.
  final bool? selected;

  /// Mono glyph or short mark (`×`, `⚙`, `＋`, …).
  final String icon;

  /// Jeansh: a drawn icon in place of the glyph, and the ink it takes.
  final IconData? data;
  final Color? color;
  final String tooltip;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;

  /// The side of its square, where not the design's.
  final double? size;
  final double iconSize;

  @override
  State<TuiIconButton> createState() => _TuiIconButtonState();
}

class _TuiIconButtonState extends State<TuiIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final enabled = widget.onPressed != null;
    final side =
        widget.size ??
        (isDesktop ? TermulButtons.square : TermulButtons.phoneSquare);
    final reach =
        widget.reach != EdgeInsets.zero || widget.size != null || isDesktop
        ? widget.reach
        : const EdgeInsets.all(
            (kMinInteractiveDimension - TermulButtons.phoneSquare) / 2,
          );
    final on = widget.selected ?? false;
    final ink =
        widget.color ??
        (on ? p.accent : (enabled && _hover ? p.text : p.muted));

    final face = Opacity(
      opacity: enabled ? 1 : TermulButtons.disabled,
      child: Ink(
        width: side,
        height: side,
        decoration: BoxDecoration(
          color: on
              ? p.selection
              : widget.framed
              ? p.sidebar
              : null,
          border: widget.framed ? Border.all(color: p.border) : null,
          borderRadius: TermulButtons.radius,
        ),
        child: Center(
          // A glyph, not words: a drag over the text beside it never
          // takes it along.
          child: ExcludeSemantics(
            child: SelectionContainer.disabled(
              child: widget.data != null
                  ? Transform.flip(
                      flipX: widget.mirrored,
                      child: Icon(
                        widget.data,
                        size: widget.iconSize,
                        color: ink,
                      ),
                    )
                  : Text(
                      widget.icon,
                      style: TextStyle(
                        fontFamily: TermulFonts.ui,
                        fontSize: widget.iconSize,
                        height: 1,
                        color: ink,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
    void onHover(bool hover) => setState(() => _hover = hover);
    final reaches = reach != EdgeInsets.zero;

    final button = Semantics(
      container: true,
      button: true,
      enabled: enabled,
      selected: widget.selected,
      label: widget.spoken ?? widget.tooltip,
      child: reaches
          ? TuiSpotInk(
              palette: p,
              wash: (box) => reach.deflateRect(Offset.zero & box.size),
              onTap: widget.onPressed,
              onLongPress: widget.onLongPress,
              onHover: onHover,
              child: Padding(padding: reach, child: face),
            )
          : InkWell(
              onTap: widget.onPressed,
              onLongPress: widget.onLongPress,
              onHover: onHover,
              hoverColor: TermulButtons.iconHover(p),
              highlightColor: TermulButtons.iconPressed(p),
              borderRadius: TermulButtons.radius,
              child: face,
            ),
    );

    return TuiTooltip(
      message: widget.tooltip,
      // Said as something else, the tooltip is for the eye alone.
      excludeFromSemantics: widget.spoken != null,
      // Below all that takes the pointer, not only the middle of the square.
      verticalOffset: reaches ? (side + reach.vertical) / 2 + 4 : null,
      // A button with an open state inks on a surface of its own: the wash
      // would be hidden under a bar that paints its background.
      child: widget.selected == null
          ? button
          : Material(type: MaterialType.transparency, child: button),
    );
  }
}

/// App-wide [TooltipThemeData] matching [TuiTooltip] visuals.
TooltipThemeData tuiTooltipTheme(TermulPalette palette) => TooltipThemeData(
  waitDuration: tuiTooltipWait,
  showDuration: tuiTooltipShow,
  padding: TermulCards.tooltipPadding,
  margin: const EdgeInsets.symmetric(horizontal: 8),
  verticalOffset: 12,
  triggerMode: TooltipTriggerMode.longPress,
  decoration: TermulCards.tooltip(palette),
  textStyle: TermulCards.tooltipText(palette),
);
