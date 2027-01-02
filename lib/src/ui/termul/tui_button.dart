// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_button.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// Drawn as the v2 design draws it (TermulButtons in termul_theme.dart): a
// rounded rectangle in one of three sizes, 44 high on a phone, the label as
// written; primary, secondary (outlined), ghost (bare), danger and link
// (bare, in the accent), soft (the accent on its own wash, as a tab that
// is showing) and profile (filled with a profile's colour). The label is the button's accessibility text, so a
// finder or a screen reader reads the word, and the button is a node of its
// own, so that word is not run together with the text beside it; a label
// wider than the room it is given, as at a large UI text size, wraps rather
// than overflows. A button can carry a widget before its label (leading), for
// the spinner of one that is running, and a `count` after it, in the
// button's own ink, part of the one button; `centered` puts the label in the middle
// of a button given a width to fill, as a profile one always does; `icon`
// draws a square button with that
// icon, its label still what is read.

import 'package:flutter/material.dart';

import '../../platform.dart';
import 'termul_theme.dart';
import 'tui_badge.dart';
import 'tui_text.dart';
import '../../telemetry/tap_log.dart';

enum TuiButtonVariant {
  primary,
  secondary,
  ghost,
  danger,
  link,
  soft,
  surface,
  profile,
}

/// The design's sizes for a desktop or a tablet; a phone draws every button
/// at its own.
enum TuiButtonSize { small, medium, large }

/// Tappable chrome control — the accent's fill on the primary one.
class TuiButton extends StatefulWidget {
  const TuiButton({
    super.key,
    required this.label,
    this.onPressed,
    this.variant = TuiButtonVariant.primary,
    this.size = TuiButtonSize.medium,
    this.prefix,
    this.leading,
    this.logName,
    this.focusable = false,
    this.focusNode,
    this.autofocus = false,
    this.centered = false,
    this.icon,
    this.selected,
    this.fill,
    this.unready = false,
    this.compact = false,
    this.oneLine = false,
    this.count = 0,
    this.spoken,
  }) : subtitle = null,
       trailing = null,
       live = false,
       menu = null,
       onLongPress = null,
       onSecondaryTapUp = null,
       keepChildSemantics = false,
       _isRow = false;

  /// Jeansh: a full-width card row button with an [icon], [label], optional
  /// [subtitle], [menu], and [trailing] text (or a chevron when omitted),
  /// sharing [TuiButton]'s corners, hover/press states and focus ring.
  const TuiButton.row({
    super.key,
    required this.icon,
    required this.label,
    this.subtitle,
    this.trailing,
    this.live = false,
    this.menu,
    this.onPressed,
    this.onLongPress,
    this.onSecondaryTapUp,
    this.logName,
    this.focusable = false,
    this.focusNode,
    this.autofocus = false,
    this.keepChildSemantics = false,
  }) : variant = TuiButtonVariant.surface,
       size = TuiButtonSize.medium,
       prefix = null,
       leading = null,
       centered = false,
       selected = null,
       fill = null,
       unready = false,
       compact = false,
       oneLine = true,
       count = 0,
       spoken = null,
       _isRow = true;

  /// Jeansh: a second line under [label] in [TuiButton.row].
  final String? subtitle;

  /// Jeansh: quiet text at the end of [TuiButton.row]; a chevron shows when
  /// omitted.
  final String? trailing;

  /// Jeansh: colours [trailing] in [TermulPalette.green] when true.
  final bool live;

  /// Jeansh: an optional menu button shown before [trailing] in [TuiButton.row].
  final Widget? menu;

  /// Jeansh: long-press and right-click handlers for [TuiButton.row].
  final VoidCallback? onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;

  /// Jeansh: leaves descendant semantics unmerged for [TuiButton.row] even
  /// without a [menu].
  final bool keepChildSemantics;

  final bool _isRow;

  /// Jeansh: a number after the label, or after the [icon], none shown at
  /// nothing.
  final int count;

  /// Jeansh: what a screen reader says in the [label]'s place, such as the
  /// label with what [count] counts.
  final String? spoken;

  /// Jeansh: dimmed, and still pressed: what it does is not to be done yet.
  final bool unready;

  /// Jeansh: keeps [size] on a phone too, for a bar too low for a phone's 44.
  final bool compact;

  /// Jeansh: a label too long for its room ends in … rather than wrapping.
  final bool oneLine;

  /// The profile's colour, for [TuiButtonVariant.profile]; its label is
  /// black or white, whichever reads on it.
  final Color? fill;

  /// Said to a screen reader where the button is one of a set, such as a tab.
  final bool? selected;

  final String label;

  /// The name a tap is logged under, always a fixed word from code: a label
  /// built from a host, a file or a session passes one, or is logged as a
  /// plain button.
  final String? logName;

