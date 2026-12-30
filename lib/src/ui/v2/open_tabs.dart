import 'dart:async';

import 'package:flutter/material.dart';

import '../../db/db_session.dart';
import '../../platform.dart';
import '../../session/session_manager.dart';
import '../../telemetry/app_log.dart';
import '../right_click.dart';
import '../tabs_shell.dart';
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

  /// The strip's own menu of [tab], and Close tab for a row that shows no ✕
  /// until pointed at. An agent's is Close view: its row closes the agent.
  List<TuiMenuEntry<VoidCallback>> menu(ShellTab tab) {
    final items = controller.menuOf(tab.id);
    final close = tab.agent == null ? 'Close tab' : 'Close view';
    return tabMenuEntries([
      ...items,
      if (!items.any((item) => item.$1 == close))
        (close, () => controller.close(tab.id)),
    ]);
  }

  /// What the strip's chip ends in: ✕, and Reconnect where the connection is
  /// gone. [close] stands in for the ✕ where the row ends more than the tab.
  Widget actions(ShellTab tab, {Widget? close}) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (tab.lost)
        SidebarAction(
          icon: Icons.refresh,
          tooltip: 'Reconnect ${tab.label}',
          logName: 'Reconnect tab',
          onPressed: () => controller.reconnect(tab.id),
        ),
      close ??
          SidebarAction(
            icon: Icons.close,
            tooltip: 'Close ${tab.label}',
            logName: 'Close tab',
            onPressed: () => controller.close(tab.id),
          ),
    ],
  );

  /// A row a tab of [some], dragged to reorder among them, [said] giving a
  /// tab's second line.
  Widget rows(
    List<ShellTab> some, {
    String? Function(ShellTab tab)? said,
    Color? colour,
  }) => _OpenTabs(this, some, said, colour);

  /// The row of a tab nothing else stands for.
  Widget tabRow(
    ShellTab tab, {
    String? said,
    Widget? trailing,
    Color? colour,
  }) => SidebarRow(
    label: (tab.hostId == machine ? tab.file : null) ?? tab.label,
    icon: tab.icon,
    colour: colour,
    neutral: true,
    logName: 'Open tab',
    selected: tab.active,
    onTap: tab.select,
    trailing: trailing,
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

  void _menu(ShellTab tab, Offset at) {
    final entries = tabMenuEntries(widget.tabs.controller.menuOf(tab.id));
    if (entries.isNotEmpty) unawaited(showActionsAt(context, at, entries));
  }

  Widget _row(int index) {
    final tab = widget.rest[index];
    final row = widget.tabs.tabRow(
      tab,
      said: widget.said?.call(tab),
      trailing: widget.tabs.actions(tab),
      colour: widget.colour,
    );
    final key = ValueKey('open:${tab.id}');
    if (isDesktop) {
      return ReorderableDragStartListener(
        key: key,
        index: index,
        child: GestureDetector(
          onSecondaryTapUp: (d) => _menu(tab, d.globalPosition),
          child: row,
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
  Widget build(BuildContext context) => ReorderableListView.builder(
    shrinkWrap: true,
    padding: EdgeInsets.zero,
    physics: const NeverScrollableScrollPhysics(),
    buildDefaultDragHandles: false,
    itemCount: widget.rest.length,
    itemBuilder: (context, index) => _row(index),
    onReorderStart: (index) => _lifted = index,
    onReorderEnd: (to) {
      final from = _lifted;
      if (isDesktop || from == null) return;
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
