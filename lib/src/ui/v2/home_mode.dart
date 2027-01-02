import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../agent/agent_focus.dart';
import '../../agent/agent_terminals.dart';
import '../../agent/workspace.dart';
import '../../app_name.dart';
import '../../models/host_profile.dart';
import '../../platform.dart';
import '../../session/local_transport.dart' show localHostId;
import '../../session/secret_ask.dart';
import '../../session/session_manager.dart';
import '../agent/close_agent.dart' show closingAgents, isClosingAgent;
import '../pane_chrome.dart';
import '../right_click.dart';
import '../tabs_shell.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_chrome.dart';
import '../termul/tui_dialog.dart';
import '../termul/tui_menu.dart';
import '../termul/tui_on_colour.dart';
import '../termul/tui_row_close.dart';
import '../toast.dart';
import 'database_body.dart';
import 'followed_shell.dart';
import 'menu_sheet.dart';
import 'home_store.dart';
import 'no_workspace.dart';
import 'open_tabs.dart';
import 'phone_tabs.dart' show showTabSheet;
import 'project_colour_panel.dart';
import 'shell_scope.dart';
import 'sidebar_row.dart';

/// The sidebar on a machine: the workspace picked, its projects with All
/// projects first, New Tab, and then one list of tabs, a project's or every
/// project's, those of no project at its end. A tab's row opens its menu. A
/// phone's Home is the same, with a row for the Home page.
class HomeMode extends StatelessWidget {
  const HomeMode({
    super.key,
    required this.sessions,
    required this.tabs,
    required this.store,
    required this.noHosts,
    required this.onAddHost,
    required this.onOpenAgent,
    this.onOpenTerminal,
    this.onNewTab,
    this.onNewTerminal,
    this.onOpenSession,
    this.onAgentWindow,
    this.phone = false,
    this.listsTabs = false,
    this.databases,
  });

  /// On a phone, whose Home lists the Home page too, and every open tab,
  /// having no strip to reach them by.
  final bool phone;

  /// The sidebar's rows are the window's tabs, the strip showing none.
  final bool listsTabs;

  /// The open databases' rows, and the pick of one more; null leaves both
  /// out.
  final DatabaseModeBody? databases;

  final SessionManager sessions;
  final TabsShellController tabs;
  final HomeStore store;

  /// The profile showing has no host saved.
  final bool noHosts;
  final VoidCallback onAddHost;

  /// Shows an agent or a terminal of [host] in its Agent mode window.
  final void Function(HostProfile host, AgentFocus focus) onOpenAgent;

  /// A plain shell on the host; null leaves "SSH terminal" out.
  final void Function(String hostId)? onOpenTerminal;

  /// The launcher, as New Tab opens it; null and it opens its menu.
  final void Function(HostProfile host)? onNewTab;

  /// A new terminal of no project.
  final void Function(HostProfile host)? onNewTerminal;

  /// A tab on the host's tmux session of that name, a terminal of no project.
  final void Function(HostProfile host, String session)? onOpenSession;

  /// An agent with no tab, opened in a window of its own; null where there can
  /// be no second window.
  final void Function(HostProfile host, AgentFocus focus)? onAgentWindow;

  /// Marks the top and bottom overflow edge dividers of the scrollable tabs
  /// list, for tests.
  static const tabsTopDividerKey = ValueKey('sidebar-tabs-more-above');
  static const tabsBottomDividerKey = ValueKey('sidebar-tabs-more-below');

