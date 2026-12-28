import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../agent/agent_focus.dart';
import '../../agent/workspace.dart';
import '../../data/host_repository.dart';
import '../../data/profile_store.dart';
import '../../data/secret_store.dart';
import '../../db/db_session.dart';
import '../../files/file_browser.dart' show RemotePath;
import '../../models/host_profile.dart';
import '../../session/local_transport.dart' show isLocalHostId;
import '../../session/session_manager.dart';
import '../../telemetry/tap_log.dart';
import '../../update/updater.dart';
import '../bug_report.dart';
import '../host_edit_page.dart';
import '../right_click.dart';
import '../settings_page.dart'
    show
        SettingsTabHost,
        appTheme,
        openSettings,
        reduceTransparency,
        settingsTabHosts;
import '../tabs_shell.dart';
import '../db_browser_page.dart' show DbOpener;
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_menu.dart';
import '../termul/tui_tooltip.dart';
import '../title_bar.dart';
import '../toast.dart' show ToastLayer;
import '../tui.dart' show spacesBackdrop;
import '../update_dialog.dart';
import 'database_body.dart';
import 'files_body.dart';
import 'files_controller.dart';
import 'git_body.dart';
import 'home_mode.dart';
import 'home_store.dart';
import 'machine_picker.dart';
import 'palette.dart';
import 'phone_chrome.dart';
import 'profile_bar.dart';
import 'right_panel.dart';
import 'shell_scope.dart';
import 'sidebar_mode.dart';
import 'update_popover.dart';

/// What the app's keys ask of a window's sidebar.
class V2ShellController {
  _V2ShellState? _state;

  /// Opens the ⌘P palette. False where there is no sidebar to open it from.
  bool openPalette() => _state?._palette() ?? false;

  /// ⌘O: the machine and workspace picker. False where there is no sidebar.
  bool openPicker() => _state?._pick() ?? false;

  /// ⌘⇧F: Files and its search. False where there is no sidebar.
  bool searchFiles() => _state?._searchFiles() ?? false;

  /// An agent's "Open in Git": Git on that project of that host, with
  /// [file]'s diff. False where it could not be shown.
  Future<bool> openGit(
    String hostId,
    String workspaceId,
    String projectId,
    String? file,
  ) async =>
      await _state?._openGit(hostId, workspaceId, projectId, file) ?? false;

  /// The mode screen in the tabs' place, as ‹ on a phone's tab bar.
  void showModes() => _state?._showModes();

  /// Home in the sidebar, where one stands beside the tabs.
  void showHome() {
    final state = _state;
    if (state != null && state._beside) state._show(SidebarMode.home);
  }

  /// Whether a narrow window has a mode screen over its tabs.
  bool get tabsCovered {
    final state = _state;
    return state != null && !state._beside && !state._tabsShown;
  }
}

/// The v2 window: the sidebar, and the tabs in a panel beside it. A narrow
/// window has the tabs alone.
class V2Shell extends StatefulWidget {
  const V2Shell({
    super.key,
    required this.repository,
    required this.secrets,
    required this.sessions,
    required this.tabs,
    required this.onOpenHost,
    this.onAddHost,
    required this.onDeleteProfile,
    required this.home,
    required this.onOpenAgent,
    required this.onOpenFile,
    required this.onOpenDiff,
    this.onOpenGitTerminal,
    this.onOpenTerminal,
    this.fileActions,
    required this.child,
    this.controller,
    this.openDatabase,
  });

  final HostRepository repository;
  final SecretStore secrets;
  final SessionManager sessions;

  /// The [TabsShell] under [child]'s.
  final TabsShellController tabs;
  final Future<void> Function(String hostId) onOpenHost;

  /// "Add host" and the connect that follows it. Left out, the host is only
  /// saved.
  final Future<void> Function()? onAddHost;

  /// Removes a profile and everything it holds, in every window.
  final Future<void> Function(String id) onDeleteProfile;

  /// What Home shows of the hosts, shared by every window.
  final HomeStore home;

  /// Shows an agent or a terminal of a host in its Agent mode window.
  final void Function(HostProfile host, AgentFocus focus) onOpenAgent;

  /// A plain shell on a host, from Home's menu; null leaves it out.
  final void Function(String hostId)? onOpenTerminal;

  /// Opens a file of a host in a tab, from the sidebar's Files mode.
  final OpenSidebarFile onOpenFile;

  /// Opens a diff in a tab, from the sidebar's Git mode.
  final OpenSidebarDiff onOpenDiff;

  /// The sidebar Git's terminal button; null leaves it out.
  final OpenGitTerminal? onOpenGitTerminal;

  /// What Files mode's menus ask of the window; null leaves them out.
  final SidebarFileActions? fileActions;

  final V2ShellController? controller;
  final Widget child;

  /// How the sidebar's Database mode connects; a test's stand-in, or the
  /// saved host's SSH connection.
  final DbOpener? openDatabase;

  static const narrowBelow = 720.0;

  /// Below this the sidebar starts as its rail, leaving the page the room it
  /// is laid out for.
  static const roomyFrom = 880.0;
  static const width = 256.0;
  static const railWidth = 60.0;
  static const collapsedKey = 'sshbox.v2.sidebar.collapsed';

  @override
  State<V2Shell> createState() => _V2ShellState();
}

