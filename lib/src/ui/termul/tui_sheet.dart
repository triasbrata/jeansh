// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_sheet.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Jeansh: TuiSheetOption takes an optional [TuiSheetOption.leading] and
// [TuiSheetOption.minHeight], and a sheet keeps clear of the system bar at
// the foot of a phone. The sheet, its title, text, buttons and option rows
// are drawn as the v2 design draws them (TermulCards); otherwise as upstream.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_button.dart';
import 'tui_progress.dart';

/// Default max width on wide viewports — phone stays edge-to-edge.
const tuiSheetMaxWidth = 480.0;

/// Opens a Termul bottom sheet over [context].
///
/// Full width on a phone; on desktop the sheet is capped at [maxWidth] and
/// centred horizontally (Flutter's modal sheet constraints). Tall content
/// should scroll inside the builder (see [TuiSheet]). A drag handle is drawn
/// unless [showHandle] is false.
Future<T?> showTuiSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool isDismissible = true,
  bool enableDrag = true,
  bool showHandle = true,
  double maxWidth = tuiSheetMaxWidth,
  double maxHeightFactor = 0.9,
}) {
  final p = TermulThemeData.page(context).palette;
  final size = MediaQuery.sizeOf(context);

  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    useSafeArea: true,
    // The card inside draws its own fill, corner and shadow.
    backgroundColor: Colors.transparent,
    elevation: 0,
    barrierColor: TermulCards.scrim(p),
    shape: const RoundedRectangleBorder(),
    constraints: BoxConstraints(
      maxWidth: maxWidth,
      maxHeight: size.height * maxHeightFactor,
    ),
    builder: (ctx) {
      // The keyboard, or with none up the system bar.
      final bottomInset =
          MediaQuery.viewInsetsOf(ctx).bottom +
          MediaQuery.paddingOf(ctx).bottom;
      return TuiRaised(
        radius: TermulCards.sheetRadius,
        child: Padding(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [if (showHandle) const TuiSheetHandle(), builder(ctx)],
          ),
        ),
      );
    },
  );
}

/// Drag affordance at the top of a sheet.
class TuiSheetHandle extends StatelessWidget {
  const TuiSheetHandle({super.key});

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      label: 'Drag handle',
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Center(
          child: Container(
            width: 36,
            height: 5,
            decoration: BoxDecoration(
              color: p.text.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(2.5),
            ),
          ),
        ),
      ),
    );
  }
}

/// Sheet body chrome: title, optional message/detail, [child], actions.
///
/// Prefer putting long content in [child] wrapped with a scroll view or a
/// height-bounded list (see [showTuiChoiceSheet]).
class TuiSheet extends StatelessWidget {
  const TuiSheet({
    super.key,
    required this.title,
    this.message,
    this.detail,
    this.actions = const [],
    this.padding = TermulCards.sheetPadding,
    this.child,
    this.flexibleChild = false,
  });

  final String title;
  final String? message;
  final String? detail;
  final List<Widget> actions;
  final EdgeInsets padding;
  final Widget? child;

  /// Jeansh: [child] takes the height that is left, for one that scrolls under
  /// a title that stays.
  final bool flexibleChild;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final body = TermulCards.body(p);

