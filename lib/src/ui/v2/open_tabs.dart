import 'dart:async';

import 'package:flutter/material.dart';

import '../../platform.dart';
import '../../session/session_manager.dart';
import '../../telemetry/app_log.dart';
import '../right_click.dart';
import '../tabs_shell.dart';
import '../termul/tui_menu.dart';
import 'home_mode.dart' show SidebarSection;
import 'sidebar_row.dart';

/// The sidebar as a window's list of tabs (Settings › Tabs, Vertical): every
/// open tab has one row there. A row that stands for a tab asks [row] for it;
/// [section] lists the rest, so it is built after the rows.
class SidebarTabs {
  SidebarTabs(this.sessions, this.controller) : all = shellTabs(sessions);

  final SessionManager sessions;
  final TabsShellController controller;
  final List<ShellTab> all;
  final _rowed = <String>{};

  /// The open tab [id], for the row that stands for it; null where no such
  /// tab is open.
  ShellTab? row(String? id) {
    final tab = all.where((tab) => tab.id == id).firstOrNull;
    if (tab != null) _rowed.add(tab.id);
    return tab;
  }

  /// The strip's own menu of [tab], and Close tab for a row that shows no ✕
  /// until pointed at.
  List<TuiMenuEntry<VoidCallback>> menu(ShellTab tab) {
    final items = controller.menuOf(tab.id);
    return tabMenuEntries([
      ...items,
      if (!items.any((item) => item.$1 == 'Close tab'))
        ('Close tab', () => controller.close(tab.id)),
    ]);
  }

  /// What the strip's chip ends in: ✕, and Reconnect where the connection is
  /// gone.
  Widget actions(ShellTab tab) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (tab.lost)
        SidebarAction(
          icon: Icons.refresh,
          tooltip: 'Reconnect ${tab.label}',
          logName: 'Reconnect tab',
          onPressed: () => controller.reconnect(tab.id),
        ),
      SidebarAction(
        icon: Icons.close,
        tooltip: 'Close ${tab.label}',
        logName: 'Close tab',
        onPressed: () => controller.close(tab.id),
      ),
    ],
  );

  /// The tabs with no row of their own; null where every one has one.
  Widget? section() {
    final rest = [
      for (final tab in all)
        if (!_rowed.contains(tab.id)) tab,
    ];
    return rest.isEmpty ? null : _OpenTabs(this, rest);
  }
}

/// Open: a row a tab, dragged to reorder.
class _OpenTabs extends StatefulWidget {
  const _OpenTabs(this.tabs, this.rest);

  final SidebarTabs tabs;
  final List<ShellTab> rest;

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
    final row = SidebarRow(
      label: tab.label,
      icon: tab.icon,
      logName: 'Open tab',
      selected: tab.active,
      onTap: tab.select,
      trailing: widget.tabs.actions(tab),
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
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SidebarSection('Open'),
      ReorderableListView.builder(
        shrinkWrap: true,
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
      ),
    ],
  );
}
