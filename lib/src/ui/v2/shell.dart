import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../agent/agent_focus.dart';
import '../../agent/workspace.dart';
import '../../chat/claude_chat.dart' show ClaudeChat;
import '../../data/host_repository.dart';
import '../../data/profile_store.dart';
import '../../data/secret_store.dart';
import '../../db/db_session.dart';
import '../../files/file_browser.dart' show RemotePath;
import '../../files/transfers.dart';
import '../../git/git_diff.dart';
import '../../models/host_profile.dart';
import '../../platform.dart';
import '../../session/session_manager.dart';
import '../../telemetry/tap_log.dart';
import '../../update/updater.dart';
import '../bug_report.dart';
import '../chat_page.dart' show ChatPage;
import '../host_edit_page.dart';
import '../right_click.dart';
import '../tab_order.dart';
import '../settings_page.dart'
    show SettingsTabHost, openSettings, reduceTransparency, settingsTabHosts;
import '../tabs_shell.dart';
import '../db_browser_page.dart' show DbOpener;
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_look.dart';
import '../termul/tui_menu.dart';
import '../termul/tui_on_colour.dart';
import '../termul/tui_side_panel.dart';
import '../termul/tui_slide_over.dart';
import '../title_bar.dart';
import '../toast.dart' show ToastLayer, showToast;
import '../update_dialog.dart';
import 'agent_tab.dart';
import 'database_body.dart';
import 'files_body.dart';
import 'files_controller.dart';
import 'git_body.dart';
import 'home_list.dart';
import 'home_mode.dart';
import 'home_store.dart';
import 'machine_picker.dart';
import 'palette.dart';
import 'phone_chrome.dart';
import 'profile_bar.dart';
import 'right_panel.dart';
import 'shell_scope.dart';
import 'sidebar_mode.dart';
import 'sidebar_row.dart';
import 'transfer_dock.dart';
import 'update_popover.dart';

/// What the app's keys ask of a window's sidebar.
class V2ShellController {
  _V2ShellState? _state;

  /// Opens the ⌘K palette. False before the shell is up.
  bool openPalette() => _state?._palette() ?? false;

  /// ⌘O and ⌘P: the machine and workspace picker. False before the shell is up.
  bool openPicker() => _state?._pick() ?? false;

  /// The saved databases, one to open picked, as New Tab's menu offers them.
  void pickDatabase() => _state?._pickDatabase();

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

  /// The panel as a page over a phone's agent screen (#1284).
  Future<void> openAgentPanel(AgentPanelAsk ask) async =>
      _state?._openAgentPanel(ask);

  /// Whether that page is up, and "Open in Git" is its Git tab's.
  bool get agentPanelUp => _state?._agentPanel != null;

  /// The mode screen in the tabs' place, as ‹ on a phone's tab bar.
  void showModes() => _state?._showModes();

  /// The right panel's key on a tab with no panel: on to the last tab that
  /// has one. False where there is no panel, or the tab showing has its own.
  bool askPanel() {
    final state = _state;
    if (state == null || !state._beside || state._right.offered) return false;
    state._showPanel(state._right.tab);
    return true;
  }

  /// ⌘B: hides or shows the sidebar. False where there is none.
  bool toggleSidebar() {
    final state = _state;
    if (state == null || !state._hasSidebar) return false;
    state._toggleSidebar();
    return true;
  }

  /// The sidebar on the machine picked, where one stands beside the tabs.
  void showPlace() {
    final state = _state;
    if (state != null && state._beside) state._showPlace();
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
    this.onNewTab,
    this.onNewTerminal,
    this.onOpenSession,
    this.onAgentWindow,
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

  /// New Tab's launcher, a new terminal of no project, and a tab on one that
  /// is there: see [HomeMode].
  final void Function(HostProfile host)? onNewTab;
  final void Function(HostProfile host)? onNewTerminal;
  final void Function(HostProfile host, String session)? onOpenSession;

  /// An agent with no tab in a window of its own: see [HomeMode].
  final void Function(HostProfile host, AgentFocus focus)? onAgentWindow;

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

  /// Room left on the card's right edge beside the docked sidebar when the
  /// window buttons are not over the strip.
  static const _cardInset = 8.0;

  /// Below this the sidebar starts hidden, leaving the page the room it is
  /// laid out for. Sized so the docked sidebar and the card's widest side
  /// list ([ChatPage.wideFrom]) both fit, so widening the window never hides a
  /// side list that a narrower window showed.
  static const roomyFrom = width + _cardInset + ChatPage.wideFrom;
  static const width = 256.0;
  static const collapsedKey = 'sshbox.v2.sidebar.collapsed';

  /// A tablet's sidebar kept open beside the tabs.
  static const dockedKey = 'sshbox.v2.sidebar.docked';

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
    // A page pushed over the shell runs this; a menu or a dialog does not.
    final covered = ModalRoute.of(context)?.secondaryAnimation;
    if (covered != _covered) {
      _covered?.removeStatusListener(_onCover);
      _covered = covered?..addStatusListener(_onCover);
    }
  }

  Animation<double>? _covered;

  void _onCover(AnimationStatus _) => setState(() {});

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

  /// The mode screen of a narrow window.
  SidebarMode _mode = SidebarMode.home;

  /// Beside the tabs the sidebar is on Home, not on a machine.
  bool _atHome = true;

  static RightPanelTab? _panelTab(SidebarMode mode) => switch (mode) {
    SidebarMode.files => RightPanelTab.files,
    SidebarMode.git => RightPanelTab.git,
    _ => null,
  };

  final _right = RightPanelController();
  final _agents = AgentPanes();

  /// The phone's agent screen the panel's page is over, while it is.
  AgentPanelAsk? _agentPanel;

  /// That page: there is one, so none is left to show another agent's
  /// machine.
  Route<void>? _panelRoute;

  /// Gives back that agent's connection, while Files and Git read over it.
  VoidCallback? _loan;
  bool _collapsed = false;
  bool _beside = false;

  /// The window has room for the whole sidebar, and whether the user opened
  /// it in one that does not.
  bool _roomy = true;
  bool _opened = false;

