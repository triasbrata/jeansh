// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_text.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// styleOf gives the line's style alone, for a caller that measures it.
// [TuiText.code] draws in the terminal's font whatever the app's own is.
// [TuiTerminalText] draws what a program printed.

import 'package:flutter/material.dart';

import '../settings_page.dart' show terminalSettings;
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
    this.code = false,
    this.maxLines,
    this.overflow,
  });

  final String data;
  final TuiTextTone tone;
  final double size;
  final bool bold;

  /// A command, a path: the terminal's font, with no tracking.
  final bool code;
  final int? maxLines;
  final TextOverflow? overflow;

  static TextStyle styleOf(
    BuildContext context, {
    TuiTextTone tone = TuiTextTone.normal,
    double size = 13,
    bool bold = false,
    bool code = false,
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
      fontFamily: code ? TermulFonts.mono : TermulFonts.ui,
      color: color,
      fontSize: size,
      fontWeight: bold ? FontWeight.w500 : FontWeight.w400,
      height: size <= 10 ? 1.3 : 1.45,
      letterSpacing: code ? 0 : (size <= 10 ? -0.3 : 0.2),
    );
  }

  @override
  Widget build(BuildContext context) => Text(
    data,
    maxLines: maxLines,
    overflow: overflow,
    style: styleOf(context, tone: tone, size: size, bold: bold, code: code),
  );
}

/// What a program printed: the terminal's font, with the glyphs it falls back
/// to, at the font's own line height.
class TuiTerminalText extends StatelessWidget {
  const TuiTerminalText(this.data, {super.key, this.size = 12});

  final String data;
  final double size;

  @override
  Widget build(BuildContext context) => Text(
    data,
    style: TextStyle(
      fontFamily: terminalSettings.value.fontFamily,
      fontFamilyFallback: terminalSettings.value.fontFamilyFallback,
      fontSize: size,
      color: TermulThemeData.of(context).palette.text,
    ),
  );
}

/// Characters a field holds but shows nothing of and gives no room, as a
/// Markdown marker away from the caret.
const tuiUnseenText = TextStyle(
  fontSize: 0.01,
  letterSpacing: 0,
  wordSpacing: 0,
  color: Color(0x00000000),
  backgroundColor: Color(0x00000000),
  decoration: TextDecoration.none,
);
