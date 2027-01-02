// Ported from TUI-Termul/termul at 27d94c6fc16502efd103ba217f9e0b52bb164dc5,
// lib/components/tui_dialog.dart. MIT License, Copyright (c) 2026 TUI-Termul: see
// LICENSE beside this file.
//
// Changed for Jeansh:
// The title is a node of its own to a screen reader, the actions after the
// first go to a line of their own rather than overflow a phone's width, and
// the message and detail scroll rather than overflow a short window, as a
// large UI text size makes them.
// A dialog of several steps can take the whole screen, as on a phone.
// Drawn as the v2 design draws it (TermulCards): a rounded raised card, the
// title as written, the buttons at the right. TuiDialogFrame is that card for a
// dialog with a layout of its own, TuiDialogScroll a body too tall for it.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'termul_theme.dart';
import 'tui_button.dart';
import 'tui_fill.dart';
import 'tui_tooltip.dart';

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
    this.fullscreen = false,
    this.bodyHeight,
    this.onClose,
  });

  /// Jeansh: the height of a [child] that scrolls on its own, such as a list,
  /// so the card does not change with what is in it. In a window too low for
  /// that the whole dialog scrolls.
  final double? bodyHeight;

  /// What a dialog with a [bodyHeight] is laid out in at the least, at text
  /// size one: under it, the title and the buttons would leave no body.
  static const _lowest = 260.0;

  /// Jeansh: the whole screen, as a dialog of several steps is on a phone:
  /// [child] takes what there is and [actions] stay at the foot.
  final bool fullscreen;

  final String title;
  final String? message;
  final String? detail;
  final Widget? child;
  final List<Widget> actions;
  final double maxWidth;

  /// Jeansh: when set, shows a [TuiIconButton] close button beside [title].
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final body = TermulCards.body(p);
    final sized = bodyHeight == null || child == null
        ? child
        : SizedBox(height: bodyHeight, child: child);
    final heading = Semantics(
      container: true,
      header: true,
      label: title,
      excludeSemantics: true,
      child: Text(title, style: TermulCards.title(p)),
    );
    final column = Column(
      mainAxisSize: fullscreen ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (onClose != null)
          Row(
            children: [
              Expanded(child: heading),
              TuiIconButton(
                icon: '×',
                data: Icons.close,
                tooltip: 'Close',
                onPressed: onClose,
              ),
            ],
          )
        else
          heading,
        // Scrolling, so a large text size on a short window gives
        // way rather than overflowing the dialog.
        if (message != null || detail != null)
          Flexible(
            child: TuiDialogScroll(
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
          fullscreen ? Expanded(child: child!) : Flexible(child: sized!),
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
    );
    return TuiDialogFrame(
      maxWidth: maxWidth,
      fullscreen: fullscreen,
      child: bodyHeight == null
          ? column
          // One tree whatever the height, so a field keeps the keyboard that
          // lowers the window.
          : LayoutBuilder(
              builder: (context, box) {
                // Larger text makes the lines taller, and more of them, so
                // what is needed grows faster than the text.
                final scale = MediaQuery.textScalerOf(context).scale(1);
                final least = _lowest * math.max(1, 1.5 * scale - .5);
                return TuiDialogScroll(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.max(box.maxHeight, least),
                    ),
                    child: column,
                  ),
                );
              },
            ),
    );
  }
}

/// Jeansh: the card every dialog is drawn in, the design's corner, border,
/// shadow and padding, for a dialog that lays out a body of its own. What dims
/// the page behind it is [TermulCards.scrim], which the theme gives every
/// `showDialog`: a caller passes no barrier colour.
class TuiDialogFrame extends StatelessWidget {
  const TuiDialogFrame({
    super.key,
    this.maxWidth = TermulCards.dialogWidth,
    this.maxHeight = double.infinity,
    this.padding = TermulCards.dialogPadding,
    this.insetPadding = TermulCards.dialogInset,
    this.alignment,
    this.fullscreen = false,
    required this.child,
  });

  /// The whole screen rather than a card over it.
  final bool fullscreen;

  /// Where in the window; the middle where null.
  final Alignment? alignment;
  final double maxWidth;
  final double maxHeight;

  /// Inside the card's edge; zero for a body that pads itself.
  final EdgeInsets padding;

  /// Between the card and the window's edge.
  final EdgeInsets insetPadding;
  final Widget child;

  @override
  Widget build(BuildContext context) => fullscreen
      ? Dialog.fullscreen(
          backgroundColor: TermulThemeData.of(context).palette.panel,
          child: Padding(padding: padding, child: child),
        )
      : _card();

  Widget _card() => Dialog(
    // The card draws its own fill, corner and shadow.
    backgroundColor: Colors.transparent,
    elevation: 0,
    shape: const RoundedRectangleBorder(),
    insetPadding: insetPadding,
    alignment: alignment,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
      child: TuiRaised(
        radius: TermulCards.dialogRadius,
        child: Padding(padding: padding, child: child),
      ),
    ),
  );
}

/// Jeansh: a dialog's body, which scrolls when it does not fit, between a title
/// and buttons that stay. An edge with more beyond it fades into the card, so a
/// line there does not read as cut in half.
class TuiDialogScroll extends StatefulWidget {
  const TuiDialogScroll({super.key, this.padding, required this.child});

  final EdgeInsets? padding;
  final Widget child;

  /// How far in from an edge the fade reaches.
  static const fade = 24.0;

  @override
  State<TuiDialogScroll> createState() => _TuiDialogScrollState();
}

class _TuiDialogScrollState extends State<TuiDialogScroll> {
  bool _above = false;
  bool _below = false;

  bool _read(ScrollMetrics metrics, int depth) {
    // A list or a field inside scrolls on its own.
    if (depth != 0) return false;
    final above = metrics.extentBefore > .5;
    final below = metrics.extentAfter > .5;
    if (above != _above || below != _below) {
      setState(() {
        _above = above;
        _below = below;
      });
    }
    return false;
  }

  Widget _edge(Color card, {required bool top}) => Positioned(
    key: ValueKey(top ? 'dialog-more-above' : 'dialog-more-below'),
    left: 0,
    right: 0,
    top: top ? 0 : null,
    bottom: top ? null : 0,
    height: TuiDialogScroll.fade,
    child: IgnorePointer(
      child: DecoratedBox(
        decoration: TuiFillDecoration(
          gradient: LinearGradient(
            begin: top ? Alignment.topCenter : Alignment.bottomCenter,
            end: top ? Alignment.bottomCenter : Alignment.topCenter,
            colors: [card, card.withValues(alpha: 0)],
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final card = TermulThemeData.of(context).palette.panel;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _read(n.metrics, n.depth),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (n) => _read(n.metrics, n.depth),
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            SingleChildScrollView(padding: widget.padding, child: widget.child),
            if (_above) _edge(card, top: true),
            if (_below) _edge(card, top: false),
          ],
        ),
      ),
    );
  }
}
