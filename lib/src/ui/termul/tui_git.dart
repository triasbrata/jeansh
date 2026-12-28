// Jeansh's own, not termul's: the Git pieces of the v2 design (library "Git /
// Repo header", "Git / Sync button" and the branch chip).

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../telemetry/tap_log.dart';
import 'termul_theme.dart';
import 'tui_badge.dart';
import 'tui_tooltip.dart';

/// How a [TuiBranchChip] is drawn.
enum TuiBranchChipStyle {
  /// Small, beside a repository's name.
  compact,

  /// The branch checked out, where there is one repository.
  full,

  /// Outlined: a branch looked at rather than the one checked out.
  outlined,
}

/// A box naming a branch, which opens a menu under itself.
class TuiBranchChip extends StatelessWidget {
  const TuiBranchChip({
    super.key,
    required this.name,
    required this.label,
    this.marks = '',
    this.onPressed,
    this.style = TuiBranchChipStyle.full,
    this.touch = false,
  });

  final String name;

  /// What the chip is read aloud as.
  final String label;

  /// What stands after the name and is never cut off, such as `*+`.
  final String marks;

  /// Given the chip's own context, to open a menu under.
  final void Function(BuildContext anchor)? onPressed;
  final TuiBranchChipStyle style;

  /// Tall enough for a finger, as on a phone.
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final compact = style == TuiBranchChipStyle.compact;
    final open = onPressed == null ? null : () => onPressed!(context);
    final text = Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontSize: style == TuiBranchChipStyle.full ? 13 : 12,
      fontWeight: compact ? FontWeight.w500 : FontWeight.w600,
    );
    final box = Material(
      color: switch (style) {
        TuiBranchChipStyle.compact => p.bg,
        TuiBranchChipStyle.full => p.surface.withValues(alpha: 0.7),
        TuiBranchChipStyle.outlined => Colors.transparent,
      },
      shape: RoundedRectangleBorder(
        borderRadius: TermulInputs.radius,
        side: compact ? BorderSide.none : BorderSide(color: p.border),
      ),
      child: InkWell(
        borderRadius: TermulInputs.radius,
        onTap: open,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: touch && !compact ? TermulInputs.phoneHeight : 0,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 6 : 10,
              vertical: switch (style) {
                TuiBranchChipStyle.compact => 3,
                TuiBranchChipStyle.full => 8,
                TuiBranchChipStyle.outlined => 6,
              },
            ),
            // Squeezed beside a long name, the pictures go before the
            // branch's name does.
            child: LayoutBuilder(
              builder: (context, room) => Row(
                children: [
                  if (room.maxWidth >= 72) ...[
                    Icon(Icons.account_tree_outlined, size: 13, color: p.dim),
                    const SizedBox(width: 5),
                  ],
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: text,
                          ),
                        ),
                        if (marks.isNotEmpty && room.maxWidth >= 28)
                          Text(marks, style: text),
                      ],
                    ),
                  ),
                  // The arrow is a picture too: a short name such as `main`
                  // stays whole in a folded header without it.
                  if (room.maxWidth >= 56)
                    Icon(Icons.keyboard_arrow_down, size: 12, color: p.dim),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return Semantics(
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: open,
      // A compact chip stays small to look at and is still a thumb's to tap.
      child: touch && compact
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: open,
              child: SizedBox(
                height: TermulInputs.phoneHeight,
                child: Center(widthFactor: 1, child: box),
              ),
            )
          : box,
    );
  }
}

/// The one button that pulls and then pushes, with what there is of each to
/// do. A count of zero is not shown.
class TuiSyncButton extends StatelessWidget {
  const TuiSyncButton({
    super.key,
    required this.label,
    required this.logName,
    this.ahead = 0,
    this.behind = 0,
    this.busy,
    this.onPressed,
    this.touch = false,
  });

  /// What it does now, shown on hover and read aloud.
  final String label;
  final String logName;

  /// Commits to push.
  final int ahead;

  /// Commits to pull.
  final int behind;