class _V2ShellState extends State<V2Shell> implements SettingsTabHost {
  /// The navigator this window's Settings tab is asked for on.
  NavigatorState? _navigator;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _navigator = Navigator.of(context);
    settingsTabHosts[_navigator!] = this;
  }

  @override
  bool openSettingsTab() {
    // A narrow window has no sidebar to list it: the page, as before.
    if (!_beside) return false;
    widget.sessions.showPage(AppPage.settings, select: true);
    return true;
  }

  @override
  bool closeSettingsTab() {
    if (widget.sessions.activePage != AppPage.settings) return false;
    widget.sessions.closePage(AppPage.settings);
    return true;
  }

  SidebarMode _mode = SidebarMode.home;

  /// Beside the tabs Files and Git are the right panel's, not the sidebar's.
  static final _sideModes = [
    for (final mode in SidebarMode.values)
      if (_panelTab(mode) == null) mode,
  ];

  static RightPanelTab? _panelTab(SidebarMode mode) => switch (mode) {
    SidebarMode.files => RightPanelTab.files,
    SidebarMode.git => RightPanelTab.git,
    _ => null,
  };

  /// The sidebar's mode: a narrow window's Files or Git screen is Home there.
  SidebarMode get _sideMode =>
      _panelTab(_mode) == null ? _mode : SidebarMode.home;

  final _right = RightPanelController();
  bool _collapsed = false;
  bool _beside = false;

  /// The window has room for the whole sidebar, and whether the user opened
  /// it in one that does not.
  bool _roomy = true;
  bool _opened = false;

  bool get _railed => _collapsed || (!_roomy && !_opened);

  /// The profile showing's hosts; null until read.
  List<HostProfile>? _hosts;

  bool _paletteOpen = false;
  bool _picking = false;

  /// The sidebar's field, which the picker opens under, and the rail's button
  /// for it, which the picker opens beside.
  final _field = GlobalKey();
  final _machineButton = GlobalKey();

  /// On a phone, the tabs cover the mode screen. They do from the start: the
  /// first thing there is to do is to pick a host.
  bool _tabsShown = true;

  /// The window was wide at the last look.
  bool _wasBeside = false;

  /// The tab showing at the last look, '' for Hosts, the tabs open then, and
  /// the one that came over a mode screen: closing that one goes back to the
  /// screen.
  String _seen = '';
  Set<String> _known = {};
  String? _revealed;

  /// The mode screen a phone's terminal opened, and that terminal's own panel.
  ({SidebarMode mode, VoidCallback panel})? _from;
  bool _looking = false;
  bool _asked = false;

  late final Map<SidebarMode, SidebarModeBody> _bodies = {
    for (final mode in SidebarMode.values)
      if (mode != SidebarMode.home)
        mode: switch (mode) {
          SidebarMode.files => FilesModeBody(
            store: widget.home,
            sessions: widget.sessions,
            noHosts: _noHosts,
            onAddHost: _addHost,
            onOpenFile: widget.onOpenFile,
            actions: widget.fileActions,
            panel: () => _panelOf(SidebarMode.files),
          ),
          SidebarMode.git => GitModeBody(
            store: widget.home,
            sessions: widget.sessions,
            noHosts: _noHosts,
            onAddHost: _addHost,
            onOpenDiff: widget.onOpenDiff,
            onOpenTerminal: widget.onOpenGitTerminal,
            panel: () => _panelOf(SidebarMode.git),
          ),
          SidebarMode.database => DatabaseModeBody(
            store: widget.home,
            sessions: widget.sessions,
            repository: widget.repository,
            secrets: widget.secrets,
            open:
                widget.openDatabase ??
                (db, {required confirmHostKey, required onSignIn}) =>
                    DbSession.open(
                      db,
                      secrets: widget.secrets,
                      confirmHostKey: confirmHostKey,
                      onSignIn: onSignIn,
                    ),
            // This computer's header stands for no saved host here: a
            // connection to it is listed under its own heading.
            noHosts: () => _hosts?.isEmpty ?? false,
          ),
          _ => PlaceholderModeBody(mode),
        },
  };

  /// This computer is a host of its own, saved or not.
  bool _noHosts() => (_hosts?.isEmpty ?? false) && !widget.home.onMachine;

  @override
  void initState() {
    super.initState();
    widget.controller?._state = this;
    profileStore.addListener(_loadHosts);
    widget.sessions.addListener(_follow);
    widget.sessions.askedAgain.addListener(_askedAgain);
    _seen = _activeTab();
    _known = {for (final tab in shellTabs(widget.sessions)) tab.id};
    widget.repository.changes.addListener(_loadHosts);
    _loadHosts();
    _loadCollapsed();
    unawaited(_right.load());
  }

  @override
  void dispose() {
    if (widget.controller?._state == this) widget.controller?._state = null;
    final navigator = _navigator;
    if (navigator != null && settingsTabHosts[navigator] == this) {
      settingsTabHosts[navigator] = null;
    }
    profileStore.removeListener(_loadHosts);
    widget.sessions.removeListener(_follow);
    widget.sessions.askedAgain.removeListener(_askedAgain);
    widget.repository.changes.removeListener(_loadHosts);
    for (final body in _bodies.values) {
      body.dispose();
    }
    _right.dispose();
    super.dispose();
  }

  String _activeTab() =>
      shellTabs(widget.sessions).where((tab) => tab.active).firstOrNull?.id ??
      '';

  /// The strip changed. It is looked at once the change is whole: a close
  /// takes its tab away first and shows the next one after, and only the two
  /// together say that nothing new was asked for.
  void _follow() {
    if (_looking) return;
    _looking = true;
    scheduleMicrotask(_look);
  }

  /// The tab already showing was asked for.
  void _askedAgain() {
    _asked = true;
    _follow();
  }

  /// Another tab shows: on a phone it comes over the mode screen, unless
  /// only because the one before it closed.
  void _look() {
    final asked = _asked;
    _asked = _looking = false;
    if (!mounted) return;
    final now = _activeTab();
    final before = _seen;
    if (now == before && !asked) return;
    // What was opened is under a panel that is over the card.
    _right.dismissOver();
    final open = {for (final tab in shellTabs(widget.sessions)) tab.id};
    final known = _known;
    _known = open;
    final closed = before.isNotEmpty && !open.contains(before);
    setState(() {
      _seen = now;
      if (!closed) {
        // A file opened on the connection just made for it: the file is
        // what the screen showed.
        if (before == _revealed && !known.contains(now)) _revealed = now;
        _uncover();
      } else if (before == _revealed) {
        _tabsShown = false;
        _revealed = null;
      }
    });
    if (_beside) _followTab();
  }

  /// The sidebar is where the tab showing is: its machine, and its workspace
  /// where the tab says which. Hosts and the app's own tabs leave it.
  void _followTab() {
    final tab = shellTabs(widget.sessions)
        .where((tab) => tab.active)
        .firstOrNull;
    if (tab == null) return;
    final agent = widget.sessions.activeAgent;
    if (agent != null) {
      return widget.home.follow(agent.hostId, agent.workspaceId);
    }
    final db = widget.sessions.activeDb;
    if (db != null) return widget.home.follow(db.db.hostId);
    final hostId = tab.hostId;
    if (hostId == null) return;
    final path = tab.path;
    widget.home.follow(
      hostId,
      path == null ? null : widget.home.projectAt(hostId, path)?.workspace,
    );
  }

  void _showModes() => setState(() {
    _tabsShown = false;
    _revealed = null;
    _from = null;
  });

  void _uncover() {
    if (_tabsShown) return;
    _tabsShown = true;
    _from = null;
    _revealed = _seen.isEmpty ? null : _seen;
  }

  /// Android's back over a tab: to the mode screen. A file and Settings
  /// answer it themselves, closing what they hold.
  void _back(bool popped, Object? _) {
    if (popped) return;
    // A page in an open drawer took this back: the drawer stays, and the tab.
    if (_drawerOpen(context)) return;
    // A mode screen a terminal opened goes back to it.
    if (!_tabsShown && _from != null) {
      setState(() {
        _tabsShown = true;
        _from = null;
      });
      return;
    }
    final kind = widget.sessions.activeKind;
    final file = widget.sessions.activeId != null && kind == TabKind.file;
    if (file || widget.sessions.activePage == AppPage.settings) return;
    setState(() => _tabsShown = false);
  }

  /// A drawer open over a tab is history of the route's own, which back
  /// closes before it does anything here.
  bool _drawerOpen(BuildContext context) =>
      ModalRoute.of(context)?.willHandlePopInternally ?? false;

  Future<void> _loadHosts() async {
    final profile = profileStore.activeId;
    final hosts = await widget.repository.inProfile(profile);
    final saved = await widget.repository.load();
    if (!mounted) return;
    widget.home.prune({for (final host in saved) host.id});
    widget.home.show(profile, hosts);
    setState(() => _hosts = hosts);
  }

  Future<void> _loadCollapsed() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() => _collapsed = prefs.getBool(V2Shell.collapsedKey) ?? false);
    }
  }

  Future<void> _setCollapsed(bool collapsed) async {
    setState(() {
      _collapsed = collapsed;
      _opened = !collapsed;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(V2Shell.collapsedKey, collapsed);
  }

  /// Where the tab showing is: its workspace and project for a file in one,
  /// else its own name, else Hosts.
  List<String> _where() {
    final tab = shellTabs(widget.sessions)
        .where((tab) => tab.active && !tab.terminal)
        .firstOrNull;
    if (tab == null) return const ['Hosts'];
    final path = tab.path;
    final place = path == null ? null : widget.home.placeOf(tab.hostId!, path);
    // A file's tab is named for its host: the file says more.
    return place == null
        ? [path == null ? tab.label : RemotePath.basename(path)]
        : [place.workspace, place.project];
  }

  /// Shows [mode]'s body, opening the sidebar for it when it is a rail.
  /// Beside the tabs, Files and Git open the right panel instead.
  void _show(SidebarMode mode) {
    if (_beside) {
      if (_panelTab(mode) case final tab?) return _right.show(tab);
    }
    setState(() {
      _mode = mode;
      _tabsShown = false;
      _from = null;
    });
    if (_beside && _railed) _setCollapsed(false);
  }

  bool _searchFiles() {
    _show(SidebarMode.files);
    final files = _bodies[SidebarMode.files]!;
    if (_beside) {
      // Its box can take the keys once the panel shows it.
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          if (mounted) files.search();
        })
        ..scheduleFrame();
    } else {
      files.search();
    }
    return true;
  }

  Future<bool> _openGit(
    String hostId,
    String workspaceId,
    String projectId,
    String? file,
  ) async {
    final home = widget.home;
    await home.pickHost(context, hostId);
    if (!mounted || home.host?.id != hostId) return false;
    home
      ..pickWorkspace(workspaceId)
      ..openProject(projectId);
    // Git says for itself what it cannot read.
    _show(SidebarMode.git);
    final project = home.project;
    if (project?.id != projectId) return false;
    if (file != null && home.connected) {
      final git = _bodies[SidebarMode.git]! as GitModeBody;
      await git.reveal(home.host!, workspaceId, project!.path, file);
    }
    return true;
  }

  /// A terminal's Git button: the panel's Git, when what it shows is that
  /// terminal's host. The host picked in the sidebar is never switched.
  bool _showGit(String hostId) {
    final home = widget.home;
    if (!_beside || home.host?.id != hostId || home.project == null) {
      return false;
    }
    _show(SidebarMode.git);
    // The sidebar's connection is its own, and may not be up yet.
    if (!home.connected) unawaited(home.ensureConnected(context));
    return true;
  }

  /// A phone terminal's Files and Git: the mode screen on the folder it is in,
  /// which is the project holding it, or the terminal's own where the host has
  /// no workspace. False, and nothing moved, where the screen cannot show that
  /// folder: the terminal opens its own panel then.
  Future<bool> _showFolder(
    SidebarMode mode,
    String hostId,
    Future<String?> Function() folder,
    VoidCallback panel,
  ) async {
    final home = widget.home;
    if (_beside) return false;
    ({String workspace, String project})? place;
    String? cwd;
    // With no workspace the mode follows the terminal by itself.
    if (!home.hasNoWorkspace(hostId)) {
      // Nothing to ask the host where it has no project to match.
      if (!home.hasProjects(hostId)) return false;
      cwd = await folder();
      if (!mounted || cwd == null) return false;
      place = home.projectAt(hostId, cwd);
      if (place == null) return false;
    }
    home.showPlace(hostId, place);
    _show(mode);
    _from = (mode: mode, panel: panel);
    if (mode == SidebarMode.files && place != null) {
      (_bodies[mode]! as FilesModeBody).show(place.project, cwd!);
    }
    // The sidebar's connection is its own, and may not be up yet.
    unawaited(home.ensureConnected(context));
    return true;
  }

  /// Back to the terminal, its own panel open.
  void _openPanel() {
    final panel = _from!.panel;
    setState(() {
      _tabsShown = true;
      _from = null;
    });
    panel();
  }

  VoidCallback? _panelOf(SidebarMode mode) =>
      _from?.mode == mode ? _openPanel : null;

  bool _pick() {
    if (!_beside) return false;
    if (!_picking) unawaited(_openPicker());
    return true;
  }

  /// What the picker opens under: the sidebar's field, or beside a rail an
  /// empty spot that puts it level with the machine button, at its right.
  Rect? _pickerAnchor() {
    final field = _field.currentContext?.findRenderObject() as RenderBox?;
    if (field != null) return field.localToGlobal(Offset.zero) & field.size;
    final button =
        _machineButton.currentContext?.findRenderObject() as RenderBox?;
    if (button == null) return null;
    // The picker opens 6 below its anchor; 16 clears the rail's well.
    return button.localToGlobal(Offset(button.size.width + 16, -6)) & Size.zero;
  }

  Future<void> _openPicker() async {
    setState(() => _picking = true);
    final picked = await showMachinePicker(
      context,
      store: widget.home,
      anchor: _pickerAnchor(),
      machineMenu: _machineMenu,
      workspaceMenu: _workspaceMenu,
      onPick: (host, ws) =>
          () => unawaited(widget.home.pickPlace(context, host.id, ws.id)),
      onNewWorkspace: (host) =>
          () => unawaited(widget.home.createWorkspaceFor(context, host)),
    );
    if (!mounted) return;
    setState(() => _picking = false);
    picked?.call();
  }

  List<TuiMenuEntry<VoidCallback>> _machineMenu(HostProfile host) =>
      machineActions(context, host, widget.onOpenTerminal);

  List<TuiMenuEntry<VoidCallback>> _workspaceMenu(
    HostProfile host,
    Workspace ws,
  ) {
    final actions = workspaceActions(widget.home, widget.onOpenAgent, host, ws);
    return [
      ...actions.take(actions.length - 1),
      const TuiMenuDivider(),
      actions.last,
    ];
  }

  /// The field's right-click: the current workspace's menu, or with none the
  /// machine's.
  void _fieldMenu(Offset at) {
    final host = _noHosts() ? null : widget.home.host;
    if (host == null) return;
    final ws = widget.home.workspace;
    final entries = ws == null ? _machineMenu(host) : _workspaceMenu(host, ws);
    if (entries.isNotEmpty) unawaited(showActionsAt(context, at, entries));
  }

  bool _palette() {
    // Asked again before it is up, it is still the one palette.
    if (!_paletteOpen) unawaited(_openPalette());
    return true;
  }

  Future<void> _openPalette() async {
    setState(() => _paletteOpen = true);
    final databases = [
      for (final db in await loadDatabases())
        if (profileStore.shows(db.profileId)) db,
    ];
    if (!mounted) return;
    final files = (_bodies[SidebarMode.files]! as FilesModeBody).current;
    await showPalette(
      context,
      groups: (typed) => _paletteGroups(databases, files, typed),
      changes: Listenable.merge([widget.sessions, widget.home, files]),
      // Names are read only from a host already connected, and only once
      // something is asked for by name.
      onType: () {
        if (widget.home.connected) unawaited(files?.readNames());
      },
    );
    if (mounted) setState(() => _paletteOpen = false);
  }

  List<PaletteGroup> _paletteGroups(
    List<DbConnection> databases,
    FilesModeController? files,
    bool typed,
  ) {
    final home = widget.home;
    final host = _hosts == null || _noHosts() ? null : home.host;
    final ws = host == null ? null : home.workspace;
    final tabs = shellTabs(widget.sessions);
    final open = {for (final tab in tabs) tab.path};
    final hosts = {for (final h in _hosts ?? const <HostProfile>[]) h.id: h};
    final chord = defaultTargetPlatform == TargetPlatform.macOS
        ? '⌘,'
        : 'Ctrl+,';
    return [
      (
        title: 'Agents',
        entries: [
          if (ws != null)
            for (final p in home.projects)
              for (final t in p.tabs)
                (
                  label: t.name,
                  detail: [
                    if (home.connected) home.statusOf(t).label,
                    ws.name,
                    p.name,
                  ].join(' · '),
                  icon: Icons.auto_awesome,
                  run: () {
                    home.openProject(p.id);
                    widget.onOpenAgent(
                      host!,
                      AgentFocus(workspace: ws.id, project: p.id, tab: t.id),
                    );
                  },
                ),
        ],
      ),
      (title: 'Files', entries: _paletteFiles(tabs, open, host, files, typed)),
      (
        title: 'Projects',
        entries: [
          if (ws != null)
            for (final p in home.projects)
              (
                label: p.name,
                detail: '${ws.name} · ${host!.displayName}',
                icon: Icons.folder_outlined,
                run: () {
                  home.openProject(p.id);
                  _show(SidebarMode.home);
                },
              ),
        ],
      ),
      (
        title: 'Hosts',
        entries: [
          for (final h in hosts.values)
            (
              label: h.displayName,
              detail: '${h.username}@${h.host}',
              icon: Icons.dns_outlined,
              run: () => widget.onOpenHost(h.id),
            ),
        ],
      ),
      (
        title: 'Database',
        entries: [
          for (final db in databases)
            if (db.direct || hosts.containsKey(db.hostId))
              (
                label: db.displayName(hosts[db.hostId]),
                detail: db.hostName(hosts[db.hostId]),
                icon: Icons.storage,
                run: () => widget.sessions.openDb(
                  db,
                  db.displayName(hosts[db.hostId]),
                  hostName: db.hostName(hosts[db.hostId]),
                ),
              ),
        ],
      ),
      (
        title: 'Tabs',
        entries: [
          for (final tab in tabs)
            if (tab.path == null && !tab.database && !tab.settings)
              (
                label: tab.label,
                detail: 'open',
                icon: tab.icon,
                run: tab.select,
              ),
        ],
      ),
      (
        title: 'Commands',
        entries: [
          if (ws != null && home.project != null)
            (
              label: 'New agent',
              detail: home.project!.name,
              icon: Icons.add,
              run: () => widget.onOpenAgent(
                host!,
                AgentFocus(
                  workspace: ws.id,
                  project: home.project!.id,
                  newAgent: true,
                ),
              ),
            ),
          (
            label: 'Open Settings',
            detail: chord,
            icon: Icons.settings_outlined,
            run: _settings,
          ),
          // The rest wait to be typed for.
          if (typed) ...[
            (label: 'Add host', detail: '', icon: Icons.add, run: _addHost),
            (
              label: 'New profile',
              detail: '',
              icon: Icons.person_add_outlined,
              run: () => newProfile(context),
            ),
            (
              label: 'Hosts',
              detail: 'dashboard',
              icon: Icons.home_outlined,
              run: () => widget.sessions.select(null),
            ),
            for (final mode in SidebarMode.values)
              (
                label: '${mode.label} mode',
                detail: _beside && _panelTab(mode) != null
                    ? 'panel'
                    : 'sidebar',
                icon: mode.icon,
                run: () => _show(mode),
              ),
            for (final profile in profileStore.profiles)
              if (profile.id != profileStore.activeId)
                (
                  label: 'Switch to ${profile.name}',
                  detail: 'profile',
                  icon: Icons.person_outline,
                  run: () => profileStore.select(profile.id),
                ),
          ],
        ],
      ),
    ];
  }

  /// The files open in a tab, then every file of the workspace by name, those
  /// only once something is typed.
  Iterable<PaletteEntry> _paletteFiles(
    List<ShellTab> tabs,
    Set<String?> open,
    HostProfile? host,
    FilesModeController? files,
    bool typed,
  ) sync* {
    for (final tab in tabs) {
      final path = tab.path;
      if (path == null) continue;
      final place = widget.home.placeOf(tab.hostId!, path);
      yield (
        label: RemotePath.basename(path),
        detail: place == null ? 'recent' : 'recent · ${place.project}',
        icon: tab.icon,
        run: tab.select,
      );
    }
    if (host == null || files == null || !typed) return;
    for (final file in files.names()) {
      if (open.contains(file.path)) continue;
      yield (
        label: RemotePath.basename(file.path),
        detail: file.folder.isEmpty
            ? file.project.name
            : '${file.project.name} · ${file.folder}',
        icon: Icons.insert_drive_file_outlined,
        run: () {
          widget.home.openProject(file.project.id);
          widget.onOpenFile(host, file.path);
        },
      );
    }
  }

  Future<void> _addHost() async {
    final add = widget.onAddHost;
    if (add != null) return add();
    await showHostEditor(
      context,
      HostEditPage(
        repository: widget.repository,
        secrets: widget.secrets,
        notifyKeys: widget.sessions.notifyKeys,
      ),
    );
  }

  void _settings() => openSettings(
    Navigator.of(context),
    notifyKeys: widget.sessions.notifyKeys,
  );

  /// The download icon: what there is to update to, by the icon; with
  /// nothing known of yet, a check.
  Future<void> _update(BuildContext icon) async {
    final update = updateAvailable.value;
    if (update == null) return checkForUpdates(context);
    final box = icon.findRenderObject()! as RenderBox;
    var at = box.localToGlobal(Offset.zero);
    // A card under a header starts below it, not over it.
    if (at.dy < MediaQuery.sizeOf(context).height / 2) {
      at += Offset(0, box.size.height);
    }
    await showUpdatePopover(context, update, at: at);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return LayoutBuilder(
      builder: (context, box) {
        final beside = _beside = box.maxWidth >= V2Shell.narrowBelow;
        _roomy = box.maxWidth >= V2Shell.roomyFrom;
        // A window made narrow keeps what the user was looking at.
        if (_wasBeside && !beside) _tabsShown = true;
        _wasBeside = beside;
        // Windows and Linux draw the window's buttons over the strip's own
        // right end, so the panel stays flush there.
        final inset = beside && !drawsWindowButtons;
        // The toasts keep to the page's own column, clear of the sidebar and
        // its rail: centred on the whole window they lay over Settings' back
        // button and the terminal's first columns.
        ToastLayer.leftInset(
          context,
          !beside
              ? 0
              : _railed
              ? _railWidth(titleBar.value.inset)
              : V2Shell.width,
        );
        final radius = BorderRadius.circular(inset ? 10 : 0);
        final row = Row(
          children: [
            if (!beside)
              const SizedBox.shrink()
            else
              SafeArea(
                right: false,
                child: _railed ? _rail(context) : _sidebar(context),
              ),
            Expanded(
              child: Padding(
                padding: inset
                    ? const EdgeInsets.fromLTRB(0, 8, 8, 8)
                    : EdgeInsets.zero,
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    border: inset ? Border.all(color: p.border) : null,
                  ),
                  child: ClipRRect(
                    borderRadius: radius,
                    child: _panel(context, beside),
                  ),
                ),
              ),
            ),
          ],
        );
        final shell = Material(
          color: p.sidebar,
          child: PopScope(
            // Hosts is where back leaves the app, as ever.
            canPop:
                beside ||
                (_tabsShown ? _activeTab().isEmpty : _from == null) ||
                _drawerOpen(context),
            onPopInvokedWithResult: _back,
            child: _backdrop(p, row, beside: beside),
          ),
        );
        // The sidebar and the strip are the title bar's own. Always wrapped:
        // a wrapper that came and went with the width would build the tabs
        // anew, and every page would lose what was open in it.
        return MediaQuery.removePadding(
          context: context,
          removeTop: beside && drawsInTitleBar,
          child: shell,
        );
      },
    );
  }

  /// Behind the sidebar and the card, in the Spaces look: the window tinted
  /// by the space's own colour, flat when Settings asks for solid panels. A
  /// phone has no sidebar and none of it; another colour theme keeps its
  /// sidebar's colour. Always the one box, so switching never rebuilds the
  /// tabs.
  Widget _backdrop(TermulPalette p, Widget child, {required bool beside}) =>
      ListenableBuilder(
        listenable: Listenable.merge([reduceTransparency, profileStore]),
        child: child,
        builder: (context, child) => DecoratedBox(
          key: const ValueKey('space-backdrop'),
          decoration: beside && appTheme.value.scheme.id == 'spaces'
              ? spacesBackdrop(
                  p,
                  profileStore.active.colour.color,
                  solid: reduceTransparency.value,
                )
              : const BoxDecoration(),
          child: child,
        ),
      );

  /// The tabs, and on a phone the mode screen in their place, with the header
  /// and the mode bar round it and round Hosts. The tabs stay at the same
  /// place in the tree at every width, so their shells live through a resize.
  Widget _panel(BuildContext context, bool beside) {
    final phone = !beside;
    final shown = beside || _tabsShown;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    // Over a tab the screen is all its own, as a shell needs it: the header
    // and the mode bar are Hosts' and the modes'.
    final chrome = phone && (!shown || _activeTab().isEmpty);
    final bar = chrome && keyboard == 0;
    return Column(
      children: [
        if (chrome) _titled(_header(context)) else const SizedBox.shrink(),
        // Keyed: the header and the bar come and go, both at once over a tab,
        // and the tabs between them must not be built anew for it.
        Expanded(
          key: const ValueKey('v2-body'),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Visibility, not Offstage alone: a page asks it whether it is
              // on screen.
              Visibility(
                visible: shown,
                maintainState: true,
                child: ExcludeFocus(
                  excluding: !shown,
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: chrome,
                    removeBottom: bar,
                    child: ShellScope(
                      beside: beside,
                      headed: chrome,
                      showGit: _showGit,
                      showFolder: _showFolder,
                      openPalette: beside ? _palette : null,
                      besidePages: beside ? _besidePages : null,
                      panelButton: beside
                          ? RightPanelButton(controller: _right)
                          : null,
                      toModes: _showModes,
                      child: widget.child,
                    ),
                  ),
                ),
              ),
              if (!shown)
                ColoredBox(
                  color: TermulThemeData.of(context).palette.sidebar,
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: true,
                    removeBottom: bar,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(10, 0, 10, keyboard),
                      child: ShellScope(
                        beside: false,
                        child: Builder(
                          builder: (context) => _modeBody(context, phone: true),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (bar)
          // Over Hosts none of the four is the screen.
          PhoneModeBar(mode: shown ? null : _mode, onMode: _show)
        else
          const SizedBox.shrink(),
      ],
    );
  }

  /// The header as a narrow desktop window's title bar: its empty space, and
  /// the band over it, move the window.
  Widget _titled(Widget header) => Stack(
    children: [
      if (drawsInTitleBar)
        const Positioned.fill(
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: dragWindow,
          ),
        ),
      header,
    ],
  );

  Widget _header(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.sessions, profileStore, widget.home]),
    builder: (context, _) {
      final where = _where();
      final chats = [
        for (final session in widget.sessions.sessions)
          if (session.chatOpen && profileStore.shows(session.host.profileId))
            session.chat,
      ];
      Widget header(bool needsYou) => PhoneHeader(
        tabs: shellTabs(widget.sessions).length,
        needsYou: needsYou,
        // Workspace and project say enough beside the profile's avatar.
        field: Breadcrumb(
          crumbs: [if (where.length < 2) profileStore.active.name, ...where],
          focused: _paletteOpen,
          onTap: _palette,
        ),
        onProfiles: (avatar) => unawaited(
          showProfileSheet(
            context,
            waiting: widget.home.waiting,
            onDelete: widget.onDeleteProfile,
            onUpdates: () => unawaited(_update(avatar)),
            onReport: () => unawaited(showBugReport(this.context)),
            onSettings: _settings,
          ),
        ),
        // Open tabs on a phone; a narrow desktop window lists them in Home.
        onTabs: () {
          if (!widget.tabs.openTabs()) _show(SidebarMode.home);
        },
      );
      return ListenableBuilder(
        listenable: Listenable.merge(chats),
        builder: (context, _) =>
            header(chats.any((chat) => chat.progress?.waitingFor != null)),
      );
    },
  );

  Widget _modeBody(BuildContext context, {bool phone = false}) =>
      (phone ? _mode : _sideMode) == SidebarMode.home
      ? ListenableBuilder(
          listenable: Listenable.merge([
            widget.sessions,
            profileStore,
            widget.home,
          ]),
          builder: (context, _) => HomeMode(
            sessions: widget.sessions,
            tabs: widget.tabs,
            store: widget.home,
            onOpenAgent: widget.onOpenAgent,
            onOpenTerminal: widget.onOpenTerminal,
            noHosts: _noHosts(),
            onAddHost: _addHost,
            listShells: phone,
          ),
        )
      : _bodies[phone ? _mode : _sideMode]!.build(context);

  /// The right panel beside the pages: [FilesModeBody] and [GitModeBody], the
  /// sidebar's own, on its host, workspace and project.
  Widget _besidePages(Widget pages) => RightPanelFrame(
    controller: _right,
    pages: pages,
    panel: (context) => RightPanel(
      tab: _right.tab,
      changes: (_bodies[SidebarMode.git]! as GitModeBody).changes,
      onTab: _right.select,
      files: _bodies[SidebarMode.files]!.build(context),
      git: _bodies[SidebarMode.git]!.build(context),
    ),
  );

  /// The band beside the Mac's window buttons: it moves the window.
  Widget _band({required Widget child}) => SizedBox(
    height: 40,
    child: Stack(
      children: [
        if (drawsInTitleBar)
          const Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: dragWindow,
            ),
          ),
        child,
      ],
    ),
  );

  Widget _spot(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    bool on = false,
  }) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      selected: on,
      child: Container(
        decoration: BoxDecoration(
          color: on ? p.selection : null,
          borderRadius: BorderRadius.circular(8),
        ),
        child: TuiIconButton(
          icon: '·',
          data: icon,
          color: on ? p.accent : p.dim,
          size: 32,
          tooltip: tooltip,
          onPressed: onPressed,
        ),
      ),
    );
  }

  Widget _search(BuildContext context) => _spot(
    context,
    icon: Icons.search,
    tooltip: defaultTargetPlatform == TargetPlatform.macOS
        ? 'Search ⌘P'
        : 'Search Ctrl+P',
    on: _paletteOpen,
    onPressed: _palette,
  );

  /// The rail's stand-in for the sidebar's field: the machine's glyph wearing
  /// the profile's colour.
  Widget _machine(BuildContext context) => ListenableBuilder(
    key: _machineButton,
    listenable: Listenable.merge([widget.sessions, profileStore, widget.home]),
    builder: (context, _) {
      final p = TermulThemeData.of(context).palette;
      final host = _noHosts() ? null : widget.home.host;
      final place = [
        host?.displayName ?? 'No machine',
        ?(host == null ? null : widget.home.workspace?.name),
      ].join(' › ');
      return Stack(
        children: [
          Container(
            decoration: BoxDecoration(
              color: (p.isLight ? p.panel : p.surface).withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(8),
            ),
            foregroundDecoration: _picking
                ? BoxDecoration(
                    border: Border.all(color: p.accent, width: 1.5),
                    borderRadius: BorderRadius.circular(8),
                  )
                : null,
            child: _spot(
              context,
              icon: host == null || isLocalHostId(host.id)
                  ? Icons.desktop_windows_outlined
                  : Icons.dns_outlined,
              tooltip: '$place  $machinePickerChord',
              on: _picking,
              onPressed: () {
                logTap(context, 'Machine button', 'button');
                _pick();
              },
            ),
          ),
          Positioned(
            right: 1,
            bottom: 1,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  color: p.sidebar,
                  shape: BoxShape.circle,
                ),
                child: ProfileDot(profileStore.active.colour, size: 8),
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _toggle(BuildContext context) => _spot(
    context,
    icon: Icons.view_sidebar_outlined,
    tooltip: _railed ? 'Show sidebar' : 'Hide sidebar',
    onPressed: () => _setCollapsed(!_railed),
  );

  Widget _updates(BuildContext context) => ValueListenableBuilder(
    valueListenable: updateAvailable,
    builder: (context, update, _) => Stack(
      children: [
        Builder(
          builder: (icon) => _spot(
            context,
            icon: Icons.file_download_outlined,
            tooltip: update == null
                ? 'Check for updates'
                : 'Update ${update.version}',
            onPressed: () => _update(icon),
          ),
        ),
        if (update != null)
          Positioned(
            top: 4,
            right: 4,
            child: IgnorePointer(
              child: Container(
                key: const ValueKey('update-badge'),
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: TermulThemeData.of(context).palette.red,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _gear(BuildContext context) => _spot(
    context,
    icon: Icons.settings_outlined,
    tooltip: 'Settings',
    onPressed: _settings,
  );

  /// A well on the sidebar: white on the light glass, whose own colour the
  /// surface is.
  BoxDecoration _well(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return BoxDecoration(
      color: (p.isLight ? p.panel : p.surface).withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(10),
    );
  }

  Widget _sidebar(BuildContext context) {
    final body = _modeBody(context);
    return SizedBox(
      width: V2Shell.width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _band(
            child: Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [_search(context), _toggle(context)],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
            child: ListenableBuilder(
              listenable: Listenable.merge([
                widget.sessions,
                profileStore,
                widget.home,
              ]),
              builder: (context, _) {
                final host = _noHosts() ? null : widget.home.host;
                return PlaceField(
                  key: _field,
                  colour: profileStore.active.colour,
                  machine: host?.displayName ?? 'No machine',
                  workspace: host == null ? null : widget.home.workspace?.name,
                  focused: _picking,
                  onTap: _pick,
                  onMenu: _fieldMenu,
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: _well(context),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final mode in _sideModes)
                    Expanded(
                      child: _spot(
                        context,
                        icon: mode.icon,
                        tooltip: mode.label,
                        on: mode == _sideMode,
                        onPressed: () => _show(mode),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: body,
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: _well(context),
              child: Row(
                children: [
                  _updates(context),
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: ListenableBuilder(
                          listenable: widget.home,
                          builder: (context, _) => ProfileDots(
                            onDelete: widget.onDeleteProfile,
                            waiting: widget.home.waiting,
                          ),
                        ),
                      ),
                    ),
                  ),
                  _gear(context),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static double _railWidth(double inset) =>
      inset - 8 > V2Shell.railWidth ? inset - 8 : V2Shell.railWidth;

  Widget _rail(BuildContext context) => ValueListenableBuilder(
    valueListenable: titleBar,
    builder: (context, measured, _) => SizedBox(
      // Wide enough that the panel starts clear of the Mac's buttons.
      width: _railWidth(measured.inset),
      child: Column(
        children: [
          _band(child: const SizedBox.expand()),
          Expanded(
            child: Container(
              width: 48,
              margin: const EdgeInsets.only(top: 8, bottom: 10),
              padding: const EdgeInsets.symmetric(vertical: 6),
              decoration: _well(context),
              child: Column(
                children: [
                  _toggle(context),
                  _search(context),
                  Container(
                    key: const ValueKey('rail divider'),
                    width: 24,
                    height: 1,
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    color: TermulThemeData.of(context).palette.border,
                  ),
                  _machine(context),
                  const SizedBox(height: 8),
                  // The modes and the dots scroll where the window is short,
                  // as a phone's on its side.
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, room) => SingleChildScrollView(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: room.maxHeight,
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                children: [
                                  for (final mode in _sideModes)
                                    _spot(
                                      context,
                                      icon: mode.icon,
                                      tooltip: mode.label,
                                      on: mode == _sideMode,
                                      onPressed: () => _show(mode),
                                    ),
                                ],
                              ),
                              ListenableBuilder(
                                listenable: widget.home,
                                builder: (context, _) => ProfileDots(
                                  vertical: true,
                                  onDelete: widget.onDeleteProfile,
                                  waiting: widget.home.waiting,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  _updates(context),
                  _gear(context),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// A phone's ⌘P field: where the user is, beside the profile's avatar. Too
/// narrow for all of it, the front goes first and the last is cut short.
class Breadcrumb extends StatelessWidget {
  const Breadcrumb({
    super.key,
    required this.crumbs,
    required this.onTap,
    this.focused = false,
  });

  /// Its palette is open: the field wears a focus ring.
  final bool focused;

  final List<String> crumbs;
  final VoidCallback onTap;

  static const _separator = '  ›  ';

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final dim = Theme.of(context).textTheme.bodyMedium!
        .copyWith(fontSize: 13, color: p.dim);
    final last = dim.copyWith(color: p.text, fontWeight: FontWeight.w600);
    final scaler = MediaQuery.textScalerOf(context);
    double widthOf(String text, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    return Semantics(
      container: true,
      button: true,
      label: 'Search, ${crumbs.join(' › ')}',
      excludeSemantics: true,
      child: Material(
        color: p.surface.withValues(alpha: 0.7),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: focused
              ? BorderSide(color: p.accent, width: 1.5)
              : BorderSide.none,
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, room) {
                        var from = 0;
                        double need() =>
                            widthOf(
                              [
                                for (final crumb in crumbs.sublist(
                                  from,
                                  crumbs.length - 1,
                                ))
                                  '$crumb$_separator',
                              ].join(),
                              dim,
                            ) +
                            widthOf(crumbs.last, last);
                        while (from < crumbs.length - 1 &&
                            need() > room.maxWidth) {
                          from++;
                        }
                        return Text.rich(
                          TextSpan(
                            children: [
                              for (final crumb in crumbs.sublist(
                                from,
                                crumbs.length - 1,
                              ))
                                TextSpan(text: '$crumb$_separator'),
                              TextSpan(text: crumbs.last, style: last),
                            ],
                          ),
                          style: dim,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(Icons.search, size: 16, color: p.dim),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
