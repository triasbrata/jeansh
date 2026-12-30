// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_dialog.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// The title is a node of its own to a screen reader, the actions after the
// first go to a line of their own rather than overflow a phone's width, and
// the message and detail scroll rather than overflow a short window, as a
// large UI text size makes them.
// Drawn as the v2 design draws it (TermulCards): a rounded raised card, the
// title as written, the buttons at the right.

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_button.dart';

/// Centered confirm dialog.
Future<bool> showTuiConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String? detail,
  String confirmLabel = 'Confirm',
  String cancelLabel = 'Cancel',
  TuiButtonVariant confirmVariant = TuiButtonVariant.danger,

  /// Jeansh: the cancel button has the keyboard, so Enter cancels.
  bool cancelDefault = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierColor: TermulCards.scrim(TermulThemeData.page(context).palette),
    builder: (ctx) => TuiDialog(
      title: title,
      message: message,
      detail: detail,
      actions: [
        TuiButton(
          label: cancelLabel,
          variant: TuiButtonVariant.secondary,
          focusable: cancelDefault,
          autofocus: cancelDefault,
          onPressed: () => Navigator.pop(ctx, false),
        ),
        TuiButton(
          label: confirmLabel,
          variant: confirmVariant,
          focusable: cancelDefault,
          onPressed: () => Navigator.pop(ctx, true),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// Jeansh: a dialog that only says something, with OK to shut it.
Future<void> showTuiNoticeDialog(
  BuildContext context, {
  required String title,
  required String message,
  String? detail,
}) => showDialog<void>(
  context: context,
  barrierColor: TermulCards.scrim(TermulThemeData.page(context).palette),
  builder: (ctx) => TuiDialog(
    title: title,
    message: message,
    detail: detail,
    actions: [
      TuiButton(
        label: 'OK',
        focusable: true,
        autofocus: true,
        onPressed: () => Navigator.pop(ctx),
      ),
    ],
  ),
);

class TuiDialog extends StatelessWidget {
  const TuiDialog({
    super.key,
    required this.title,
    this.message,
    this.detail,
    this.child,
    this.actions = const [],
    this.maxWidth = TermulCards.dialogWidth,
  });

  final String title;
  final String? message;
  final String? detail;
  final Widget? child;
  final List<Widget> actions;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final body = TermulCards.body(p);
    return Dialog(
      // The card draws its own fill, corner and shadow.
      backgroundColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(),
      insetPadding: TermulCards.dialogInset,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: TuiRaised(
          radius: TermulCards.dialogRadius,
          child: Padding(
            padding: TermulCards.dialogPadding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  container: true,
                  header: true,
                  label: title,
                  excludeSemantics: true,
                  child: Text(title, style: TermulCards.title(p)),
                ),
                // Scrolling, so a large text size on a short window gives
                // way rather than overflowing the dialog.
                if (message != null || detail != null)
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (message != null) ...[
                            const SizedBox(height: TermulCards.titleGap),
                            Text(message!, style: body),
                          ],
                          if (detail != null) ...[
                            const SizedBox(height: TermulCards.titleGap),
                            Text(detail!, style: body),
                          ],
                        ],
                      ),
                    ),
                  ),
                // Flexible, so a child taller than a short window — the font
                // list's 420 — gives way rather than overflowing the dialog.
                if (child != null) ...[
                  const SizedBox(height: 12),
                  Flexible(child: child!),
                ],
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: TermulCards.actionsGap),
                  // All at the right while they fit; past that, the first on
                  // a line and the rest under it.
                  OverflowBar(
                    alignment: MainAxisAlignment.end,
                    spacing: TermulCards.buttonGap,
                    overflowSpacing: 8,
                    overflowAlignment: OverflowBarAlignment.end,
                    children: [
                      actions.first,
                      if (actions.length > 1)
                        OverflowBar(
                          spacing: TermulCards.buttonGap,
                          overflowSpacing: 8,
                          overflowAlignment: OverflowBarAlignment.end,
                          children: [...actions.skip(1)],
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
