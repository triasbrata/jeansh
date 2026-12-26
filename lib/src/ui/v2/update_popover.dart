import 'dart:async';

import 'package:flutter/material.dart';

import '../../update/updater.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_popover.dart';
import '../toast.dart';
import '../update_dialog.dart';

/// What [update] is waiting for, in a card above [at]: a restart once it is
/// downloaded, else the dialog that downloads it.
Future<void> showUpdatePopover(
  BuildContext context,
  Update update, {
  required Offset at,
}) async {
  final restart = await showTuiPopover<bool>(
    context,
    at: at,
    builder: (card) => ValueListenableBuilder(
      valueListenable: updateDownload,
      builder: (card, download, _) {
        final ready =
            download?.phase == DownloadPhase.ready &&
            download?.handOver == null &&
            download?.update.label == update.label;
        final p = TermulThemeData.of(card).palette;
        final text = Theme.of(card).textTheme;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              ready
                  ? 'Version ${update.version} is ready'
                  : 'Version ${update.version} is available',
              style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              ready
                  ? 'Restart to finish updating.'
                  : 'Download it, then restart to update.',
              style: text.bodySmall!.copyWith(color: p.dim),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                TuiButton(
                  label: ready ? 'Restart to update' : 'Update',
                  logName: ready ? 'Restart to update' : 'Update',
                  onPressed: () => Navigator.of(card).pop(ready),
                ),
                TuiButton(
                  label: 'Later',
                  logName: 'Later',
                  variant: TuiButtonVariant.secondary,
                  onPressed: () => Navigator.of(card).pop(),
                ),
              ],
            ),
          ],
        );
      },
    ),
  );
  if (restart == null || !context.mounted) return;
  if (!restart) return showUpdate(context, update);
  try {
    await restartToUpdate();
  } catch (error) {
    if (context.mounted) {
      showToast(
        context,
        '${error is UpdateException ? error.message : error} It is in your '
        'Downloads instead.',
        type: TuiToastType.error,
      );
    }
  }
}