  @override
  Widget build(BuildContext context) {
    final host = noHosts ? null : store.host;
    final list = listsTabs || phone
        ? SidebarTabs(sessions, tabs, machine: host?.id)
        : null;
    final all = list?.all ?? shellTabs(sessions);
    if (host == null) {
      return ListView(
        padding: const EdgeInsets.only(top: 8),
        // Every row built: the strip's name scrolls to the tab's own.
        scrollCacheExtent: _everyRow,
        children: [
          if (noHosts) ...[
            const SidebarRow(
              label: 'No workspace',
              icon: Icons.layers_outlined,
              bold: true,
            ),
            NoWorkspace(store: store, onAddHost: onAddHost, inList: true),
          ],
          if (phone)
            SidebarRow(
              label: 'Home',
              icon: Icons.home_outlined,
              logName: 'Home',
              selected: all.every((tab) => !tab.active),
              onTap: () => sessions.select(null),
            ),
          ..._tabList(context, host, list, all),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxProjectsHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight * 0.4
            : double.infinity;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 8),
            HostHeader(
              store: store,
              extra: (context) => _hostEntries(context, host),
            ),
            if (phone)
              SidebarRow(
                label: 'Home',
                icon: Icons.home_outlined,
                logName: 'Home',
                selected: all.every((tab) => !tab.active),
                onTap: () => sessions.select(null),
              ),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxProjectsHeight),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _projects(context, host),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: _TabsScrollView(
                children: [
                  _newTab(context, host),
                  ..._tabList(context, host, list, all),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  static const _everyRow = ScrollCacheExtent.pixels(10000);

  /// The one list: each project shown in turn, its agents, terminals,
  /// databases and other tabs, then what is of no project. A project's rows
  /// are built first, as they say which tabs they stand for.
  List<Widget> _tabList(
    BuildContext context,
    HostProfile? host,
    SidebarTabs? list,
    List<ShellTab> all,
  ) {
    final p = TermulThemeData.of(context).palette;
    final ws = host == null ? null : store.workspace;
    final shown = ws == null ? const <AgentProject>[] : store.shownProjects;
    final every = ws != null && store.allProjects;
    final away = !store.connected;
    // The sidebar host's shells; another host's are tabs like the rest.
    final shells = [
      for (final tab in all)
        if (tab.terminal && tab.hostId == host?.id)
          for (final session in sessions.sessions)
            if (tab.id == '${TabKind.terminal.name}:${session.id}:')
              (tab, session),
    ];
    // The shells a terminal's row stands for.
    final stood = <String>{};
    // The agents and terminals as listed, each with what a tap on it does:
    // where a closed one on show goes next.
    final order = <(String, VoidCallback)>[];
    Color? colourFor(String? project) => project == null
        ? null
        : store.projectColourOf(host!.id, ws!, project)?.picked;
    List<Widget> databaseRows(String? project, String? named) =>
        databases?.openRows(
          context,
          list,
          touch: phone,
          colour: colourFor(project),
          where: (db) => projectOfDatabase(store, db) == project,
          of: named == null ? null : (_) => named,
        ) ??
        const [];
    // By project, then those of none under null.
    final own = <String?, List<Widget>>{
      for (final project in shown)
        project.id: [
          if (!away) ...[
            for (final tab in project.tabs)
              _agent(context, host!, ws!, project, tab, list, every, order),
            // Once, where all of them are listed.
            if (!store.tmux && project == shown.last)
              _Line('Terminals are in the agent window', color: p.dim),
            for (final terminal in store.terminalsOf(project))
              _terminal(
                context,
                host!,
                ws!,
                project,
                terminal,
                shells: shells,
                list: list,
                every: every,
                stood: stood,
                order: order,
              ),
          ],
        ],
      null: [
        if (!away && ws != null)
          for (final terminal in store.looseTerminals)
            _terminal(
              context,
              host!,
              ws,
              null,
              terminal,
              shells: shells,
              list: list,
              every: every,
              stood: stood,
              order: order,
            ),
      ],
    };
    final connections = {
      for (final id in own.keys)
        id: databaseRows(
          id,
          every ? shown.where((p) => p.id == id).firstOrNull?.name : null,
        ),
    };

    // The tabs with no row yet: with its project, or at the end where it is
    // of none. Another project's, with one picked, waits for its own.
    final rest = list == null
        ? [
            for (final (tab, _) in shells)
              if (!stood.contains(tab.id)) tab,
          ]
        : list.unclaimed;
    final groups = <List<Widget>>[];
    for (final id in own.keys) {
      final project = shown.where((p) => p.id == id).firstOrNull;
      final mine = [
        for (final tab in rest)
          if (projectOfTab(store, tab) == id) tab,
      ];
      final others = [
        for (final tab in mine)
          if (!shells.any((s) => s.$1.id == tab.id)) tab,
      ];
      String? said(ShellTab tab) {
        final what = tab.what;
        if (!every || what == null) return null;
        if (project != null) return '$what · ${project.name}';
        return what == 'File' || what == 'Diff'
            ? '$what · outside projects'
            : null;
      }

      final focused = all.where((tab) => tab.active).firstOrNull?.id;
      final shellRows = [
        for (final (tab, session) in shells)
          if (mine.contains(tab))
            _held(
              context,
              tab,
              _dragToSplit(
                tab,
                _ShellRow(
                  key: ValueKey(tab.id),
                  tab: tab,
                  shell: session,
                  open: list,
                  said: project == null ? null : said(tab),
                  colour: colourFor(id),
                  onClose: () => tabs.close(tab.id),
                  // Every pane drawn, not the focused one alone.
                  onScreen: () =>
                      tab.active ||
                      (focused != null && tabs.beside(tab.id, focused)),
                ),
                colour: colourFor(id),
              ),
            ),
      ];
      groups.add([
        ...own[id]!,
        ...shellRows,
        ...connections[id]!,
        // A phone's row opens its tab's sheet; elsewhere they drag.
        if (others.isNotEmpty && phone)
          for (final tab in others)
            _held(
              context,
              tab,
              list!.tabRow(tab, said: said(tab), colour: colourFor(id)),
            )
        else if (others.isNotEmpty)
          list!.rows(others, said: said, colour: colourFor(id)),
      ]);
    }

    // The faded rows of a host away; why is said once, and not faded.
    final why = _Line(
      'Not available while ${host?.displayName} is disconnected',
      color: p.dim,
    );
    final filled = [
      for (final rows in groups)
        if (rows.isNotEmpty) rows,
    ];
    return [
      if (away && shown.isNotEmpty) why,
      for (final (i, rows) in filled.indexed) ...[
        if (i > 0) const SizedBox(height: 6),
        ...rows,
      ],
    ];
  }

  /// The row under the projects that starts something: a click opens the
  /// launcher, its chevron the menu. With no project the launcher has nothing
  /// to offer, and the row opens the menu.
  Widget _newTab(BuildContext context, HostProfile host) => Builder(
    builder: (row) {
      void menu() => unawaited(_newTabMenu(context, row, host));
      final launch = store.projects.isEmpty ? null : onNewTab;
      return SidebarRow(
        label: 'New Tab',
        icon: Icons.add,
        touch: phone,
        trailing: SidebarAction(
          icon: Icons.expand_more,
          tooltip: 'New tab menu',
          logName: 'New tab menu',
          touch: phone,
          onPressed: menu,
        ),
        logName: 'New tab',
        onTap: launch == null ? menu : () => launch(host),
      );
    },
  );

  Future<void> _newTabMenu(
    BuildContext context,
    BuildContext row,
    HostProfile host,
  ) {
    final ws = store.workspace;
    final project = store.project;
    final box = row.findRenderObject()! as RenderBox;
    final database = databases;
    return showModeActions(row, box.localToGlobal(Offset(0, box.size.height)), [
      TuiMenuItem(
        value: () {
          if (ws == null) {
            unawaited(createWorkspaceFor(context, store));
          } else if (project == null) {
            unawaited(store.addProject(context));
          } else {
            store.showProject(project.id);
            onOpenAgent(
              host,
              AgentFocus(workspace: ws.id, project: project.id, newAgent: true),
            );
          }
        },
        label: 'Agent',
        leading: const Icon(Icons.auto_awesome, size: 14),
        shortcut: !isDesktop
            ? null
            : defaultTargetPlatform == TargetPlatform.macOS
            ? '⌘T'
            : 'Ctrl+T',
        logName: 'New agent',
      ),
      _action('Terminal', Icons.terminal, () {
        // With no workspace there is the host's plain shell.
        ws == null ? onOpenTerminal?.call(host.id) : onNewTerminal?.call(host);
      }, logName: 'New terminal'),
      if (database != null)
        _action(
          'Database',
          Icons.storage_outlined,
          () => unawaited(database.pickDatabase(row, sheet: phone)),
          logName: 'Open database',
        ),
    ], sheet: phone);
  }

  /// [row] with its tab's menu: the strip's own at the pointer, or on a
  /// phone a sheet named for the tab, without what a phone has no panes or
  /// windows for.
  Widget _dragToSplit(
    ShellTab tab,
    Widget child, {
    String? label,
    Color? colour,
  }) {
    if (phone) return child;
    return TabSplitDraggable(
      data: TabSplitDrag(
        scope: tabs,
        id: tab.id,
        label: label ?? tab.label,
        icon: tab.icon,
        colour: colour,
      ),
      child: child,
    );
  }

  Widget _held(BuildContext context, ShellTab tab, Widget row) {
    final phone = !isDesktop && ShellScope.phone(context);
    void open(Offset at) {
      var menu = _tabMenu(context, tab);
      if (!phone) {
        // A desktop's row shows its ✕ only when pointed at.
        if (isDesktop) menu = SidebarTabs.withClose(tabs, tab, menu);
        unawaited(showActionsAt(context, at, tabMenuEntries(menu)));
        return;
      }
      unawaited(showTabSheet(context, tab.label, menu, icons: false));
    }

    return GestureDetector(
      key: ValueKey('held:${tab.id}'),
      onSecondaryTapUp: phone ? null : (d) => open(d.globalPosition),
      onLongPressStart: (d) => open(d.globalPosition),
      child: row,
    );
  }

  /// [tab]'s own menu, without what a phone has no panes or windows for.
  List<(String, VoidCallback)> _tabMenu(BuildContext context, ShellTab tab) {
    final menu = tabs.menuOf(tab.id);
    if (isDesktop || !ShellScope.phone(context)) return menu;
    return [
      for (final entry in menu)
        if (entry.$1 != 'Close pane' && !entry.$1.startsWith('Move ')) entry,
    ];
  }

  /// [host]'s agent window, asked to do what a menu here says, after which
  /// the list is read again.
  void _ask(
    HostProfile host,
    Workspace ws,
    AgentMenuAction action, {
    AgentProject? project,
    AgentTab? tab,
  }) => _askWindow(
    store,
    onOpenAgent,
    host,
    ws,
    action,
    project: project,
    tab: tab,
  );

  /// What a phone's switcher offers of the workspace and its host.
  List<TuiMenuEntry<VoidCallback>> _hostEntries(
    BuildContext context,
    HostProfile host,
  ) {
    final ws = store.workspace;
    final workspace = [
      if (ws != null) ...workspaceActions(store, onOpenAgent, host, ws),
    ];
    return [
      // Delete stays last, under the host's own.
      ...workspace.take(ws == null ? 0 : workspace.length - 1),
      ...machineActions(context, host, onOpenTerminal),
      if (workspace.isNotEmpty) workspace.last,
    ];
  }

  /// The projects, All projects first; or, with no workspace to show, the
  /// way to make one.
  List<Widget> _projects(BuildContext context, HostProfile host) {
    final ws = store.workspace;
    if (ws == null) {
      return phone
          ? [NoWorkspace(store: store, inList: true)]
          : _noProjects(
              context,
              () => unawaited(createWorkspaceFor(context, store)),
            );
    }
    final every = store.allProjects;
    final current = store.picked?.id;
    Widget dim(Widget child) =>
        store.connected ? child : Opacity(opacity: 0.45, child: child);
    return [
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!phone && store.projects.isEmpty)
            ..._noProjects(context, () => unawaited(store.addProject(context)))
          else
            SidebarSection(
              'Projects',
              add: 'New project',
              onAdd: () => unawaited(store.addProject(context)),
            ),
          if (store.offersAll)
            SidebarRow(
              label: 'All projects',
              icon: Icons.layers_outlined,
              touch: phone,
              bold: every,
              selected: !phone && every,
              logName: 'All projects',
              onTap: store.pickAllProjects,
            ),
          for (final project in store.projects)
            Builder(
              builder: (row) =>
                  _project(row, host, ws, project, project.id == current),
            ),
          if (store.archived.isNotEmpty) _archived(context),
        ].map(dim).toList(),
      ),
    ];
  }

  /// A machine with no project: the folder to open is what there is to do.
  List<Widget> _noProjects(BuildContext context, VoidCallback open) => [
    const SidebarSection('Projects'),
    // Until the host has been asked there may be some.
    if (store.known || store.onMachine)
      _Line('No projects yet', color: TermulThemeData.of(context).palette.dim),
    SidebarRow(
      label: 'Open folder',
      icon: Icons.add,
      logName: 'Open folder',
      onTap: open,
    ),
  ];

  Widget _project(
    BuildContext context,
    HostProfile host,
    Workspace ws,
    AgentProject project,
    bool current,
  ) {
    void menu(Offset at) => unawaited(
      showActionsAt(context, at, [
        TuiMenuItem(
          value: () => store.openProject(project.id),
          label: 'Open',
          leading: const Icon(Icons.folder_outlined, size: 14),
          logName: 'Open project',
        ),
        TuiMenuItem(
          value: () {
            store.showProject(project.id);
            onOpenAgent(
              host,
              AgentFocus(workspace: ws.id, project: project.id, newAgent: true),
            );
          },
          label: 'New agent here',
          leading: const Icon(Icons.auto_awesome, size: 14),
          logName: 'New agent here',
        ),
        TuiMenuItem(
          value: () {
            store.showProject(project.id);
            unawaited(_newTerminal(context, host, ws, project));
          },
          label: 'New terminal here',
          leading: const Icon(Icons.terminal, size: 14),
          logName: 'New terminal here',
        ),
        const TuiMenuDivider(),
        TuiMenuItem(
          value: () => unawaited(store.renameProject(context, project)),
          label: 'Rename…',
          leading: const Icon(Icons.edit_outlined, size: 14),
          logName: 'Rename project',
        ),
        TuiMenuItem(
          value: () => unawaited(
            pickProjectColour(context, store, host.id, ws.id, project),
          ),
          label: 'Colour…',
          leading: const Icon(Icons.palette_outlined, size: 14),
          logName: 'Project colour',
        ),
        TuiMenuItem(
          value: () => unawaited(store.setDefault(context, project.id)),
          label: 'Set as default',
          leading: const Icon(Icons.star_outline, size: 14),
          logName: 'Set default project',
        ),
        TuiMenuItem(
          value: () =>
              _ask(host, ws, AgentMenuAction.changeFolder, project: project),
          label: 'Change folder…',
          leading: const Icon(Icons.drive_file_move_outline, size: 14),
          logName: 'Change project folder',
        ),
        const TuiMenuDivider(),
        TuiMenuItem(
          value: () => unawaited(store.archive(context, project.id)),
          label: 'Archive project',
          leading: const Icon(Icons.archive_outlined, size: 14),
          logName: 'Archive project',
        ),
        TuiMenuItem(
          value: () =>
              _ask(host, ws, AgentMenuAction.removeProject, project: project),
          label: 'Remove project…',
          leading: const Icon(Icons.delete_outline, size: 14),
          logName: 'Remove project',
          destructive: true,
        ),
      ]),
    );

    final missing = store.missing(project);

    return GestureDetector(
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      onLongPressStart: (d) => menu(d.globalPosition),
      child: SidebarRow(
        label: project.name,
        touch: phone,
        icon: missing ? Icons.warning_amber_outlined : Icons.folder_outlined,
        iconColor: missing ? TermulThemeData.of(context).palette.yellow : null,
        colour: store.projectColourOf(host.id, ws, project.id)?.picked,
        subtitle: missing
            ? Text(
                'folder missing: change it from the menu',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall!.copyWith(
                  fontSize: 11,
                  color: TermulThemeData.of(context).palette.yellow,
                ),
              )
            : null,
        badge: project.id == store.defaultProject ? 'default' : null,
        bold: current,
        selected: !phone && current,
        logName: 'Project',
        onTap: () {
          store.openProject(project.id);
          // An agent's card on show follows to the project.
          if (sessions.activeAgent?.hostId == host.id) {
            onOpenAgent(
              host,
              AgentFocus(workspace: ws.id, project: project.id),
            );
          }
        },
      ),
    );
  }

  /// The projects put away, each to be brought back.
  Widget _archived(BuildContext context) => Builder(
    builder: (row) => SidebarRow(
      label: 'Archived (${store.archived.length})',
      icon: Icons.inventory_2_outlined,
      touch: phone,
      tone: TermulThemeData.of(context).palette.dim,
      logName: 'Archived projects',
      onTap: () {
        final box = row.findRenderObject()! as RenderBox;
        unawaited(
          showActionsAt(
            context,
            box.localToGlobal(Offset(0, box.size.height)),
            [
              for (final project in store.archived)
                TuiMenuItem(
                  value: () => unawaited(store.restore(context, project.id)),
                  label: 'Restore ${project.name}',
                  logName: 'Restore project',
                ),
            ],
          ),
        );
      },
    ),
  );

  Widget _agent(
    BuildContext context,
    HostProfile host,
    Workspace ws,
    AgentProject project,
    AgentTab tab,
    SidebarTabs? list,
    bool every,
    List<(String, VoidCallback)> order,
  ) {
    final p = TermulThemeData.of(context).palette;
    final mine = _view(host, ws, tab);
    final held = mine == null ? null : list?.row(agentTabId(mine));
    final status = store.statusOf(tab);
    final said = store.statusWords(tab);
    final window = onAgentWindow;
    final colour = switch (status) {
      HomeAgentStatus.working || HomeAgentStatus.running => p.green,
      HomeAgentStatus.needsYou => p.yellow,
      HomeAgentStatus.stopped => p.red,
      _ => p.dim,
    };
    void open() {
      store.showProject(project.id);
      onOpenAgent(
        host,
        AgentFocus(workspace: ws.id, project: project.id, tab: tab.id),
      );
    }

    order.add(('agent:${tab.id}', open));
    void ask(AgentMenuAction action) =>
        _ask(host, ws, action, project: project, tab: tab);
    final forkable = store.canFork(tab);
    void shut() => unawaited(_closeAgent(context, host, ws, tab, order));
    void menu(Offset at) => unawaited(
      showActionsAt(context, at, [
        // A tab open for it is there to be picked, not opened.
        if (mine == null)
          TuiMenuItem(value: open, label: 'Open', logName: 'Open agent'),
        TuiMenuItem(
          value: () => ask(AgentMenuAction.renameAgent),
          label: 'Rename…',
          logName: 'Rename agent',
        ),
        TuiMenuItem(
          value: () => ask(AgentMenuAction.resetAgentName),
          label: 'Reset to automatic name',
          logName: 'Reset agent name',
        ),
        TuiMenuItem(
          value: () => ask(AgentMenuAction.forkAgent),
          label: 'Fork',
          logName: 'Fork agent',
          enabled: forkable,
          tooltip: forkable ? null : forkDisabledEmptyReason,
          line: forkable ? null : forkDisabledEmptyReason,
        ),
        TuiMenuItem(
          value: () => ask(AgentMenuAction.sleepWhenIdle),
          label: 'Sleep when idle…',
          logName: 'Agent sleep when idle',
        ),
        TuiMenuItem(
          value: () => ask(AgentMenuAction.restartAgent),
          label: 'Restart agent',
          logName: 'Restart agent',
          enabled: store.connected,
        ),
        if (store.needsReload(tab))
          TuiMenuItem(
            value: () => ask(AgentMenuAction.reloadAgent),
            label: 'Reload agent…',
            logName: 'Reload agent',
          ),
        // The open tab's own entries, but its Rename and Fork: the agent
        // provides both itself, above.
        if (held != null)
          for (final entry in list!.menu(held))
            if (entry is! TuiMenuItem<VoidCallback> ||
                (entry.label != 'Rename tab…' && entry.label != 'Fork'))
              entry,
        // With a tab, Move to window is its way to a window of its own.
        if (mine == null && window != null && !phone)
          TuiMenuItem(
            value: () => window(
              host,
              AgentFocus(workspace: ws.id, project: project.id, tab: tab.id),
            ),
            label: 'Open in new window',
            logName: 'Open agent in new window',
          ),
        const TuiMenuDivider(),
        TuiMenuItem(
          value: shut,
          label: 'Close agent',
          logName: 'Close agent',
          destructive: true,
          enabled: !isClosingAgent(host.id, ws.id, tab.id),
        ),
      ]),
    );
    // The ✕ closes the agent, open as a tab or not: the tab's own would close
    // the view alone and leave the row.
    final close = SidebarAction.close(
      tooltip: 'Close ${tab.name}',
      logName: 'Close agent',
      onPressed: shut,
      singleClick: true,
    );
    final showing = sessions.activeAgent;
    return ValueListenableBuilder<Set<(String, String, String)>>(
      valueListenable: closingAgents,
      builder: (context, closing, _) {
        final shutting = closing.contains((host.id, ws.id, tab.id));
        return GestureDetector(
          onSecondaryTapUp: (d) => menu(d.globalPosition),
          onLongPressStart: (d) => menu(d.globalPosition),
          child: SidebarRow(
            label: tab.name,
            icon: Icons.auto_awesome,
            colour: store.projectColourOf(host.id, ws, project.id)?.picked,
            selected:
                showing?.hostId == host.id &&
                showing?.workspaceId == ws.id &&
                showing?.agentTabId == tab.id,
            trailing: shutting
                ? const SidebarSpinner(size: 14)
                : held == null
                ? null
                : list!.reconnect(held),
            close: shutting ? null : close,
            subtitle: SidebarStatus(
              shutting
                  ? 'Closing…'
                  : every
                  ? '$said · ${project.name}'
                  : said,
              dot: shutting ? p.dim : colour,
            ),
            touch: phone,
            logName: 'Agent',
            onTap: open,
          ),
        );
      },
    );
  }

  /// Closes the agent [tab] and its view; where it was on show, the next row
  /// of [order] takes its place, else the one before.
  Future<void> _closeAgent(
    BuildContext context,
    HostProfile host,
    Workspace ws,
    AgentTab tab,
    List<(String, VoidCallback)> order,
  ) async {
    // Read before the close: the row and its view are gone after it.
    final shown = sessions.activeAgent;
    final showing =
        shown?.hostId == host.id &&
        shown?.workspaceId == ws.id &&
        shown?.agentTabId == tab.id;
    final at = order.indexWhere((row) => row.$1 == 'agent:${tab.id}');
    final next = at + 1 < order.length
        ? order[at + 1]
        : at > 0
        ? order[at - 1]
        : null;
    if (!await store.closeAgent(context, tab)) return;
    final view = _view(host, ws, tab);
    if (view != null) sessions.closeAgent(view);
    if (showing) next?.$2();
  }

  /// The open tab of the agent [tab]: one at most.
  OpenAgentTab? _view(HostProfile host, Workspace ws, AgentTab tab) => sessions
      .agentTabs
      .where(
        (open) =>
            open.hostId == host.id &&
            open.workspaceId == ws.id &&
            open.agentTabId == tab.id,
      )
      .firstOrNull;

  /// A terminal of [project], or of none; open as a tab where a shell of
  /// [shells] is attached to its tmux session, and then its row, which [stood]
  /// is told.
  Widget _terminal(
    BuildContext context,
    HostProfile host,
    Workspace ws,
    AgentProject? project,
    TerminalTab terminal, {
    required List<(ShellTab, LiveSession)> shells,
    required SidebarTabs? list,
    required bool every,
    required Set<String> stood,
    required List<(String, VoidCallback)> order,
  }) {
    final attached = [
      for (final (tab, session) in shells)
        if (session.tmuxName == terminal.session) tab,
    ];
    stood.addAll([for (final tab in attached) tab.id]);
    // A second shell on the one session has no row here: it has its own.
    final held = attached.isEmpty ? null : list?.row(attached.first.id);
    final shown = attached.firstOrNull;
    // The ✕ ends the terminal, open as a tab or not: the tab's own would
    // close the tab alone and leave the row.
    final close = SidebarAction.close(
      tooltip: 'Close ${terminal.label}',
      logName: 'Close terminal',
      onPressed: () =>
          unawaited(_closeTerminal(context, project, terminal, attached)),
      // An agent closed above it brings this ✕ under the pointer.
      singleClick: true,
    );
    void menu(Offset at) =>
        _terminalMenu(context, at, project, terminal, attached);
    // Listed here, it is in no panel: a tab of its own.
    void open() {
      if (shown != null) return shown.select();
      onOpenSession?.call(host, terminal.session);
    }

    order.add(('terminal:${terminal.session}', open));
    final colour = project == null
        ? null
        : store.projectColourOf(host.id, ws, project.id)?.picked;
    final row = SidebarRow(
      label: terminal.label,
      icon: Icons.terminal,
      colour: colour,
      neutral: true,
      subtitle: SidebarStatus(
        !every
            ? project?.path ?? '~'
            : project == null
            ? 'Terminal'
            : 'Terminal · ${project.name}',
      ),
      logName: 'Terminal',
      touch: phone,
      selected: attached.any((tab) => tab.active),
      trailing: held == null ? null : list!.reconnect(held),
      close: close,
      onTap: open,
    );
    return GestureDetector(
      // The same key a row with a tab has anywhere in the list.
      key: ValueKey(
        shown == null ? 'terminal:${terminal.session}' : 'held:${shown.id}',
      ),
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      onLongPressStart: (d) => menu(d.globalPosition),
      child: shown == null
          ? row
          : _dragToSplit(shown, row, label: terminal.label, colour: colour),
    );
  }

  /// A terminal row's menu: where it is listed, ending it, and its open
  /// tab's own entries.
  void _terminalMenu(
    BuildContext context,
    Offset at,
    AgentProject? project,
    TerminalTab terminal,
    List<ShellTab> attached,
  ) {
    final ws = store.workspace;
    final hostId = store.host?.id;
    TuiMenuItem<VoidCallback> to(String id, String label, String logName) =>
        TuiMenuItem(
          // Where it is already: a panel's own stays the panel's.
          value: () {
            if (id == (project?.id ?? '')) return;
            unawaited(store.moveTerminal(context, terminal, id));
          },
          label: label,
          leading: TuiProjectIcon(
            ws == null || hostId == null
                ? null
                : store.projectColourOf(hostId, ws, id)?.picked,
          ),
          checked: id == (project?.id ?? ''),
          logName: logName,
        );
    void projects() => unawaited(
      showModeActions(
        context,
        at,
        [
          to('', 'No project', 'Move terminal to no project'),
          for (final p in store.projects)
            to(p.id, p.name, 'Move terminal to project'),
        ],
        sheet: phone,
        title: 'Move to project',
      ),
    );
    final tab = attached.firstOrNull;
    final held = tab == null
        ? const <TuiMenuEntry<VoidCallback>>[]
        : tabMenuEntries([
            // Its own Rename is the session's, which every device reads.
            for (final entry in _tabMenu(context, tab))
              if (entry.$1 != 'Rename tab…') entry,
          ]);
    // Where to list it goes above the tab's record and its ✕.
    var split = held.indexWhere(
      (e) =>
          e is TuiMenuItem<VoidCallback> &&
          (e.label == 'Pane record' || e.label == 'Close tab'),
    );
    if (split < 0) split = held.length;
    unawaited(
      showModeActions(
        context,
        at,
        [
          _action(
            'Rename',
            Icons.edit_outlined,
            () => unawaited(store.renameTerminal(context, terminal)),
            logName: 'Rename terminal',
          ),
          ...held.take(split),
          TuiMenuItem(
            value: projects,
            label: 'Move to project',
            shortcut: '›',
            leading: const Icon(Icons.folder_outlined, size: 14),
            logName: 'Move terminal',
          ),
          _action(
            'Close terminal…',
            Icons.delete_outline,
            () =>
                unawaited(_closeTerminal(context, project, terminal, attached)),
            logName: 'Close terminal',
            destructive: true,
          ),
          if (split < held.length) const TuiMenuDivider(),
          ...held.skip(split),
        ],
        sheet: phone,
        title: terminal.label,
      ),
    );
  }

  /// Ends a terminal of [project], or of none, and closes its tabs, asking
  /// where something runs in it.
  Future<void> _closeTerminal(
    BuildContext context,
    AgentProject? project,
    TerminalTab terminal,
    List<ShellTab> attached,
  ) async {
    final busy = await store.terminalBusy(terminal, project);
    if (!context.mounted) return;
    if (busy) {
      final ok = await showTuiConfirmDialog(
        context,
        title: 'Close terminal',
        message: 'Close ${terminal.label}?',
        detail: 'Something is running in it. Closing ends it.',
        confirmLabel: 'Close',
        cancelLabel: 'Keep it',
      );
      if (!ok) return;
    }
    if (!await store.closeTerminal(terminal, project)) {
      if (context.mounted) {
        showToast(
          context,
          'The terminal could not be closed.',
          type: TuiToastType.warning,
        );
      }
      return;
    }
    for (final session in sessions.sessions.toList()) {
      if (session.tmuxName == terminal.session) {
        await sessions.close(session.id);
      }
    }
  }

  Future<void> _newTerminal(
    BuildContext context,
    HostProfile host,
    Workspace ws,
    AgentProject project,
  ) async {
    // A Windows host's terminals live in its window: show that.
    if (store.connected && !store.tmux) {
      onOpenAgent(
        host,
        AgentFocus(workspace: ws.id, project: project.id, terminal: 1),
      );
      return;
    }
    final session = await store.newProjectTerminal(context, project);
    if (session != null) onOpenSession?.call(host, session);
  }
}

/// [host]'s agent window, asked to do [action] to [ws], after which the list
/// is read again.
void _askWindow(
  HomeStore store,
  void Function(HostProfile host, AgentFocus focus) onOpenAgent,
  HostProfile host,
  Workspace ws,
  AgentMenuAction action, {
  AgentProject? project,
  AgentTab? tab,
}) => onOpenAgent(
  host,
  AgentFocus(
    workspace: ws.id,
    project: project?.id,
    tab: tab?.id,
    action: action,
    done: () => unawaited(store.refresh()),
    imported: (workspaceId, tabId) =>
        unawaited(store.showImported(host.id, workspaceId, tabId)),
  ),
);

TuiMenuItem<VoidCallback> _action(
  String label,
  IconData icon,
  VoidCallback run, {
  required String logName,
  bool destructive = false,
}) => TuiMenuItem(
  value: run,
  label: label,
  leading: Icon(icon, size: 14),
  logName: logName,
  destructive: destructive,
);

/// What can be done to [ws] of [host], from the agent window's rail and
/// header; deleting it is last.
List<TuiMenuItem<VoidCallback>> workspaceActions(
  HomeStore store,
  void Function(HostProfile host, AgentFocus focus) onOpenAgent,
  HostProfile host,
  Workspace ws,
) {
  TuiMenuItem<VoidCallback> ask(
    String label,
    IconData icon,
    AgentMenuAction action, {
    required String logName,
    bool destructive = false,
  }) => _action(
    label,
    icon,
    () => _askWindow(store, onOpenAgent, host, ws, action),
    logName: logName,
    destructive: destructive,
  );
  return [
    ask(
      'Rename workspace…',
      Icons.edit_outlined,
      AgentMenuAction.renameWorkspace,
      logName: 'Rename workspace',
    ),
    ask(
      'Database access…',
      Icons.storage_outlined,
      AgentMenuAction.databaseAccess,
      logName: 'Database access',
    ),
    ask(
      'Import Claude sessions…',
      Icons.download_outlined,
      AgentMenuAction.importSessions,
      logName: 'Import Claude sessions',
    ),
    ask(
      'Wake sleeping agents…',
      Icons.alarm,
      AgentMenuAction.wakeHooks,
      logName: 'Agent wake hooks',
    ),
    ask(
      'Delete workspace…',
      Icons.delete_outline,
      AgentMenuAction.deleteWorkspace,
      logName: 'Delete workspace',
      destructive: true,
    ),
  ];
}

/// What can be done on [host] itself.
List<TuiMenuItem<VoidCallback>> machineActions(
  BuildContext context,
  HostProfile host,
  void Function(String hostId)? onOpenTerminal,
) => [
  if (onOpenTerminal != null)
    _action(
      'SSH terminal',
      Icons.terminal,
      () => onOpenTerminal(host.id),
      logName: 'Agent ssh terminal',
    ),
  if (host.id == localHostId)
    _action(
      'Reach from other devices…',
      Icons.info_outline,
      () => unawaited(_reach(context)),
      logName: 'Other devices',
    ),
];

/// What this machine tells about reaching its workspaces from a phone or
/// another computer: they live where a server's do, so an ordinary SSH host
/// with Agent mode opens them live. Jeansh turns none of it on.
const _reachSteps = [
  'Turn on Remote Login (macOS), sshd (Linux) or OpenSSH Server (Windows).',
  'Add this machine as a host, with Agent mode on.',
  'Open it from the other device.',
];

Future<void> _reach(BuildContext context) => showDialog<void>(
  context: context,
  builder: (ctx) => TuiDialog(
    title: 'Open from other devices',
    message: [
      for (var i = 0; i < _reachSteps.length; i++)
        '${i + 1}. ${_reachSteps[i]}',
      '$appName does not turn it on.',
    ].join('\n'),
    actions: [
      TuiButton(
        label: 'Close',
        logName: 'Close',
        onPressed: () => Navigator.pop(ctx),
      ),
    ],
  ),
);

/// A menu at the pointer, or on a phone a [sheet] from the bottom.
Future<void> showModeActions(
  BuildContext context,
  Offset at,
  List<TuiMenuEntry<VoidCallback>> entries, {
  required bool sheet,
  String? title,
}) async {
  if (sheet) {
    (await showMenuSheet<VoidCallback>(context, entries, title: title))?.call();
  } else {
    await showActionsAt(context, at, entries);
  }
}

/// [child] made tall enough for a finger, where [touch].
Widget forFinger(Widget child, {required bool touch}) => touch
    ? ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: SidebarRow.touchHeight,
          minWidth: SidebarRow.touchHeight,
        ),
        child: child,
      )
    : child;

