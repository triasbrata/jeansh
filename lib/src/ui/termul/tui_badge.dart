// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_badge.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh: a TuiBadge can have an icon before its word, and has
// round ends; a TuiCountBadge can be quiet, in the ink of what holds it (ink,
// on).

import 'package:flutter/material.dart';

import '../tui.dart' show tuiContrast, tuiContrasted;
import 'termul_palette.dart';
import 'termul_theme.dart';
import 'tui_on_colour.dart';
import 'tui_text.dart';

enum TuiAgentState { working, blocked, done, idle, unknown }

extension TuiAgentStateX on TuiAgentState {
  String get glyph => switch (this) {
    TuiAgentState.working => '●',
    TuiAgentState.blocked => '◉',
    TuiAgentState.done => '●',
    TuiAgentState.idle => '○',
    TuiAgentState.unknown => '·',
  };

  String get label => name;

  TuiTextTone get tone => switch (this) {
    TuiAgentState.working => TuiTextTone.green,
    TuiAgentState.blocked => TuiTextTone.yellow,
    TuiAgentState.done => TuiTextTone.blue,
    TuiAgentState.idle => TuiTextTone.dim,
    TuiAgentState.unknown => TuiTextTone.muted,
  };
}

/// Agent/runtime status glyph with optional text label.
class TuiStatusDot extends StatelessWidget {
  const TuiStatusDot({super.key, required this.state, this.showLabel = false});

  final TuiAgentState state;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: showLabel ? '${state.label} agent' : '${state.label} status',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TuiText(state.glyph, tone: state.tone, size: 12, bold: true),
          if (showLabel) ...[
            const SizedBox(width: 6),
            TuiText(state.label, tone: state.tone, size: 11),
          ],
        ],
      ),
    );
  }
}

/// Small outlined tag for model names, keys, or meta labels.
class TuiBadge extends StatelessWidget {
  const TuiBadge({
    super.key,
    required this.label,
    this.tone = TuiTextTone.muted,
    this.icon,
    this.on,
  });

  final String label;
  final TuiTextTone tone;

  /// Jeansh: before the word, in its colour.
  final IconData? icon;

  /// Jeansh: when set (e.g. an environment bar's fill), tints the pill off
  /// [on] and chooses black or white ink for high contrast (>= 4.5:1 on
  /// colours where either ink passes).
  final Color? on;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final on = this.on;
    final Color fill;
    final Color border;
    final Color? ink;
    if (on == null) {
      fill = p.surface;
      border = p.border;
      ink = null;
    } else {
      const white = Color(0xFFFFFFFF);
      const black = Color(0xFF000000);
      final chosen = tuiContrast(white, on) >= tuiContrast(black, on)
          ? white
          : black;
      fill = Color.alphaBlend(
        (chosen == black ? white : black).withValues(alpha: 0.16),
        on,
      );
      border = chosen.withValues(alpha: 0.30);
      ink = chosen;
    }
    final text = ink == null
        ? TuiText(label, tone: tone, size: 10, bold: true)
        : TuiOnColour(ink: ink, child: TuiText(label, size: 10, bold: true));
    return Semantics(
      label: label,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: fill,
          border: Border.all(color: border),
          borderRadius: TermulInputs.badgeRadius,
        ),
        child: switch (icon) {
          null => text,
          final icon => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 11,
                color: ink ?? TuiText.styleOf(context, tone: tone).color,
              ),
              const SizedBox(width: 4),
              Flexible(child: text),
            ],
          ),
        },
      ),
    );
  }
}

/// Numeric counter chip — unread counts, tab badges.
class TuiCountBadge extends StatelessWidget {
  const TuiCountBadge({
    super.key,
    required this.count,
    this.max = 99,
    this.pill = false,
    this.suffix = '',
    this.ink,
    this.on = Colors.transparent,
  });

  final int count;
  final int max;

  /// Jeansh: rounded at both ends, as the v2 design draws a count.
  final bool pill;

  /// Jeansh: what stands after the number, such as `↑`.
  final String suffix;

  /// Jeansh: the text colour of what holds the count, a tab's: the number is
  /// in it on a faint wash of it, not on a fill of the accent. It moves from
  /// [ink] only as far as 4.5:1 asks.
  final Color? ink;

  /// Jeansh: what [ink] is written on, such as a picked tab's wash, over the
  /// page or a panel.
  final Color on;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    if (count <= 0) return const SizedBox.shrink();
    final text = '${count > max ? '$max+' : '$count'}$suffix';
    final ink = this.ink;
    final wash = ink?.withValues(alpha: .1);
    return Semantics(
      label: '$count items',
      child: Container(
        constraints: const BoxConstraints(minWidth: 18),
        // A quiet one is never taller than the words beside it.
        padding: EdgeInsets.symmetric(
          horizontal: 5,
          vertical: ink == null ? 2 : 1,
        ),
        decoration: BoxDecoration(
          color: wash ?? p.accent,
          border: ink == null ? Border.all(color: p.accent) : null,
          borderRadius: pill
              ? const BorderRadius.all(Radius.circular(9))
              : null,
        ),
        // As tall as its number in a taller row, not as tall as the row.
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            text,
            style: TextStyle(
              fontFamily: TermulFonts.ui,
              fontSize: 10,
              fontWeight: FontWeight.w500,
              color: ink == null
                  ? (p.isLight ? p.panel : p.bg)
                  : _readable(p, ink, wash!),
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }

  Color _readable(TermulPalette p, Color ink, Color wash) {
    var colour = ink;
    // A count's holder can lie on the page, a panel or a bar.
    for (final page in [p.bg, p.panel, p.sidebar]) {
      colour = tuiContrasted(
        colour,
        Color.alphaBlend(wash, Color.alphaBlend(on, page)),
        4.5,
      );
    }
    return colour;
  }
}
