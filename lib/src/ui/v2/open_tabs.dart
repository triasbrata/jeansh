import 'dart:async';

import 'package:flutter/material.dart';

import '../../db/db_session.dart';
import '../../platform.dart';
import '../../session/session_manager.dart';
import '../../telemetry/app_log.dart';
import '../pane_chrome.dart';
import '../right_click.dart';
import '../tabs_shell.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_menu.dart';
import 'home_mode.dart' show SidebarSection, SidebarStatus;
import 'home_store.dart';
import 'sidebar_row.dart';

/// The sidebar as a window's list of tabs (Settings › Tabs, Vertical): every
/// open tab has one row there. A row that stands for a tab asks [row] for it;
/// [section] lists the rest, so it is built after the rows.
class SidebarTabs {
  SidebarTabs(this.sessions, this.controller, {this.machine})
    : all = shellTabs(sessions);

  /// The host the sidebar is on, whose file rows leave its name out.
  final String? machine;

  final SessionManager sessions;
  final TabsShellController controller;
  final List<ShellTab> all;
  final _rowed = <String>{};

  /// The tabs no row stands for yet.
  List<ShellTab> get unclaimed => [
    for (final tab in all)
      if (!_rowed.contains(tab.id)) tab,
  ];

  /// The open tab [id], for the row that stands for it; null where no such
  /// tab is open.
  ShellTab? row(String? id) {
    final tab = all.where((tab) => tab.id == id).firstOrNull;
    if (tab != null) _rowed.add(tab.id);
    return tab;
  }

  /// The strip's own menu of [tab], with its Close: see [withClose].
  List<TuiMenuEntry<VoidCallback>> menu(ShellTab tab) =>
      tabMenuEntries(withClose(controller, tab, controller.menuOf(tab.id)));

  /// [items] of [tab]'s menu, and Close tab for a row that shows no ✕ until
  /// pointed at. An agent's is Close view: its row closes the agent.
  static List<(String, VoidCallback)> withClose(
    TabsShellController controller,
    ShellTab tab,
    List<(String, VoidCallback)> items,
  ) {
    final close = tab.agent == null ? 'Close tab' : 'Close view';
    return [
      ...items,
      if (!items.any((item) => item.$1 == close))
        (close, () => controller.close(tab.id)),
    ];
  }

  /// Reconnect where [tab]'s connection is gone, for its row's
  /// [SidebarRow.trailing]: news, which stays in sight.
  Widget? reconnect(ShellTab tab) => tab.lost
      ? SidebarAction(
          icon: Icons.refresh,
          tooltip: 'Reconnect ${tab.label}',
          logName: 'Reconnect tab',
          onPressed: () => controller.reconnect(tab.id),
        )
      : null;

  /// The ✕ of [tab]'s row, for its [SidebarRow.close].
  Widget close(ShellTab tab) => SidebarAction.close(
    tooltip: 'Close ${tab.label}',
    logName: 'Close tab',
    onPressed: () => controller.close(tab.id),
  );

  /// A row a tab of [some], dragged to reorder among them, [said] giving a
  /// tab's second line.
  Widget rows(
    List<ShellTab> some, {
    String? Function(ShellTab tab)? said,
    Color? colour,
  }) => _OpenTabs(this, some, said, colour);

  /// The row of a tab nothing else stands for.
  Widget tabRow(ShellTab tab, {String? said, Color? colour}) => SidebarRow(
    label: (tab.hostId == machine ? tab.file : null) ?? tab.label,
    icon: tab.icon,
    colour: colour,
    neutral: true,
    logName: 'Open tab',
    selected: tab.active,
    onTap: tab.select,
    trailing: reconnect(tab),
    close: close(tab),
    subtitle: said == null ? null : SidebarStatus(said),
  );

  /// Open: the tabs with no row of their own; null where every one has one.
  Widget? section() {
    final rest = unclaimed;
    return rest.isEmpty
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [const SidebarSection('Open'), rows(rest)],
          );
  }
}

