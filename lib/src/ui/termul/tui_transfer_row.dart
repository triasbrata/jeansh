// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_transfer_row.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// A compact form, TuiTransferRow.compact: a name, a percent and a bar, for
// the window's transfer bar and the line over a file page.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_button.dart';
import 'tui_on_colour.dart';
import 'tui_progress.dart';
import 'tui_tooltip.dart';

/// Upload vs download — shown as a mono glyph, not a colour wash.
enum TuiTransferDirection { download, upload }

/// Lifecycle of one transfer row.
enum TuiTransferStatus { running, done, failed, cancelled }

extension TuiTransferDirectionX on TuiTransferDirection {
  String get glyph => switch (this) {
    TuiTransferDirection.download => '↓',
    TuiTransferDirection.upload => '↑',
  };

  String get verb => switch (this) {
    TuiTransferDirection.download => 'Downloading',
    TuiTransferDirection.upload => 'Uploading',
  };

  String get pastVerb => switch (this) {
    TuiTransferDirection.download => 'Downloaded',
    TuiTransferDirection.upload => 'Uploaded',
  };

  String get noun => switch (this) {
    TuiTransferDirection.download => 'Download',
    TuiTransferDirection.upload => 'Upload',
  };
}

/// Formats a byte count the way transfer rows show sizes (`1.2 MB`).
String formatTuiBytes(num bytes) {
  final b = bytes.toDouble().abs();
  if (b < 1024) return '${b.round()} B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
  if (b < 1024 * 1024 * 1024) {
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Status line under the file name — host, size, speed, or failure reason.
String tuiTransferStatusLine({
  required TuiTransferDirection direction,
  required TuiTransferStatus status,
  String? host,
  int doneBytes = 0,
  int totalBytes = 0,
  double speedBytesPerSec = 0,
  String? error,
  bool cancelling = false,
  String? phase,
  String? note,
}) {
  final hostBit = (host == null || host.isEmpty)
      ? ''
      : ' ${direction == TuiTransferDirection.download ? 'from' : 'to'} $host';
  final speed = '${formatTuiBytes(speedBytesPerSec)}/s';

  return switch (status) {
    TuiTransferStatus.running when cancelling => 'Cancelling…',
    TuiTransferStatus.running when phase != null => '$phase$hostBit',
    TuiTransferStatus.running =>
      '${direction.verb}$hostBit · ${formatTuiBytes(doneBytes)}'
          '${totalBytes > 0 ? ' of ${formatTuiBytes(totalBytes)}' : ''} · $speed',
    TuiTransferStatus.done =>
      '${direction.pastVerb}$hostBit · '
          '${formatTuiBytes(totalBytes > 0 ? totalBytes : doneBytes)} · $speed'
          '${note == null || note.isEmpty ? '' : ' · $note'}',
    TuiTransferStatus.failed =>
      '${direction.noun}$hostBit failed'
          '${error == null || error.isEmpty ? '' : ': $error'}',
    TuiTransferStatus.cancelled => '${direction.noun}$hostBit cancelled',
  };
}

/// One row in a Transfers list — name, host, direction, size, speed, bar, action.
///
/// Presentation-only: pass plain fields from whatever owns the transfer model
/// (Jeansh `Transfer`, a mock, …).
class TuiTransferRow extends StatelessWidget {
  const TuiTransferRow({
    super.key,
    required this.name,
    required this.direction,
    required this.status,
    this.host,
    this.doneBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
    this.progress,
    this.error,
    this.cancelling = false,
    this.phase,
    this.note,
    this.onCancel,
    this.onOpen,
    this.onRetry,
    this.dense = false,
  }) : compact = false,
       both = false,
       boxed = false,
       semanticLabel = null,
       onTap = null,
       onDismiss = null;

  /// The short form: [name] is all it says, as the caller words it, with the
  /// percent beside it and the bar under it while it runs.
  const TuiTransferRow.compact({
    super.key,
    required this.name,
    required this.direction,
    required this.status,
    this.progress,
    this.phase,
    this.cancelling = false,
    this.onCancel,
    this.onDismiss,
    this.onTap,
    this.both = false,
    this.boxed = false,
    this.semanticLabel,
  }) : compact = true,
       host = null,
       doneBytes = 0,
       totalBytes = 0,
       speedBytesPerSec = 0,
       error = null,
       note = null,
       onOpen = null,
       onRetry = null,
       dense = false;

  final bool compact;

  /// Compact: transfers both ways, so neither arrow alone will do.
  final bool both;

  /// Compact: on a wash of its own, as the foot of a sidebar has it.
  final bool boxed;

  /// Compact: what a screen reader says in place of [name] and the percent.
  final String? semanticLabel;

  /// Compact: the row was pressed, apart from its ✕.
  final VoidCallback? onTap;

  /// Compact: takes a failed row away.
  final VoidCallback? onDismiss;

  final String name;
  final TuiTransferDirection direction;
  final TuiTransferStatus status;
  final String? host;
  final int doneBytes;
  final int totalBytes;
  final double speedBytesPerSec;

  /// 0–1 while [status] is running; `null` = indeterminate.
  final double? progress;
  final String? error;
  final bool cancelling;

  /// What a running transfer is doing while it has no byte count.
  final String? phase;

  /// A line kept on a finished row, such as files that failed.
  final String? note;
  final VoidCallback? onCancel;
  final VoidCallback? onOpen;
  final VoidCallback? onRetry;
  final bool dense;

  bool get _running => status == TuiTransferStatus.running;

  String get statusLine => tuiTransferStatusLine(
    direction: direction,
    status: status,
    host: host,
    doneBytes: doneBytes,
    totalBytes: totalBytes,
    speedBytesPerSec: speedBytesPerSec,
    error: error,
    cancelling: cancelling,
    phase: phase,
    note: note,
  );

  Widget _compact(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    final failed = status == TuiTransferStatus.failed;
    // On a profile's look `deep` is the ink itself, and its red is the one
    // that reads there.
    final danger = TuiOnColour.maybeOf(context) == null && p.isLight
        ? p.deep
        : p.red;
    final words = theme.textTheme.bodySmall!.copyWith(
      color: failed ? danger : p.text,
    );
    final share = progress;
    final percent = _running && share != null ? (share * 100).floor() : null;
    final close = _running ? onCancel : onDismiss;

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              both ? '⇅' : direction.glyph,
              style: words.copyWith(
                fontFamily: TermulFonts.ui,
                color: failed ? danger : p.accent,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: words,
              ),
            ),
            if (percent != null) ...[
              const SizedBox(width: 6),
              Text('$percent%', style: words.copyWith(color: p.muted)),
            ],
          ],
        ),
        if (_running && phase != null)
          Text(
            phase!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: words.copyWith(color: p.muted),
          ),
        if (_running) ...[
          const SizedBox(height: 4),
          TuiProgressBar(
            value: share,
            tone: cancelling ? TuiProgressTone.muted : TuiProgressTone.accent,
          ),
        ],
      ],
    );

    final row = Row(
      children: [
        Expanded(
          child: Semantics(
            container: true,
            button: onTap != null,
            label:
                semanticLabel ?? (percent == null ? name : '$name $percent%'),
            onTap: onTap,
            excludeSemantics: true,
            child: onTap == null
                ? body
                : MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onTap,
                      child: body,
                    ),
                  ),
          ),
        ),
        if (close != null) ...[
          const SizedBox(width: 4),
          TuiIconButton(
            icon: '×',
            data: Icons.close,
            color: p.muted,
            size: 24,
            tooltip: _running
                ? 'Cancel ${direction.noun.toLowerCase()}'
                : 'Dismiss',
            onPressed: _running && cancelling ? null : close,
          ),
        ],
      ],
    );
    if (!boxed) return row;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: TermulInputs.rowRadius,
      ),
      child: Padding(padding: const EdgeInsets.all(8), child: row),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (compact) return _compact(context);
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    final failed = status == TuiTransferStatus.failed;

    return Semantics(
      label: '$name. $statusLine',
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: dense ? 12 : 16,
          vertical: dense ? 8 : 12,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                direction.glyph,
                style: TextStyle(
                  fontFamily: TermulFonts.ui,
                  fontSize: 16,
                  height: 1,
                  color: failed ? (p.isLight ? p.deep : p.red) : p.accent,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium!.copyWith(
                      color: p.text,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    statusLine,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall!.copyWith(
                      color: failed ? (p.isLight ? p.deep : p.red) : p.muted,
                      height: 1.35,
                    ),
                  ),
                  if (_running) ...[
                    const SizedBox(height: 6),
                    TuiProgressBar(
                      value: progress,
                      height: 2,
                      tone: cancelling
                          ? TuiProgressTone.muted
                          : TuiProgressTone.accent,
                    ),
                  ],
                  if (failed) ...[
                    const SizedBox(height: 6),
                    const TuiProgressBar(
                      value: 1,
                      height: 2,
                      tone: TuiProgressTone.danger,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            _TransferAction(
              status: status,
              cancelling: cancelling,
              onCancel: onCancel,
              onOpen: onOpen,
              onRetry: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}

class _TransferAction extends StatelessWidget {
  const _TransferAction({
    required this.status,
    required this.cancelling,
    this.onCancel,
    this.onOpen,
    this.onRetry,
  });

  final TuiTransferStatus status;
  final bool cancelling;
  final VoidCallback? onCancel;
  final VoidCallback? onOpen;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    switch (status) {
      case TuiTransferStatus.running:
        if (onCancel == null) return const SizedBox(width: 36, height: 36);
        return TuiIconButton(
          icon: '×',
          tooltip: cancelling ? 'Cancelling…' : 'Cancel',
          onPressed: cancelling ? null : onCancel,
        );
      case TuiTransferStatus.done:
        if (onOpen == null) return const SizedBox.shrink();
        return TuiButton(
          label: 'Open',
          variant: TuiButtonVariant.secondary,
          onPressed: onOpen,
        );
      case TuiTransferStatus.failed:
        if (onRetry == null) return const SizedBox.shrink();
        return TuiButton(
          label: 'Retry',
          variant: TuiButtonVariant.secondary,
          onPressed: onRetry,
        );
      case TuiTransferStatus.cancelled:
        if (onRetry == null) return const SizedBox.shrink();
        return TuiButton(
          label: 'Retry',
          variant: TuiButtonVariant.secondary,
          onPressed: onRetry,
        );
    }
  }
}
