// Jeansh's own, in termul's style: termul has no chip that opens a menu.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_tooltip.dart';

/// A pill that opens something, such as the composer's mode and model chips:
/// no fill at rest, filled under the pointer, tinted in the accent with its
/// chevron turned up while what it opened is up, and ringed in the accent
/// while it holds the keyboard.
class TuiChip extends StatefulWidget {
  const TuiChip({
    super.key,
    this.tapKey,
    required this.label,
    this.tip = '',
    this.hint,
    this.dot,
    this.icon,
    this.tint,
    this.words = const [],
    this.ink,
    this.trailing = const [],
    this.chevron = false,
    this.outlined = false,
    this.framed = false,
    this.toggled,
    required this.onTap,
  });

  /// On what takes the tap, so its semantics are the chip's own.
  final Key? tapKey;

  /// What a screen reader says, whatever the chip shows.
  final String label;
  final String? hint;
  final String tip;

  /// A spot of colour before the words.
  final Color? dot;
  final IconData? icon;

  /// The icon's colour where it is not the words'.
  final Color? tint;

  /// The first in the chip's ink, the rest muted, a dot between each two.
  final List<String> words;

  /// The ink of the icon and the first word, where not the text's.
  final Color? ink;

  /// Drawn after the words, such as a ring.
  final List<Widget> trailing;
  final bool chevron;

  /// Draws a hairline border at rest (muted unless [framed] is true).
  final bool outlined;

  /// Draws an accent border around the chip, e.g. on a picked row or active
  /// toggle.
  final bool framed;

  /// Semantics toggle state for chips that switch something on or off.
  final bool? toggled;

  /// Opens what the chip opens from [anchor], done when that closes. Null for
  /// a chip that only says something.
  final Future<void> Function(BuildContext anchor)? onTap;

  static const _pill = BorderRadius.all(Radius.circular(999));

  /// Room for a cut name, and for each thing that follows it.
  static const _least = 72.0;
  static const _leastMore = 48.0;

  @override
  State<TuiChip> createState() => _TuiChipState();
}

class _TuiChipState extends State<TuiChip> {
  var _open = false;
  var _hover = false;
  var _focused = false;

  Future<void> _tap(BuildContext anchor) async {
    setState(() => _open = true);
    try {
      await widget.onTap!(anchor);
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final active = widget.onTap != null;
    final ink = _open ? p.accent : widget.ink ?? p.text;
    final fill = _open
        ? TermulInputs.lit(p)
        : active && _hover
        ? p.text.withValues(alpha: .07)
        : null;
    final hasOutline = widget.outlined || widget.framed;
    Widget word(String text, Color color) => Text(
      text,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontFamily: TermulFonts.ui,
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: color,
      ),
    );
    final least =
        (TuiChip._least +
            (widget.words.length > 1 ? TuiChip._leastMore : 0) +
            (widget.trailing.isNotEmpty ? TuiChip._leastMore : 0)) *
        math.max(1, MediaQuery.textScalerOf(context).scale(12) / 12);
    return Builder(
      builder: (anchor) {
        final tap = active ? () => _tap(anchor) : null;
        return TuiTooltip(
          message: widget.tip,
          excludeFromSemantics: true,
          child: Semantics(
            container: true,
            button: active,
            toggled: widget.toggled,
            label: widget.label,
            hint: widget.hint,
            excludeSemantics: true,
            onTap: tap,
            child: InkWell(
              key: widget.tapKey,
              onTap: tap,
              borderRadius: TuiChip._pill,
              hoverColor: Colors.transparent,
              focusColor: Colors.transparent,
              onHover: (on) => setState(() => _hover = on),
              onFocusChange: (on) => setState(() => _focused = on),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 1),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: fill,
                    borderRadius: TuiChip._pill,
                    border: Border.all(
                      width: 2,
                      color: _focused && !_open
                          ? TermulInputs.ring(p)
                          : Colors.transparent,
                    ),
                  ),
                  child: (() {
                    final inner = ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: 26,
                        minWidth: 32,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        // The first word is cut where the row is short of
                        // room. Only under [_least] is the whole scaled down.
                        child: LayoutBuilder(
                          builder: (context, room) => FittedBox(
                            fit: BoxFit.scaleDown,
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: math.max(room.maxWidth, least),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (widget.dot case final dot?) ...[
                                    TuiDot(color: _open ? p.accent : dot),
                                    if (widget.words.isNotEmpty)
                                      const SizedBox(width: 6),
                                  ],
                                  if (widget.icon case final icon?) ...[
                                    Icon(
                                      icon,
                                      size: 14,
                                      color: _open
                                          ? p.accent
                                          : widget.tint ?? ink,
                                    ),
                                    if (widget.words.isNotEmpty)
                                      const SizedBox(width: 6),
                                  ],
                                  for (final (n, text) in widget.words.indexed)
                                    if (n == 0)
                                      Flexible(child: word(text, ink))
                                    else ...[
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 3,
                                        ),
                                        child: word('·', p.dim),
                                      ),
                                      word(text, p.muted),
                                    ],
                                  ...widget.trailing,
                                  if (widget.chevron) ...[
                                    const SizedBox(width: 4),
                                    Icon(
                                      _open
                                          ? Icons.expand_less
                                          : Icons.expand_more,
                                      size: 14,
                                      color: _open ? p.accent : p.dim,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                    if (!hasOutline) return inner;
                    return DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: TuiChip._pill,
                        border: Border.all(
                          color: widget.framed ? p.accent : p.border,
                        ),
                      ),
                      child: inner,
                    );
                  })(),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A word on a list with its way off it, with a field's corners: a tap takes
/// it off.
class TuiRemovableChip extends StatelessWidget {
  const TuiRemovableChip({
    super.key,
    this.tapKey,
    required this.label,
    required this.semanticLabel,
    required this.onRemove,
    this.minHeight = 28,
  });

  /// On what takes the tap.
  final Key? tapKey;
  final String label;

  /// What a screen reader calls the button.
  final String semanticLabel;
  final VoidCallback onRemove;

  /// A finger's height on a phone.
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final radius = TermulInputs.fieldRadius(context);
    return Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      onTap: onRemove,
      child: InkWell(
        key: tapKey,
        onTap: onRemove,
        borderRadius: radius,
        child: Container(
          constraints: BoxConstraints(minHeight: minHeight),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(color: p.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontFamily: TermulFonts.ui,
                  fontSize: 12,
                  color: p.text,
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.close, size: 13, color: p.muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// A round spot of colour, such as a state's before its word.
class TuiDot extends StatelessWidget {
  const TuiDot({super.key, required this.color, this.size = 7});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: DecoratedBox(
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    ),
  );
}