/// The head of a mode that reads a host: what the connection is doing, and on a
/// phone the workspace and its host with the menu of others. Beside the
/// sidebar the field above it says where this is, and opens the picker.
class HostHeader extends StatelessWidget {
  const HostHeader({
    super.key,
    required this.store,
    this.dropped,
    this.quiet = false,
    this.touch = false,
    this.extra,
  });

  /// More of the menu, under the hosts: Home's actions on the workspace.
  final List<TuiMenuEntry<VoidCallback>> Function(BuildContext context)? extra;

  /// A phone's: taller, its menu a sheet.
  final bool touch;

  final HomeStore store;

  /// Set where a mode found the connection gone: a red dot on a phone's row.
  final ValueListenable<bool>? dropped;

  /// Set by a mode that says for itself that the host is connecting or
  /// disconnected.
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final host = store.host!;
    final dropped = this.dropped;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (ShellScope.phone(context) && !ShellScope.fixedPlaceOf(context))
          dropped == null
              ? _switcher(context, host)
              : ValueListenableBuilder(
                  valueListenable: dropped,
                  builder: (context, gone, _) =>
                      _switcher(context, host, gone: gone),
                ),
        if (store.connecting && !quiet)
          _Line('Connecting to ${host.displayName}…', color: p.dim)
        else if (!store.connected && store.known && !quiet)
          _Line(
            '${host.displayName} is disconnected ·',
            color: p.red,
            action: 'Reconnect',
            onAction: () => unawaited(store.ensureConnected(context)),
            touch: touch,
          )
        else if (store.error != null)
          _Line(store.error!, color: p.red),
      ],
    );
  }

  /// `edot · dev-box`: the workspace and its host, and the menu of others.
  Widget _switcher(
    BuildContext context,
    HostProfile host, {
    bool gone = false,
  }) {
    final workspace = store.workspace;
    // Not said until the host has been asked: there may be one. It is said
    // alone, the screen below naming the host.
    // This computer is named alone until it has a workspace.
    final name =
        workspace?.name ??
        (store.known && !store.onMachine ? 'No workspace' : null);
    final label = name == null
        ? host.displayName
        : workspace == null
        ? name
        : '$name · ${host.displayName}';
    return Builder(
      builder: (row) => SidebarRow(
        label: label,
        icon: Icons.layers_outlined,
        bold: true,
        touch: touch,
        logName: 'Workspace switcher',
        mark: gone ? '●' : null,
        markColor: TermulThemeData.of(context).palette.red,
        trailing: IgnorePointer(
          child: Icon(
            Icons.keyboard_arrow_down,
            size: 14,
            color: TermulThemeData.of(context).palette.dim,
          ),
        ),
        onTap: () {
          final box = row.findRenderObject()! as RenderBox;
          unawaited(
            showModeActions(
              context,
              box.localToGlobal(Offset(0, box.size.height)),
              _switcherEntries(context, host),
              sheet: touch,
            ),
          );
        },
      ),
    );
  }

  List<TuiMenuEntry<VoidCallback>> _switcherEntries(
    BuildContext context,
    HostProfile host,
  ) => [
    if (store.workspaces.isNotEmpty) ...[
      TuiMenuHeader('Workspaces on ${host.displayName}'),
      for (final ws in store.workspaces)
        TuiMenuItem(
          value: () => store.pickWorkspace(ws.id),
          label: ws.name,
          checked: ws.id == store.workspace?.id,
          logName: 'Pick workspace',
        ),
    ],
    if (store.otherHosts.isNotEmpty) ...[
      const TuiMenuHeader('Other hosts'),
      for (final other in store.otherHosts)
        TuiMenuItem(
          value: () => unawaited(store.pickHost(context, other.id)),
          label: other.displayName,
          leading: const Icon(Icons.dns_outlined, size: 14),
          logName: 'Pick host',
        ),
    ],
    const TuiMenuDivider(),
    TuiMenuItem(
      value: () => unawaited(store.createWorkspaceFor(context, host)),
      label: 'New workspace…',
      leading: const Icon(Icons.add, size: 14),
      logName: 'New workspace',
    ),
    ...?extra?.call(context),
  ];
}

