// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_text.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// styleOf gives the line's style alone, for a caller that measures it.

import 'package:flutter/material.dart';

import 'termul_theme.dart';

enum TuiTextTone {
  normal,
  muted,
  dim,
  accent,
  green,
  yellow,
  red,
  blue,
  cyan,
  magenta,
}

/// Mono body line — primary typography primitive for panes and chrome.
class TuiText extends StatelessWidget {
  const TuiText(
    this.data, {
    super.key,
    this.tone = TuiTextTone.normal,
    this.size = 13,
    this.bold = false,
    this.maxLines,
    this.overflow,
  });

  final String data;
  final TuiTextTone tone;
  final double size;
  final bool bold;
  final int? maxLines;
  final TextOverflow? overflow;

  static TextStyle styleOf(
    BuildContext context, {
    TuiTextTone tone = TuiTextTone.normal,
    double size = 13,
    bool bold = false,
  }) {
    final p = TermulThemeData.of(context).palette;
    final color = switch (tone) {
      TuiTextTone.normal => p.text,
      TuiTextTone.muted => p.muted,
      TuiTextTone.dim => p.dim,
      TuiTextTone.accent => p.accent,
      TuiTextTone.green => p.green,
      TuiTextTone.yellow => p.yellow,
      TuiTextTone.red => p.red,
      TuiTextTone.blue => p.blue,
      TuiTextTone.cyan => p.cyan,
      TuiTextTone.magenta => p.magenta,
    };

    return TextStyle(
      fontFamily: TermulFonts.ui,
      color: color,
      fontSize: size,
      fontWeight: bold ? FontWeight.w500 : FontWeight.w400,
      height: size <= 10 ? 1.3 : 1.45,
      letterSpacing: size <= 10 ? -0.3 : 0.2,
    );
  }

  @override
  Widget build(BuildContext context) => Text(
    data,
    maxLines: maxLines,
    overflow: overflow,
    style: styleOf(context, tone: tone, size: size, bold: bold),
  );
}
