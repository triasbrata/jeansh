// Jeansh's own, in termul's style: one saved host in a settings list.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_progress.dart';
import 'tui_text.dart';

/// A saved host in a settings list: a filled card with its [name], what it is
/// at and the [control] that changes it, all on one line behind a server
/// mark. [stacked], as on a phone, puts the state under a larger name.
class TuiHostRow extends StatelessWidget {
  const TuiHostRow({
    super.key,
    required this.name,
    this.status,
    this.statusTone = TuiTextTone.dim,
    this.error,
    this.busy = false,
    this.control,
    this.stacked = false,
  });

  final String name;

  /// A quiet line on what the host is at.
  final String? status;
  final TuiTextTone statusTone;

  /// What went wrong, in red across the foot of the card.
  final String? error;

  /// Something is under way: a spinner stands before [control].
  final bool busy;

  /// At the row's end.
  final Widget? control;
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final title = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: p.text,
        fontSize: stacked ? 15 : 13,
        fontWeight: FontWeight.w600,
        fontFamily: TermulFonts.mono,
      ),
    );
    final state = TuiText(status ?? '', tone: statusTone, size: 12);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (stacked)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      title,
                      if (status != null) ...[const SizedBox(height: 4), state],
                    ],
                  ),
                )
              else ...[
                Icon(Icons.dns_outlined, size: 14, color: p.dim),
                const SizedBox(width: 10),
                Expanded(flex: 2, child: title),
                if (status != null) ...[
                  const SizedBox(width: 10),
                  Expanded(flex: 4, child: state),
                ],
              ],
              if (busy) ...[
                const TuiSpinner(style: TuiSpinnerStyle.ring, size: 14),
                const SizedBox(width: 10),
              ],
              ?control,
            ],
          ),
          if (error case final error?)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: TuiText(error, tone: TuiTextTone.red, size: 12),
            ),
        ],
      ),
    );
  }
}