  /// Jeansh: reached with Tab and worked with Enter or Space. Off unless a
  /// screen asks: a button that took focus would take it from a terminal too.
  final bool focusable;

  /// Jeansh: a [focusable] button's node, for a caller that moves to it.
  final FocusNode? focusNode;

  /// Jeansh: a [focusable] button that takes the keyboard when it appears.
  final bool autofocus;
  final VoidCallback? onPressed;
  final TuiButtonVariant variant;
  final TuiButtonSize size;
  final String? prefix;

  /// Jeansh: the label in the middle of a button wider than it.
  final bool centered;

  /// Jeansh: drawn alone in a rounded square, in the label's place.
  final IconData? icon;

  /// A mark before the label that is not a letter, such as a spinner. Added
  /// for Jeansh.
  final Widget? leading;

  static ({double height, double padding, double font}) _sizeOf(
    BuildContext context,
    TuiButtonSize size,
    bool compact,
  ) {
    // A touch screen narrower than a tablet, either way up.
    final phone = !isDesktop && MediaQuery.sizeOf(context).shortestSide < 600;
    return phone && !compact
        ? TermulButtons.phone
        : switch (size) {
            TuiButtonSize.small => TermulButtons.small,
            TuiButtonSize.medium => TermulButtons.medium,
            TuiButtonSize.large => TermulButtons.large,
          };
  }

  static TextStyle _styleOf(double font, [Color? color]) => TextStyle(
    fontFamily: TermulFonts.ui,
    color: color,
    fontSize: font,
    fontWeight: TermulButtons.weight,
    height: 1.2,
  );