/// The caption over a group of rows, with its add button where it has one.
class SidebarSection extends StatelessWidget {
  const SidebarSection(
    this.title, {
    super.key,
    this.of,
    this.add,
    this.onAdd,
    this.touch = false,
  });

  /// A phone's: the add button sized for a finger.
  final bool touch;

  final String title;

  /// What the rows are of, after the title; a name, which keeps its case.
  final String? of;

  /// What the add button says it does; null for no button.
  final String? add;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              of == null ? title.toUpperCase() : '${title.toUpperCase()} · $of',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(
                color: p.muted,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (add != null)
            SidebarAction(
              icon: Icons.add,
              tooltip: add!,
              logName: add!,
              onPressed: onAdd!,
              touch: touch,
            ),
        ],
      ),
    );
  }
}

/// A row's second line: a status dot and a few words.
class SidebarStatus extends StatelessWidget {
  const SidebarStatus(this.text, {super.key, this.dot});

  final String text;
  final Color? dot;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Row(
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(
            color: dot ?? p.dim,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            softWrap: false,
            overflow: TuiFadeOut.overflowOf(context),
            // The full ink on the picked row, whose wash the muted one does
            // not read on.
            style: Theme.of(context).textTheme.bodySmall!.copyWith(
              fontSize: 11,
              color: SidebarPicked.of(context) ? p.text : p.muted,
            ),
          ),
        ),
      ],
    );
  }
}