  /// A tablet's sidebar opens over the page, and docks where there is room.
  static bool get _tablet => !isDesktop;
  bool _docked = false;

  bool get _hidden =>
      _tablet ? !(_docked && _roomy) : _collapsed || (!_roomy && !_opened);

  /// The user put the sidebar away in a window with room for it. A Mac's
  /// window buttons go with it then, and only then: a window too narrow for
  /// the sidebar keeps them over the strip, or it would have no way to close.
  bool get _putAway => _roomy && _collapsed;

  /// The hidden sidebar over the page: a pointer at the window's edge brought
  /// it, or a tablet's button.
  bool _over = false;

  /// It has slid all the way in.
  bool _arrived = false;

  /// It is on screen: from being asked for until it has slid all the way out.
  bool _onScreen = false;

  /// The window's view, and its Mac buttons as last asked: shown or not, and
  /// where. A window starts with them in a docked sidebar's row.
  int _view = 0;
  static const _lightsAtFirst = (shown: true, at: lightsInSidebar);
  ({bool shown, Offset at}) _lights = _lightsAtFirst;

  /// The frame left round the card with the sidebar hidden.
  static const _frame = 6.0;

  /// The profile showing's hosts; null until read.
  List<HostProfile>? _hosts;

  bool _paletteOpen = false;
  bool _picking = false;

  /// The sidebar's field, which the picker opens under.
  final _field = GlobalKey();

  /// What the transfer bar says, wherever the window has it.
  late final _transfers = TransferNews(
    transfers,
    announce: (words) {
      if (!mounted) return;
      unawaited(
        SemanticsService.sendAnnouncement(
          View.of(context),
          words,
          Directionality.of(context),
        ),
      );
    },
  );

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

  /// The tabs shown that have the right panel, the last one last.
  final _panelTabs = <String>[];

  /// The floating sidebar, to find the row of the tab on screen in.
  final _floatingKey = GlobalKey();