  /// Drawn in the arrows' place while it runs.
  final Widget? busy;
  final VoidCallback? onPressed;

  /// Sized for a finger, as on a phone.
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final onPressed = this.onPressed == null
        ? null
        : () {
            logTap(context, logName, 'button');
            this.onPressed!();
          };
    final counts = [
      if (ahead > 0) '$ahead to push',
      if (behind > 0) '$behind to pull',
    ].join(', ');
    return Semantics(
      container: true,
      button: true,
      enabled: onPressed != null,
      label: label,
      value: counts,
      onTap: onPressed,
      excludeSemantics: true,
      child: TuiTooltip(
        message: label,
        child: InkWell(
          borderRadius: TermulInputs.radius,
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: touch ? TermulInputs.phoneHeight : 0,
              minHeight: touch ? TermulInputs.phoneHeight : 0,
            ),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  busy ??
                      Icon(
                        Icons.sync,
                        size: touch ? 18 : 15,
                        color: onPressed == null
                            ? p.dim.withValues(alpha: TermulInputs.disabled)
                            : p.muted,
                      ),
                  if (ahead > 0) ...[
                    const SizedBox(width: 3),
                    TuiCountBadge(count: ahead, suffix: '↑', pill: true),
                  ],
                  if (behind > 0) ...[
                    const SizedBox(width: 3),
                    TuiCountBadge(count: behind, suffix: '↓', pill: true),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A repository's line in a list of several, which folds what is under it.
class TuiRepoHeader extends StatelessWidget {
  const TuiRepoHeader({
    super.key,
    required this.name,
    required this.open,
    required this.onToggle,
    this.onPickName,
    this.chip,
    this.trailing = const [],
    this.touch = false,
  });

  final String name;
  final bool open;
  final VoidCallback onToggle;

  /// Where set, the name opens a menu of its own under itself.
  final void Function(BuildContext anchor)? onPickName;

  /// What shares the room with the name, such as the branch of a folded one.
  final Widget? chip;
  final List<Widget> trailing;

  /// Tall enough for a finger, as on a phone.
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Text(
      name,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.bodyMedium!.copyWith(fontSize: 13),
    );
    final pick = onPickName;
    final title = pick == null
        ? text
        : Builder(
            builder: (anchor) => Semantics(
              container: true,
              button: true,
              label: 'Repository',
              child: InkWell(
                onTap: () => pick(anchor),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: touch ? TermulInputs.phoneHeight : 0,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(child: text),
                      Icon(Icons.keyboard_arrow_down, size: 14, color: p.dim),
                    ],
                  ),
                ),
              ),
            ),
          );
    return Semantics(
      container: true,
      button: true,
      expanded: open,
      child: InkWell(
        borderRadius: TermulInputs.radius,
        onTap: () {
          logTap(context, 'Git project', 'row');
          onToggle();
        },
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: touch ? TermulInputs.phoneHeight : 30,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 0),
            child: Row(
              children: [
                Icon(
                  open ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_right,
                  size: 14,
                  color: p.dim,
                ),
                const SizedBox(width: 4),
                Icon(Icons.folder_outlined, size: 15, color: p.accent),
                const SizedBox(width: 7),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, room) => Row(
                      children: [
                        // The name is laid out first, and leaves the chip
                        // room for a few letters. Short names are as wide as
                        // each other, so their chips stand in a column.
                        ConstrainedBox(
                          constraints: chip == null
                              ? BoxConstraints(maxWidth: room.maxWidth)
                              : BoxConstraints(
                                  // Given up where there is little to spare.
                                  minWidth: room.maxWidth >= 112 ? 52 : 0,
                                  maxWidth: math.max(52, room.maxWidth - 52),
                                ),
                          child: Align(
                            widthFactor: 1,
                            alignment: Alignment.centerLeft,
                            child: title,
                          ),
                        ),
                        if (chip != null) ...[
                          const SizedBox(width: 4),
                          Flexible(child: chip!),
                        ],
                      ],
                    ),
                  ),
                ),
                ...trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