/// A row a tab, dragged to reorder.
class _OpenTabs extends StatefulWidget {
  const _OpenTabs(this.tabs, this.rest, this.said, this.colour);

  final SidebarTabs tabs;
  final List<ShellTab> rest;
  final String? Function(ShellTab tab)? said;

  /// The project's colour these rows wear.
  final Color? colour;

  @override
  State<_OpenTabs> createState() => _OpenTabsState();
}

class _OpenTabsState extends State<_OpenTabs> {
  int? _lifted;
  Offset _at = Offset.zero;

  // Desktop drag state: reorder vertically inside the list, or drag out onto
  // a pane to split it.
  final _rowKeys = <String, GlobalKey>{};
  final _outside = ValueNotifier(false);
  int? _pointer;
  Offset? _downAt;
  int? _draggingIndex;
  int? _dropAt;

  @override
  void dispose() {
    _outside.dispose();
    super.dispose();
  }

  /// True while the pointer is within the sidebar list's horizontal band.
  /// Vertical overshoot above the first row or below the last stays a reorder
  /// rather than canceling it or popping out the split-drag chip.
  bool _insideList(Offset global) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached) return true;
    final local = box.globalToLocal(global);
    return local.dx >= 0 && local.dx <= box.size.width;
  }

  void _onSplitDragUpdate(DragUpdateDetails details) {
    final outside = !_insideList(details.globalPosition);
    if (_outside.value != outside) {
      _outside.value = outside;
      if (outside && _dropAt != null) setState(() => _dropAt = null);
    }
  }

  void _onSplitDragEnd([DraggableDetails? _]) {
    _outside.value = false;
  }

  void _rowDown(int index, PointerDownEvent event) {
    if (event.buttons != 1) return;
    _pointer = event.pointer;
    _downAt = event.position;
    _draggingIndex = null;
    _dropAt = null;
    _lifted = index;
    _outside.value = false;
  }

  void _rowMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    if (_draggingIndex == null) {
      if ((event.position - _downAt!).distance <= 8) return;
      setState(() => _draggingIndex = _lifted);
    }
    final outside = !_insideList(event.position);
    if (_outside.value != outside) _outside.value = outside;
    if (outside) {
      if (_dropAt != null) setState(() => _dropAt = null);
      return;
    }
    int? drop;
    for (final (i, tab) in widget.rest.indexed) {
      final box = _rowKeys[tab.id]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached) continue;
      final mid = box.localToGlobal(Offset.zero).dy + box.size.height / 2;
      if (event.position.dy < mid) {
        drop = i;
        break;
      }
    }
    drop ??= widget.rest.length;
    if (drop != _dropAt) setState(() => _dropAt = drop);
  }

  void _rowUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    final from = _draggingIndex;
    final to = _dropAt;
    final outside = _outside.value || !_insideList(event.position);
    _pointer = null;
    _downAt = null;
    _lifted = null;
    _outside.value = false;
    if (from == null) return;
    setState(() {
      _draggingIndex = null;
      _dropAt = null;
    });
    if (event is PointerCancelEvent || outside || to == null) return;
    if (to == from || to == from + 1) return;
    final ids = [for (final tab in widget.rest) tab.id];
    final target = to > from ? to - 1 : to;
    ids.insert(target, ids.removeAt(from));
    appLog.add('action tab reorder');
    reorderShellTabs(widget.tabs.sessions, ids);
  }

  void _menu(ShellTab tab, Offset at) {
    // A finger's row keeps its ✕, so its menu is the chip's own.
    final entries = isDesktop
        ? widget.tabs.menu(tab)
        : tabMenuEntries(widget.tabs.controller.menuOf(tab.id));
    if (entries.isNotEmpty) unawaited(showActionsAt(context, at, entries));
  }

  Widget _row(int index) {
    final tab = widget.rest[index];
    final row = widget.tabs.tabRow(
      tab,
      said: widget.said?.call(tab),
      colour: widget.colour,
    );
    final key = ValueKey('open:${tab.id}');
    if (isDesktop) {
      final p = TermulThemeData.of(context).palette;
      final before = _draggingIndex != null && _dropAt == index;
      final after =
          _draggingIndex != null &&
          _dropAt == widget.rest.length &&
          index == widget.rest.length - 1;
      final label =
          (tab.hostId == widget.tabs.machine ? tab.file : null) ?? tab.label;
      return Listener(
        key: key,
        onPointerDown: (e) => _rowDown(index, e),
        onPointerMove: _rowMove,
        onPointerUp: _rowUp,
        onPointerCancel: _rowUp,
        child: KeyedSubtree(
          key: _rowKeys.putIfAbsent(tab.id, GlobalKey.new),
          child: Opacity(
            opacity: _draggingIndex == index ? 0.4 : 1,
            child: Stack(
              children: [
                TabSplitDraggable(
                  data: TabSplitDrag(
                    scope: widget.tabs.controller,
                    id: tab.id,
                    label: label,
                    icon: tab.icon,
                    colour: widget.colour,
                  ),
                  showChip: _outside,
                  onDragUpdate: _onSplitDragUpdate,
                  onDragEnd: _onSplitDragEnd,
                  onDraggableCanceled: (_, _) => _onSplitDragEnd(),
                  child: GestureDetector(
                    onSecondaryTapUp: (d) => _menu(tab, d.globalPosition),
                    child: row,
                  ),
                ),
                if (before)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: ColoredBox(
                        color: p.accent,
                        child: const SizedBox(height: 2),
                      ),
                    ),
                  ),
                if (after)
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: ColoredBox(
                        color: p.accent,
                        child: const SizedBox(height: 2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    // A finger: a long press lifts the row, which opens its menu when let go
    // where it was, as a chip on the strip does.
    return ReorderableDelayedDragStartListener(
      key: key,
      index: index,
      child: Listener(
        onPointerDown: (event) => _at = event.position,
        child: row,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ids = {for (final tab in widget.rest) tab.id};
    _rowKeys.removeWhere((id, _) => !ids.contains(id));
    if (isDesktop) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (var i = 0; i < widget.rest.length; i++) _row(i)],
      );
    }
    return ReorderableListView.builder(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: widget.rest.length,
      itemBuilder: (context, index) => _row(index),
      onReorderStart: (index) => _lifted = index,
      onReorderEnd: (to) {
        final from = _lifted;
        if (from == null) return;
        if (to == from || to == from + 1) _menu(widget.rest[from], _at);
      },
      onReorderItem: (from, to) {
        final ids = [for (final tab in widget.rest) tab.id];
        ids.insert(to, ids.removeAt(from));
        appLog.add('action tab reorder');
        reorderShellTabs(widget.tabs.sessions, ids);
      },
    );
  }
}

/// The project of [store]'s workspace that [tab] is of; null where of none.
String? projectOfTab(HomeStore store, ShellTab tab) {
  final hostId = tab.hostId;
  return hostId == null
      ? null
      : store.listedProject(
          hostId,
          store.placeOfTab(
            hostId,
            agent: tab.agent,
            folder: tab.folder,
            tmux: tab.tmux,
          ),
        );
}

/// The colour [tab]'s icon wears: its project's, on whichever machine it is;
/// null where it is of none.
Color? colourOfTab(HomeStore store, ShellTab tab) {
  final hostId = tab.hostId;
  return hostId == null
      ? null
      : store.colourAt(
          hostId,
          store.placeOfTab(
            hostId,
            agent: tab.agent,
            folder: tab.folder,
            tmux: tab.tmux,
          ),
        );
}

/// The project of [store]'s workspace that [db] is of: a SQLite file in its
/// folder. A server's database is of none.
String? projectOfDatabase(HomeStore store, DbConnection db) =>
    db.kind != DbKind.sqlite || db.direct
    ? null
    : store.listedProject(
        db.hostId,
        store.placeOfTab(db.hostId, folder: db.database),
      );
