// Jeansh's own, in termul's style: the bar under a data grid that says what
// is waiting to be saved, drawn as the "Changes bar" of "Spaces · Components".

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_button.dart';

/// "⚠ N unsaved changes" with Discard, Preview SQL and Save in an amber
/// card, red on a production database. Shown only while something is pending;
/// the host decides when.
class TuiPendingBar extends StatelessWidget {
  const TuiPendingBar({
    super.key,
    required this.message,
    this.onPreview,
    this.onDiscard,
    this.onSave,
    this.busy = false,
    this.previewLabel = 'Preview SQL',
    this.saveLabel = 'Save',
    this.production = false,
  });

  /// `1 unsaved change`.
  final String message;
  final VoidCallback? onPreview;
  final VoidCallback? onDiscard;
  final VoidCallback? onSave;

  /// What the preview button says: `Preview commands` for Redis, for one.
  final String previewLabel;

  /// What the last button says: `Apply` for a change of structure.
  final String saveLabel;

  /// A save is running: the buttons rest.
  final bool busy;

  /// The database is a production one: the bar turns red, and the last
  /// button says more is asked after it.
  final bool production;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final tone = production ? p.red : p.yellow;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: DecoratedBox(
        key: const ValueKey('pending-card'),
        decoration: BoxDecoration(
          color: Color.alphaBlend(tone.withValues(alpha: .14), p.panel),
          borderRadius: const BorderRadius.all(Radius.circular(10)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 6,
            spacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.warning_amber_rounded, size: 18, color: tone),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      message,
                      style: TextStyle(
                        fontFamily: TermulFonts.ui,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: p.text,
                      ),
                    ),
                  ),
                ],
              ),
              // Wraps in a pane as narrow as a small phone.
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  TuiButton(
                    label: 'Discard',
                    logName: 'Discard',
                    variant: TuiButtonVariant.link,
                    onPressed: busy ? null : onDiscard,
                  ),
                  TuiButton(
                    label: previewLabel,
                    logName: 'Preview',
                    variant: TuiButtonVariant.link,
                    onPressed: busy ? null : onPreview,
                  ),
                  TuiButton(
                    label: production ? '$saveLabel…' : saveLabel,
                    logName: saveLabel,
                    variant: production
                        ? TuiButtonVariant.danger
                        : TuiButtonVariant.primary,
                    onPressed: busy ? null : onSave,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
