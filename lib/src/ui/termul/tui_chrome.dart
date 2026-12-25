// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_chrome.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// TuiSectionLabel is drawn as written, as the v2 design's section headers,
// or in [TuiSectionLabel.caps] where the design draws small capitals; it is
// named to a screen reader as written, and as a node of its own.

import 'package:flutter/material.dart';

import 'termul_theme.dart';

/// Section heading used in settings and gallery rails.
class TuiSectionLabel extends StatelessWidget {
  const TuiSectionLabel(this.title, {super.key, this.caps = false});

  final String title;

  /// The small capitals over a sidebar's or a menu's rows.
  final bool caps;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      container: true,
      header: true,
      label: title,
      excludeSemantics: true,
      child: Text(
        caps ? title.toUpperCase() : title,
        style: TextStyle(
          fontFamily: TermulFonts.mono,
          fontSize: caps ? 11 : 13,
          fontWeight: FontWeight.w600,
          letterSpacing: caps ? .4 : 0,
          height: 1.4,
          color: caps ? p.dim : p.muted,
        ),
      ),
    );
  }
}

/// Hairline horizontal rule — chrome divider.
class TuiDivider extends StatelessWidget {
  const TuiDivider({super.key, this.height = 1, this.indent = 0});

  final double height;
  final double indent;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Padding(
      padding: EdgeInsets.only(left: indent),
      child: Container(height: height, color: p.border),
    );
  }
}
