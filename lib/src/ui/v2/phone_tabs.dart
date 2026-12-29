import 'dart:async';

import 'package:flutter/material.dart';

import '../../chat/claude_chat.dart' show ChatProgress;
import '../right_click.dart';
import '../tab_tags.dart';
import '../termul/tui_on_colour.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_input.dart';
import '../termul/tui_sheet.dart';

/// What a tab's dot says: its agent is working or asks for the user, or its
/// connection is gone.
enum TabState { none, working, disconnected, needsYou }

/// The most pressing of [states], for a folded tag.
TabState pressing(Iterable<TabState> states) =>
    states.fold(TabState.none, (a, b) => b.index > a.index ? b : a);

Color? _dotColor(TermulPalette p, TabState state) => switch (state) {
  TabState.none => null,
  TabState.working => p.green,
  TabState.disconnected => p.red,
  TabState.needsYou => p.yellow,
};

/// A state's dot, named by it.
Widget _dot(TermulPalette p, TabState state) => Container(
  key: ValueKey('phone-dot-${state.name}'),
  width: 8,
  height: 8,
  decoration: BoxDecoration(color: _dotColor(p, state), shape: BoxShape.circle),
);

/// [tab]'s icon with its state's dot on the corner.
Widget _tabIcon(
  BuildContext context,
  PhoneTab tab,
  TabState state,
  double size,
) {
  final p = TermulThemeData.of(context).palette;
  final tint = switch (tab.colour) {
    // The bar's and the list's fill, near enough for both.
    final picked? => tuiProjectInk(context, picked, on: p.surface),
    null => tab.connected && !tab.neutral ? p.accent : p.muted,
  };
  return SizedBox.square(
    dimension: size + 6,
    child: Stack(
      children: [
        Center(
          child: switch (tab.mark) {
            null => Icon(tab.icon, size: size, color: tint),
            final mark when tab.colour == null && !tab.neutral => mark,
            final mark => IconTheme.merge(
              data: IconThemeData(color: tint),
              child: mark,
            ),
          },
        ),
        if (state != TabState.none)
          Positioned(top: 0, right: 0, child: _dot(p, state)),
      ],
    ),
  );
}

/// How many tabs are open, in the bar and in the mode headers: a square, with
/// a yellow dot when an agent in another tab asks for the user.
class TabCount extends StatelessWidget {
  const TabCount({super.key, required this.count, this.needsYou = false});

  final int count;
  final bool needsYou;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          constraints: const BoxConstraints(minWidth: 24),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          decoration: BoxDecoration(
            border: Border.all(color: p.muted, width: 1.5),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            '$count',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium!
                .copyWith(color: p.text, fontSize: 12),
          ),
        ),
        if (needsYou)
          Positioned(top: -4, right: -4, child: _dot(p, TabState.needsYou)),
      ],
    );
  }
}

