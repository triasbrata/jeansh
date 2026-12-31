import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';

import '../../platform.dart';
import '../../telemetry/tap_log.dart';
import '../double_click.dart';
import '../termul/tui_on_colour.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_progress.dart';
import '../termul/tui_row_close.dart';

/// What stands in front of a [SidebarRow]'s icon.
enum SidebarChevron {
  /// Something that opens, shut.
  closed,

  /// Something that opens, open.
  open,

  /// Its contents are on their way: a spinner takes the chevron's place.
  loading,

  /// Nothing opens here, but the row lines up under rows that do, a step in
  /// from their icons, as a file sits under its folder.
  blank,
}

/// A row of the file tree, the library's "Tree row": a step of
/// [SidebarRow.treeIndent] a level, a file keeping only its chevron's room, a
/// folder's icon in the accent and a file's left neutral.
enum SidebarTree { folder, file }

/// What git says of a row's file, with the letter and the colour that say it
/// in the file tree and in Git's lists alike. The letter stands at the right
/// edge. A tree row's name takes the colour, a deleted one struck through; any
/// other row's name stays as it is and its icon takes the colour.
enum SidebarGit {
  modified('M'),
  added('A'),
  deleted('D'),
  renamed('R'),
  copied('C'),
  conflicted('!');

  const SidebarGit(this.letter);

  final String letter;

  Color ink(TermulPalette p) => switch (this) {
    modified => p.yellow,
    added => p.green,
    deleted || conflicted => p.red,
    renamed || copied => p.accent,
  };
}

/// One row of the v2 sidebar: chevron, icon, label, then what belongs to it —
/// a dim detail and a count after the label, a mark at the right edge, a
/// second line under the label — with the selected row drawn filled.
///
/// Every mode of the sidebar lists with this row. It is as tall as its text
/// needs and no shorter than [minHeight], so a large UI text size grows it
/// rather than clipping it.
class SidebarRow extends StatelessWidget {
  const SidebarRow({
    super.key,
    required this.label,
    this.title,
    this.emphasize = const [],
    this.marks = const [],
    this.heading,
    this.lines = 1,
    this.depth = 0,
    this.chevron,
    this.onChevron,
    this.chevronLabel,
    this.icon,
    this.leading,
    this.iconColor,
    this.colour,
    this.neutral = false,
    this.detail,
    this.detailDot,
    this.badge,
    this.mark,
    this.markColor,
    this.markLabel,
    this.detailYields = false,
    this.beforeMark,
    this.hoverActions,
    this.trailing,
    this.close,
    this.subtitle,
    this.selected = false,
    this.bold = false,
    this.caps = false,
    this.tone,
    this.onTap,
    this.logName,
    this.touch = false,
    this.tree,
    this.git,
    this.chevronAtEnd = false,
    this.byAgent = false,
    this.focusNode,
    this.onPoint,
    this.iconOnly = false,
  });

  /// In a list with one picked row: the pointer moved over this one. The row
  /// then has no wash of its own under the pointer, [selected] alone lighting
  /// it (see [TuiPointerPick]).
  final VoidCallback? onPoint;

  /// Only the [icon], or [leading], in the middle of the row, for a column too
  /// narrow for names: [label] is read aloud, not drawn, and nothing else of
  /// the row shows.
  final bool iconOnly;

  /// Where a list moves the keyboard from row to row itself.
  final FocusNode? focusNode;

  final String label;

  /// Drawn in the label's place, which is then not said, such as a heading
  /// that opens a menu of its own. A finger's chevron beside one is as tall as
  /// the row.
  final Widget? title;

  /// Words, in lower case, to mark wherever the label holds them.
  final List<String> emphasize;

  /// Parts of the label to mark as [emphasize] marks words, each from one
  /// offset to before another, such as what a search matched.
  final List<(int, int)> marks;

  /// A bold line over the label, such as the agent a search hit is in.
  final String? heading;

  /// How many lines the label may take before it is cut. One of several keeps
  /// its weight while [selected], or picking it would wrap it anew.
  final int lines;

  /// How many steps in the row sits.
  final int depth;

  /// Null leaves no room for one.
  final SidebarChevron? chevron;

  /// A tap on the chevron alone, which does not run [onTap]; [chevronLabel]
  /// is what it says it does.
  final VoidCallback? onChevron;
  final String? chevronLabel;
  final IconData? icon;

  /// Drawn in the icon's place, such as git's letter in its box.
  final Widget? leading;

