import 'dart:async';

import 'package:flutter/material.dart';

import '../../chat/claude_chat.dart' show ChatProgress;
import '../right_click.dart';
import '../tab_tags.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_input.dart';
import '../termul/tui_sheet.dart';

/// One entry of a phone's tabs: a tab, or a split's tabs as one.
class PhoneTab {
  const PhoneTab({
    required this.icon,
    this.mark,
    required this.title,
    required this.about,
    this.changes,
    this.connected = false,
    required this.selected,
    this.tag,
    required this.menu,
    required this.onTap,
    required this.onClose,
    this.onReconnect,
  });

  final IconData icon;

  /// Drawn in [icon]'s place: a database's brand mark.
  final Widget? mark;
  final String title;

  /// The line under the title, and whether it asks for the user. Asked again
  /// when [changes] says so.
  final (String, bool) Function() about;
  final Listenable? changes;
  final bool connected;
  final bool selected;
  final TabTag? tag;
  final List<(String, VoidCallback)> menu;
  final VoidCallback onTap;
  final VoidCallback onClose;

  /// Takes the close button's place in the bar once the connection is gone.
  final VoidCallback? onReconnect;
}

/// The line under a chat tab's name, and whether it asks for the user.
(String, bool) chatAbout(String where, ChatProgress? progress) =>
    switch (progress) {
      null => (where, false),
      ChatProgress(waitingFor: null) => ('$where · working', false),
      _ => ('$where · needs you', true),
    };

/// The bar under a tab: back to the modes, the tab itself, how many are open
/// and a new one. A swipe along it goes to the neighbouring tab.
class PhoneTabBar extends StatefulWidget {
  const PhoneTabBar({
    super.key,
    required this.tab,
    required this.count,
    required this.position,
    required this.positions,
    required this.onBack,
    required this.onCount,
    required this.onNew,
    required this.onSwipe,
  });

  /// The tab showing.
  final PhoneTab tab;
  final int count;

  /// Where [tab] is among the [positions] a swipe goes through.
  final int position;
  final int positions;
  final VoidCallback onBack;
  final VoidCallback onCount;
  final VoidCallback onNew;

  /// +1 to the next tab, -1 to the one before.
  final ValueChanged<int> onSwipe;

  /// How long the dots stay after a swipe.
  static const dotsFor = Duration(milliseconds: 1200);

  @override
  State<PhoneTabBar> createState() => _PhoneTabBarState();
}

class _PhoneTabBarState extends State<PhoneTabBar> {
  double _swiped = 0;
  bool _dots = false;
  Timer? _hide;

  void _start(DragStartDetails _) {
    _hide?.cancel();
    _swiped = 0;
    setState(() => _dots = true);
  }

