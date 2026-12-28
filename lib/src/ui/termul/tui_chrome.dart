// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_chrome.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// TuiSectionLabel is drawn as written, as the v2 design's section headers,
// or in [TuiSectionLabel.caps] where the design draws small capitals; it is
// named to a screen reader as written, and as a node of its own.

import 'package:flutter/material.dart';

import '../../telemetry/tap_log.dart';
import 'termul_theme.dart';
import 'tui_tooltip.dart';

/// Section heading used in settings and gallery rails.
class TuiSectionLabel extends StatelessWidget {
  const TuiSectionLabel(
    this.title, {
    super.key,
    this.caps = false,
    this.onTap,
    this.tooltip,
    this.logName,
  });

  final String title;

  /// The small capitals over a sidebar's or a menu's rows.
  final bool caps;

  /// Jeansh: makes the title a button, such as one that opens what else there
  /// is to do with what it names; it then stays on one line with a chevron
  /// after it, [tooltip] saying it in full.
  final VoidCallback? onTap;
  final String? tooltip;

  /// The name a tap is logged under, a fixed word from code.
  final String? logName;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final tap = onTap;
    final text = Text(
      caps ? title.toUpperCase() : title,
      semanticsLabel: title,
      maxLines: tap == null ? null : 1,
      overflow: tap == null ? null : TextOverflow.ellipsis,
      style: TextStyle(
        fontFamily: TermulFonts.ui,
        fontSize: caps ? 11 : 13,
        fontWeight: FontWeight.w600,
        letterSpacing: caps ? .4 : 0,
        height: 1.4,
        color: caps ? p.dim : p.muted,
      ),
    );
    if (tap == null) {
      return Semantics(
        container: true,
        header: true,
        label: title,
        excludeSemantics: true,
        child: text,
      );
    }
    final button = Semantics(
      container: true,
      button: true,
      child: InkWell(
        borderRadius: TermulButtons.radius,
        onTap: () {
          logTap(context, logName, 'button');
          tap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: text),
              const SizedBox(width: 2),
              Icon(
                Icons.keyboard_arrow_down,
                size: 14,
                color: caps ? p.dim : p.muted,
              ),
            ],
          ),
        ),
      ),
    );
    final said = tooltip;
    return said == null ? button : TuiTooltip(message: said, child: button);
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
