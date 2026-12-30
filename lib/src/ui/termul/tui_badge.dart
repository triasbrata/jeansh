// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_badge.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh: a TuiBadge can have an icon before its word, and has
// round ends.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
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
  });

  final String label;
  final TuiTextTone tone;

  /// Jeansh: before the word, in its colour.
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      label: label,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: p.surface,
          border: Border.all(color: p.border),
          borderRadius: TermulInputs.badgeRadius,
        ),
        child: switch (icon) {
          null => TuiText(label, tone: tone, size: 10, bold: true),
          final icon => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 11,
                color: TuiText.styleOf(context, tone: tone).color,
              ),
              const SizedBox(width: 4),
              Flexible(child: TuiText(label, tone: tone, size: 10, bold: true)),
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
  });

  final int count;
  final int max;

  /// Jeansh: rounded at both ends, as the v2 design draws a count.
  final bool pill;

  /// Jeansh: what stands after the number, such as `↑`.
  final String suffix;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    if (count <= 0) return const SizedBox.shrink();
    final text = '${count > max ? '$max+' : '$count'}$suffix';
    return Semantics(
      label: '$count items',
      child: Container(
        constraints: const BoxConstraints(minWidth: 18),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: p.accent,
          border: Border.all(color: p.accent),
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
              color: p.isLight ? p.panel : p.bg,
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }
}