  /// The icon's colour when it is not the usual one.
  final Color? iconColor;

  /// The project's colour the icon wears, as picked: shown as it reads here.
  final Color? colour;

  /// A tab's row: of no project its icon is neutral, the accent nowhere on it.
  final bool neutral;

  /// Dim monospace text straight after the label, such as `:40`.
  final String? detail;

  /// Where set, [detail] is a state: a few words behind a dot of this colour.
  final Color? detailDot;

  /// A count in a pill after the label.
  final String? badge;

  /// A letter at the right edge, such as git's `M`.
  final String? mark;
  final Color? markColor;

  /// What [mark] is read aloud as, in place of the letter.
  final String? markLabel;

  /// [detail] is a path that gives way, ending in …, before the label does.
  final bool detailYields;

  /// What stands at the right end ahead of [mark].
  final Widget? beforeMark;

  /// Controls shown ahead of [mark] while the pointer or the keyboard's focus
  /// is on the row, and always to a screen reader.
  final Widget? hoverActions;

  /// What stands at the right end all the time: a control, such as Reconnect,
  /// or a state. A tap on it is its own and does not run [onTap]. The caller
  /// keeps it within [minHeight], or the row grows.
  final Widget? trailing;

  /// The ✕ of a tab's row, ending it. A desktop's row shows it only while the
  /// pointer or the keyboard's focus is on the row, and to a screen reader; a
  /// finger cannot point, so elsewhere it stays. Every tab row gives its ✕
  /// here, so that none can differ. With one, the label and the second line
  /// fade out where too long, the ✕ over their end; with something standing
  /// at the right end, that stands left of the ✕ and the ✕ keeps its room.
  final Widget? close;

  /// A second line, under the label.
  final Widget? subtitle;

  final bool selected;
  final bool bold;

  /// The label drawn in small capitals, as a section's heading on a phone;
  /// [label] is still what is read aloud.
  final bool caps;

  /// The label's colour when it is not the usual one.
  final Color? tone;

  final VoidCallback? onTap;

  /// The fixed word a tap is logged under; never anything from the host.
  final String? logName;

  /// Tall enough for a finger, as on a phone.
  final bool touch;

  /// Null outside the file tree.
  final SidebarTree? tree;

  /// Null where git says nothing of the row.
  final SidebarGit? git;

  /// The chevron ends the row, its icon keeping the left edge in line with the
  /// rows about it.
  final bool chevronAtEnd;

  /// The agent on screen changed what the row names: a small mark at the
  /// right edge.
  final bool byAgent;

  static const byAgentIcon = Icons.auto_awesome;
  static const byAgentTip = 'Changed by this agent';

  static const double minHeight = 30;
  static const double touchHeight = 44;
  static const double indent = 16;
  static const double treeHeight = 28;
  static const double treeIndent = 14;

  /// The label, its [marks] and what matches [emphasize] in [strong].
  TextSpan _marked(TextStyle strong) {
    final marked = List.filled(label.length, false);
    for (final (from, to) in marks) {
      final start = from.clamp(0, label.length);
      marked.fillRange(start, to.clamp(start, label.length), true);
    }
    final lower = label.toLowerCase();
    // A letter whose lower case is longer would put the marks out of place.
    if (lower.length == label.length) {
      for (final word in emphasize) {
        for (
          var at = lower.indexOf(word);
          at >= 0;
          at = lower.indexOf(word, at + word.length)
        ) {
          marked.fillRange(at, at + word.length, true);
        }
      }
    }
    if (!marked.contains(true)) return TextSpan(text: label);
    final spans = <TextSpan>[];
    var from = 0;
    for (var i = 1; i <= label.length; i++) {
      if (i < label.length && marked[i] == marked[from]) continue;
      spans.add(
        TextSpan(
          text: label.substring(from, i),
          style: marked[from] ? strong : null,
        ),
      );
      from = i;
    }
    return TextSpan(children: spans);
  }

  /// How far in from the row's content a fade ends with the ✕ over it, and
  /// without: 41 and 14 from the row's right edge.
  static const double _clearOfClose = 33;
  static const double _clearAtRest = 6;

  @override
  Widget build(BuildContext context) =>
      hoverActions == null && (close == null || !isDesktop)
      ? _row(context, active: false)
      : _Pointed(builder: (active) => _row(context, active: active));

