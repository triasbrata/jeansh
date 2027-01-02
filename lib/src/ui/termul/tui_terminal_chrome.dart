// Jeansh's own, in termul's style: the v2 terminal tab's chrome from S17, S18
// and S22p — find bar, reconnect overlay card, phone connection pill, phone
// pane chip, split pane title bar, and the phone's "Couldn't reconnect" dialog.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'termul_theme.dart';
import 'tui_button.dart';
import 'tui_dialog.dart';
import 'tui_progress.dart';
import 'tui_search_box.dart';
import 'tui_tooltip.dart';

/// Semantic tone for a small circular status dot.
enum TuiTerminalDotTone { connected, connecting, reconnecting, offline }

/// Small circular status dot used in terminal bars and connection pills.
class TuiTerminalStatusDot extends StatelessWidget {
  const TuiTerminalStatusDot({
    super.key,
    required this.tone,
    this.size = 7,
  });

  final TuiTerminalDotTone tone;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final colour = switch (tone) {
      TuiTerminalDotTone.connected => p.green,
      TuiTerminalDotTone.connecting ||
      TuiTerminalDotTone.reconnecting => p.yellow,
      TuiTerminalDotTone.offline => p.muted,
    };
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: colour, shape: BoxShape.circle),
    );
  }
}

/// S17's compact find bar shown directly below the terminal header.
class TuiTerminalFindBar extends StatelessWidget {
  const TuiTerminalFindBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.countLabel,
    required this.hasMatches,
    required this.onChanged,
    required this.onNext,
    required this.onPrevious,
    required this.onClose,
    this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String countLabel;
  final bool hasMatches;
  final ValueChanged<String> onChanged;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onClose;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final dim = Theme.of(context).textTheme.bodySmall!.copyWith(
      color: p.dim,
      fontSize: 11,
    );
    return Focus(
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          onClose();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.enter) {
          final shift = HardwareKeyboard.instance.isShiftPressed;
          if (shift) {
            onPrevious();
          } else {
            onNext();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: p.panel,
          border: Border(bottom: BorderSide(color: p.border)),
        ),
        child: Row(
          children: [
            Expanded(
              child: TuiSearchBox(
                fieldKey: const ValueKey('terminal-find-input'),
                controller: controller,
                focusNode: focusNode,
                hint: 'Find in terminal',
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: onChanged,
                onEditingComplete: () {
                  final shift = HardwareKeyboard.instance.isShiftPressed;
                  if (shift) {
                    onPrevious();
                  } else {
                    onNext();
                  }
                },
                onClear: onClear,
              ),
            ),
            if (countLabel.isNotEmpty) ...[
              const SizedBox(width: 10),
              Text(
                countLabel,
                key: const ValueKey('terminal-find-count'),
                maxLines: 1,
                style: dim,
              ),
            ],
            const SizedBox(width: 6),
            TuiIconButton(
              key: const ValueKey('terminal-find-prev'),
              icon: '↑',
              data: Icons.keyboard_arrow_up,
              tooltip: 'Previous match',
              size: 28,
              iconSize: 16,
              onPressed: hasMatches ? onPrevious : null,
            ),
            const SizedBox(width: 2),
            TuiIconButton(
              key: const ValueKey('terminal-find-next'),
              icon: '↓',
              data: Icons.keyboard_arrow_down,
              tooltip: 'Next match',
              size: 28,
              iconSize: 16,
              onPressed: hasMatches ? onNext : null,
            ),
            const SizedBox(width: 2),
            TuiIconButton(
              key: const ValueKey('terminal-find-close'),
              icon: '×',
              data: Icons.close,
              tooltip: 'Close find',
              size: 28,
              iconSize: 15,
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}

/// S17's centered overlay card while automatically reconnecting or after all
/// reconnect attempts have failed.
class TuiReconnectCard extends StatelessWidget {
  const TuiReconnectCard({
    super.key,
    required this.hostName,
    required this.reconnecting,
    this.onCancel,
    this.onReconnect,
    this.onCloseTab,
  });

  final String hostName;
  final bool reconnecting;
  final VoidCallback? onCancel;
  final VoidCallback? onReconnect;
  final VoidCallback? onCloseTab;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final titleStyle = Theme.of(context).textTheme.titleSmall!.copyWith(
      color: p.text,
      fontWeight: FontWeight.w600,
    );
    return ColoredBox(
      color: TermulCards.lightScrim(p),
      child: Center(
        child: Container(
          constraints: const BoxConstraints(minWidth: 260, maxWidth: 380),
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
          decoration: BoxDecoration(
            color: p.panel,
            borderRadius: TermulCards.dialogRadius,
            border: Border.all(color: p.border),
            boxShadow: TermulCards.shadow,
          ),
          child: reconnecting
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const TuiSpinner(
                      style: TuiSpinnerStyle.ring,
                      size: 22,
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Reconnecting to $hostName…',
                      textAlign: TextAlign.center,
                      style: titleStyle,
                    ),
                    if (onCancel != null) ...[
                      const SizedBox(height: 10),
                      TuiButton(
                        key: const ValueKey('reconnect-cancel'),
                        label: 'Cancel',
                        logName: 'Cancel reconnect',
                        variant: TuiButtonVariant.link,
                        size: TuiButtonSize.small,
                        onPressed: onCancel,
                      ),
                    ],
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.wifi_off, size: 28, color: p.red),
                    const SizedBox(height: 12),
                    Text(
                      'Connection lost',
                      textAlign: TextAlign.center,
                      style: titleStyle,
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        if (onReconnect != null)
                          TuiButton(
                            key: const ValueKey('reconnect-retry'),
                            label: 'Reconnect',
                            logName: 'Reconnect',
                            variant: TuiButtonVariant.primary,
                            onPressed: onReconnect,
                          ),
                        if (onCloseTab != null)
                          TuiButton(
                            key: const ValueKey('reconnect-close-tab'),
                            label: 'Close tab',
                            logName: 'Close tab',
                            variant: TuiButtonVariant.secondary,
                            onPressed: onCloseTab,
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

/// S22p's floating connection pill shown above the phone key bar.
class TuiPhoneConnectionPill extends StatelessWidget {
  const TuiPhoneConnectionPill({
    super.key,
    required this.tone,
    required this.message,
  });

  final TuiTerminalDotTone tone;
  final String message;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border.all(color: p.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          TuiTerminalStatusDot(tone: tone),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

/// S22p's top-right `1/2 ▾` pane switcher chip on a phone in a tmux split.
class TuiPaneChip extends StatelessWidget {
  const TuiPaneChip({
    super.key,
    required this.current,
    required this.total,
    required this.onTap,
  });

  final int current;
  final int total;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      button: true,
      label: 'Pane $current of $total',
      child: Material(
        color: p.panel.withValues(alpha: 0.92),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: p.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('phone-pane-chip'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$current/$total',
                  style: Theme.of(context).textTheme.labelSmall!.copyWith(
                    color: p.text,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(Icons.arrow_drop_down, size: 16, color: p.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// S18's pane title bar across the top of a split pane.
class TuiPaneTitleBar extends StatelessWidget {
  const TuiPaneTitleBar({
    super.key,
    required this.title,
    required this.focused,
    this.disconnectedText,
    this.onReconnect,
    this.showControls = false,
    this.dragHandle,
    this.onMenu,
    this.onClose,
  });

  final String title;
  final bool focused;

  /// When non-null, rendered in red after/in place of [title] with an optional
  /// [onReconnect] action on the right (S17 frame 4/5).
  final String? disconnectedText;
  final VoidCallback? onReconnect;

  /// Whether the `···` and `×` buttons are shown (hovered or expanded).
  final bool showControls;

  /// Optional widget wrapping or preceding the title to act as a drag handle.
  final Widget? dragHandle;

  /// Opens the pane menu, its anchor at the global position passed in.
  final void Function(Offset at)? onMenu;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final disconnected = disconnectedText != null;
    final bg = focused ? p.selection : p.panel;
    final fg = disconnected
        ? p.red
        : (focused ? p.text : p.dim);
    final label = Row(
      children: [
        Icon(
          Icons.terminal,
          size: 13,
          color: disconnected ? p.red : (focused ? p.accent : p.dim),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            disconnected ? disconnectedText! : title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall!.copyWith(
              color: fg,
              fontWeight: focused ? FontWeight.w600 : FontWeight.w400,
              fontSize: 12,
            ),
          ),
        ),
      ],
    );
    return Container(
      key: const ValueKey('pane-title-bar'),
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: bg,
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: dragHandle != null
                ? Stack(
                    fit: StackFit.expand,
                    alignment: Alignment.centerLeft,
                    children: [
                      Align(alignment: Alignment.centerLeft, child: label),
                      dragHandle!,
                    ],
                  )
                : label,
          ),
          if (disconnected && onReconnect != null)
            TuiButton(
              key: const ValueKey('pane-reconnect'),
              label: 'Reconnect',
              logName: 'Reconnect',
              variant: TuiButtonVariant.link,
              size: TuiButtonSize.small,
              onPressed: onReconnect,
            ),
          if (showControls) ...[
            if (onMenu != null)
              Builder(
                builder: (btnContext) => TuiIconButton(
                  key: const ValueKey('pane options'),
                  icon: '···',
                  data: Icons.more_horiz,
                  tooltip: 'Pane options',
                  size: 24,
                  iconSize: 14,
                  onPressed: () {
                    final box = btnContext.findRenderObject()! as RenderBox;
                    onMenu!(
                      box.localToGlobal(box.size.bottomRight(Offset.zero)),
                    );
                  },
                ),
              ),
            if (onClose != null) ...[
              const SizedBox(width: 2),
              TuiIconButton(
                key: const ValueKey('pane close'),
                icon: '×',
                data: Icons.close,
                tooltip: 'Close pane',
                size: 24,
                iconSize: 14,
                onPressed: onClose,
              ),
            ],
          ],
        ],
      ),
    );
  }
}

/// S22p's "Couldn't reconnect" dialog shown on a phone after automatic
/// reconnect exhausts its attempts.
class TuiReconnectDialog extends StatelessWidget {
  const TuiReconnectDialog({
    super.key,
    required this.hostName,
    required this.attempts,
    required this.hasTmux,
    required this.onRetry,
    this.onWake,
    required this.onCloseTab,
  });

  final String hostName;
  final int attempts;
  final bool hasTmux;
  final VoidCallback onRetry;

  /// Null when the host has no known Wake-on-LAN MAC address.
  final VoidCallback? onWake;
  final VoidCallback onCloseTab;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final message = hasTmux
        ? '$hostName did not answer after $attempts tries. '
              'The tmux session keeps running on the host.'
        : '$hostName did not answer after $attempts tries.';
    return TuiDialog(
      title: "Couldn't reconnect",
      message: message,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          TuiButton(
            key: const ValueKey('dialog-retry'),
            label: 'Retry',
            logName: 'Retry',
            variant: TuiButtonVariant.primary,
            centered: true,
            onPressed: onRetry,
          ),
          if (onWake != null) ...[
            const SizedBox(height: 10),
            TuiButton(
              key: const ValueKey('dialog-wake'),
              label: 'Wake host',
              logName: 'Wake host',
              variant: TuiButtonVariant.secondary,
              centered: true,
              onPressed: onWake,
            ),
          ],
          const SizedBox(height: 10),
          Material(
            color: p.surface,
            borderRadius: TermulButtons.radius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const ValueKey('dialog-close-tab'),
              onTap: onCloseTab,
              child: Container(
                height: TermulButtons.phone.height,
                alignment: Alignment.center,
                child: Text(
                  'Close tab',
                  style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                    color: p.red,
                    fontWeight: TermulButtons.weight,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shows S22p's "Couldn't reconnect" dialog using the theme's scrim.
Future<void> showTuiReconnectDialog(
  BuildContext context, {
  required String hostName,
  required int attempts,
  required bool hasTmux,
  required VoidCallback onRetry,
  VoidCallback? onWake,
  required VoidCallback onCloseTab,
}) => showDialog<void>(
  context: context,
  barrierColor: TermulCards.scrim(TermulThemeData.page(context).palette),
  builder: (ctx) => TuiReconnectDialog(
    hostName: hostName,
    attempts: attempts,
    hasTmux: hasTmux,
    onRetry: () {
      Navigator.pop(ctx);
      onRetry();
    },
    onWake: onWake == null
        ? null
        : () {
            Navigator.pop(ctx);
            onWake();
          },
    onCloseTab: () {
      Navigator.pop(ctx);
      onCloseTab();
    },
  ),
);