/// A sentence in the list, and what can be done about it.
class _Line extends StatelessWidget {
  const _Line(
    this.text, {
    required this.color,
    this.action,
    this.onAction,
    this.touch = false,
  });

  final bool touch;

  final String text;
  final Color color;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall!.copyWith(color: color);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(text, style: style),
          if (action != null)
            Semantics(
              button: true,
              child: InkWell(
                onTap: onAction,
                child: forFinger(
                  Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Text(
                      action!,
                      style: style.copyWith(
                        color: TermulThemeData.of(context).palette.accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  touch: touch,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class SidebarEmpty extends StatelessWidget {
  const SidebarEmpty({
    super.key,
    this.title,
    required this.detail,
    this.action,
    this.onPressed,
    this.touch = false,
  });

  /// A phone's: the button sized for a finger.
  final bool touch;
  final String? title;
  final String detail;

  /// Null where there is nothing to do about it.
  final String? action;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null) ...[
            Text(
              title!,
              style: text.bodyMedium!.copyWith(
                color: p.text,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
          ],
          Text(detail, style: text.bodySmall!.copyWith(color: p.dim)),
          if (action case final action?) ...[
            const SizedBox(height: 10),
            forFinger(
              TuiButton(label: action, logName: action, onPressed: onPressed),
              touch: touch,
            ),
          ],
        ],
      ),
    );
  }
}

/// What a mode says of a host whose connect stopped for a secret that is not
/// saved, with the button that asks for it.
class NeedsSecretNote extends StatelessWidget {
  const NeedsSecretNote({
    super.key,
    required this.store,
    required this.needs,
    this.touch = false,
  });

  final HomeStore store;
  final SecretKind needs;
  final bool touch;

  @override
  Widget build(BuildContext context) => SidebarEmpty(
    touch: touch,
    detail: needs.needs,
    action: needs.action,
    onPressed: () => unawaited(store.ensureConnected(context)),
  );
}

/// An open shell in the sidebar, the folder it is in under it.
class _ShellRow extends StatefulWidget {
  const _ShellRow({
    super.key,
    required this.tab,
    required this.shell,
    required this.onClose,
    required this.onScreen,
    this.open,
    this.said,
    this.colour,
  });

  /// The project's colour the icon wears.
  final Color? colour;

  /// Whether the tab is on screen: see [ShellFolder.onScreen].
  final bool Function() onScreen;

  final ShellTab tab;
  final LiveSession shell;
  final VoidCallback onClose;

  /// Set where this row is the tab, the strip showing none.
  final SidebarTabs? open;

  /// The second line in place of the folder.
  final String? said;

  @override
  State<_ShellRow> createState() => _ShellRowState();
}

class _ShellRowState extends State<_ShellRow> {
  String? _folder;

  @override
  Widget build(BuildContext context) {
    final tab = widget.tab;
    Widget row() => SidebarRow(
      label: tab.label,
      icon: tab.icon,
      colour: widget.colour,
      neutral: true,
      logName: 'Open tab',
      selected: tab.active,
      onTap: tab.select,
      subtitle: switch (widget.said ?? _folder) {
        final said? => SidebarStatus(said),
        null => null,
      },
      trailing: widget.open?.reconnect(tab),
      close:
          widget.open?.close(tab) ??
          SidebarAction.close(
            tooltip: 'Close ${tab.label}',
            logName: 'Close tab',
            onPressed: widget.onClose,
          ),
    );
    if (!widget.shell.isConnected) return row();
    return ShellFolder(
      shell: widget.shell,
      onScreen: widget.onScreen,
      onFolder: (folder) => _folder = folderFromHome(folder, widget.shell.host),
      builder: (context, _) => row(),
    );
  }
}

/// The scrollable tabs list below the pinned Projects section, showing
/// hairline edge dividers only at edges with content scrolled out of view.
class _TabsScrollView extends StatefulWidget {
  const _TabsScrollView({required this.children});

  final List<Widget> children;

  @override
  State<_TabsScrollView> createState() => _TabsScrollViewState();
}

class _TabsScrollViewState extends State<_TabsScrollView> {
  final _scroll = ScrollController();
  bool _above = false;
  bool _below = false;

  @override
  void initState() {
    super.initState();
    _scheduleSync();
  }

  @override
  void didUpdateWidget(_TabsScrollView old) {
    super.didUpdateWidget(old);
    _scheduleSync();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scheduleSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _read(_scroll.position, 0);
    });
  }

  bool _read(ScrollMetrics metrics, int depth) {
    // Nested shrink-wrapped reorderable lists scroll on their own depth.
    if (depth != 0 || !mounted) return false;
    final above = metrics.extentBefore > 0.5;
    final below = metrics.extentAfter > 0.5;
    if (above != _above || below != _below) {
      setState(() {
        _above = above;
        _below = below;
      });
    }
    return false;
  }

  Widget _edge({required bool top}) => Positioned(
    key: top ? HomeMode.tabsTopDividerKey : HomeMode.tabsBottomDividerKey,
    left: 0,
    right: 0,
    top: top ? 0 : null,
    bottom: top ? null : 0,
    child: const IgnorePointer(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 8),
        child: TuiDivider(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => _read(n.metrics, n.depth),
        child: NotificationListener<ScrollNotification>(
          onNotification: (n) => _read(n.metrics, n.depth),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ListView(
                controller: _scroll,
                // Every row built: the strip's name scrolls to the tab's own.
                scrollCacheExtent: HomeMode._everyRow,
                children: widget.children,
              ),
              if (_above) _edge(top: true),
              if (_below) _edge(top: false),
            ],
          ),
        ),
      );
}