    return Padding(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: TermulCards.title(p)),
          ),
          if (message != null) ...[
            const SizedBox(height: TermulCards.titleGap),
            Text(message!, style: body),
          ],
          if (detail != null) ...[
            const SizedBox(height: TermulCards.titleGap),
            Text(detail!, style: body),
          ],
          if (child != null) ...[
            const SizedBox(height: 16),
            flexibleChild ? Flexible(child: child!) : child!,
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: TermulCards.sheetActionsGap),
            // At the right, the rest under the first where a phone has no
            // room for them beside it.
            Wrap(
              alignment: WrapAlignment.end,
              spacing: TermulCards.buttonGap,
              runSpacing: 8,
              children: [
                actions.first,
                if (actions.length > 1)
                  Wrap(
                    spacing: TermulCards.buttonGap,
                    runSpacing: 8,
                    children: actions.skip(1).toList(),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Inline loading block for sheets (connect progress, waiting on auth).
class TuiSheetLoading extends StatelessWidget {
  const TuiSheetLoading({super.key, this.label = 'Connecting…'});

  final String label;

  @override
  Widget build(BuildContext context) {
    return TuiSpinner(label: label, size: 14);
  }
}

/// One row in a choice sheet — mono label, optional meta, tap target.
class TuiSheetOption extends StatelessWidget {
  const TuiSheetOption({
    super.key,
    required this.label,
    this.meta,
    this.selected = false,
    this.enabled = true,
    this.onTap,
    this.leading,
    this.minHeight = TermulCards.optionHeight,
    this.inset = 4,
    this.mark = '✓',
    this.destructive = false,
    this.trailing,
    this.maxLines,
    this.tail,
    this.flush = false,
  });

  final String label;
  final String? meta;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;

  /// Jeansh: drawn before the label, 20 square, such as a menu row's icon.
  final Widget? leading;

  /// Jeansh: the least height of the row, for a finger.
  final double minHeight;

  /// Jeansh: how far in from the row's sides the [selected] highlight starts,
  /// the words standing 8 further in: more for a row as wide as its sheet.
  final double inset;

  /// Jeansh: what marks the [selected] row, such as a menu's tick.
  final String mark;

  /// Jeansh: a row that removes something, in danger ink.
  final bool destructive;

  /// Jeansh: at the row's end, such as a button that acts on it alone.
  final Widget? trailing;

  /// Jeansh: the most lines [label] takes, cut with "…"; all it needs where
  /// null.
  final int? maxLines;

  /// Jeansh: said last on [meta]'s line and what is cut there, however long:
  /// [meta] stays whole, on a second line where one cannot hold it.
  final String? tail;

  /// Jeansh: the words stand at the sheet's own edge, in one line with its
  /// headings, rather than [inset] and 8 further in.
  final bool flush;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final fg = !enabled
        ? p.dim
        : destructive
        ? p.red
        : p.text;
    final small = TextStyle(
      fontFamily: TermulFonts.ui,
      fontSize: 11,
      color: p.dim,
      height: 1.3,
    );

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        hoverColor: p.selection,
        child: Container(
          constraints: BoxConstraints(minHeight: minHeight),
          margin: EdgeInsets.symmetric(horizontal: flush ? 0 : inset),
          decoration: selected
              ? BoxDecoration(
                  color: TermulInputs.lit(p),
                  borderRadius: TermulCards.optionRadius,
                )
              : null,
          padding: EdgeInsets.symmetric(horizontal: flush ? 0 : 8, vertical: 8),
          child: Row(
            children: [
              if (leading != null) ...[
                SizedBox.square(
                  dimension: TermulCards.optionIcon,
                  child: Center(
                    child: IconTheme.merge(
                      data: IconThemeData(
                        size: TermulCards.optionIcon,
                        color: p.muted,
                      ),
                      child: leading!,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: maxLines,
                      overflow: maxLines == null ? null : TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: TermulFonts.ui,
                        fontSize: 16,
                        fontWeight: FontWeight.w400,
                        color: fg,
                        height: 1.3,
                      ),
                    ),
                    if (meta != null) ...[
                      const SizedBox(height: 2),
                      tail == null ? Text(meta!, style: small) : _tailed(small),
                    ],
                  ],
                ),
              ),
              ?trailing,
              if (selected)
                Text(
                  mark,
                  style: TextStyle(
                    fontFamily: TermulFonts.ui,
                    color: p.accent,
                    fontSize: 16,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// [meta] and [tail] in as many lines as [meta] alone asks for.
  Widget _tailed(TextStyle style) => LayoutBuilder(
    builder: (context, box) {
      final facts = TextPainter(
        text: TextSpan(
          text: '$meta · …',
          style: DefaultTextStyle.of(context).style.merge(style),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: box.maxWidth);
      final lines = facts.computeLineMetrics().length;
      facts.dispose();
      return Text(
        '$meta · $tail',
        maxLines: lines,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    },
  );
}

/// Confirm / prompt sheet with cancel + primary (or destructive) action.
///
/// Returns `true` on confirm, `false` on cancel, `null` if dismissed.
Future<bool?> showTuiConfirmSheet(
  BuildContext context, {
  required String title,
  required String message,
  String? detail,
  String confirmLabel = 'Confirm',
  String cancelLabel = 'Cancel',
  TuiButtonVariant confirmVariant = TuiButtonVariant.primary,
  Widget? child,
}) {
  return showTuiSheet<bool>(
    context,
    builder: (ctx) => TuiSheet(
      title: title,
      message: message,
      detail: detail,
      actions: [
        TuiButton(
          label: cancelLabel,
          variant: TuiButtonVariant.secondary,
          onPressed: () => Navigator.pop(ctx, false),
        ),
        TuiButton(
          label: confirmLabel,
          variant: confirmVariant,
          onPressed: () => Navigator.pop(ctx, true),
        ),
      ],
      child: child,
    ),
  );
}

/// Error sheet with optional retry — returns `true` if retry tapped.
Future<bool?> showTuiErrorSheet(
  BuildContext context, {
  required String title,
  required String message,
  String? detail,
  String retryLabel = 'Retry',
  String dismissLabel = 'Close',
}) {
  return showTuiSheet<bool>(
    context,
    builder: (ctx) => TuiSheet(
      title: title,
      message: message,
      detail: detail,
      actions: [
        TuiButton(
          label: dismissLabel,
          variant: TuiButtonVariant.secondary,
          onPressed: () => Navigator.pop(ctx, false),
        ),
        TuiButton(
          label: retryLabel,
          prefix: '↻',
          onPressed: () => Navigator.pop(ctx, true),
        ),
      ],
    ),
  );
}

/// Loading sheet — caller dismisses via [Navigator.pop] when done.
Future<T?> showTuiLoadingSheet<T>(
  BuildContext context, {
  String title = 'Status',
  String message = 'Working…',
  String loadingLabel = 'Connecting…',
  bool isDismissible = false,
  bool enableDrag = false,
}) {
  return showTuiSheet<T>(
    context,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    showHandle: isDismissible,
    builder: (ctx) => TuiSheet(
      title: title,
      message: message,
      child: TuiSheetLoading(label: loadingLabel),
    ),
  );
}

/// Pick one option from a list. Returns the selected value, or null.
Future<T?> showTuiChoiceSheet<T>(
  BuildContext context, {
  required String title,
  String? message,
  String? detail,
  required List<({T value, String label, String? meta})> options,
  T? selected,
}) {
  return showTuiSheet<T>(
    context,
    builder: (ctx) {
      final maxListH = MediaQuery.sizeOf(ctx).height * 0.45;
      return TuiSheet(
        title: title,
        message: message,
        detail: detail,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxListH),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: options.length,
            separatorBuilder: (_, _) => Divider(
              height: 1,
              color: TermulThemeData.of(ctx).palette.border,
            ),
            itemBuilder: (context, i) {
              final opt = options[i];
              return TuiSheetOption(
                label: opt.label,
                meta: opt.meta,
                selected: selected == opt.value,
                onTap: () => Navigator.pop(ctx, opt.value),
              );
            },
          ),
        ),
      );
    },
  );
}