  /// Jeansh: how wide a button of [label] draws, with a [leading] mark the
  /// size of an icon or none, for a row that has to know whether its words fit.
  static double widthOf(
    BuildContext context,
    String label, {
    TuiButtonSize size = TuiButtonSize.medium,
    bool compact = false,
    bool leading = false,
  }) {
    final drawn = _sizeOf(context, size, compact);
    final words = TextPainter(
      text: TextSpan(
        text: label,
        style: DefaultTextStyle.of(context).style.merge(_styleOf(drawn.font)),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = words.width;
    words.dispose();
    // The padding and the border, each side.
    return width +
        2 * drawn.padding +
        (leading ? TermulButtons.icon + TermulButtons.gap : 0);
  }

  @override
  State<TuiButton> createState() => _TuiButtonState();
}

class _TuiButtonState extends State<TuiButton> {
  bool _hover = false;
  bool _pressed = false;
  bool _focused = false;

  /// Jeansh: the focus itself, ringed or not, for a reader of the screen.
  bool _has = false;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final enabled = widget.onPressed != null;
    final onPressed = enabled
        ? () {
            logTap(context, widget.logName, 'button');
            widget.onPressed!();
          }
        : null;

    final colors = switch (widget.variant) {
      TuiButtonVariant.primary => TermulButtons.primary(p),
      TuiButtonVariant.secondary => TermulButtons.secondary(p),
      TuiButtonVariant.ghost => TermulButtons.ghost(p),
      TuiButtonVariant.danger => TermulButtons.danger(p),
      TuiButtonVariant.link => TermulButtons.link(p),
      TuiButtonVariant.soft => TermulButtons.soft(p),
      TuiButtonVariant.surface => TermulButtons.surface(p),
      TuiButtonVariant.profile => TermulButtons.profile(
        widget.fill ?? p.accent,
      ),
    };
    final held = enabled && _pressed;
    final hovered = enabled && _hover;
    final bg = held ? colors.pressed : (hovered ? colors.hover : colors.fill);
    final fg = held || hovered ? colors.hoverInk : colors.ink;

    final size = TuiButton._sizeOf(context, widget.size, widget.compact);
    final style = TuiButton._styleOf(size.font, fg);

    final count = TuiCountBadge(
      count: widget.count,
      pill: true,
      ink: fg,
      on: bg,
    );

    final theme = Theme.of(context);
    final inner = MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        onTap: onPressed,
        onLongPress: enabled ? widget.onLongPress : null,
        onSecondaryTapUp: enabled ? widget.onSecondaryTapUp : null,
        child: Opacity(
          opacity: enabled && !widget.unready ? 1 : TermulButtons.disabled,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 80),
            decoration: BoxDecoration(
              color: bg,
              border: Border.all(color: _focused ? p.text : colors.border),
              borderRadius: TermulButtons.radius,
            ),
            child: widget._isRow
                ? Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: TermulButtons.medium.padding - 1,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        if (widget.icon != null) ...[
                          Icon(widget.icon, size: 20, color: p.accent),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium!.copyWith(
                                  color: fg,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (widget.subtitle case final subtitle?)
                                Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall!.copyWith(
                                    color: p.dim,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        ?widget.menu,
                        if (widget.trailing case final trailing?)
                          Text(
                            trailing,
                            style: theme.textTheme.labelSmall!.copyWith(
                              color: widget.live || trailing == 'Connected'
                                  ? p.green
                                  : p.dim,
                            ),
                          )
                        else
                          Icon(Icons.chevron_right, size: 18, color: p.dim),
                      ],
                    ),
                  )
                : widget.icon != null
                ? SizedBox(
                    height: TermulButtons.square,
                    width: widget.count > 0 ? null : TermulButtons.square,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (widget.count > 0)
                          const SizedBox(width: TermulButtons.gap),
                        Icon(widget.icon, size: TermulButtons.icon, color: fg),
                        if (widget.count > 0) ...[
                          const SizedBox(width: TermulButtons.gap),
                          count,
                          const SizedBox(width: TermulButtons.gap),
                        ],
                      ],
                    ),
                  )
                : ConstrainedBox(
                    // The border is one of the design's pixels.
                    constraints: BoxConstraints(minHeight: size.height - 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment:
                          widget.centered ||
                              widget.variant == TuiButtonVariant.profile
                          ? MainAxisAlignment.center
                          : MainAxisAlignment.start,
                      children: [
                        Flexible(
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: size.padding - 1,
                              vertical: 4,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (widget.leading != null) ...[
                                  widget.leading!,
                                  const SizedBox(width: TermulButtons.gap),
                                ],
                                if (widget.prefix != null) ...[
                                  Text(widget.prefix!, style: style),
                                  const SizedBox(width: TermulButtons.gap),
                                ],
                                Flexible(
                                  child: Text(
                                    widget.label,
                                    style: style,
                                    maxLines: widget.oneLine ? 1 : null,
                                    overflow: widget.oneLine
                                        ? TextOverflow.ellipsis
                                        : null,
                                  ),
                                ),
                                if (widget.count > 0) ...[
                                  const SizedBox(width: TermulButtons.gap),
                                  count,
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
    final button =
        widget._isRow && (widget.menu != null || widget.keepChildSemantics)
        ? Semantics(container: true, child: inner)
        : Semantics(
            container: true,
            button: true,
            enabled: enabled,
            selected: widget.selected,
            focusable: widget.focusable ? enabled : null,
            focused: widget.focusable ? _has : null,
            label: widget.spoken ?? widget.label,
            onTap: onPressed,
            excludeSemantics: true,
            child: inner,
          );
    if (!widget.focusable) return button;
    return FocusableActionDetector(
      enabled: enabled,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      // No node of its own: an unnamed focusable node around the button is
      // what a driver or a screen reader would land on instead of it.
      includeFocusSemantics: false,
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onPressed?.call();
            return null;
          },
        ),
      },
      onFocusChange: (has) => setState(() => _has = has),
      onShowFocusHighlight: (focused) => setState(() => _focused = focused),
      child: button,
    );
  }
}

/// Keyboard chord hint: boxed keys + dim action label.
class TuiKeyHint extends StatelessWidget {
  const TuiKeyHint({
    super.key,
    required this.keys,
    required this.label,
    this.icons,
  }) : row = false;

  /// A line of a list of shortcuts: the keys in a chip as wide as the others,
  /// what they do in the text's own size beside it.
  const TuiKeyHint.row({super.key, required this.keys, required this.label})
    : icons = null,
      row = true;

  final bool row;

  /// What the keys are called, for a reader of the screen.
  final String keys;
  final String label;

  /// Icons to draw in place of the [keys] text, for keys a terminal font may
  /// not have a glyph for (arrows, Return): drawn from the icon font, which
  /// is always there.
  final List<IconData>? icons;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    if (row) {
      return Semantics(
        container: true,
        label: '$keys $label',
        excludeSemantics: true,
        child: Row(
          children: [
            Container(
              constraints: const BoxConstraints(minWidth: 52),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: TermulInputs.rowRadius,
              ),
              child: Text(
                keys,
                textAlign: TextAlign.center,
                style: TermulInputs.note(p, p.text),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TermulInputs.row(
                  p,
                  p.text,
                ).copyWith(fontWeight: TermulButtons.weight),
              ),
            ),
          ],
        ),
      );
    }
    return Semantics(
      label: '$keys $label',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              border: Border.all(color: p.border),
              color: p.surface,
            ),
            child: icons == null
                ? TuiText(keys, tone: TuiTextTone.accent, size: 11, bold: true)
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final icon in icons!)
                        Icon(icon, size: 12, color: p.accent),
                    ],
                  ),
          ),
          const SizedBox(width: 6),
          TuiText(label, tone: TuiTextTone.dim, size: 11),
        ],
      ),
    );
  }
}
