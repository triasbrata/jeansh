// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_button.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// The label's accessibility text is the label as written, not the
// upper-cased one drawn, so a finder or a screen reader reads the word;
// and the button is a node of its own, so that word is not run together
// with the text beside it; a label wider than the room it is given, as at
// a large UI text size, wraps rather than overflows. A button can carry a
// widget before its label (leading), for the spinner of one that is running;
// `centered` puts the label in the middle of a button given a width to fill;
// `icon` draws a square button with that icon, its label still what is read.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_text.dart';
import '../../telemetry/tap_log.dart';

enum TuiButtonVariant { primary, secondary, danger }

/// Tappable chrome control — paper primary on light themes.
class TuiButton extends StatefulWidget {
  const TuiButton({
    super.key,
    required this.label,
    this.onPressed,
    this.variant = TuiButtonVariant.primary,
    this.prefix,
    this.leading,
    this.logName,
    this.centered = false,
    this.icon,
  });

  final String label;

  /// The name a tap is logged under, always a fixed word from code: a label
  /// built from a host, a file or a session passes one, or is logged as a
  /// plain button.
  final String? logName;
  final VoidCallback? onPressed;
  final TuiButtonVariant variant;
  final String? prefix;

  /// Jeansh: the label in the middle of a button wider than it.
  final bool centered;

  /// Jeansh: drawn alone in a rounded square, in the label's place.
  final IconData? icon;

  /// A mark before the label that is not a letter, such as a spinner. Added
  /// for Jeansh.
  final Widget? leading;

  @override
  State<TuiButton> createState() => _TuiButtonState();
}

class _TuiButtonState extends State<TuiButton> {
  bool _hover = false;
  bool _pressed = false;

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

    // Light primary: paper fill + ink label + indigo mark square.
    // Dark themes keep filled accent primary.
    final lightPrimary =
        p.isLight &&
        widget.icon == null &&
        widget.variant == TuiButtonVariant.primary;

    late final Color fg;
    late final Color bg;
    late final Color border;

    switch (widget.variant) {
      case TuiButtonVariant.primary:
        if (lightPrimary) {
          fg = enabled ? p.text : p.dim;
          bg = enabled ? (_hover ? p.bg : p.panel) : p.bg;
          border = Colors.transparent;
        } else {
          fg = p.bg;
          bg = enabled
              ? (_pressed
                    ? p.accent.withValues(alpha: 0.85)
                    : (_hover ? p.accent.withValues(alpha: 0.92) : p.accent))
              : p.dim;
          border = bg;
        }
      case TuiButtonVariant.secondary:
        fg = enabled ? (p.isLight ? p.accent : p.text) : p.dim;
        bg = _hover && enabled ? p.selection : Colors.transparent;
        border = p.border;
      case TuiButtonVariant.danger:
        fg = p.isLight ? p.panel : p.bg;
        bg = enabled ? p.deep : p.dim;
        border = bg;
    }

    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      label: widget.label,
      onTap: onPressed,
      excludeSemantics: true,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
          onTap: onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 80),
            decoration: BoxDecoration(
              color: bg,
              border: Border.all(color: border),
              borderRadius: widget.icon == null
                  ? null
                  : BorderRadius.circular(8),
            ),
            child: widget.icon != null
                ? SizedBox.square(
                    dimension: 32,
                    child: Icon(widget.icon, size: 18, color: fg),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: widget.centered
                        ? MainAxisAlignment.center
                        : MainAxisAlignment.start,
                    children: [
                      Flexible(
                        child: Padding(
                          padding: EdgeInsets.only(
                            left: lightPrimary ? 12 : 12,
                            right: lightPrimary ? 8 : 12,
                            top: 6,
                            bottom: 6,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.leading != null) ...[
                                widget.leading!,
                                const SizedBox(width: 6),
                              ],
                              if (widget.prefix != null && !lightPrimary) ...[
                                Text(
                                  widget.prefix!,
                                  style: TextStyle(
                                    fontFamily: TermulFonts.mono,
                                    color: fg,
                                    fontSize: 11,
                                    height: 1.2,
                                    letterSpacing: 0.4,
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                              Flexible(
                                child: Text(
                                  widget.label.toUpperCase(),
                                  style: TextStyle(
                                    fontFamily: TermulFonts.mono,
                                    color: fg,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                    height: 1.2,
                                    letterSpacing: 0.4,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (lightPrimary)
                        Container(
                          width: 28,
                          height: 28,
                          color: enabled ? p.accent : p.dim,
                          alignment: Alignment.center,
                          child: Text(
                            widget.prefix ?? '/',
                            style: TextStyle(
                              fontFamily: TermulFonts.display,
                              color: p.panel,
                              fontSize: 14,
                              fontWeight: FontWeight.w400,
                              height: 1,
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ),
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
  });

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