  Widget _row(BuildContext context, {required bool active}) {
    final p = TermulThemeData.of(context).palette;
    final gitInk = git?.ink(p);
    final letter = mark ?? git?.letter;
    final closes = close != null && !iconOnly;
    final shownClose = closes && (active || !isDesktop) ? close : null;
    // A name that fades is cut bare, the fade being its end.
    final cut = closes ? TextOverflow.clip : TextOverflow.ellipsis;
    // In the tree the name says it; elsewhere the icon does.
    final nameInk = tree == null ? null : gitInk;
    final struck = tree != null && git == SidebarGit.deleted;
    final base = Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontSize: 13,
      height: 1.3,
      color: tone ?? nameInk ?? p.text,
      fontWeight:
          bold || (selected && lines == 1 && tree == null && git == null)
          ? FontWeight.w600
          : FontWeight.w400,
      decoration: struck ? TextDecoration.lineThrough : null,
      decorationColor: gitInk,
    );
    final mono = TextStyle(
      fontFamily: TermulFonts.mono,
      fontSize: 12,
      color: p.dim,
    );
    final lead = switch (chevron) {
      null => null,
      SidebarChevron.blank => SizedBox(width: tree == null ? 22 : 14),
      SidebarChevron.loading => const SizedBox(
        width: 14,
        child: SidebarSpinner(size: 14),
      ),
      SidebarChevron.open => Icon(
        Icons.keyboard_arrow_down,
        size: 14,
        color: p.dim,
      ),
      SidebarChevron.closed => Icon(
        Icons.keyboard_arrow_right,
        size: 14,
        color: p.dim,
      ),
    };

