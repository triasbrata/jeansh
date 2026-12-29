// Jeansh's own, in termul's style: a row of the v2 design's readiness checks
// (library "Git / Check row"): a mark, what was checked, and what is to be done
// about it.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_progress.dart';
import 'tui_text.dart';

/// What a [TuiCheckRow] found. What is missing is marked without a colour: red
/// is for a check that failed.
enum TuiCheckMark { ok, missing, failed, busy }

class TuiCheckRow extends StatelessWidget {
  const TuiCheckRow({
    super.key,
    required this.mark,
    required this.label,
    this.note,
    this.action,
  });

  final TuiCheckMark mark;
  final String label;

  /// A dim word at the row's end.
  final String? note;

  /// At the row's end, such as a small button.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 36),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 16,
              child: Center(
                child: switch (mark) {
                  TuiCheckMark.ok => Icon(
                    Icons.check,
                    size: 15,
                    color: p.green,
                  ),
                  TuiCheckMark.missing => Icon(
                    Icons.remove,
                    size: 15,
                    color: p.dim,
                  ),
                  TuiCheckMark.failed => Icon(
                    Icons.close,
                    size: 15,
                    color: p.red,
                  ),
                  TuiCheckMark.busy => const TuiSpinner(
                    style: TuiSpinnerStyle.ring,
                    size: 13,
                  ),
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: TuiText(label)),
            if (note != null) ...[
              const SizedBox(width: 8),
              TuiText(note!, tone: TuiTextTone.dim, size: 12),
            ],
            if (action != null) ...[const SizedBox(width: 8), action!],
          ],
        ),
      ),
    );
  }
}