  void _end([DragEndDetails? details]) {
    final speed = details?.primaryVelocity ?? 0;
    final far = _swiped.abs() > 48 ? _swiped : (speed.abs() > 300 ? speed : 0);
    // The finger pulls the next tab in from the right.
    if (far != 0) widget.onSwipe(far < 0 ? 1 : -1);
    _hide = Timer(PhoneTabBar.dotsFor, () => setState(() => _dots = false));
  }

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final tab = widget.tab;
    final text = Theme.of(context).textTheme.bodyMedium!;
    Widget button(String label, VoidCallback onTap, Widget child) => Semantics(
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: InkResponse(
        onTap: onTap,
        child: SizedBox.square(dimension: 44, child: Center(child: child)),
      ),
    );
    final ended = tab.onReconnect != null;
    final pill = HeldMenu(
      menu: tab.menu,
      child: Container(
        height: 44,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(12),
          border: ended ? Border.all(color: p.red) : null,
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 12, right: 4),
              child: Row(
                children: [
                  tab.mark ??
                      Icon(
                        tab.icon,
                        size: 16,
                        color: tab.connected ? p.accent : p.muted,
                      ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      tab.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.copyWith(
                        color: p.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (tab.onReconnect case final reconnect?)
                    TuiButton(
                      label: 'Reconnect',
                      logName: 'Reconnect',
                      onPressed: reconnect,
                    )
                  else
                    button(
                      'Close ${tab.title}',
                      tab.onClose,
                      Icon(Icons.close, size: 16, color: p.dim),
                    ),
                ],
              ),
            ),
            if (tab.tag case final tag?)
              Positioned(
                left: 12,
                right: 12,
                bottom: 0,
                height: 3,
                child: ColoredBox(
                  key: const ValueKey('phone-tab-tag'),
                  color: tagColor(p, tag.color),
                ),
              ),
          ],
        ),
      ),
    );
    return ColoredBox(
      color: p.sidebar,
      child: SafeArea(
        top: false,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: _start,
          onHorizontalDragUpdate: (d) => _swiped += d.delta.dx,
          onHorizontalDragEnd: _end,
          onHorizontalDragCancel: _end,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    button(
                      'Back to modes',
                      widget.onBack,
                      Icon(Icons.chevron_left, color: p.muted),
                    ),
                    Expanded(child: pill),
                    button(
                      'Open tabs, ${widget.count}',
                      widget.onCount,
                      Container(
                        constraints: const BoxConstraints(minWidth: 24),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          border: Border.all(color: p.muted, width: 1.5),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${widget.count}',
                          textAlign: TextAlign.center,
                          style: text.copyWith(color: p.text, fontSize: 12),
                        ),
                      ),
                    ),
                    button(
                      'New tab',
                      widget.onNew,
                      Icon(Icons.add, color: p.muted),
                    ),
                  ],
                ),
                // Room kept for the dots, so the tab above never changes
                // height as they come and go.
                SizedBox(
                  height: 10,
                  child: !_dots
                      ? null
                      : FittedBox(
                          key: const ValueKey('phone-tab-dots'),
                          fit: BoxFit.scaleDown,
                          child: Row(
                            children: [
                              for (var i = 0; i < widget.positions; i++)
                                Container(
                                  width: i == widget.position ? 12 : 6,
                                  height: 6,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: i == widget.position
                                        ? p.accent
                                        : p.border,
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// [child] opening [menu] on a press held and lifted where it began: held and
/// moved, the same press drags.
class HeldMenu extends StatefulWidget {
  const HeldMenu({super.key, required this.menu, required this.child});

  final List<(String, VoidCallback)> menu;
  final Widget child;

  @override
  State<HeldMenu> createState() => _HeldMenuState();
}

class _HeldMenuState extends State<HeldMenu> {
  Offset? _pressed;

  void _open([Offset? at]) {
    final box = context.findRenderObject()! as RenderBox;
    showActionsAt(
      context,
      at ?? box.localToGlobal(box.size.center(Offset.zero)),
      tabMenuEntries(widget.menu),
    );
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onLongPressStart: (d) => _pressed = d.globalPosition,
    onLongPressEnd: (d) {
      if ((d.globalPosition - _pressed!).distance > 18) return;
      _open(d.globalPosition);
    },
    child: Semantics(onLongPress: _open, child: widget.child),
  );
}

/// A tab's row in Open tabs.
class PhoneTabRow extends StatelessWidget {
  const PhoneTabRow({super.key, required this.tab});

  final PhoneTab tab;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context).textTheme;
    final tag = tab.tag;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: HeldMenu(
        menu: tab.menu,
        child: Material(
          color: tab.selected ? p.selection : p.surface,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: tag == null
                  ? null
                  : Border(
                      left: BorderSide(color: tagColor(p, tag.color), width: 3),
                    ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: tab.selected,
                    child: InkWell(
                      onTap: tab.onTap,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
                        child: Row(
                          children: [
                            tab.mark ??
                                Icon(
                                  tab.icon,
                                  size: 18,
                                  color: tab.connected ? p.accent : p.muted,
                                ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    tab.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.bodyMedium!.copyWith(
                                      color: p.text,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  ListenableBuilder(
                                    listenable:
                                        tab.changes ??
                                        const AlwaysStoppedAnimation(0),
                                    builder: (context, _) {
                                      final (line, alert) = tab.about();
                                      return Text(
                                        line,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.bodySmall!.copyWith(
                                          color: alert ? p.yellow : p.dim,
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close ${tab.title}',
                  onPressed: tab.onClose,
                  icon: Icon(Icons.close, size: 16, color: p.dim),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A tag's line in Open tabs: a tap folds and unfolds its tabs.
class PhoneTagRow extends StatelessWidget {
  const PhoneTagRow({
    super.key,
    required this.tag,
    required this.count,
    required this.onTap,
    required this.menu,
  });

  final TabTag tag;

  /// How many tabs a folded tag holds.
  final int count;
  final VoidCallback onTap;
  final List<(String, VoidCallback)> menu;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context).textTheme;
    final folded = '$count ${count == 1 ? 'tab' : 'tabs'}';
    return HeldMenu(
      menu: menu,
      child: Semantics(
        container: true,
        button: true,
        label: 'Tag ${tag.name}, ${tag.collapsed ? 'folded, $folded' : 'open'}',
        excludeSemantics: true,
        onTap: onTap,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 36,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                children: [
                  Icon(Icons.circle, size: 10, color: tagColor(p, tag.color)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      tag.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.bodyMedium!.copyWith(
                        color: p.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (tag.collapsed)
                    Text(
                      folded,
                      style: theme.bodySmall!.copyWith(color: p.dim),
                    ),
                  Icon(
                    tag.collapsed ? Icons.chevron_right : Icons.expand_more,
                    size: 18,
                    color: p.dim,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Every open tab, full screen, in the strip's place.
class PhoneOpenTabs extends StatefulWidget {
  const PhoneOpenTabs({
    super.key,
    required this.count,
    required this.rows,
    required this.scroll,
    required this.scrollKey,
    required this.onDone,
    required this.onNew,
  });

  final int count;

  /// The list's rows, those matching the filter's text when it has any.
  final List<Widget> Function(String filter) rows;

  /// The strip's own, so a drag near an edge scrolls on.
  final ScrollController scroll;
  final Key scrollKey;
  final VoidCallback onDone;
  final VoidCallback onNew;

  @override
  State<PhoneOpenTabs> createState() => _PhoneOpenTabsState();
}

class _PhoneOpenTabsState extends State<PhoneOpenTabs> {
  final _filter = TextEditingController();

  @override
  void initState() {
    super.initState();
    _filter.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context).textTheme;
    final rows = widget.rows(_filter.text.trim().toLowerCase());
    return Scaffold(
      backgroundColor: p.sidebar,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'Open tabs',
                        style: theme.titleLarge!.copyWith(
                          color: p.text,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  TuiButton(
                    label: 'Done',
                    logName: 'Done',
                    variant: TuiButtonVariant.ghost,
                    onPressed: widget.onDone,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TuiInput(
                controller: _filter,
                leading: Icon(Icons.search, size: 16, color: p.dim),
                hint: 'Filter ${widget.count} tabs',
                textInputAction: TextInputAction.search,
              ),
              const SizedBox(height: 8),
              Expanded(
                child: SingleChildScrollView(
                  key: widget.scrollKey,
                  controller: widget.scroll,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: rows.isEmpty
                        ? [
                            Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text(
                                'No tab matches',
                                textAlign: TextAlign.center,
                                style: theme.bodySmall!.copyWith(color: p.dim),
                              ),
                            ),
                          ]
                        : rows,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TuiButton(
                label: 'New tab',
                logName: 'New tab',
                centered: true,
                onPressed: widget.onNew,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What the tag sheet answers beside a tag's id.
const newTagChoice = '';
const noTagChoice = '-';

/// The phone's "Add to tag": the tags with the tab's own checked, a new one,
/// and out of its tag. Null when dismissed.
Future<String?> showTagSheet(
  BuildContext context,
  List<TabTag> tags,
  String? current,
) => showTuiSheet<String>(
  context,
  builder: (sheet) {
    final p = TermulThemeData.of(sheet).palette;
    Widget option(String label, Widget leading, String value) => TuiSheetOption(
      label: label,
      leading: SizedBox(width: 16, child: Center(child: leading)),
      selected: value == current,
      meta: value == current ? 'Current' : null,
      minHeight: 48,
      onTap: () => Navigator.of(sheet).pop(value),
    );
    return Flexible(
      child: TuiSheet(
        title: 'Add to tag',
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
        child: Flexible(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final tag in tags)
                option(
                  tag.name,
                  Icon(Icons.circle, size: 12, color: tagColor(p, tag.color)),
                  tag.id,
                ),
              option(
                'New tag…',
                Icon(Icons.add, size: 16, color: p.muted),
                newTagChoice,
              ),
              if (current != null)
                option(
                  'Remove from tag',
                  Icon(Icons.close, size: 16, color: p.muted),
                  noTagChoice,
                ),
            ],
          ),
        ),
      ),
    );
  },
);