    // A chevron with a tap of its own, wherever it stands.
    final toggle = lead == null || onChevron == null
        ? lead
        : Semantics(
            // Beside a heading that is a button of its own, so is the arrow.
            container: title != null,
            button: true,
            label: chevronLabel,
            child: InkWell(
              onTap: () {
                logTap(context, logName, 'chevron');
                onChevron!();
              },
              child: title != null && touch && !chevronAtEnd
                  // As tall as a finger's row, and no wider: the heading
                  // keeps its room.
                  ? ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: touchHeight),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: lead,
                        ),
                      ),
                    )
                  : !chevronAtEnd
                  ? Padding(
                      padding: EdgeInsets.fromLTRB(
                        4,
                        subtitle == null ? 8 : 0,
                        4,
                        8,
                      ),
                      child: lead,
                    )
                  : ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: touch ? touchHeight : 0,
                        minHeight: touch ? touchHeight : 0,
                      ),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: lead,
                        ),
                      ),
                    ),
            ),
          );

    final name = caps
        ? Text(
            label.toUpperCase(),
            semanticsLabel: label,
            maxLines: 1,
            softWrap: false,
            overflow: cut,
            style: base.copyWith(fontSize: 11),
          )
        : Text.rich(
            _marked(
              base.copyWith(color: p.accent, fontWeight: FontWeight.w700),
            ),
            maxLines: lines,
            softWrap: lines > 1,
            overflow: cut,
            style: base,
          );
    // The name is laid out first, so the path has only what it leaves.
    final yielding = LayoutBuilder(
      builder: (context, room) => Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: room.maxWidth),
            child: name,
          ),
          if (detail != null)
            Flexible(
              child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(
                  detail!,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: base.copyWith(
                    fontSize: 12,
                    color: p.dim,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    // What stands at the right end all the time.
    final standing = <Widget>[
      if (byAgent) ...[
        const SizedBox(width: 6),
        Tooltip(
          message: byAgentTip,
          child: Icon(byAgentIcon, size: 12, color: p.accent),
        ),
      ],
      if (letter != null) ...[
        const SizedBox(width: 6),
        Text(
          letter,
          semanticsLabel: markLabel,
          style: mono.copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: markColor ?? gitInk,
          ),
        ),
      ],
      if (trailing != null) ...[const SizedBox(width: 6), trailing!],
    ];
    // With nothing at the right end the ✕ lies over the name; otherwise it has
    // a room of its own there, last but for a chevron.
    final slot = closes ? TuiRowCloseSlot(child: shownClose) : null;
    final inline =
        closes && (beforeMark != null || standing.isNotEmpty || chevronAtEnd);
    final clearAt = inline
        ? 0.0
        : shownClose != null
        ? _clearOfClose
        : _clearAtRest;
    Widget faded(Widget line) =>
        closes ? TuiFadeOut(clearAt: clearAt, child: line) : line;
    final end = <Widget>[
      ...standing,
      if (inline) ...[const SizedBox(width: 6), slot!],
      if (chevronAtEnd && toggle != null) ...[const SizedBox(width: 6), toggle],
    ];

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (heading case final over?)
          Text(
            over,
            maxLines: 1,
            softWrap: false,
            overflow: cut,
            style: base.copyWith(fontWeight: FontWeight.w600),
          ),
        Row(
          children: [
            if (detailYields)
              Expanded(child: yielding)
            else if (closes)
              Expanded(child: faded(title ?? name))
            else
              Flexible(child: title ?? name),
            if (detail != null && !detailYields) ...[
              const SizedBox(width: 6),
              if (detailDot case final dot?) ...[
                Icon(Icons.circle, size: 6, color: dot),
                const SizedBox(width: 4),
                Text(
                  detail!,
                  style: base.copyWith(
                    fontSize: 11,
                    color: p.dim,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ] else
                Text(detail!, style: mono),
            ],
            if (badge != null) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(badge!, style: mono.copyWith(fontSize: 10)),
              ),
            ],
          ],
        ),
        if (subtitle != null)
          faded(SidebarPicked(picked: selected, child: subtitle!)),
      ],
    );

    final handler = onTap == null
        ? null
        : () {
            logTap(context, logName, 'row');
            onTap!();
          };

    final glyph = icon == null
        ? null
        : Icon(
            icon,
            size: 15,
            color:
                iconColor ??
                switch (colour) {
                  final picked? => tuiProjectInk(context, picked),
                  null => null,
                } ??
                switch (tree) {
                  SidebarTree.folder => p.accent,
                  SidebarTree.file => p.muted,
                  null =>
                    gitInk ??
                        (!selected ? p.dim : (neutral ? p.text : p.accent)),
                },
          );

    final content = Padding(
      padding: EdgeInsets.fromLTRB(
        // A chevron to tap takes the left edge into its own room.
        (onChevron == null || chevronAtEnd ? 4 : 0) +
            (tree == null ? indent : treeIndent) * depth,
        subtitle == null && lines == 1 ? 0 : 4,
        8,
        subtitle == null && lines == 1 ? 0 : 4,
      ),
      child: Row(
        crossAxisAlignment: subtitle == null
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          if (lead != null && onChevron != null && !chevronAtEnd)
            toggle!
          else if (lead != null && !chevronAtEnd) ...[
            lead,
            const SizedBox(width: 4),
          ],
          if (leading != null) ...[leading!, const SizedBox(width: 7)],
          if (glyph != null) ...[
            Padding(
              padding: EdgeInsets.only(top: subtitle == null ? 0 : 2),
              child: glyph,
            ),
            const SizedBox(width: 7),
          ],
          Expanded(child: body),
          if (beforeMark != null) ...[const SizedBox(width: 6), beforeMark!],
          if (active && hoverActions != null) ...[
            const SizedBox(width: 6),
            hoverActions!,
          ],
          ...end,
        ],
      ),
    );

    final said = Semantics(
      container: true,
      button: onTap != null,
      selected: selected,
      label: iconOnly ? label : null,
      child: Material(
        color: selected ? p.selection : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          onTap: handler,
          focusNode: focusNode,
          borderRadius: BorderRadius.circular(6),
          hoverColor: onPoint == null ? TuiPickRow.wash(p) : Colors.transparent,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: touch
                  ? touchHeight
                  : tree == null
                  ? minHeight
                  : treeHeight,
            ),
            child: iconOnly
                ? Center(heightFactor: 1, child: leading ?? glyph)
                : slot == null || inline
                ? content
                : Stack(
                    fit: StackFit.passthrough,
                    children: [
                      content,
                      Positioned(
                        top: 0,
                        bottom: 0,
                        right: 8,
                        child: Center(child: slot),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
    return onPoint == null
        ? said
        : TuiPointerPick(onPoint: onPoint, child: said);
  }
}

/// Says to a row's second line whether its row is the one picked, whose wash
/// leaves a fainter ink hard to read.
class SidebarPicked extends InheritedWidget {
  const SidebarPicked({super.key, required this.picked, required super.child});

  final bool picked;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SidebarPicked>()?.picked ??
      false;

  @override
  bool updateShouldNotify(SidebarPicked old) => old.picked != picked;
}

/// `+12 -3`: the lines a file gained and lost. A null or, unless [zeros], a
/// zero count is left out.
class SidebarLines extends StatelessWidget {
  const SidebarLines(this.added, this.removed, {super.key, this.zeros = false});

  final int? added;
  final int? removed;
  final bool zeros;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final style = Theme.of(context).textTheme.bodySmall!
        .copyWith(fontFamily: TermulFonts.mono, fontSize: 11);
    final least = zeros ? -1 : 0;
    final a = (added ?? 0) > least ? '+${added ?? 0}' : null;
    final r = (removed ?? 0) > least ? '-${removed ?? 0}' : null;
    return Text.rich(
      TextSpan(
        children: [
          if (a != null)
            TextSpan(
              text: a,
              style: style.copyWith(color: p.green),
            ),
          if (a != null && r != null) const TextSpan(text: ' '),
          if (r != null)
            TextSpan(
              text: r,
              style: style.copyWith(color: p.red),
            ),
        ],
      ),
      style: style,
    );
  }
}

/// Whether the pointer or the keyboard's focus is on what [builder] draws, or
/// a screen reader is reading it, which has neither.
class _Pointed extends StatefulWidget {
  const _Pointed({required this.builder});

  final Widget Function(bool active) builder;

  @override
  State<_Pointed> createState() => _PointedState();
}

class _PointedState extends State<_Pointed> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (focused) => setState(() => _focused = focused),
    child: MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: widget.builder(
        _hovered || _focused || MediaQuery.accessibleNavigationOf(context),
      ),
    ),
  );
}

