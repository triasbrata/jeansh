import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../agent/agent_focus.dart';
import '../../agent/agent_terminals.dart';
import '../../agent/workspace.dart';
import '../../app_name.dart';
import '../../models/host_profile.dart';
import '../../platform.dart';
import '../../session/local_transport.dart' show localHostId;
import '../../session/session_manager.dart';
import '../right_click.dart';
import '../tabs_shell.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_dialog.dart';
import '../termul/tui_menu.dart';
import 'followed_shell.dart';
import 'menu_sheet.dart';
import 'home_store.dart';
import 'no_workspace.dart';
import 'phone_tabs.dart' show showTabSheet;
import 'shell_scope.dart';
import 'sidebar_row.dart';

/// The sidebar on a machine: the workspace picked, its projects, the unfolded
/// ones' agents and terminals, the host's open shells and the open databases.
/// A tab's row opens its menu. A phone's Home is the same, with a row for the
/// Home page and the open tabs, having no strip to reach them by.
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
    this.phone = false,
    this.databases,
  });

  /// On a phone, whose Home lists the Home page and the open tabs too.
  final bool phone;

  /// The open databases, under the workspace; null on a phone, which has a
  /// Database screen.
  final Widget? databases;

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

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final all = shellTabs(sessions);
    final host = noHosts ? null : store.host;
    // The sidebar host's shells are under Terminals, whatever folder each is
    // in; another host's are in the strip, or on a phone under Open tabs.
    final shells = [
      for (final tab in all)
        if (tab.terminal && tab.hostId == host?.id)
          for (final session in sessions.sessions)
            if (tab.id == '${TabKind.terminal.name}:${session.id}:')
              (tab, session),
    ];
    final listed = {for (final (tab, _) in shells) tab.id};
    final others = [
      for (final tab in all)
        if (tab.listed && !listed.contains(tab.id)) tab,
    ];
    final rows = [
      for (final (tab, session) in shells)
        _held(
          context,
          tab,
          _ShellRow(
            key: ValueKey(tab.id),
            tab: tab,
            shell: session,
            onClose: () => tabs.close(tab.id),
          ),
        ),
    ];
    return ListView(
      padding: const EdgeInsets.only(top: 8),
      children: [
        if (noHosts) ...[
          const SidebarRow(
            label: 'No workspace',
            icon: Icons.layers_outlined,
            bold: true,
          ),
          NoWorkspace(store: store, onAddHost: onAddHost, inList: true),
        ],
        if (host != null)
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
        // A host's shells are listed here even with no workspace: a phone's
        // above the way to make one, the sidebar's under it.
        if (!phone && host != null) ..._workspace(context, host, rows, shells),
        if (store.workspace == null && rows.isNotEmpty) ...[
          const SidebarSection('Terminals'),
          ...rows,
        ],
        if (phone && host != null) ..._workspace(context, host, rows, shells),
        ?databases,
        if (phone && others.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 14, 8, 4),
            child: Text(
              'Open tabs',
              style: text.bodySmall!.copyWith(
                color: p.muted,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          for (final tab in others)
            _held(
              context,
              tab,
              SidebarRow(
                key: ValueKey(tab.id),
                label: tab.label,
                icon: tab.icon,
                logName: 'Open tab',
                selected: tab.active,
                onTap: tab.select,
                trailing: SidebarAction(
                  icon: Icons.close,
                  tooltip: 'Close ${tab.label}',
                  logName: 'Close tab',
                  onPressed: () => tabs.close(tab.id),
                ),
              ),
            ),
        ],
      ],
    );
  }

  /// [row] with its tab's menu: the strip's own at the pointer, or on a
  /// phone a sheet named for the tab, without what a phone has no panes or
  /// windows for.
  Widget _held(BuildContext context, ShellTab tab, Widget row) {
    final phone = !isDesktop && ShellScope.phone(context);
    void open(Offset at) {
      final menu = tabs.menuOf(tab.id);
      if (!phone) {
        unawaited(showActionsAt(context, at, tabMenuEntries(menu)));
        return;
      }
      unawaited(
        showTabSheet(context, tab.label, [
          for (final entry in menu)
            if (entry.$1 != 'Close pane' && !entry.$1.startsWith('Move '))
              entry,
        ], icons: false),
      );
    }

    return GestureDetector(
      key: ValueKey('held:${tab.id}'),
      onSecondaryTapUp: phone ? null : (d) => open(d.globalPosition),
      onLongPressStart: (d) => open(d.globalPosition),
      child: row,
    );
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

  /// The projects, then each unfolded one's agents and terminals; or, with no
  /// workspace to show, the way to make one.
  List<Widget> _workspace(
    BuildContext context,
    HostProfile host,
    List<Widget> shells,
    List<(ShellTab, LiveSession)> openShells,
  ) {
    final ws = store.workspace;
    if (ws == null) {
      return phone
          ? [NoWorkspace(store: store, inList: true)]
          : _noProjects(
              context,
              () => unawaited(createWorkspaceFor(context, store)),
            );
    }
    final p = TermulThemeData.of(context).palette;
    final current = store.project?.id;
    final unfolded = store.unfolded;
    final shown = {for (final project in unfolded) project.id};
    final away = !store.connected;
    final unavailable =
        'Not available while ${host.displayName} is disconnected';
    Widget dim(Widget child) =>
        away ? Opacity(opacity: 0.45, child: child) : child;
    // A tap under a project is work on it: Files and Git go there too.
    void openAgent(AgentProject project, AgentFocus focus) {
      store.openProject(project.id);
      onOpenAgent(host, focus);
    }

    return [
      dim(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!phone && store.projects.isEmpty)
              ..._noProjects(
                context,
                () => unawaited(store.addProject(context)),
              )
            else
              SidebarSection(
                'Projects',
                add: 'New project',
                onAdd: () => unawaited(store.addProject(context)),
              ),
            for (final project in store.projects)
              _project(
                context,
                host,
                ws,
                project,
                current: project.id == current,
                unfolded: shown.contains(project.id),
              ),
            if (store.archived.isNotEmpty) _archived(context),
            for (final project in unfolded) ...[
              SidebarSection(
                'Agents',
                of: project.name,
                add: 'New agent',
                onAdd: () => openAgent(
                  project,
                  AgentFocus(
                    workspace: ws.id,
                    project: project.id,
                    newAgent: true,
                  ),
                ),
              ),
              if (away)
                _Line(unavailable, color: p.dim)
              else if (project.tabs.isEmpty) ...[
                _Line('No agents yet', color: p.dim),
                // A phone has no page beside the list to start one from.
                if (phone)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                    child: TuiButton(
                      label: 'New agent',
                      logName: 'New agent',
                      centered: true,
                      onPressed: () => openAgent(
                        project,
                        AgentFocus(
                          workspace: ws.id,
                          project: project.id,
                          newAgent: true,
                        ),
                      ),
                    ),
                  ),
              ] else
                for (final tab in project.tabs)
                  _agent(context, host, ws, project, tab),
              SidebarSection(
                'Terminals',
                of: project.name,
                add: 'New terminal',
                onAdd: () {
                  store.openProject(project.id);
                  unawaited(_newTerminal(context, host, ws, project));
                },
              ),
              if (away)
                _Line(unavailable, color: p.dim)
              // The shells follow the last project's terminals.
              else if (project != unfolded.last || shells.isEmpty)
                if (!store.tmux)
                  _Line('Terminals are in the agent window', color: p.dim)
                else if (store.terminalsOf(project).isEmpty)
                  _Line('No terminals yet', color: p.dim),
              if (!away)
                for (final terminal in store.terminalsOf(project))
                  _terminal(host, ws, project, terminal, shells: openShells),
            ],
          ],
        ),
      ),
      // Outside the dimming: a shell's tab is there whatever the workspace's
      // connection is doing.
      if (unfolded.isEmpty && shells.isNotEmpty)
        const SidebarSection('Terminals'),
      ...shells,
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
    AgentProject project, {
    required bool current,
    required bool unfolded,
  }) {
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
            store.openProject(project.id);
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
            store.openProject(project.id);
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
        chevron: unfolded ? SidebarChevron.open : SidebarChevron.closed,
        onChevron: () => store.toggleUnfolded(project.id),
        chevronLabel: '${unfolded ? 'Fold' : 'Unfold'} ${project.name}',
        icon: missing ? Icons.warning_amber_outlined : Icons.folder_outlined,
        iconColor: missing ? TermulThemeData.of(context).palette.yellow : null,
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
      chevron: SidebarChevron.blank,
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
  ) {
    final p = TermulThemeData.of(context).palette;
    final status = store.statusOf(tab);
    final colour = switch (status) {
      HomeAgentStatus.working || HomeAgentStatus.running => p.green,
      HomeAgentStatus.needsYou => p.yellow,
      HomeAgentStatus.stopped => p.red,
      _ => p.dim,
    };
    void open() {
      store.openProject(project.id);
      onOpenAgent(
        host,
        AgentFocus(workspace: ws.id, project: project.id, tab: tab.id),
      );
    }

    void ask(AgentMenuAction action) =>
        _ask(host, ws, action, project: project, tab: tab);
    void menu(Offset at) => unawaited(
      showActionsAt(context, at, [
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
          value: () => ask(AgentMenuAction.sleepWhenIdle),
          label: 'Sleep when idle…',
          logName: 'Agent sleep when idle',
        ),
        if (store.needsReload(tab))
          TuiMenuItem(
            value: () => ask(AgentMenuAction.reloadAgent),
            label: 'Reload agent…',
            logName: 'Reload agent',
          ),
        const TuiMenuDivider(),
        TuiMenuItem(
          value: () => ask(AgentMenuAction.removeAgent),
          label: 'Remove agent…',
          logName: 'Remove agent',
          destructive: true,
        ),
      ]),
    );
    final showing = sessions.activeAgent;
    return GestureDetector(
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      onLongPressStart: (d) => menu(d.globalPosition),
      child: SidebarRow(
        label: tab.name,
        icon: Icons.auto_awesome,
        selected:
            showing?.hostId == host.id &&
            showing?.workspaceId == ws.id &&
            showing?.agentTabId == tab.id,
        openMark: sessions.agentTabs.any(
          (open) =>
              open.hostId == host.id &&
              open.workspaceId == ws.id &&
              open.agentTabId == tab.id,
        ),
        subtitle: SidebarStatus(status.label, dot: colour),
        logName: 'Agent',
        onTap: open,
      ),
    );
  }

  /// A project's terminal; open as a tab where a shell of [shells] is
  /// attached to its tmux session.
  Widget _terminal(
    HostProfile host,
    Workspace ws,
    AgentProject project,
    TerminalTab terminal, {
    required List<(ShellTab, LiveSession)> shells,
  }) {
    final attached = [
      for (final (tab, session) in shells)
        if (session.tmuxName == terminal.session) tab,
    ];
    return SidebarRow(
      label: terminal.label,
      icon: Icons.terminal,
      subtitle: SidebarStatus(project.path),
      logName: 'Terminal',
      openMark: attached.isNotEmpty,
      selected: attached.any((tab) => tab.active),
      onTap: () {
        store.openProject(project.id);
        onOpenAgent(
          host,
          AgentFocus(
            workspace: ws.id,
            project: project.id,
            terminal: terminal.n,
          ),
        );
      },
    );
  }

  Future<void> _newTerminal(
    BuildContext context,
    HostProfile host,
    Workspace ws,
    AgentProject project,
  ) async {
    // A Windows host's terminals live in its window: show that.
    final n = store.connected && !store.tmux
        ? 1
        : await store.newTerminal(context);
    if (n == null) return;
    onOpenAgent(
      host,
      AgentFocus(workspace: ws.id, project: project.id, terminal: n),
    );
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
        if (ShellScope.phone(context))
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
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall!
                .copyWith(fontSize: 11, color: p.dim),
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
    required this.action,
    required this.onPressed,
    this.touch = false,
  });

  /// A phone's: the button sized for a finger.
  final bool touch;
  final String? title;
  final String detail;
  final String action;
  final VoidCallback onPressed;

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
          const SizedBox(height: 10),
          forFinger(
            TuiButton(label: action, logName: action, onPressed: onPressed),
            touch: touch,
          ),
        ],
      ),
    );
  }
}

/// An open shell in the sidebar, the folder it is in under it.
class _ShellRow extends StatefulWidget {
  const _ShellRow({
    super.key,
    required this.tab,
    required this.shell,
    required this.onClose,
  });

  final ShellTab tab;
  final LiveSession shell;
  final VoidCallback onClose;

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
      logName: 'Open tab',
      selected: tab.active,
      openMark: true,
      onTap: tab.select,
      subtitle: _folder == null ? null : SidebarStatus(_folder!),
      trailing: SidebarAction(
        icon: Icons.close,
        tooltip: 'Close ${tab.label}',
        logName: 'Close tab',
        onPressed: widget.onClose,
      ),
    );
    if (!widget.shell.isConnected) return row();
    return ShellFolder(
      shell: widget.shell,
      onFolder: (folder) => _folder = folderFromHome(folder, widget.shell.host),
      builder: (context, _) => row(),
    );
  }
}