/// One entry of a phone's tabs: a tab, or a split's tabs as one.
class PhoneTab {
  const PhoneTab({
    required this.icon,
    this.mark,
    this.colour,
    this.neutral = false,
    required this.name,
    this.closeLabel,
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

  /// The project's colour the icon wears, as picked.
  final Color? colour;

  /// Whether a tab of no project is neutral, whatever its state.
  final bool neutral;

  /// The tab's title, asked again when [changes] says so: a chat takes the
  /// name of the session it watches.
  final String Function() name;
  String get title => name();

  /// What the ✕ is called, where 'Close' and the title is not enough.
  final String Function()? closeLabel;
  String get closeName => closeLabel?.call() ?? 'Close $title';

  /// The line under the title, and what its dot says. Asked again when
  /// [changes] says so.
  final (String, TabState) Function() about;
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

/// The line under a chat tab's name, and its dot.
(String, TabState) chatAbout(String where, ChatProgress? progress) =>
    switch (progress) {
      null => ('$where · Agent', TabState.none),
      ChatProgress(waitingFor: null) => ('Agent · working', TabState.working),
      _ => ('Agent · needs you', TabState.needsYou),
    };

/// The bar under a tab: back to the modes, the tab itself, how many are open
/// and a new one. A swipe along it goes to the neighbouring tab.
class PhoneTabBar extends StatefulWidget {
  const PhoneTabBar({
    super.key,
    required this.tab,
    required this.count,
    this.needsYou,
    this.changes,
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

  /// Whether an agent in another tab asks for the user, asked again, as the
  /// tab's own name and dot are, when [changes] says so.
  final bool Function()? needsYou;
  final Listenable? changes;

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
    Widget pill() => HeldMenu(
      menu: tab.menu,
      title: tab.title,
      onClose: tab.onClose,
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
                  _tabIcon(context, tab, tab.about().$2, 16),
                  const SizedBox(width: 6),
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
                      tab.closeName,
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
                    Expanded(
                      child: ListenableBuilder(
                        listenable:
                            widget.changes ?? const AlwaysStoppedAnimation(0),
                        builder: (context, _) => pill(),
                      ),
                    ),
                    ListenableBuilder(
                      listenable:
                          widget.changes ?? const AlwaysStoppedAnimation(0),
                      builder: (context, _) {
                        final needs = widget.needsYou?.call() ?? false;
                        return button(
                          'Open tabs, ${widget.count}'
                          '${needs ? ', one needs you' : ''}',
                          widget.onCount,
                          TabCount(count: widget.count, needsYou: needs),
                        );
                      },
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
  const HeldMenu({
    super.key,
    required this.menu,
    this.title,
    this.onClose,
    required this.child,
  });

  final List<(String, VoidCallback)> menu;

  /// A tab's name and ✕: its menu is then the tab sheet. A tag's line has
  /// neither, and opens a popup.
  final String? title;
  final VoidCallback? onClose;
  final Widget child;

  @override
  State<HeldMenu> createState() => _HeldMenuState();
}

class _HeldMenuState extends State<HeldMenu> {
  Offset? _pressed;

  void _open([Offset? at]) {
    if (widget.title case final title?) {
      showTabSheet(context, title, phoneMenu(widget.menu, widget.onClose!));
      return;
    }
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
  const PhoneTabRow({super.key, required this.tab, this.splitting = false});

  final PhoneTab tab;

  /// A tab is held over its middle: letting go splits the two.
  final bool splitting;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context).textTheme;
    final tag = tab.tag;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: HeldMenu(
        menu: tab.menu,
        title: tab.title,
        onClose: tab.onClose,
        child: Material(
          color: tab.selected ? p.selection : p.surface,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: splitting
                  ? Border.all(color: p.accent, width: 2)
                  : tag == null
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
                        child: ListenableBuilder(
                          listenable:
                              tab.changes ?? const AlwaysStoppedAnimation(0),
                          builder: (context, _) {
                            final (line, state) = tab.about();
                            return Row(
                              children: [
                                _tabIcon(context, tab, state, 18),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
                                      Text(
                                        splitting ? 'Drop to split' : line,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.bodySmall!.copyWith(
                                          color: splitting
                                              ? p.accent
                                              : state == TabState.needsYou
                                              ? p.yellow
                                              : p.dim,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: tab.closeName,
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
    this.state = TabState.none,
    this.dropInto = false,
  });

  final TabTag tag;

  /// How many tabs a folded tag holds.
  final int count;

  /// The most pressing of a folded tag's tabs, which it hides.
  final TabState state;

  /// A tab is held over this line: letting go puts it in the tag.
  final bool dropInto;
  final VoidCallback onTap;
  final List<(String, VoidCallback)> menu;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context).textTheme;
    final folded = '$count ${count == 1 ? 'tab' : 'tabs'}';
    return HeldMenu(
      menu: menu,
      // No node of its own: it is the one the held press is on, so a screen
      // reader can hold it for the tag's menu.
      child: Semantics(
        button: true,
        label: 'Tag ${tag.name}, ${tag.collapsed ? 'folded, $folded' : 'open'}',
        excludeSemantics: true,
        onTap: onTap,
        child: InkWell(
          onTap: onTap,
          child: Container(
            height: 36,
            decoration: dropInto
                ? BoxDecoration(
                    border: Border.all(color: p.accent, width: 2),
                    borderRadius: BorderRadius.circular(8),
                  )
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                children: [
                  Icon(Icons.circle, size: 10, color: tagColor(p, tag.color)),
                  const SizedBox(width: 8),
                  Flexible(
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
                  if (tag.collapsed && state != TabState.none) ...[
                    const SizedBox(width: 6),
                    _dot(p, state),
                  ],
                  const Spacer(),
                  if (dropInto)
                    Text(
                      'Drop to add',
                      style: theme.bodySmall!.copyWith(color: p.accent),
                    )
                  else if (tag.collapsed)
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
                    variant: TuiButtonVariant.secondary,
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

/// A tab's menu as S8 draws it: the design's entries first, in its words and
/// order, then whatever else v1 offers for the tab, and Close tab last.
List<(String, VoidCallback)> phoneMenu(
  List<(String, VoidCallback)> menu,
  VoidCallback close,
) {
  const words = {
    'Group with…': 'Split with…',
    'Attach to a session…': 'Attach tmux session…',
    'Detach': 'Detach · keep running',
  };
  const first = [
    'Rename tab…',
    'Duplicate session',
    'Add to tag…',
    'Split with…',
    'Attach tmux session…',
    'Pane record',
    'Detach · keep running',
  ];
  var closeTab = close;
  final rest = <(String, VoidCallback)>[];
  for (final (label, run) in menu) {
    switch (label) {
      // Detach by another name, and in the tag sheet.
      case 'Close and keep running' || 'Remove from tag':
        break;
      case 'Close tab':
        closeTab = run;
      default:
        rest.add((words[label] ?? label, run));
    }
  }
  return [
    for (final name in first)
      for (final entry in rest)
        if (entry.$1 == name) entry,
    for (final entry in rest)
      if (!first.contains(entry.$1)) entry,
    ('Close tab', closeTab),
  ];
}

IconData _menuIcon(String label) => switch (label) {
  'Rename tab…' => Icons.edit_outlined,
  'Duplicate session' => Icons.add,
  'Add to tag…' => Icons.layers_outlined,
  'Split with…' || 'Split right' || 'Split down' => Icons.splitscreen_outlined,
  'Attach tmux session…' || 'Detach · keep running' => Icons.dns_outlined,
  'Pane record' => Icons.description_outlined,
  'Close tab' || 'Close pane' => Icons.close,
  _ => Icons.chevron_right,
};

/// The tab's menu, up from the bottom.
Future<void> showTabSheet(
  BuildContext context,
  String title,
  List<(String, VoidCallback)> menu, {
  bool icons = true,
}) async {
  final run = await showTuiSheet<VoidCallback>(
    context,
    builder: (sheet) {
      final p = TermulThemeData.of(sheet).palette;
      return Flexible(
        child: TuiSheet(
          title: title,
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
          child: Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final (label, run) in menu)
                  TuiSheetOption(
                    label: label,
                    leading: icons
                        ? Icon(
                            _menuIcon(label),
                            color: label == 'Close tab' ? p.red : p.muted,
                          )
                        : null,
                    enabled: !identical(run, disabledAction),
                    onTap: () => Navigator.of(sheet).pop(run),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
  run?.call();
}

/// What the tag sheet answers beside a tag's id.
const newTagChoice = '';
const noTagChoice = '-';
const editTagChoice = '~';

/// The phone's "Add to tag": the tags with the tab's own checked, a new one,
/// out of its tag, and its tag's name and colour. Null when dismissed.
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
      leading: leading,
      selected: value == current,
      meta: value == current ? 'Current' : null,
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
              option('New tag…', Icon(Icons.add, color: p.muted), newTagChoice),
              if (current != null) ...[
                option(
                  'Remove from tag',
                  Icon(Icons.close, color: p.muted),
                  noTagChoice,
                ),
                option(
                  'Rename or recolour '
                  '${tags.firstWhere((tag) => tag.id == current).name}…',
                  Icon(Icons.settings_outlined, color: p.muted),
                  editTagChoice,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  },
);