/// A turning arrow: something is being read from the host. It stands still
/// where the platform has animations off.
class SidebarSpinner extends StatefulWidget {
  const SidebarSpinner({super.key, this.size = 14, this.color});

  final double size;

  /// Null for the accent.
  final Color? color;

  @override
  State<SidebarSpinner> createState() => _SidebarSpinnerState();
}

class _SidebarSpinnerState extends State<SidebarSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _turn = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _turn.stop();
    } else if (!_turn.isAnimating) {
      _turn.repeat();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _turn,
    child: Icon(
      Icons.refresh,
      size: widget.size,
      color: widget.color ?? TermulThemeData.of(context).palette.accent,
    ),
  );
}

/// A small control at a row's right end, dim and dead with no [onPressed].
class SidebarAction extends StatelessWidget {
  const SidebarAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.logName,
    required this.onPressed,
    this.touch = false,
    this.singleClick = false,
    this.busy = false,
  }) : closesRow = false;

  /// The ✕ of a tab's row, for [SidebarRow.close]: a [TuiRowClose].
  const SidebarAction.close({
    super.key,
    required this.tooltip,
    required this.logName,
    required this.onPressed,
    this.singleClick = false,
  }) : icon = Icons.close,
       touch = false,
       busy = false,
       closesRow = true;

  final bool closesRow;

  /// What it was pressed for is under way: a spinner in the icon's place, and
  /// no press.
  final bool busy;
  final IconData icon;
  final String tooltip;
  final String logName;
  final VoidCallback? onPressed;

  /// For one whose row goes as it is pressed, as a ✕: the next row slides
  /// under the pointer, so the second press of a double-click is not taken,
  /// whichever of these it falls on.
  final bool singleClick;

  /// The last press of a [singleClick] one, and whether it was the second
  /// half of a double-click.
  static PointerDownEvent? _press;
  static bool _second = false;

  /// Sized for a finger, as on a phone.
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final onPressed = busy ? null : this.onPressed;
    final size = touch ? 18.0 : 14.0;
    final tap = onPressed == null
        ? null
        : () {
            final second = singleClick && _second;
            _second = false;
            if (second) return;
            logTap(context, logName, 'button');
            onPressed();
          };
    final button = Semantics(
      container: true,
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: closesRow
            ? TuiRowClose(onTap: tap)
            : InkResponse(
                radius: touch ? 22 : 14,
                onTap: tap,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: touch ? SidebarRow.touchHeight : 0,
                    minHeight: touch ? SidebarRow.touchHeight : 0,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(5),
                    child: busy
                        ? SizedBox.square(
                            dimension: size,
                            child: Center(child: TuiSpinner(size: size - 2)),
                          )
                        : Icon(
                            icon,
                            size: size,
                            color: onPressed == null
                                ? p.dim.withValues(alpha: 0.4)
                                : p.dim,
                          ),
                  ),
                ),
              ),
      ),
    );
    if (!singleClick) return button;
    return Listener(
      onPointerDown: (press) {
        final first = _press;
        // A shorter way than a double-click's own: past it is another row.
        _second =
            first != null && isDoubleClick(first, press, slop: kTouchSlop);
        _press = press;
      },
      child: button,
    );
  }
}