  /// What slides it, which knows how far it is from its place.
  final _slideKey = GlobalKey<TuiSlideOverState>();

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
            onOpenFile: _openFile,
            actions: _fileActions(),
            panel: () => _panelOf(SidebarMode.files),
            above: _usedByAgent,
          ),
          SidebarMode.git => GitModeBody(
            store: widget.home,
            sessions: widget.sessions,
            noHosts: _noHosts,
            onAddHost: _addHost,
            onOpenDiff: _openDiff,
            onOpenTerminal: _gitTerminal(),
            panel: () => _panelOf(SidebarMode.git),
            editedByAgent: (hostId) => {
              for (final file in _shownAgent(hostId)?.changed ?? const [])
                file.path,
            },
          ),
          SidebarMode.database => DatabaseModeBody(
            store: widget.home,
            sessions: widget.sessions,
            repository: widget.repository,
            secrets: widget.secrets,
            open:
                widget.openDatabase ??
                (
                  db, {
                  required confirmHostKey,
                  required onSignIn,
                  required askSecret,
                }) => DbSession.open(
                  db,
                  secrets: widget.secrets,
                  confirmHostKey: confirmHostKey,
                  onSignIn: onSignIn,
                  askSecret: askSecret,
                ),
            // This computer's header stands for no saved host here: a
            // connection to it is listed under its own heading.
            noHosts: () => _hosts?.isEmpty ?? false,
          ),
          _ => PlaceholderModeBody(mode),
        },
  };

  DatabaseModeBody get _database =>
      _bodies[SidebarMode.database]! as DatabaseModeBody;

  /// This computer is a host of its own, saved or not.
  bool _noHosts() => (_hosts?.isEmpty ?? false) && !widget.home.onMachine;

  @override
  void initState() {
    super.initState();
    widget.controller?._state = this;
    profileStore.addListener(_loadHosts);
    tabLayout.addListener(_onLayout);
    widget.sessions.addListener(_offer);
    widget.sessions.addListener(_follow);
    widget.sessions.askedAgain.addListener(_askedAgain);
    _offer();
    _seen = _activeTab();
    _atHome = _seen.isEmpty;
    _known = {for (final tab in shellTabs(widget.sessions)) tab.id};
    widget.repository.changes.addListener(_loadHosts);
    _loadHosts();
    _loadCollapsed();
    FocusManager.instance.addEarlyKeyEventHandler(_onEscape);
    _agents.onToggle = _right.toggle;
    _agents.isPage = () => _right.paged;
    _right.addListener(_onPage);
    unawaited(_right.load());
    // Listening from the start, for an end nothing on screen showed.
    _transfers;
  }

  /// The transfer bar was pressed: the Transfers page, what failed now seen.
  void _openTransfers() {
    _transfers.dismiss();
    // Already the tab showing, nothing turns that would uncover it from
    // under a phone's mode screen.
    final there = widget.sessions.transfersActive;
    widget.sessions.showTransfers(select: true);
    setState(() {
      _over = false;
      if (there) _uncover();
    });
  }

  /// The panel is there for the tab showing, or not, at once: before anything
  /// is drawn of it.
  void _offer() =>
      _right.offer(panelShowing(widget.sessions) != PanelOffer.none);

  /// The panel showed as a page at the last look.
  bool _paged = false;

  /// The page covers the tab on screen: Files and Git go where that tab is.
  void _onPage() {
    if (_right.paged == _paged) return;
    setState(() => _paged = _right.paged);
    if (_paged) {
      _followTab();
      _followProject();
    }
    _tellPanel();
    // The sidebar's connection is its own, and may not be up yet. Nobody
    // asked for this one: it puts no question for a password, and Files and
    // Git say what they need.
    if (_paged && !widget.home.connected) {
      unawaited(widget.home.ensureConnected(context, ask: false));
    }
  }

  /// Tells Files and Git which tab they are beside, or over; a phone's screens
  /// follow none.
  void _tellPanel() {
    if (_agentPanel case final ask?) {
      return widget.home.onTab((
        host: ask.hostId,
        agent: (workspace: ask.workspaceId, tab: ask.tabId),
        folder: null,
        tmux: null,
      ));
    }
    final tab = _beside || _right.paged
        ? shellTabs(widget.sessions).where((tab) => tab.active).firstOrNull
        : null;
    final host = tab?.hostId;
    if (tab != null && tab.panel != PanelOffer.none) {
      _panelTabs
        ..remove(tab.id)
        ..add(tab.id);
    }
    widget.home.onTab(
      host == null
          ? null
          : (host: host, agent: tab!.agent, folder: tab.folder, tmux: tab.tmux),
    );
  }

  /// Opens the panel on [which]; where the tab showing has none, on the last
  /// tab that does. False, and said, where no open tab does.
  bool _showPanel(RightPanelTab which) {
    if (_right.offered) {
      _right.show(which);
      return true;
    }
    final open = {
      for (final tab in shellTabs(widget.sessions))
        if (tab.panel != PanelOffer.none) tab.id: tab,
    };
    final last =
        _panelTabs.reversed.map((id) => open[id]).nonNulls.firstOrNull ??
        open.values.lastOrNull;
    if (last == null) {
      showToast(context, 'No open tab has Files or Git');
      return false;
    }
    last.select();
    // After the switch is looked at, which would take a panel over the card
    // away again.
    scheduleMicrotask(() {
      if (mounted) _right.show(which);
    });
    return true;
  }

  @override
  void dispose() {
    if (widget.controller?._state == this) widget.controller?._state = null;
    final navigator = _navigator;
    if (navigator != null && settingsTabHosts[navigator] == this) {
      settingsTabHosts[navigator] = null;
    }
    profileStore.removeListener(_loadHosts);
    tabLayout.removeListener(_onLayout);
    FocusManager.instance.removeEarlyKeyEventHandler(_onEscape);
    _covered?.removeStatusListener(_onCover);
    if (_lights != _lightsAtFirst) {
      placeWindowLights(_lightsAtFirst.shown, _lightsAtFirst.at, _view);
    }
    widget.sessions.removeListener(_offer);
    widget.sessions.removeListener(_follow);
    widget.sessions.askedAgain.removeListener(_askedAgain);
    widget.repository.changes.removeListener(_loadHosts);
    _transfers.dispose();
    for (final body in _bodies.values) {
      body.dispose();
    }
    _right.dispose();
    _agents.dispose();
    _revealing?.cancel();
    super.dispose();
  }

  void _onLayout() => setState(() {});

  /// The sidebar's rows are the window's tabs, and none are on top: Vertical,
  /// off a phone, with the sidebar in its place, hidden or over the page
  /// (#1139).
  bool get _listsTabs =>
      (_beside || isDesktop) && tabLayout.value == TabLayout.vertical;

  /// A narrow desktop window has a sidebar over the page where it lists the
  /// tabs, and no other.
  bool get _hasSidebar => _beside || _listsTabs;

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
    final tab = shellTabs(widget.sessions)
        .where((tab) => tab.active)
        .firstOrNull;
    setState(() {
      _seen = now;
      // Picked: a tablet's sidebar gets out of the way, and a narrow
      // window's.
      if (_tablet || !_beside) _over = false;
      // Hosts is Home; a tab of a machine is on it; Settings and Transfers
      // are neither.
      if (now.isEmpty) {
        _atHome = true;
      } else if (tab != null && tab.hostId != null && !tab.database) {
        _atHome = false;
      }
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
    if (_hasSidebar) _followTab();
    _followProject();
    if (now != before) _tellPanel();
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
      return widget.home.follow(agent.hostId, agent.workspaceId, true);
    }
    final db = widget.sessions.activeDb;
    if (db != null) return widget.home.follow(db.db.hostId);
    final hostId = tab.hostId;
    if (hostId == null) return;
    final workspace = widget.home
        .placeOfTab(hostId, folder: tab.folder, tmux: tab.tmux)
        ?.workspace;
    widget.home.follow(
      hostId,
      // A terminal's session may name one that is gone.
      widget.home.workspacesOf(hostId).any((w) => w.id == workspace)
          ? workspace
          : null,
    );
  }

  /// The project picked in the sidebar is the one of the tab showing, so that
  /// the tab has its row; All projects stays.
  void _followProject() {
    final tab = shellTabs(widget.sessions)
        .where((tab) => tab.active)
        .firstOrNull;
    final hostId = tab?.hostId;
    if (tab == null || hostId == null) return;
    final place = widget.home.placeOfTab(
      hostId,
      agent: tab.agent,
      folder: tab.folder,
      tmux: tab.tmux,
    );
    if (place != null) widget.home.followProject(hostId, place);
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
    if (_over) return _closeOver();
    if (_right.paged) return _right.close();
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
    widget.home.show(profile, hosts, saved);
    setState(() => _hosts = hosts);
  }

  Future<void> _loadCollapsed() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        _collapsed = prefs.getBool(V2Shell.collapsedKey) ?? false;
        _docked = prefs.getBool(V2Shell.dockedKey) ?? false;
      });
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

  Future<void> _setDocked(bool docked) async {
    setState(() {
      _docked = docked;
      _over = false;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(V2Shell.dockedKey, docked);
  }

  void _toggleSidebar() {
    if (!_beside) {
      _over ? _closeOver() : _openOver();
    } else if (!_tablet) {
      _over = false;
      unawaited(_setCollapsed(!_hidden));
    } else if (!_hidden) {
      unawaited(_setDocked(false));
    } else if (_over) {
      _closeOver();
    } else {
      _openOver();
    }
  }

  /// Asked for something the sidebar holds: it comes where it can be seen.
  void _reveal() {
    if (!mounted || !_hidden) return;
    if (_tablet) {
      _openOver();
    } else {
      unawaited(_setCollapsed(false));
    }
  }

  void _openOver() {
    // A soft keyboard would cover the sidebar's foot.
    if (_tablet) FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _over = true);
  }

  void _closeOver() {
    if (_over) setState(() => _over = false);
  }

  Timer? _revealing;

  /// The sidebar over the page, at the row of the tab on screen.
  void _openAtTab() {
    _openOver();
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealTab());
    // Once more: a shell's row grows a line as its folder is read.
    _revealing?.cancel();
    _revealing = Timer(const Duration(milliseconds: 300), _revealTab);
  }

  void _revealTab() {
    final sidebar = _floatingKey.currentContext;
    if (!mounted || sidebar == null) return;
    Element? row;
    void look(Element element) {
      if (row != null) return;
      final widget = element.widget;
      // A project picked is marked too, and is no tab's row.
      if (widget is SidebarRow &&
          widget.selected &&
          widget.logName != 'Project' &&
          widget.logName != 'All projects') {
        row = element;
        return;
      }
      element.visitChildren(look);
    }

    sidebar.visitChildElements(look);
    if (row case final row?) {
      unawaited(Scrollable.ensureVisible(row, alignment: .5));
    }
  }

  KeyEventResult _onEscape(KeyEvent event) {
    if (!_over ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return KeyEventResult.ignored;
    }
    _closeOver();
    return KeyEventResult.handled;
  }

  /// A pointer at the left edge brings the hidden sidebar, and one out on the
  /// page takes it away. What is opened over it, a menu, keeps it.
  void _pointer(double x) {
    if (!(_beside ? _hidden : _listsTabs)) return;
    if (!_over && x <= _frame) {
      setState(() => _over = true);
    } else if (_over && x > _frame + V2Shell.width + 16) {
      setState(() => _over = false);
    }
  }

  /// The red button's middle over the hidden sidebar come in as a card.
  static const _lightsOverCard = Offset(
    _frame + lightsInset,
    _frame + lightsInset,
  );

  /// Where the Mac's buttons stand: over the card once it is there, in a
  /// docked sidebar's row, else in the middle of the strip's or the band's
  /// height, inside the card's frame where the page has one. [covered] is a
  /// page over the shell.
  Offset _lightsAt(bool beside, {required bool covered}) {
    if (covered) return lightsInBand;
    if (_arrived) return _lightsOverCard;
    if (!beside) return lightsInBand;
    if (_hidden) return lightsInBand + const Offset(_frame, _frame);
    return lightsInSidebar;
  }

  /// A Mac's three window buttons go and come with its sidebar, and stand
  /// where it has them. They do not ride its slide: the runner hears of a
  /// place a frame or more late and draws apart from Flutter, so they would
  /// slip about on the card. They come once it has arrived and go as it
  /// starts to leave.
  void _showLights(BuildContext context, bool shown, Offset at) {
    final lights = (shown: shown, at: at);
    if (!hasWindowLights || lights == _lights) return;
    _lights = lights;
    final view = _view = View.of(context).viewId;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => placeWindowLights(shown, at, view),
    );
  }

  /// Where the tab showing is: its workspace and project for a file in one,
  /// else its own name, else Hosts.
  List<String> _where() {
    final tab = shellTabs(widget.sessions)
        .where((tab) => tab.active && !tab.terminal)
        .firstOrNull;
    if (tab == null) return const ['Home'];
    final path = tab.path;
    final place = path == null ? null : widget.home.placeOf(tab.hostId!, path);
    // A file's tab is named for its host: the file says more.
    return place == null
        ? [path == null ? tab.label : RemotePath.basename(path)]
        : [place.workspace, place.project];
  }

  /// Shows [mode]'s screen on a phone. Beside the tabs, Files and Git open the
  /// right panel, and the rest is Home, which has the databases.
  void _show(SidebarMode mode) {
    if (_beside) {
      if (_panelTab(mode) case final tab?) {
        _showPanel(tab);
        return;
      }
    }
    setState(() {
      _mode = mode;
      _tabsShown = false;
      _from = null;
    });
    if (!_beside) return;
    _goHome();
    // After the tabs have said what shows, which would close it again.
    scheduleMicrotask(_reveal);
  }

  /// The Hosts page and the sidebar's Home beside it.
  void _goHome() {
    setState(() => _atHome = true);
    widget.sessions.select(null);
  }

  void _goPlace() {
    if (_atHome) setState(() => _atHome = false);
  }

  void _showPlace() {
    _goPlace();
    _reveal();
  }

  void _openMachine(HostProfile host) {
    _goPlace();
    unawaited(widget.home.pickHost(context, host.id));
  }

  bool _searchFiles() {
    // The panel, beside the pages or as the page over them.
    final panel = _beside || _right.paged;
    if (panel && !_showPanel(RightPanelTab.files)) return true;
    if (!panel) _show(SidebarMode.files);
    final files = _bodies[SidebarMode.files]!;
    if (panel) {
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
    // Read before the pick, which may take the page away.
    final paged = _right.paged || _agentPanel != null;
    final home = widget.home;
    await home.pickHost(context, hostId);
    if (!mounted || home.host?.id != hostId) return false;
    home
      ..pickWorkspace(workspaceId)
      ..openProject(projectId);
    // Git says for itself what it cannot read.
    paged ? _right.select(RightPanelTab.git) : _show(SidebarMode.git);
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
      _agentPanel == null && _from?.mode == mode ? _openPanel : null;

  bool _pick() {
    if (_picking) return true;
    // It opens under the sidebar's field, so a sidebar comes first where there
    // is one; a narrow window with none has it in the corner.
    if (_hasSidebar && (!_beside || _hidden) && !_over) {
      _openOver();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_picking) unawaited(_openPicker());
      });
    } else {
      unawaited(_openPicker());
    }
    return true;
  }

  /// What the picker opens under: the sidebar's field, where it comes to
  /// rest if the sidebar is still sliding in.
  Rect? _pickerAnchor() {
    final field = _field.currentContext?.findRenderObject() as RenderBox?;
    if (field == null) return null;
    return field.localToGlobal(Offset.zero).translate(-_slid, 0) & field.size;
  }

  /// How far the sidebar over the page is from its place.
  double get _slid => _slideKey.currentState?.offset ?? 0;

  Future<void> _openPicker() async {
    setState(() => _picking = true);
    final picked = await showMachinePicker(
      context,
      store: widget.home,
      anchor: _pickerAnchor(),
      machineMenu: _machineMenu,
      workspaceMenu: _workspaceMenu,
      onPick: (host, ws) => () {
        _goPlace();
        unawaited(widget.home.pickPlace(context, host.id, ws.id));
      },
      onNewWorkspace: (host) => () {
        _goPlace();
        unawaited(widget.home.createWorkspaceFor(context, host));
      },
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

  void _pickDatabase() {
    // On its way out it is brought back, as for the machine picker: the menu
    // hangs under the field, and its rows need the field to stay.
    if (_onScreen && !_over) _openOver();
    unawaited(
      _database.pickDatabase(
        _field.currentContext ?? context,
        sheet: !_beside,
        slid: () => _slid,
      ),
    );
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
                    if (home.connected) home.statusWords(t),
                    ws.name,
                    p.name,
                  ].join(' · '),
                  icon: Icons.auto_awesome,
                  run: () {
                    home.showProject(p.id);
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
                  _beside ? _showPlace() : _show(SidebarMode.home);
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
              label: 'Home',
              detail: 'dashboard',
              icon: Icons.home_outlined,
              run: _goHome,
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
          widget.home.showProject(file.project.id);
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
        final turned = _wasBeside != beside;
        if (turned) {
          _over = false;
          scheduleMicrotask(() {
            if (mounted) _tellPanel();
          });
        }
        _wasBeside = beside;
        // Where the sidebar can come over the page. Anywhere else it goes at
        // once: docked, it is never on screen twice.
        final floats = beside ? _hidden : _listsTabs;
        if (!floats) _over = false;
        if (!_over) _arrived = false;
        if (!floats || turned) {
          _onScreen = false;
        } else if (_over) {
          _onScreen = true;
        }
        // A page over the shell has no sidebar, and keeps the Mac's buttons.
        // Over the page they come once the sidebar is under them.
        final covered = !(_covered?.isDismissed ?? true);
        _showLights(
          context,
          !beside || !_putAway || _arrived || covered,
          _lightsAt(beside, covered: covered),
        );
        // Windows and Linux draw the window's buttons over the strip's own
        // right end, so the panel stays flush there beside the sidebar.
        // With it hidden the look frames the card on every side.
        final padding = !beside
            ? EdgeInsets.zero
            : _hidden
            ? const EdgeInsets.all(_frame)
            : drawsWindowButtons
            ? EdgeInsets.zero
            : const EdgeInsets.fromLTRB(0, 8, V2Shell._cardInset, 8);
        final framed = padding != EdgeInsets.zero;
        // The toasts keep to the page's own column, clear of the sidebar:
        // centred on the whole window they lay over Settings' back button and
        // the terminal's first columns.
        ToastLayer.leftInset(context, !beside || _hidden ? 0 : V2Shell.width);
        final radius = framed ? TuiFloat.card.radius : BorderRadius.zero;
        final row = Row(
          children: [
            if (!beside || _hidden)
              const SizedBox.shrink()
            else
              SafeArea(right: false, child: _inked()),
            Expanded(
              child: Padding(
                padding: padding,
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    border: framed ? Border.all(color: p.border) : null,
                  ),
                  child: ClipRRect(
                    borderRadius: radius,
                    child: _underPage(beside, _panel(context, beside)),
                  ),
                ),
              ),
            ),
          ],
        );
        // Always the one stack, so the sidebar coming over the page never
        // builds the tabs anew.
        final layers = MouseRegion(
          opaque: false,
          onHover: _tablet ? null : (event) => _pointer(event.localPosition.dx),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // A layer of its own, so a slide over it paints none of it.
              RepaintBoundary(child: row),
              // Turned narrow or wide, it goes at once: the screen there may
              // hold the same list.
              if (floats && !turned) _floating(box.biggest, p),
            ],
          ),
        );
        final shell = Material(
          color: p.sidebar,
          child: PopScope(
            // Hosts is where back leaves the app, as ever.
            canPop:
                !_over &&
                !_paged &&
                (beside ||
                    (_tabsShown ? _activeTab().isEmpty : _from == null) ||
                    _drawerOpen(context)),
            onPopInvokedWithResult: _back,
            child: _onLook(
              layers,
              beside: beside,
              paintKey: const ValueKey('space-backdrop'),
            ),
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

  /// [child] on the profile's look, painted again as it is dragged, or flat
  /// when Settings asks for solid panels. A phone has no sidebar and none of
  /// it. Always the one box, so switching never rebuilds the tabs.
  Widget _onLook(
    Widget child, {
    bool beside = true,
    Key? paintKey,
    TuiFloat? float,
    Rect? window,
  }) => ListenableBuilder(
    listenable: Listenable.merge([reduceTransparency, profileStore.live]),
    child: child,
    builder: (context, child) => TuiLookSurface(
      paintKey: paintKey,
      look: beside ? _paint(context) : null,
      solid: reduceTransparency.value,
      float: float,
      window: window,
      child: child!,
    ),
  );

  LookPaint _paint(BuildContext context) =>
      lookPaint(profileStore.active.look, Theme.of(context).brightness);

  /// The sidebar in the look's ink.
  Widget _inked() => ListenableBuilder(
    listenable: profileStore.live,
    child: Builder(builder: _sidebar),
    builder: (context, child) {
      final paint = _paint(context);
      return TuiOnColour(
        ink: paint.ink,
        child: TuiSidebarGround(fill: tuiHardestFill(paint), child: child!),
      );
    },
  );

  /// The hidden sidebar over the page: a card inside the frame under a
  /// pointer, a drawer from the edge on a tablet. It shows the piece of the
  /// [window]'s look that lies under it, as the sidebar beside the page does,
  /// on its way in and out too.
  Widget _floating(Size window, TermulPalette p) {
    final inset = _tablet ? 0.0 : _frame;
    return TuiSlideOver(
      key: _slideKey,
      shown: _over,
      width: V2Shell.width + MediaQuery.paddingOf(context).left,
      inset: inset,
      onArrived: () {
        _arrived = true;
        _showLights(context, true, _lightsOverCard);
      },
      // After the frame: this may come during a build.
      onGone: () => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_over) setState(() => _onScreen = false);
      }),
      scrim: _tablet
          ? Semantics(
              button: true,
              label: 'Close the sidebar',
              onTap: _closeOver,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: _closeOver,
                child: ColoredBox(color: TermulCards.scrim(p)),
              ),
            )
          : null,
      builder: (context, offset, child) => _onLook(
        child,
        float: _tablet ? TuiFloat.drawer : TuiFloat.card,
        window: Offset(-inset - offset, -inset) & window,
      ),
      child: KeyedSubtree(
        key: _floatingKey,
        // A Mac's buttons stand in its top row, which so starts at its top
        // even where a narrow window's pages keep clear of them.
        child: SafeArea(top: !hasWindowLights, right: false, child: _inked()),
      ),
    );
  }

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
    // With no sidebar to stand at the foot of, the transfer bar is at the
    // page's, over the phone's mode bar. A soft keyboard would cover it.
    final docked = (phone || _hidden) && keyboard == 0;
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
                  child: _clearOfTransfers(
                    removeTop: chrome,
                    removeBottom: bar,
                    docked: docked,
                    child: ShellScope(
                      beside: beside,
                      headed: chrome,
                      showGit: _showGit,
                      showFolder: _showFolder,
                      openPalette: beside ? _palette : null,
                      home: widget.home,
                      onMachine: beside && !_atHome,
                      openMachine: beside ? _openMachine : null,
                      besidePages: beside ? _besidePages : null,
                      rightPanel: _right,
                      panelButton: beside || isDesktop
                          ? RightPanelButton(controller: _right)
                          : null,
                      agentPanes: beside || isDesktop ? _agents : null,
                      sidebarButton: _hasSidebar
                          ? Builder(builder: _toggle)
                          : null,
                      sidebarHidden: !beside || _hidden,
                      lightsOverStrip: beside && _hidden && !_putAway,
                      listsTabs: _listsTabs,
                      tabName: _listsTabs && (!beside || _hidden)
                          ? Builder(builder: _tabName)
                          : null,
                      toModes: _showModes,
                      child: widget.child,
                    ),
                  ),
                ),
              ),
              // Not while a phone's page over an agent has its body.
              if (!shown && _agentPanel == null)
                ColoredBox(
                  color: TermulThemeData.of(context).palette.sidebar,
                  child: _clearOfTransfers(
                    removeTop: true,
                    removeBottom: bar,
                    docked: docked,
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
        if (docked)
          // Under the floating sidebar, which has a bar of its own until it
          // is gone: the room is kept, so the page does not jump.
          Visibility(
            visible: !_onScreen,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: _dock(bottom: !bar, sidebar: false),
          )
        else
          const SizedBox.shrink(),
        if (bar)
          // Over Hosts none of the four is the screen.
          PhoneModeBar(mode: shown ? null : _mode, onMode: _show)
        else
          const SizedBox.shrink(),
      ],
    );
  }

  /// [child] without the bottom inset where the mode bar, or the transfer bar
  /// under it, has it. Built again only as the transfer bar comes and goes.
  Widget _clearOfTransfers({
    required bool removeTop,
    required bool removeBottom,
    required bool docked,
    required Widget child,
  }) => ValueListenableBuilder(
    valueListenable: _transfers.shown,
    child: child,
    builder: (context, shown, child) => MediaQuery.removePadding(
      context: context,
      removeTop: removeTop,
      removeBottom: removeBottom || (docked && shown),
      child: child!,
    ),
  );

  /// The transfer bar on the page's own colour. [bottom] keeps it clear of a
  /// phone's gesture bar where nothing is under it.
  Widget _dock({required bool bottom, required bool sidebar}) {
    final bar = TransferDockBar(
      news: _transfers,
      onOpen: _openTransfers,
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
    );
    if (sidebar) return bar;
    return ValueListenableBuilder(
      valueListenable: _transfers.shown,
      child: bar,
      builder: (context, shown, bar) => shown
          ? ColoredBox(
              color: TermulThemeData.of(context).palette.bg,
              child: SafeArea(top: false, bottom: bottom, child: bar!),
            )
          : const SizedBox.shrink(),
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

  /// A phone's mode screen, or what the sidebar lists: Home's, or the
  /// machine's.
  Widget _modeBody(BuildContext context, {bool phone = false}) {
    if (phone && _mode != SidebarMode.home) {
      return _bodies[_mode]!.build(context);
    }
    if (!phone && _atHome) {
      return HomeList(
        tabs: _listsTabs ? widget.tabs : null,
        changes: _database.changes,
        store: widget.home,
        sessions: widget.sessions,
        noHosts: _hosts?.isEmpty ?? false,
        onAddHost: _addHost,
        onOpenMachine: _openMachine,
        machineMenu: _machineMenu,
        databases: _database.homeSection,
      );
    }
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.sessions,
        profileStore,
        widget.home,
        _database.changes,
      ]),
      builder: (context, _) => HomeMode(
        sessions: widget.sessions,
        tabs: widget.tabs,
        store: widget.home,
        onOpenAgent: widget.onOpenAgent,
        onOpenTerminal: widget.onOpenTerminal,
        onNewTab: widget.onNewTab,
        onNewTerminal: widget.onNewTerminal,
        onOpenSession: widget.onOpenSession,
        onAgentWindow: widget.onAgentWindow,
        noHosts: _noHosts(),
        onAddHost: _addHost,
        phone: phone,
        listsTabs: !phone && _listsTabs,
        databases: _database,
      ),
    );
  }

  /// The agent the panel is of: the one a phone's page is over, else the one
  /// whose tab is on screen.
  ({String host, String workspace, String tab})? get _panelAgent {
    if (_agentPanel case final ask?) {
      return (host: ask.hostId, workspace: ask.workspaceId, tab: ask.tabId);
    }
    final tab = widget.sessions.activeAgent;
    if (tab == null) return null;
    return (host: tab.hostId, workspace: tab.workspaceId, tab: tab.agentTabId);
  }

  AgentPane? _paneOf(({String host, String workspace, String tab}) on) =>
      _agentPanel?.hostId == on.host
      ? _agentPanel!.source.agentPane(on.workspace, on.tab)
      : _agents.pane(on.host, on.workspace, on.tab);

  /// The lists of that agent, where it is one of [hostId]'s; null for a shell
  /// tab, and where there is no right panel.
  AgentPane? _shownAgent(String hostId) {
    final on = _panelAgent;
    return on == null || on.host != hostId ? null : _paneOf(on);
  }

  /// Above the Files tab's tree, only with something in it.
  Widget? _usedByAgent(String hostId) {
    final agent = _shownAgent(hostId);
    if (agent == null || !agent.used) return null;
    return AgentUsedSection(pane: agent, shut: _agents.shut, touch: _tablet);
  }

  /// The right panel beside the pages.
  Widget _besidePages(Widget pages) => RightPanelFrame(
    controller: _right,
    pages: pages,
    panel: (context) => _panelContent(),
  );

  /// [child], and in a desktop window too narrow for the sidebar the panel as a
  /// page over it. Always the one frame, so that a resize builds nothing anew.
  Widget _underPage(bool beside, Widget child) => LayoutBuilder(
    builder: (context, box) {
      final narrow = !beside && isDesktop;
      // A narrow tablet too: it has no page, and the card with a panel over
      // it is gone, so nothing covers the tab there.
      if (!beside) _right.room(box.maxWidth, page: true);
      return ListenableBuilder(
        listenable: _right,
        child: child,
        builder: (context, child) => TuiSidePanelFrame(
          width: box.maxWidth,
          over: true,
          full: true,
          onDismiss: _right.close,
          // The view under the page does not hear its panel's key.
          dismissKeys: [rightPanelKey()],
          onResize: _right.resize,
          onResizeEnd: () {},
          panel: narrow && _right.shown
              ? ListenableBuilder(
                  listenable: Listenable.merge([
                    widget.sessions,
                    _agents,
                    _shownChat(),
                  ]),
                  builder: (context, _) => RightPanelPage(
                    needsYou: _needsYou(),
                    title:
                        shellTabs(widget.sessions)
                            .where((tab) => tab.active)
                            .firstOrNull
                            ?.label ??
                        '',
                    onBack: _right.close,
                    panel: _panelContent(),
                  ),
                )
              : null,
          child: child!,
        ),
      );
    },
  );

  /// The chat of a terminal, where its tab is the one on screen.
  ClaudeChat? _shownChat() =>
      widget.sessions.activeId != null &&
          widget.sessions.activeKind == TabKind.chat
      ? widget.sessions.active?.chat
      : null;

  /// Whether the tab on screen waits for the person: an agent's, or a
  /// terminal's chat.
  bool _needsYou() {
    final agent = widget.sessions.activeAgent;
    if (agent == null) return _shownChat()?.needsYou ?? false;
    return _agents
            .pane(agent.hostId, agent.workspaceId, agent.agentTabId)
            ?.needsYou ??
        false;
  }

  /// A phone has no room for the panel beside its agent screen: the same tabs
  /// are a page over it, and Files and Git are of that agent's project.
  Future<void> _openAgentPanel(AgentPanelAsk ask) async {
    final home = widget.home;
    if (_panelRoute case final last? when last.isActive) {
      last.navigator!.removeRoute(last);
    }
    _loan?.call();
    _loan = null;
    home.follow(ask.hostId, ask.workspaceId, true);
    setState(() => _agentPanel = ask);
    _tellPanel();
    // Without a connection of the sidebar's own, Files and Git read over the
    // agent's. With that down too, one is made as for a narrow window's page:
    // nobody asked for it, so it puts no question for a password. Only ever to
    // the agent's host.
    final host = home.host;
    if (host != null && host.id == ask.hostId && !home.connected) {
      if (ask.session.isConnected) {
        _loan = home.lend(host, homeLinkOf(ask.session, close: () {}));
      } else {
        unawaited(home.ensureConnected(context, ask: false));
      }
    }
    final navigator = Navigator.of(ask.context);
    final route = rightPanelRoute(
      changes: Listenable.merge([
        widget.sessions,
        _right,
        ask.source.paneChanges,
      ]),
      title: ask.title,
      needsYou: () =>
          ask.source.agentPane(ask.workspaceId, ask.tabId)?.needsYou ?? false,
      panel: (_) =>
          ShellScope(beside: false, fixedPlace: true, child: _panelContent()),
    );
    // The agent closed elsewhere: its page goes.
    void gone() {
      if (!route.isActive || ask.source.hasAgent(ask.workspaceId, ask.tabId)) {
        return;
      }
      route.isCurrent ? navigator.pop() : navigator.removeRoute(route);
    }

    // The agent may have changed files in the turn that ended.
    void reread() => (_bodies[SidebarMode.git]! as GitModeBody).reread(
      ask.hostId,
      ask.workspaceId,
    );
    ask.source.paneChanges.addListener(gone);
    ask.turns.addListener(reread);
    _panelRoute = route;
    unawaited(navigator.push(route));
    // Up until it has left the screen, not only until it is popped.
    await route.completed;
    ask.source.paneChanges.removeListener(gone);
    ask.turns.removeListener(reread);
    if (!mounted || !identical(_agentPanel, ask)) return;
    setState(() => _agentPanel = null);
    _loan?.call();
    _loan = null;
    if (home.leaveVisit(ask.hostId)) _followTab();
    _tellPanel();
  }

  /// What opens in a tab is under a phone's agent screen: that is left first.
  void _leaveAgent() => _agentPanel?.leave();

  /// A file or a diff of the agent's host is a screen over its page, which
  /// going back returns to.
  void _openFile(
    HostProfile host,
    String path, {
    int? line,
    String? highlight,
  }) {
    if (_agentPanel case final ask? when ask.hostId == host.id) {
      return ask.openFile(path, line: line, highlight: highlight);
    }
    _leaveAgent();
    widget.onOpenFile(host, path, line: line, highlight: highlight);
  }

  void _openDiff(HostProfile host, GitDiff diff) {
    if (_agentPanel case final ask? when ask.hostId == host.id) {
      return ask.openDiff(diff);
    }
    _leaveAgent();
    widget.onOpenDiff(host, diff);
  }

  SidebarFileActions? _fileActions() {
    final actions = widget.fileActions;
    if (actions == null) return null;
    return (
      openTerminal: (host, folder) {
        _leaveAgent();
        actions.openTerminal(host, folder);
      },
      typePath: (host, path) {
        _leaveAgent();
        actions.typePath(host, path);
      },
      openHtml: (host, path) {
        _leaveAgent();
        actions.openHtml(host, path);
      },
      removed: actions.removed,
      renamed: actions.renamed,
      saveRoot: actions.saveRoot,
    );
  }

  OpenGitTerminal? _gitTerminal() {
    final open = widget.onOpenGitTerminal;
    if (open == null) return null;
    return (host, folder, tab) {
      _leaveAgent();
      return open(host, folder, tab);
    };
  }

  /// The panel's tabs and what they hold: [FilesModeBody] and [GitModeBody],
  /// the sidebar's own, on its host, workspace and project, and the agent's.
  Widget _panelContent() => ListenableBuilder(
    listenable: Listenable.merge([widget.sessions, _agents, widget.home]),
    builder: (context, _) {
      final on = _panelAgent;
      final agent = on == null ? null : _paneOf(on);
      // The panel beside an agent is that agent's. The sidebar's Home, which
      // every window shares, may be taken elsewhere by a pick or by another
      // window: then nothing of that place shows under the agent.
      final workspace = widget.home.workspace?.id;
      final elsewhere = on == null
          ? null
          : widget.home.host?.id != on.host
          ? 'on this agent’s machine'
          // No workspace picked is one not read yet, which the body says.
          : on.workspace.isNotEmpty &&
                workspace != null &&
                workspace != on.workspace
          ? 'in this agent’s workspace'
          : null;
      Widget body(SidebarMode mode) => elsewhere != null
          ? SidebarEmpty(detail: 'Files and Git are not $elsewhere.')
          : _bodies[mode]!.build(context);
      return RightPanel(
        tab: _right.tabFor(agent: agent != null),
        onTab: _right.select,
        files: body(SidebarMode.files),
        git: body(SidebarMode.git),
        agent: agent == null
            ? null
            : AgentTabBody(
                key: ValueKey('${on!.host}/${on.tab}'),
                pane: agent,
                shut: _agents.shut,
                touch: _tablet,
              ),
      );
    },
  );

  /// The band beside the Mac's window buttons: it moves the window. On a Mac
  /// its row is in the middle of it, on the buttons' line.
  Widget _band({required Widget child}) => SizedBox(
    height: hasWindowLights ? 2 * lightsInset : windowButtonsHeight,
    child: Stack(
      alignment: hasWindowLights
          ? Alignment.center
          : AlignmentDirectional.topStart,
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

  Widget _search(BuildContext context) => TuiSidebarSpot(
    icon: Icons.search,
    tooltip: defaultTargetPlatform == TargetPlatform.macOS
        ? 'Search ⌘K'
        : 'Search Ctrl+K',
    on: _paletteOpen,
    onPressed: _palette,
  );

  Widget _toggle(BuildContext context) => TuiSidebarSpot(
    icon: Icons.view_sidebar_outlined,
    mirrored: true,
    tooltip: !_beside || _hidden ? 'Show sidebar' : 'Hide sidebar',
    onPressed: () {
      logTap(context, 'Sidebar', 'button');
      _toggleSidebar();
    },
  );

  /// The tab on screen, icon and name, in a strip with no tabs of its own:
  /// it says where the user is, and opens the sidebar there.
  Widget _tabName(BuildContext context) => ListenableBuilder(
    listenable: widget.sessions,
    builder: (context, _) {
      final tab = shellTabs(widget.sessions)
          .where((tab) => tab.active)
          .firstOrNull;
      // Within the sidebar's width: a pointer past it would take the sidebar
      // away again. 48 is the button ahead of it.
      final inset = drawsInTitleBar ? titleBar.value.inset : 0.0;
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: V2Shell.width - inset - 48),
        child: TuiButton(
          label: tab?.label ?? 'Home',
          leading: Icon(
            tab?.icon ?? Icons.home_outlined,
            size: TermulButtons.icon,
            color: TermulThemeData.of(context).palette.muted,
          ),
          variant: TuiButtonVariant.ghost,
          size: TuiButtonSize.small,
          oneLine: true,
          logName: 'Tab on screen',
          onPressed: _openAtTab,
        ),
      );
    },
  );

  Widget _updates(BuildContext context) => ValueListenableBuilder(
    valueListenable: updateAvailable,
    builder: (context, update, _) => Stack(
      children: [
        Builder(
          builder: (icon) => TuiSidebarSpot(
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

  Widget _gear(BuildContext context) => TuiSidebarSpot(
    icon: Icons.settings_outlined,
    tooltip: 'Settings',
    onPressed: _settings,
  );

  Widget _sidebar(BuildContext context) {
    final body = _modeBody(context);
    return SizedBox(
      width: V2Shell.width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _band(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  // Only over the page is a tablet's sidebar hidden.
                  if (_tablet && _roomy && _hidden)
                    TuiSidebarSpot(
                      icon: Icons.view_sidebar_outlined,
                      mirrored: true,
                      tooltip: 'Keep the sidebar open',
                      onPressed: () {
                        logTap(context, 'Keep the sidebar open', 'button');
                        unawaited(_setDocked(true));
                      },
                    ),
                  const Spacer(),
                  _search(context),
                ],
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
                  atHome: _atHome,
                  machine: host?.displayName ?? 'No machine',
                  workspace: host == null ? null : widget.home.workspace?.name,
                  focused: _picking,
                  onHome: _goHome,
                  onTap: _pick,
                  onMenu: _fieldMenu,
                );
              },
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: body,
            ),
          ),
          _dock(bottom: false, sidebar: true),
          Padding(
            padding: const EdgeInsets.all(10),
            child: TuiSidebarFoot(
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
}

/// A phone's ⌘K field: where the user is, beside the profile's avatar. Too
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
