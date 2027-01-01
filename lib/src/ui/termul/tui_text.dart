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

/// Jeansh: [text], its [marks] and what matches a word of [words], in lower
/// case, in [strong]: a list's row marking what was typed to find it.
TextSpan tuiMarked(
  String text,
  List<String> words,
  TextStyle strong, {
  List<(int, int)> marks = const [],
}) {
  if (words.isEmpty && marks.isEmpty) return TextSpan(text: text);
  final marked = List.filled(text.length, false);
  for (final (from, to) in marks) {
    final start = from.clamp(0, text.length);
    marked.fillRange(start, to.clamp(start, text.length), true);
  }
  final lower = text.toLowerCase();
  // A letter whose lower case is longer would put the marks out of place.
  if (lower.length == text.length) {
    for (final word in words) {
      for (
        var at = lower.indexOf(word);
        at >= 0;
        at = lower.indexOf(word, at + word.length)
      ) {
        marked.fillRange(at, at + word.length, true);
      }
    }
  }
  if (!marked.contains(true)) return TextSpan(text: text);
  final spans = <TextSpan>[];
  var from = 0;
  for (var i = 1; i <= text.length; i++) {
    if (i < text.length && marked[i] == marked[from]) continue;
    spans.add(
      TextSpan(
        text: text.substring(from, i),
        style: marked[from] ? strong : null,
      ),
    );
    from = i;
  }
  return TextSpan(children: spans);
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
