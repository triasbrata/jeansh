// Jeansh's own, in termul's style: one database or speech engine as a card.
// screens/components/TuiEngineTile in the DB UI flow, and TuiEngineTile.choice
// for Settings › Dictation and the composer's dictation chooser.

import 'package:flutter/material.dart';

import 'termul_palette.dart';
import 'termul_theme.dart';
import 'tui_badge.dart';
import 'tui_button.dart';
import 'tui_progress.dart';
import 'tui_text.dart';

/// Availability of a downloadable local engine model.
enum TuiEngineModelStatus { available, downloading, failed, ready }

/// Download / disk state shown inside a [TuiEngineTile.choice] footer.
class TuiEngineModelState {
  const TuiEngineModelState({
    required this.status,
    this.sizeLabel,
    this.progress,
    this.error,
  });

  final TuiEngineModelStatus status;

  /// Download size (when [TuiEngineModelStatus.available] or downloading) or
  /// size on disk (when [TuiEngineModelStatus.ready]).
  final String? sizeLabel;

  /// 0–1 while [status] is [TuiEngineModelStatus.downloading]; `null` sweeps
  /// indeterminately.
  final double? progress;

  /// Why the download failed when [status] is [TuiEngineModelStatus.failed].
  final String? error;

  /// Whether the engine can be selected right now.
  bool get selectable => status == TuiEngineModelStatus.ready;
}

/// An engine's brand [mark] over its name and what it connects through,
/// in a bordered card with a field's corners; the border takes the accent when
/// [selected]. [TuiEngineTile.choice] is the radio-marked card variant with an
/// optional privacy warning badge and downloadable model footer.
class TuiEngineTile extends StatelessWidget {
  const TuiEngineTile({
    super.key,
    this.mark,
    required this.name,
    this.subtitle = 'via SSH host',
    this.selected = false,
    this.selectedColor,
    this.onTap,
  }) : _isChoice = false,
       warning = false,
       badge = null,
       modelState = null,
       onDownload = null,
       onRetry = null,
       onRemove = null;

  /// A selectable engine card with a radio mark, [name], a [subtitle] saying
  /// where audio or work goes, an optional warning [badge], and an optional
  /// downloadable [modelState] footer (Download, progress, error + Retry, or
  /// size on disk + Remove).
  const TuiEngineTile.choice({
    super.key,
    required this.name,
    required this.subtitle,
    this.selected = false,
    this.selectedColor,
    this.warning = false,
    this.badge,
    this.modelState,
    this.onTap,
    this.onDownload,
    this.onRetry,
    this.onRemove,
  }) : _isChoice = true,
       mark = null;

  /// The engine's tile, as the brand badge draws it; a tile with none is the
  /// name and what it connects through alone.
  final Widget? mark;
  final String name;
  final String subtitle;
  final bool selected;

  /// The border of a selected tile; green for the DB tile, accent for
  /// [TuiEngineTile.choice], when left out.
  final Color? selectedColor;
  final VoidCallback? onTap;

  final bool _isChoice;

  /// Draws [subtitle] and [badge] in the warning tone (e.g. audio may leave
  /// the device).
  final bool warning;

  /// Optional short pill shown beside [name] in [TuiEngineTile.choice].
  final String? badge;

  /// Optional download / disk state footer for a local model card.
  final TuiEngineModelState? modelState;
  final VoidCallback? onDownload;
  final VoidCallback? onRetry;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    if (_isChoice) return _buildChoice(context, p);
    final theme = Theme.of(context);
    return Semantics(
      container: true,
      button: onTap != null,
      selected: selected,
      label: '$name, $subtitle',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: mark == null
              ? const EdgeInsets.symmetric(horizontal: 8, vertical: 8)
              : const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: p.panel,
            borderRadius: TermulInputs.fieldRadius(context),
            border: Border.all(
              color: selected ? selectedColor ?? p.green : p.border,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (mark case final mark?) ...[mark, const SizedBox(height: 10)],
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium!.copyWith(color: p.text),
              ),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall!.copyWith(
                  color: p.muted,
                  letterSpacing: TermulFonts.tracking(0.5),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChoice(BuildContext context, TermulPalette p) {
    final model = modelState;
    final canSelect = onTap != null && (model?.selectable ?? true);
    final isSelected = selected && (model?.selectable ?? true);
    final accent = selectedColor ?? p.accent;
    final radius = TermulInputs.fieldRadius(context);

    final radio = Icon(
      isSelected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
      size: 16,
      color: isSelected ? accent : p.dim,
    );

    final header = Semantics(
      inMutuallyExclusiveGroup: true,
      checked: isSelected,
      enabled: canSelect,
      child: InkWell(
        onTap: canSelect ? onTap : null,
        borderRadius: radius,
        child: Padding(
          padding: model == null
              ? const EdgeInsets.all(12)
              : const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: model == null || model.selectable
                    ? radio
                    : Opacity(opacity: TermulInputs.disabled, child: radio),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        TuiText(name, bold: true),
                        if (badge case final badge?)
                          TuiBadge(
                            label: badge,
                            tone: warning
                                ? TuiTextTone.yellow
                                : TuiTextTone.muted,
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    TuiText(
                      subtitle,
                      size: 12,
                      tone: warning ? TuiTextTone.yellow : TuiTextTone.muted,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return Material(
      color: isSelected ? p.selection : p.panel,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: isSelected ? accent : p.border),
        borderRadius: radius,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          if (model != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(38, 0, 12, 12),
              child: _ModelFooter(
                state: model,
                onDownload: onDownload,
                onRetry: onRetry,
                onRemove: onRemove,
              ),
            ),
        ],
      ),
    );
  }
}

class _ModelFooter extends StatelessWidget {
  const _ModelFooter({
    required this.state,
    this.onDownload,
    this.onRetry,
    this.onRemove,
  });

  final TuiEngineModelState state;
  final VoidCallback? onDownload;
  final VoidCallback? onRetry;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) => switch (state.status) {
    TuiEngineModelStatus.available => _actionRow(
      sizeLabel: state.sizeLabel,
      actionLabel: 'Download',
      onPressed: onDownload,
    ),
    TuiEngineModelStatus.downloading => TuiProgress(
      label: state.sizeLabel == null
          ? 'Downloading…'
          : 'Downloading (${state.sizeLabel})…',
      value: state.progress,
    ),
    TuiEngineModelStatus.failed => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TuiProgress(error: true, errorText: state.error ?? 'Download failed'),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: TuiButton(
            label: 'Retry',
            variant: TuiButtonVariant.secondary,
            size: TuiButtonSize.small,
            onPressed: onRetry,
          ),
        ),
      ],
    ),
    TuiEngineModelStatus.ready => _actionRow(
      sizeLabel: state.sizeLabel,
      actionLabel: 'Remove',
      onPressed: onRemove,
    ),
  };

  Widget _actionRow({
    required String? sizeLabel,
    required String actionLabel,
    required VoidCallback? onPressed,
  }) => Row(
    children: [
      Expanded(
        child: sizeLabel == null
            ? const SizedBox.shrink()
            : TuiText(sizeLabel, size: 12, tone: TuiTextTone.dim),
      ),
      const SizedBox(width: 8),
      TuiButton(
        label: actionLabel,
        variant: TuiButtonVariant.secondary,
        size: TuiButtonSize.small,
        onPressed: onPressed,
      ),
    ],
  );
}
