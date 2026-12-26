// ignore_for_file: sort_child_properties_last

import 'dart:async';
import 'dart:convert' show LineSplitter;
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../agent/agent_attach.dart' show AttachedImage;
import '../../agent/agent_background.dart' show stripControls;
import '../../agent/agent_chat.dart';
import '../../agent/agent_processes.dart';
import '../../agent/agent_schedules.dart' show ScheduleRun;
import '../../app_name.dart';
import '../../chat/claude_chat.dart' show ChatSaid;
import '../../agent/agent_cli.dart';
import '../../db/ai/ade_databases.dart';
import 'ade_db_access.dart';
import 'ade_db_card.dart' show OpenInDatabase;
import '../../agent/agent_ensure.dart' show LiveAgentRemote;
import '../../agent/agent_files.dart';
import '../../agent/agent_idle.dart';
import '../../agent/agent_git.dart';
import '../../agent/agent_peers.dart';
import '../../agent/agent_working.dart';
import '../../git/git_diff.dart';
import '../../platform.dart';
import '../../agent/agent_layout.dart';
import '../../agent/agent_search.dart';
import '../../agent/agent_focus.dart';
import '../../agent/agent_terminals.dart' show TerminalRun;
import '../../agent/agent_workspaces.dart';
import '../../agent/workspace.dart';
import '../../notifications/agent_notices.dart';
import '../../session/local_transport.dart' show localHostId;
import '../../session/session_manager.dart';
import '../agent_window.dart' show OtherDevicesInfo;
import '../chat_page.dart' show FolderPicker;
import '../ctrl_click.dart' show LinkCandidate, LinkKind;
import '../terminal_page.dart' show openUrl;
import '../toast.dart';
import '../tui.dart';
import '../../windows/windows.dart' show WindowKey;
import '../title_bar.dart';
import '../git_diff_page.dart';
import '../v2/menu_sheet.dart';
import '../v2/phone_tabs.dart';
import 'agent_defaults.dart';
import 'agent_details.dart';
import 'agent_composer.dart' show agentColumnWidth;
import 'agent_dialogs.dart';
import '../../agent/agent_import.dart';
import 'agent_import.dart';
import 'agent_launcher.dart';
import 'agent_palette.dart';
import 'agent_panel.dart';
import 'process_view.dart';
import 'schedules_view.dart';
import 'sub_agent_view.dart';
import '../../files/file_browser.dart'
    show FileBrowser, FileBrowserException, RemoteEntryKind, RemotePath;
import '../../files/local_file_browser.dart' show windowsLocalBrowser;
import '../file_editor_page.dart' show FileEditorPage, confirmClosingFile;

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../agent/agent_wake_hooks.dart';

import 'agent_tab_view.dart';
import 'agent_terminal.dart';

/// What a tab chip says its agent is doing.
enum AgentTabStatus { working, running, sleeping, waking, exited, notStarted }

/// A name for this device that other devices read in "answered on …": plain
/// characters only, since it goes to the host as an argument.
String agentDeviceName() {
  String raw;
  try {
    raw = Platform.localHostname;
  } catch (_) {
    raw = defaultTargetPlatform.name;
  }
  final clean = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '');
  return clean.isEmpty ? defaultTargetPlatform.name : clean;
}

/// Shows the card's tab of the sub-agent at the end of [chain], named [title],
/// or with an empty chain the agent's own.
typedef OpenSubTab = void Function(
  String workspaceId,
  String tabId,
  List<String> chain,
  String title,
);

/// What an [AgentWorkspaceView] draws around the picked agent. [window] is an
/// Agent window's own rail, header and tab strip. [card] is for a tab of the
/// main window, where its sidebar and strip do those jobs: only the agent's
/// conversation, its panel and the dock, the agent named by the view's focus.
/// A focus naming only a project shows the agent last seen in it, else its
/// first, and makes one where it has none.
/// A phone's agent screen is the same in both.
enum AgentChrome { window, card }

/// The window's body once jeansh-agent is on the host: the workspace rail,
/// the agent tabs, and the picked agent's view.
class AgentWorkspaceView extends StatefulWidget {
  const AgentWorkspaceView({
    super.key,
    required this.session,
    required this.onClose,
    this.onReconnect,
    this.onOpenTerminal,
    this.onOpenGit,
    this.phoneBar,
    this.focus,
    this.chrome = AgentChrome.window,
    this.active = true,
    this.onShowAgent,
    this.onAgentRemoved,
    this.subTabs,
    this.onOpenSubTab,
    this.onOpenFile,
    this.databases,
    this.onOpenDatabase,
    @visibleForTesting this.workspaces,
    @visibleForTesting this.pickFolder,
    @visibleForTesting this.tabView,
    @visibleForTesting this.chatFor,
    @visibleForTesting this.searchOpen,
    @visibleForTesting this.recent,
    @visibleForTesting this.gitRun,
    @visibleForTesting this.terminalRun,
    @visibleForTesting this.openPty,
    @visibleForTesting this.openCommand,
    @visibleForTesting this.browser,
    @visibleForTesting this.editor,
    this.pollEvery = const Duration(seconds: 5),
    this.holdEvery = const Duration(seconds: 6),
  });

  final LiveSession session;
  final VoidCallback onClose;

  /// The window's database bridge (#548), and where its cards lead.
  final AdeDatabases? databases;
  final OpenInDatabase? onOpenDatabase;

  /// Opens a plain terminal on this host: the top bar's SSH terminal button.
  /// Null shows none.
  final VoidCallback? onOpenTerminal;

  /// Shows a project of this host in Git mode, with a file's diff if one is
  /// named. Null leaves "Open in Git" out.
  final void Function(String workspaceId, String projectId, String? file)?
  onOpenGit;

  /// The shell's tab bar under a phone's agent screen, [pill] on it; null
  /// where there is none.
  final Widget? Function(PhoneTab pill)? phoneBar;

  /// What the sidebar asks this window to show, then and later.
  final ValueListenable<AgentFocus?>? focus;
  final AgentChrome chrome;

  /// False while the view is kept but not on show, so its chords are left to
  /// whatever is.
  final bool active;

  /// The view shows another agent than before, whatever picked it: the card's
  /// tabs follow.
  final void Function(String workspaceId, AgentTab tab)? onShowAgent;

  /// An agent went with what a sidebar menu asked for.
  final void Function(String workspaceId, String tabId)? onAgentRemoved;

  /// In the card: the host's sub-agent tabs, drawn here since the agents'
  /// conversations are read here.
  final AgentSubTabs? subTabs;

  /// In the card a sub-agent and a file opened in full are tabs of the
  /// window's own strip, this view having none.
  final OpenSubTab? onOpenSubTab;
  final void Function(String path, int? line)? onOpenFile;

  /// Connects the session again after it dropped, in the connect sheet. Null
  /// where nothing can, which then shows no bar.
  final Future<bool> Function()? onReconnect;
  final AgentWorkspaces? workspaces;
  final PickFolder? pickFolder;

  /// Draws the picked agent; the real one by default.
  final Widget Function(BuildContext context, AgentTabContext tab)? tabView;

  /// Makes the attach model of a tab; a test's own.
  final AgentChat Function(String wsId, AgentTab tab, String? session)? chatFor;
  final Duration pollEvery;

  /// How often a session held because it runs in the background elsewhere is
  /// asked whether it still does.
  final Duration holdEvery;

  /// Opens a search channel; the host's by default.
  final AgentSearchOpen? searchOpen;
  final AgentRecent? recent;

  /// Runs a git command on the host; the session's own by default.
  final GitRun? gitRun;

  /// Runs a tmux command for the terminals, and opens a pty for one.
  final TerminalRun? terminalRun;
  final OpenPty? openPty;

  /// Opens the command of a terminal in tmux's control mode; the session's
  /// own channel by default.
  final OpenCommand? openCommand;

  /// The files of the host; the session's own by default.
  final FileBrowser? browser;

  /// Draws the editor of a file opened in full; Jeansh's file editor page by
  /// default.
  final Widget Function(
    BuildContext context,
    String path,
    int? line,
    VoidCallback close,
  )?
  editor;

  @override
  State<AgentWorkspaceView> createState() => _AgentWorkspaceViewState();
}

class _AgentWorkspaceViewState extends State<AgentWorkspaceView>
    with WidgetsBindingObserver {
  late final AgentWorkspaces _ws =
      widget.workspaces ??
      AgentWorkspaces(
        AgentCli(
          LiveAgentRemote(widget.session).exec,
          device: agentDeviceName(),
        ),
      );
  final Map<String, AgentChat> _chats = {};

  /// The workspaces open in the rail (an accordion: several may be), kept for
  /// next time per host.
  final Set<String> _expanded = {};
  String? _railSelected;
  bool _railLoaded = false;
  bool _railStored = false;
  String get _railKey => 'sshbox.agent.rail.open.${widget.session.host.id}';

  Future<void> _loadRail() async {
    List<String>? saved;
    try {
      saved = (await SharedPreferences.getInstance()).getStringList(_railKey);
    } catch (_) {}
    if (!mounted) return;
    _railLoaded = true;
    _railStored = saved != null;
    setState(() {
      _expanded.addAll(saved ?? const []);
      // Nothing kept yet: the one picked is open, as it always was.
      final id = _ws.selectedId;
      if (!_railStored && id != null) _expanded.add(id);
    });
  }

  void _saveRail() {
    unawaited(() async {
      try {
        await (await SharedPreferences.getInstance()).setStringList(
          _railKey,
          _expanded.toList(),
        );
      } catch (_) {}
    }());
  }

  void _setOpen(String id, bool open) {
    setState(() => open ? _expanded.add(id) : _expanded.remove(id));
    _tick.value++; // the phone's workspace sheet
    _saveRail();
  }

  final Map<String, Future<void>> _starting = {};
  late final AgentRecent _recent =
      widget.recent ?? AgentRecent(widget.session.host.id);
  String? _touched;

  /// Agents opened from a search: not started if they were not running.
  final Set<String> _noWake = {};

  /// Ended processes closed with their ×, and what was last read of each
  /// one's output, both by `ws/tab/id`.
  final Set<String> _dismissed = {};
  final Map<String, List<String>> _tails = {};
  String? _revealKey;
  String? _revealUuid;
  Timer? _poll;

  bool _paletteOpen = false;

  /// The projects whose terminal has been shown: each keeps its own dock, so
  /// going back to one finds its tabs as they were.
  final Map<String, ({Workspace ws, AgentProject project})> _docks = {};

  // The files panel and the files opened in full.
  final List<_FileTab> _fileTabs = [];
  String? _activeFile;

  /// Sub-agents opened in tabs of their own, and the one on show. Like file
  /// tabs they are this window's alone: never saved, never listed.
  final List<_SubTab> _subTabs = [];
  String? _activeSub;
  final Map<String, AgentGit> _gits = {};
  final Map<String, List<String>> _recentFiles = {};
  final Map<String, bool> _wasWorking = {};
  PeekRequest? _peekRequest;
  int _peekNonce = 0;
  final _tick = ValueNotifier<int>(0);

  /// Null where the connection cannot browse files: then there is no panel.
  FileBrowser? get _browser =>
      widget.browser ??
      (widget.session.canBrowseFiles
          ? widget.session.fileBrowser
          : widget.session.agentExe != null
          ? _windowsFiles ??= windowsLocalBrowser()
          : null);

  /// This Windows machine's own files, for the panel: there is no shell
  /// session to browse through, so the disk is read directly.
  FileBrowser? _windowsFiles;

  AgentGit _gitFor(AgentProject project) {
    return _gits.putIfAbsent(project.path, () {
      final git = AgentGit(
        widget.gitRun ?? LiveAgentRemote(widget.session).exec,
        project.path,
        windows: widget.session.agentOnWindows,
      );
      git.addListener(_changed);
      // Not now: this is called while building, and a refresh notifies.
      scheduleMicrotask(() {
        if (mounted) unawaited(git.refresh());
      });
      return git;
    });
  }

  void _refreshGit() {
    final project = _ws.selectedTab?.project;
    if (project != null) unawaited(_gitFor(project).refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _refreshGit();
    agentNotices.look();
  }

  /// Whether nothing opaque lies over this view.
  bool _visible = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
  }

  /// The agent whose tab is on show here, for its notification.
  ShownAgent? _shownAgent() {
    final ws = _ws.selected;
    final sel = _ws.selectedTab;
    if (!_visible || _activeFile != null || _activeSub != null) return null;
    if (ws == null || sel == null) return null;
    return (host: widget.session.host.id, ws: ws.id, tab: sel.tab.id);
  }

  List<String> _recentOf(String wsId, String tabId) {
    final key = '$wsId/$tabId';
    final known = _recentFiles[key];
    if (known != null) return known;
    _recentFiles[key] = const [];
    unawaited(
      AgentRecentFiles(widget.session.host.id, wsId, tabId).load().then((list) {
        if (mounted) setState(() => _recentFiles[key] = list);
      }),
    );
    return const [];
  }

  void _peeked(String wsId, String tabId, String path) {
    unawaited(
      AgentRecentFiles(widget.session.host.id, wsId, tabId).touch(path).then((
        list,
      ) {
        if (mounted) setState(() => _recentFiles['$wsId/$tabId'] = list);
      }),
    );
  }

  /// A path tapped in the conversation, or a file picked in the panel's list
  /// from the outside: the panel peeks at it.
  void _peekPath(String path, int? line) {
    if (_phone(context)) return _openFull(path, line);
    // A path tapped in the conversation brings a closed panel back.
    if (agentLayout.panel == AgentPanelState.closed && !_panelFolded) {
      unawaited(agentLayout.setPanel(AgentPanelState.normal));
    }
    setState(() => _peekRequest = PeekRequest(path, line, ++_peekNonce));
    if (!_wide(context) || _panelFolded) unawaited(_openFilesPage());
  }

  @visibleForTesting
  void peekForTest(String path, int? line) => _peekPath(path, line);

  /// Whether what opens beside an agent goes on the window's strip. A phone's
  /// agent screen keeps its pages.
  bool get _inCard => widget.chrome == AgentChrome.card && !_phone(context);

  bool _wide(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= AgentLayoutSetting.narrowBelow;

  /// "Open full": the file in Jeansh's editor. In a wide window it is a tab
  /// beside the agents, one tab to a file: a file already open is shown, not
  /// opened a second time. On a phone it is the editor's own page.
  void _openFull(String path, int? line) {
    if (widget.onOpenFile case final open? when _inCard) {
      return open(path, line);
    }
    if (_browser == null && widget.editor == null) return;
    if (!_wide(context)) {
      unawaited(
        Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (ctx) =>
                _editorFor(ctx, path, line, () => Navigator.of(ctx).pop()),
          ),
        ),
      );
      return;
    }
    final existing = _fileTabs.where((t) => t.path == path).firstOrNull;
    setState(() {
      if (existing == null) {
        _fileTabs.add(_FileTab(path, line));
      } else if (line != null) {
        existing.line = line;
      }
      _activeFile = path;
      _activeSub = null;
    });
  }

  /// A path a terminal printed, opened with a Ctrl+tap or its menu: a file
  /// opens in full, as one picked in the files panel does. A relative path
  /// starts from the project's folder. Web addresses are the terminal's own.
  Future<void> _openTerminalLink(
    AgentProject project,
    LinkCandidate link, {
    List<String> longer = const [],
  }) async {
    final browser = _browser;
    if (browser == null) return;
    final target = link.target;
    try {
      final path = RemotePath.normalize(
        target.startsWith('/') || target.startsWith('~')
            ? RemotePath.resolve(
                target,
                target.startsWith('/') ? '/' : await browser.resolveHome(),
              )
            : RemotePath.join(project.path, target),
      );
      final kind = await browser.stat(path);
      if (!mounted) return;
      switch (kind) {
        case RemoteEntryKind.file:
          _openFull(path, null);
        case null:
          // A bare name only counted if it was there.
          if (link.kind == LinkKind.name) return;
          showToast(context, 'Not found: $path', type: TuiToastType.error);
        default:
          showToast(context, 'Not a file: $path', type: TuiToastType.error);
      }
    } on FileBrowserException catch (error) {
      if (mounted) {
        showToast(context, error.message, type: TuiToastType.error);
      }
    }
  }

  Widget _editorFor(
    BuildContext context,
    String path,
    int? line,
    VoidCallback close,
  ) =>
      widget.editor?.call(context, path, line, close) ??
      FileEditorPage(
        browser: _browser!,
        path: path,
        line: line,
        onClose: close,
        draftKey: '${widget.session.host.id}:$path',
        host: widget.session.host.displayName,
      );

  void _closeFile(String path) => setState(() {
    _fileTabs.removeWhere((t) => t.path == path);
    if (_activeFile == path) _activeFile = null;
  });

  /// A file tab's own ✕ or Close file, which the editor inside never sees.
  Future<void> _askThenCloseFile(String path) async {
    final key = '${widget.session.host.id}:$path';
    if (await confirmClosingFile(context, key) && mounted) _closeFile(path);
  }

  /// The agent's own conversation, over any file or sub-agent tab.
  void _showAgent() {
    _activeFile = null;
    _activeSub = null;
  }

  void _openSubTab(String wsId, String tabId, List<String> chain) {
    if (widget.onOpenSubTab case final open?) {
      final chat = _chats['$wsId/$tabId'];
      final name = chat == null ? 'agent' : subNameOf(chat, chain.last);
      return open(wsId, tabId, chain, name);
    }
    final tab = _SubTab(wsId, tabId, chain);
    setState(() {
      final at = _subTabs.indexWhere((t) => t.key == tab.key);
      if (at < 0) {
        _subTabs.add(tab);
      } else {
        _subTabs[at] = tab;
      }
      _activeFile = null;
      _activeSub = tab.key;
    });
  }

  void _closeSubTab(String key) => setState(() {
    _subTabs.removeWhere((t) => t.key == key);
    if (_activeSub == key) _activeSub = null;
  });

  Future<void> _stopSubAgent(
    AgentChat chat,
    String agent,
    PanelSubAgent sub,
  ) async {
    final yes = await confirmStopSubAgent(
      context,
      sub: sub.name,
      agent: agent,
      foreground: sub.foreground,
    );
    if (!yes || !mounted) return;
    if (!chat.stopBackground(sub.taskId!)) {
      showToast(context, 'Not stopped: no link to the agent just now.');
    }
  }

  /// The card shows a sub-agent's tab and an agent is wanted: its tab takes
  /// the sub-agent's place.
  void _leaveSubTab(String wsId, String tabId) {
    if (widget.subTabs?.shown == null) return;
    widget.onOpenSubTab?.call(wsId, tabId, const [], _agentName(wsId, tabId));
  }

  /// A sub-agent's tab in the card. No panel stands beside it, so a path in
  /// it opens as a file tab.
  Widget _cardSubView(OpenAgentTab t) {
    final key = '${t.workspaceId}/${t.agentTabId}';
    final chat = _chats[key];
    if (chat == null) {
      return const Center(
        child: TuiText('Reading the agent…', tone: TuiTextTone.muted),
      );
    }
    final agent = _agentName(t.workspaceId, t.agentTabId);
    void open(List<String> chain) =>
        _openSubTab(t.workspaceId, t.agentTabId, chain);
    return SubAgentTabView(
      chat: chat,
      agent: agent,
      chain: t.chain,
      onAgent: () => _leaveSubTab(t.workspaceId, t.agentTabId),
      onLevel: (i) => open(t.chain.sublist(0, i + 1)),
      onStop: (sub) => unawaited(_stopSubAgent(chat, agent, sub)),
      onTapLink: (text, href, title) {
        final file = parseFileLink(href);
        final project = _ws.workspaces
            .where((w) => w.id == t.workspaceId)
            .firstOrNull
            ?.projectOfTab(t.agentTabId);
        if (file == null || project == null) {
          return _subLink(text, href, title);
        }
        _openFull(resolveAgentPath(file.path, project.path), file.line);
      },
      onOpenSub: (id) => open([...t.chain, id]),
    );
  }

  /// A link in a sub-agent's conversation: a path is peeked, the web opened.
  void _subLink(String text, String? href, String title) {
    final file = parseFileLink(href);
    if (file != null) return _peekPath(file.path, file.line);
    final url = Uri.tryParse(href ?? '');
    if (url != null && url.hasScheme) unawaited(openUrl(context, url));
  }

  Widget _subView(_SubTab t) {
    final chat = _chats['${t.ws}/${t.tab}'];
    if (chat == null) {
      return const Center(
        child: TuiText('Reading the agent…', tone: TuiTextTone.muted),
      );
    }
    final agent = _agentName(t.ws, t.tab);
    return SubAgentTabView(
      chat: chat,
      agent: agent,
      chain: t.chain,
      onAgent: () => _openAgent((ws: t.ws, tab: t.tab)),
      onLevel: (i) => _openSubTab(t.ws, t.tab, t.chain.sublist(0, i + 1)),
      onClose: () => _closeSubTab(t.key),
      onTapLink: _subLink,
      onOpenSub: (id) => _openSubTab(t.ws, t.tab, [...t.chain, id]),
    );
  }

  String _agentName(String wsId, String tabId) =>
      _ws.workspaces
          .where((w) => w.id == wsId)
          .firstOrNull
          ?.allTabs
          .where((t) => t.id == tabId)
          .firstOrNull
          ?.name ??
      'agent';

  void _selectAgentTab(String id) {
    setState(_showAgent);
    _ws.selectTab(id);
  }

  /// The window is too narrow for the File and Git panel beside the
  /// conversation, so it is its rail and opens as the Files page.
  bool _panelFolded = false;

  Future<void> _openFilesPage() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (ctx) => Scaffold(
        appBar: AppBar(title: const Text('Files')),
        body: ValueListenableBuilder(
          valueListenable: _tick,
          builder: (_, _, _) =>
              _panel(
                fullPage: true,
                onOpenFull: (path, line) {
                  // In a wide window the file is a tab under this page.
                  if (_wide(context) || _inCard) Navigator.of(ctx).pop();
                  _openFull(path, line);
                },
              ) ??
              const SizedBox(),
        ),
      ),
    ),
  );

  /// The sessions [chat] talks with, each with the sidebar's agent it is.
  List<PanelPeer> _peersOf(AgentChat chat, AgentRef own) {
    final agents = [
      for (final w in _ws.workspaces)
        for (final t in w.allTabs) (ref: (ws: w.id, tab: t.id), name: t.name),
    ];
    return [for (final peer in chat.peers) _peerRow(peer, agents, own)];
  }

  PanelPeer _peerRow(
    AgentPeer peer,
    List<({AgentRef ref, String name})> agents,
    AgentRef own,
  ) {
    final ref = agentOfPeer(peer, agents, own: own);
    if (ref == null) return PanelPeer(peer: peer);
    final status = statusOf(ref.ws, ref.tab);
    final asking =
        (status == AgentTabStatus.running ||
            status == AgentTabStatus.working) &&
        (_ws.infoOf(ref.ws, ref.tab)?.asking ?? 0) > 0;
    return PanelPeer(
      peer: peer,
      agent: ref,
      status: asking ? 'needs you' : _word(status),
      needsYou: asking,
    );
  }

  /// Shows an agent of this host, in whatever workspace and project it is.
  void _openAgent(AgentRef agent) {
    final w = _ws.workspaces.where((w) => w.id == agent.ws).firstOrNull;
    final project = w?.projects
        .where((p) => p.tabs.any((t) => t.id == agent.tab))
        .firstOrNull;
    if (project == null) return;
    setState(_showAgent);
    _setOpen(agent.ws, true);
    _ws.selectProject(agent.ws, project.id);
    _ws.selectTab(agent.tab);
    _leaveSubTab(agent.ws, agent.tab);
  }

  /// Puts a closed panel back.
  void _reopenPanel() {
    _peekRequest = null;
    unawaited(agentLayout.setPanel(AgentPanelState.normal));
  }

  /// The right panel for the picked agent; null with none picked.
  Widget? _panel({
    bool fullPage = false,
    double room = double.infinity,
    void Function(String path, int? line)? onOpenFull,
    VoidCallback? closeDetails,
  }) {
    final ws = _ws.selected;
    final sel = _ws.selectedTab;
    final browser = _browser;
    if (ws == null || sel == null || browser == null) return null;
    final key = '${ws.id}/${sel.tab.id}';
    final details = closeDetails != null;
    if (!fullPage && !details && agentLayout.panel == AgentPanelState.closed) {
      return null;
    }
    // What takes the user back to the conversation from a page of its own.
    final leave = fullPage ? () => Navigator.of(context).pop() : closeDetails;
    final git = _gitFor(sel.project);
    final chat = _chats[key];
    return AgentRightPanel(
      key: ValueKey(
        'panel-$key${fullPage ? '-page' : ''}${details ? '-details' : ''}',
      ),
      details: details,
      onOpenDiff: (file) => _openPhoneDiff(git, file),
      browser: browser,
      root: sel.project.path,
      changed: changedFiles(
        chat?.fileHistory ?? const [],
        root: sel.project.path,
      ),
      files: sessionFiles(
        chat?.fileHistory ?? const [],
        root: sel.project.path,
      ),
      subAgents: chat == null ? const [] : panelSubAgents(chat),
      peers: chat == null
          ? const []
          : _peersOf(chat, (ws: ws.id, tab: sel.tab.id)),
      onOpenAgent: (agent) {
        // From the Files page or Details, back to the conversation first.
        leave?.call();
        _openAgent(agent);
      },
      onClose: () => _peekRequest = null,
      chat: chat,
      onTapLink: _subLink,
      onOpenSubTab: (chain) {
        if (details) return _openSubScreen(chat!, sel.tab.name, chain.last);
        if (fullPage) Navigator.of(context).pop();
        _openSubTab(ws.id, sel.tab.id, chain);
      },
      onStopSub: chat == null
          ? null
          : (sub) => unawaited(_stopSubAgent(chat, sel.tab.name, sub)),
      recent: _recentOf(ws.id, sel.tab.id),
      git: git,
      onOpenInGit: widget.onOpenGit == null
          ? null
          : (file) {
              leave?.call();
              widget.onOpenGit!(ws.id, sel.project.id, file);
            },
      // Folded, a tapped path goes to the Files page instead.
      request: details || (!fullPage && _panelFolded) ? null : _peekRequest,
      fullPage: fullPage,
      folded: !fullPage && !details && _panelFolded,
      onUnfold: () => unawaited(_openFilesPage()),
      room: room,
      onOpenFull: onOpenFull ?? _openFull,
      onPeeked: (path) => _peeked(ws.id, sel.tab.id, path),
    );
  }

  /// The end of a turn: the files may have changed under the git status.
  final _naming = <String>{};

  /// An agent the app named (Agent N) is renamed once, from the first message
  /// the user sent it.
  void _nameWatch(String wsId, String tabId, AgentChat chat) {
    final key = '$wsId/$tabId';
    if (_naming.contains(key)) return;
    final tab = _ws.workspaces
        .where((w) => w.id == wsId)
        .firstOrNull
        ?.allTabs
        .where((t) => t.id == tabId)
        .firstOrNull;
    if (tab == null || !tab.autoName) return;
    // The first message loaded is not the first one sent.
    if (chat.moreBefore) return;
    final first = chat.entries
        .whereType<ChatSaid>()
        .where((e) => e.mine)
        .firstOrNull;
    if (first == null) return;
    _naming.add(key);
    unawaited(
      _ws.nameFromPrompt(wsId, tabId, first.text).whenComplete(() {
        _naming.remove(key);
      }),
    );
  }

  void _turnWatch(String wsId, String tabId, AgentChat chat) {
    final key = '$wsId/$tabId';
    final was = _wasWorking[key] ?? false;
    _wasWorking[key] = chat.working;
    if (was && !chat.working) {
      final project = _ws.workspaces
          .where((w) => w.id == wsId)
          .firstOrNull
          ?.projectOfTab(tabId);
      if (project != null) unawaited(_gitFor(project).refresh());
    }
  }

  bool _terminalFocused() {
    final focus = FocusManager.instance.primaryFocus?.context;
    return focus?.findAncestorWidgetOfExactType<AgentTerminalView>() != null;
  }

  /// Cmd+P (Ctrl+P elsewhere), heard whatever has the focus: a shortcut
  /// bound under the page's focus is lost the moment the focused widget goes
  /// (an agent that stops takes its composer along) and the focus falls to
  /// the route's own scope. Only this window's, only its topmost page.
  bool _onKey(KeyEvent event) {
    if (!widget.active || event is! KeyDownEvent) return false;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.keyP &&
        key != LogicalKeyboardKey.keyB &&
        key != LogicalKeyboardKey.keyJ &&
        key != LogicalKeyboardKey.keyT) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    if (keys.isAltPressed) return false;
    if (mac
        ? !keys.isMetaPressed || keys.isControlPressed
        : !keys.isControlPressed || keys.isMetaPressed) {
      return false;
    }
    if (key == LogicalKeyboardKey.keyT) {
      // New agent. Not Shift+T, and, where Ctrl+T is the shell's own
      // (transpose), not while a terminal has the focus.
      if (keys.isShiftPressed || !mounted || !WindowKey.of(context)) {
        return false;
      }
      if (ModalRoute.of(context)?.isCurrent == false) return false;
      if (!mac && _terminalFocused()) return false;
      unawaited(_newAgent());
      return true;
    }
    // P is the palette, Shift+B the panel, J and Shift+J the terminal; the
    // other pairs are not ours.
    final panel = key == LogicalKeyboardKey.keyB;
    final terminal = key == LogicalKeyboardKey.keyJ;
    if (!terminal && panel != keys.isShiftPressed) return false;
    // A sub-agent's tab has neither to show.
    if ((panel || terminal) && widget.subTabs?.shown != null) return false;
    if (!mounted || !WindowKey.of(context)) return false;
    if (ModalRoute.of(context)?.isCurrent == false) return false;
    if (_phone(context)) {
      if (terminal) {
        setState(() => _phoneTerminal = !_phoneTerminal);
        return true;
      }
      if (panel) {
        if (_ws.selectedTab != null) _openDetails();
        return true;
      }
    }
    if (terminal) {
      final now = agentLayout.terminal;
      unawaited(
        agentLayout.setTerminal(
          keys.isShiftPressed
              ? (now == AgentTerminalSize.maximized
                    ? AgentTerminalSize.normal
                    : AgentTerminalSize.maximized)
              : (now == AgentTerminalSize.normal
                    ? AgentTerminalSize.folded
                    : AgentTerminalSize.normal),
        ),
      );
      return true;
    }
    if (panel) {
      // With no room beside the conversation the panel is a page of its own.
      if (_panelFolded && _ws.selectedTab != null) {
        unawaited(_openFilesPage());
        return true;
      }
      switch (agentLayout.panel) {
        case AgentPanelState.closed:
          _reopenPanel();
        case AgentPanelState.minimized:
          unawaited(agentLayout.setPanel(AgentPanelState.normal));
        case AgentPanelState.normal || AgentPanelState.expanded:
          unawaited(agentLayout.setPanel(AgentPanelState.minimized));
      }
      return true;
    }
    if (_paletteOpen) return false;
    unawaited(_palette());
    return true;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    WidgetsBinding.instance.addObserver(this);
    _ws.addListener(_changed);
    agentNotices.watch(this, _shownAgent);
    _ws.onStates = (reading) =>
        agentNotices.read(widget.session.host, _ws, reading);
    widget.session.addListener(_changed);
    agentLayout.addListener(_changed);
    widget.focus?.addListener(_focusAsked);
    unawaited(agentLayout.load());
    unawaited(_loadRail());
    unawaited(
      _ws.load().then((_) {
        _focusAsked();
        _openSelected();
        return _syncIdleDefault();
      }),
    );
    _idleSent = agentDefaults.idle.value;
    agentDefaults.idle.addListener(_pushIdleDefault);
    unawaited(_wakeHooksFirstRun());
    _poll = Timer.periodic(widget.pollEvery, (_) {
      if (widget.session.isConnected) unawaited(_ws.refreshStates());
    });
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    WidgetsBinding.instance.removeObserver(this);
    for (final g in _gits.values) {
      g.dispose();
    }
    _tick.dispose();
    _poll?.cancel();
    agentDefaults.idle.removeListener(_pushIdleDefault);
    widget.focus?.removeListener(_focusAsked);
    agentNotices.unwatch(this);
    _ws.onStates = null;
    _ws.removeListener(_changed);
    widget.session.removeListener(_changed);
    agentLayout.removeListener(_changed);
    for (final t in _holdTimers.values) {
      t.cancel();
    }
    for (final chat in _chats.values) {
      chat.dispose();
    }
    if (widget.workspaces == null) _ws.dispose();
    super.dispose();
  }

  /// The last [AgentFocus] shown.
  AgentFocus? _focused;

  /// The last one whose agent is picked: [_focused] is set on the way there.
  AgentFocus? _picked;

  /// A sidebar menu's action is under way: what it selects behind its dialog
  /// is no agent the user went to.
  bool _acting = false;

  /// The agent last seen in each project, by `ws/project`: where the card
  /// goes back to when the project is picked again.
  final _lastSeen = <String, String>{};

  /// Projects, by `ws/project`, whose first agent the card is making.
  final _makingFirst = <String>{};

  /// In the card the focus says which agent shows, so none is started on the
  /// way to it: not the one the first read of the host picks, nor the one a
  /// project picks before its tab is.
  bool get _picking {
    final asked = widget.focus?.value;
    return widget.chrome == AgentChrome.card &&
        asked != null &&
        !identical(asked, _picked);
  }

  void _focusAsked() => unawaited(_showFocus());

  Future<void> _showFocus() async {
    final asked = widget.focus?.value;
    if (asked == null || identical(asked, _focused) || !_ws.loaded) return;
    _focused = asked;
    bool known() {
      final w = _ws.workspaces
          .where((w) => w.id == asked.workspace)
          .firstOrNull;
      final id = asked.project;
      if (id == null) return w != null;
      final project = w?.project(id);
      return project != null &&
          (asked.tab == null || project.tabs.any((t) => t.id == asked.tab));
    }

    // Made in the sidebar since this window last read the host.
    if (!known()) {
      await _ws.load();
    } else if (!asked.wake) {
      // Nothing is to be started, and the states may be a poll old.
      await _ws.refreshStates();
    }
    if (!mounted || !identical(asked, _focused)) return;
    if (!known()) {
      showToast(context, 'That is gone.', type: TuiToastType.warning);
      // The card stands for that one agent: no other is woken in its place.
      if (widget.chrome == AgentChrome.card) {
        _noWake.add('${_ws.selectedId}/${_ws.selectedTabId}');
      }
      _picked = asked;
      // Nothing to carry the launcher's choice out on: its tab goes.
      if (asked.launch != null) asked.done?.call();
      return;
    }
    setState(_showAgent);
    if (asked.launch case final choice?) {
      // The card's tab standing in shows first, so that what is opened takes
      // its place. Until the choice is carried out nothing else is opened.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final ws = _ws.workspaces.firstWhere((w) => w.id == asked.workspace);
      _ws.selectWorkspace(ws.id);
      final show = await _carryOut(ws, choice, asked);
      if (!mounted) return;
      if (identical(asked, _focused)) {
        _picked = asked;
        if (show) {
          _touched = null;
          _openSelected();
        }
      }
      asked.done?.call();
      return;
    }
    final action = asked.action;
    if (action != null) {
      _picked = asked;
      final had = _allAgents();
      _acting = true;
      try {
        await _act(action, asked);
      } finally {
        _acting = false;
      }
      // An agent, its project or its workspace may be what was removed.
      for (final (ws, tab) in had.difference(_allAgents())) {
        widget.onAgentRemoved?.call(ws, tab);
      }
      // One that came in (an import) is what the view is on now, as in a
      // window: in the card it gets its tab, and whoever asked is told.
      final ws = _ws.selected;
      final now = _ws.selectedTab?.tab;
      if (ws != null && now != null && !had.contains((ws.id, now.id))) {
        widget.onShowAgent?.call(ws.id, now);
        asked.imported?.call(ws.id, now.id);
      }
      asked.done?.call();
      return;
    }
    _setOpen(asked.workspace, true);
    final project = asked.project;
    final card = widget.chrome == AgentChrome.card;
    if (project == null) {
      _ws.selectWorkspace(asked.workspace);
    } else {
      _ws.selectProject(asked.workspace, project);
    }
    final tab = asked.tab;
    if (tab != null) {
      final key = '${asked.workspace}/$tab';
      asked.wake ? _noWake.remove(key) : _noWake.add(key);
      _ws.selectTab(tab);
    } else if (card && project != null) {
      final seen = _lastSeen['${asked.workspace}/$project'];
      if (_ws.selectedProject?.tabs.any((t) => t.id == seen) ?? false) {
        _ws.selectTab(seen!);
      }
    }
    _picked = asked;
    _openSelected();
    // A project picked over a sub-agent's tab shows its agent.
    if (tab == null && _ws.selectedTab != null) {
      _leaveSubTab(asked.workspace, _ws.selectedTab!.tab.id);
    }
    if (card &&
        project != null &&
        tab == null &&
        asked.terminal == null &&
        !asked.newAgent) {
      await _makeFirst(asked.workspace, project);
    }
    if (asked.terminal != null) {
      await agentLayout.load();
      if (agentLayout.terminal == AgentTerminalSize.folded) {
        await agentLayout.setTerminal(AgentTerminalSize.normal);
      }
    }
    if (asked.newAgent) await _newAgent();
  }

  Set<(String, String)> _allAgents() => {
    for (final w in _ws.workspaces)
      for (final t in w.allTabs) (w.id, t.id),
  };

  /// A project picked in the card that has no agent gets one, as the
  /// launcher makes it with nothing typed, so the card does not stay on
  /// another project's.
  Future<void> _makeFirst(String wsId, String projectId) async {
    final key = '$wsId/$projectId';
    final empty = _ws.selectedProject?.tabs.isEmpty ?? false;
    if (!empty || !_makingFirst.add(key)) return;
    final tab = await _guard(
      () => _ws.addTab(
        wsId,
        projectId,
        model: agentDefaults.value.model,
        permissionMode: agentDefaults.value.permission,
        onlyIfShown: true,
      ),
    );
    _makingFirst.remove(key);
    if (tab is AgentTab) _giveDefaultEffort('$wsId/${tab.id}');
  }

  /// What a menu of the sidebar asked: what the same entry of the rail or the
  /// header does.
  Future<void> _act(AgentMenuAction action, AgentFocus asked) async {
    final w = _ws.workspaces.firstWhere((w) => w.id == asked.workspace);
    final project = asked.project == null ? null : w.project(asked.project!);
    final tab = project?.tabs.where((t) => t.id == asked.tab).firstOrNull;
    // Asked about an agent, not to start it: it stays as it is.
    if (tab != null) _noWake.add('${w.id}/${tab.id}');
    // The workspace the question is about is the one behind it.
    if (_ws.selectedId != w.id) _ws.selectWorkspace(w.id);
    final databases = widget.databases;
    switch (action) {
      case AgentMenuAction.renameWorkspace:
        await _renameWorkspace(w);
      case AgentMenuAction.databaseAccess:
        if (databases != null) await showDbAccess(context, databases, w);
      case AgentMenuAction.deleteWorkspace:
        await _deleteWorkspace(w);
      case AgentMenuAction.importSessions:
        await _importSessions();
      case AgentMenuAction.wakeHooks:
        await _wakeHooksDialog();
      case AgentMenuAction.changeFolder:
        if (project != null) await _changeFolder(w, project);
      case AgentMenuAction.removeProject:
        if (project != null) await _removeProject(w, project);
      case AgentMenuAction.renameAgent:
        if (tab != null) {
          await _renameTabDialog((project: project!, tab: tab));
        }
      case AgentMenuAction.resetAgentName:
        if (tab != null) await _resetTabName((project: project!, tab: tab));
      case AgentMenuAction.sleepWhenIdle:
        if (tab != null) await _idleDialog((project: project!, tab: tab));
      case AgentMenuAction.reloadAgent:
        if (tab != null) await _reloadDialog(w.id, tab.id);
      case AgentMenuAction.removeAgent:
        if (tab != null) await _removeTab(w, tab);
    }
  }

  /// Whether each project's folder is on the host, by path: false is a folder
  /// that is not there, which the sidebar warns of and the terminal says.
  final _folderOk = <String, bool>{};
  final _probing = <String>{};

  /// Why an agent's start failed, by `ws/tab`; the tab says it.
  final _startErrors = <String, String>{};

  /// Looks once for each project's folder on the host.
  void _probeFolders() {
    final session = widget.session;
    final browser =
        widget.browser ?? (session.canBrowseFiles ? session.fileBrowser : null);
    if (browser == null) return;
    for (final w in _ws.workspaces) {
      for (final p in w.projects) {
        final path = p.path;
        if (_folderOk.containsKey(path) || !_probing.add(path)) continue;
        unawaited(() async {
          try {
            var at = path;
            if (at == '~' || at.startsWith('~/')) {
              at = (await browser.resolveHome()) + at.substring(1);
            }
            final kind = await browser.stat(at);
            _folderOk[path] = kind == RemoteEntryKind.directory;
          } catch (_) {
            // Unknown: no warning on a host that cannot be asked.
          } finally {
            _probing.remove(path);
            if (mounted) setState(() {});
          }
        }());
      }
    }
  }

  bool _missing(AgentProject p) => _folderOk[p.path] == false;

  void _changed() {
    if (!mounted) return;
    _probeFolders();
    final notice = _ws.notice;
    if (notice != null) {
      _ws.notice = null;
      showToast(context, notice, type: TuiToastType.warning);
    }
    // Picking another workspace opens it; the one that was picked stays as
    // it was left, open or shut.
    final id = _ws.selectedId;
    if (id != null && id != _railSelected && _railLoaded) {
      if (_railSelected != null || !_railStored) {
        if (_expanded.add(id)) _saveRail();
      }
    }
    _railSelected = id;
    _tick.value++;
    setState(() {});
    _openSelected();
  }

  /// Starts and attaches the picked agent, once.
  void _openSelected() {
    if (_picking) return;
    final sel = _ws.selectedTab;
    final ws = _ws.selected;
    if (sel == null || ws == null) return;
    final key = '${ws.id}/${sel.tab.id}';
    _lastSeen['${ws.id}/${sel.project.id}'] = sel.tab.id;
    if (_touched != key) {
      _touched = key;
      unawaited(_recent.touch(ws.id, sel.tab.id));
      if (!_acting) widget.onShowAgent?.call(ws.id, sel.tab);
    }
    if (_chats.containsKey(key) || _starting.containsKey(key)) return;
    if (_noWake.contains(key)) {
      final state = _ws.stateOf(ws.id, sel.tab.id);
      if (state != 'running' && state != 'sleeping') return;
    }
    _starting[key] = _attach(ws.id, sel.tab.id).whenComplete(() {
      _starting.remove(key);
    });
  }

  Future<void> _attach(
    String wsId,
    String tabId, {
    String? permission,
    bool fork = false,
    bool recheck = false,
  }) async {
    if (_chats.containsKey('$wsId/$tabId')) return;
    try {
      // A session that still runs in the background elsewhere is not resumed:
      // claude refuses, and the tab would say only that the agent exited.
      if (!fork) {
        final hold = await _holdOf(wsId, tabId, recheck: recheck);
        if (!mounted || _chats.containsKey('$wsId/$tabId')) return;
        if (hold != null) {
          _enterHold(wsId, tabId, hold);
          return;
        }
      }
      final session = await _ws.ensureStarted(
        wsId,
        tabId,
        permissionMode: permission,
        fork: fork,
      );
      if (!mounted) return;
      final tab = _ws.workspaces
          .where((w) => w.id == wsId)
          .expand((w) => w.allTabs)
          .where((t) => t.id == tabId)
          .firstOrNull;
      if (tab == null) return;
      final chat =
          widget.chatFor?.call(wsId, tab, session) ??
          AgentChat(
            open: widget.session.openChannel,
            ws: wsId,
            tab: tabId,
            device: agentDeviceName(),
            sessionId: session,
            history: _ws.cli.transcript,
            pages: _ws.cli.pages,
            prompts: _ws.cli.prompts,
            pictures: _ws.cli.picture,
            taskTail: _ws.cli.taskTail,
            subAgents: _ws.cli.subAgents,
            subAgentLines: _ws.cli.subAgentLines,
            canReconnect: () => widget.session.isConnected,
          );
      _chats['$wsId/$tabId'] = chat
        ..addListener(_changed)
        ..addListener(() => _turnWatch(wsId, tabId, chat))
        ..addListener(() => _nameWatch(wsId, tabId, chat))
        ..addListener(() => _bgWatch(wsId, tabId, chat))
        ..addListener(() => _authWatch(wsId, tabId, chat))
        ..addListener(() => _sessionWatch(wsId, tabId, chat));
      setState(() {});
      unawaited(chat.connect());
      _sendFirst('$wsId/$tabId');
      _startErrors.remove('$wsId/$tabId');
    } on AgentCliException catch (e) {
      _startFailed(wsId, tabId, e.message);
    } catch (e) {
      // What went wrong, not a bare "could not start".
      _startFailed(wsId, tabId, 'Could not start the agent on the host: $e');
    }
  }

  // ---- a session that runs in the background elsewhere ---------------------

  /// `ws/tab`s waiting for the other session to finish (Wait pressed).
  final _holdWaiting = <String>{};
  final _holdTimers = <String, Timer>{};
  final _bgSwitching = <String>{};
  final _savingSession = <String>{};

  /// The hold for the tab, when its Claude session is alive on the host and no
  /// agent of this tab runs here; null otherwise or where it cannot be asked.
  Future<BackgroundHold?> _holdOf(
    String wsId,
    String tabId, {
    bool recheck = false,
  }) async {
    final tab = _ws.workspaces
        .where((w) => w.id == wsId)
        .expand((w) => w.allTabs)
        .where((t) => t.id == tabId)
        .firstOrNull;
    final session = tab?.session;
    if (session == null) return null;
    if (!recheck) {
      final state = _ws.stateOf(wsId, tabId);
      if (state == 'running' || state == 'sleeping') return null;
    }
    try {
      final status = await _ws.cli.sessionStatus(session);
      if (!status.live) return null;
      return BackgroundHold(session: session, id: status.id, busy: status.busy);
    } catch (_) {
      return null;
    }
  }

  void _enterHold(String wsId, String tabId, BackgroundHold hold) {
    final key = '$wsId/$tabId';
    final chat = AgentChat(
      open: widget.session.openChannel,
      ws: wsId,
      tab: tabId,
      device: agentDeviceName(),
      sessionId: hold.session,
      history: _ws.cli.transcript,
      prompts: _ws.cli.prompts,
      pictures: _ws.cli.picture,
      taskTail: _ws.cli.taskTail,
      subAgents: _ws.cli.subAgents,
      subAgentLines: _ws.cli.subAgentLines,
      hold: hold,
    );
    _chats[key] = chat..addListener(_changed);
    _holdTimers[key]?.cancel();
    _holdTimers[key] = Timer.periodic(
      widget.holdEvery,
      (_) => unawaited(_holdTick(wsId, tabId)),
    );
    setState(() {});
    unawaited(chat.connect());
  }

  void _leaveHold(String key) {
    _holdTimers.remove(key)?.cancel();
    _holdWaiting.remove(key);
    _chats.remove(key)?.dispose();
  }

  /// The other session finished: the tab becomes a normal agent, resumed.
  Future<void> _holdTick(String wsId, String tabId) async {
    final key = '$wsId/$tabId';
    final held = _chats[key]?.hold;
    if (held == null || !mounted) return;
    try {
      final status = await _ws.cli.sessionStatus(held.session);
      if (status.live || !mounted || _chats[key]?.hold == null) return;
    } catch (_) {
      return;
    }
    _leaveHold(key);
    setState(() {});
    await _attach(wsId, tabId);
  }

  void _holdWait(String wsId, String tabId) {
    setState(() => _holdWaiting.add('$wsId/$tabId'));
  }

  Future<void> _holdFork(String wsId, String tabId) async {
    _leaveHold('$wsId/$tabId');
    setState(() {});
    await _attach(wsId, tabId, fork: true);
  }

  Future<void> _holdStop(Workspace w, AgentTab t) async {
    final key = '${w.id}/${t.id}';
    final hold = _chats[key]?.hold;
    if (hold == null) return;
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Stop it there',
      message: 'Stop "${t.name}" and continue it here?',
      detail:
          '${hold.id.isEmpty ? 'The session' : 'Session ${hold.id}'} is '
          '${hold.busy ? 'working right now: stopping it cuts its turn short. ' : 'running in the background: '}'
          'Stopping it ends that process, and a question it is waiting on is '
          'lost. The conversation is kept and goes on here.',
      confirmLabel: hold.busy ? 'Stop it anyway' : 'Stop it',
      cancelLabel: 'Leave it running',
    );
    if (!ok || !mounted) return;
    try {
      await _ws.cli.importAdopt(
        session: hold.session,
        ws: w.id,
        tab: t.id,
        stop: true,
        force: hold.busy,
      );
    } catch (e) {
      if (mounted) {
        showToast(context, 'Not stopped: $e', type: TuiToastType.warning);
      }
      return;
    }
    if (!mounted) return;
    _leaveHold(key);
    setState(() {});
    await _attach(w.id, t.id);
  }

  /// The relay said claude would not resume the session as it runs in the
  /// background: the tab turns into a held one, never a bare "exited".
  void _bgWatch(String wsId, String tabId, AgentChat chat) {
    final key = '$wsId/$tabId';
    if (!chat.bgRefused || !_bgSwitching.add(key)) return;
    scheduleMicrotask(() async {
      if (_chats[key] != chat) {
        _bgSwitching.remove(key);
        return;
      }
      _chats.remove(key)?.dispose();
      await _attach(wsId, tabId, recheck: true);
      _bgSwitching.remove(key);
    });
  }

  /// `ws/tab`s whose relay was already moved into the user's tmux server for
  /// "Not logged in": once, then the sign-in card.
  final _authRetried = <String>{};

  /// ...and the ones whose second relay has not replayed its log yet: the card
  /// waits, since the replay passes the old "Not logged in" again before the
  /// new process's start clears it.
  final _authRetrying = <String>{};
  final _authFirst = <String, AgentChat>{};

  /// On a Mac the login Keychain follows the security session, which a relay
  /// detached from an SSH login lacks: its claude says "Not logged in" where
  /// the same claude in the user's tmux is signed in. Before showing the
  /// sign-in card the relay is started again from tmux, once.
  void _authWatch(String wsId, String tabId, AgentChat chat) {
    final key = '$wsId/$tabId';
    if (_authRetrying.contains(key) &&
        _authRetried.contains(key) &&
        chat.caughtUp &&
        !identical(_authFirst[key], chat)) {
      _authRetrying.remove(key);
      setState(() {});
    }
    if (!chat.notSignedIn || !_authRetried.add(key)) return;
    _authRetrying.add(key);
    _authFirst[key] = chat;
    scheduleMicrotask(() async {
      if (!mounted || _chats[key] != chat) {
        _authRetrying.remove(key);
        return;
      }
      try {
        await _ws.cli.stop(wsId, tabId);
      } catch (_) {
        // Not running any more: the start below begins it.
      }
      if (!mounted || _chats[key] != chat) return;
      _chats.remove(key)?.dispose();
      try {
        await _ws.ensureStarted(wsId, tabId, via: 'tmux');
      } catch (_) {
        // The attach below says what is wrong.
      }
      if (!mounted) return;
      setState(() {});
      _openSelected();
    });
  }

  /// A copy made of a session that runs elsewhere has a session id of its
  /// own: kept in the workspace, for every device.
  void _sessionWatch(String wsId, String tabId, AgentChat chat) {
    final sid = chat.sessionId;
    final tab = _ws.workspaces
        .where((w) => w.id == wsId)
        .expand((w) => w.allTabs)
        .where((t) => t.id == tabId)
        .firstOrNull;
    if (sid == null || tab == null || tab.session == sid) return;
    final key = '$wsId/$tabId';
    if (!_savingSession.add(key)) return;
    unawaited(
      _ws
          .setTabSession(wsId, tabId, sid)
          .whenComplete(() => _savingSession.remove(key)),
    );
  }

  /// A start the host refused: said in the tab, with Retry and Change
  /// project folder, and in a toast; the folder, when that is what it said, is
  /// marked missing.
  void _startFailed(String wsId, String tabId, String message) {
    if (!mounted) return;
    _startErrors['$wsId/$tabId'] = message;
    if (message.contains('is not a folder')) {
      final project = _ws.workspaces
          .where((w) => w.id == wsId)
          .firstOrNull
          ?.projectOfTab(tabId);
      if (project != null) _folderOk[project.path] = false;
    }
    showToast(context, message, type: TuiToastType.warning);
    setState(() {});
  }

  /// Types [text] into the project's terminal for the person, opening the
  /// terminal if it is folded. No Enter: they press it.
  void _typeInTerminal(String wsId, String projectId, String text) {
    if (_phone(context)) setState(() => _phoneTerminal = true);
    if (agentLayout.terminal == AgentTerminalSize.folded) {
      unawaited(agentLayout.setTerminal(AgentTerminalSize.normal));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      agentTerminalInput.value = AgentTerminalInput(
        wsId: wsId,
        projectId: projectId,
        text: text,
      );
    });
  }

  void _retryStart(String wsId, String tabId) {
    _startErrors.remove('$wsId/$tabId');
    setState(() {});
    _openSelected();
  }

  /// Points the project at another folder, for every device, and starts the
  /// agent that could not start.
  Future<void> _changeFolder(Workspace w, AgentProject p) async {
    final picked = await _pickFolder(p.path);
    if (picked == null || !mounted || picked == p.path) return;
    await _guard(() => _ws.setProjectPath(w.id, p.id, picked));
    if (!mounted) return;
    _folderOk.remove(p.path);
    for (final t in p.tabs) {
      _startErrors.remove('${w.id}/${t.id}');
    }
    _probeFolders();
    setState(() {});
    _openSelected();
  }

  AgentTabStatus statusOf(String wsId, String tabId) {
    final chat = _chats['$wsId/$tabId'];
    if (chat != null) {
      if (chat.sleep == 'sleeping') return AgentTabStatus.sleeping;
      if (chat.sleep == 'waking') return AgentTabStatus.waking;
      if (chat.working) return AgentTabStatus.working;
    }
    return switch (_ws.stateOf(wsId, tabId)) {
      'running' => AgentTabStatus.running,
      'sleeping' => AgentTabStatus.sleeping,
      'exited' => AgentTabStatus.exited,
      _ => chat != null ? AgentTabStatus.running : AgentTabStatus.notStarted,
    };
  }

  Future<String?> _pickFolder(String start) async {
    final custom = widget.pickFolder;
    if (custom != null) return custom(start);
    final session = widget.session;
    String? home;
    try {
      home = await session.fileBrowser.resolveHome();
    } catch (_) {}
    if (!mounted) return null;
    return showDialog<String>(
      context: context,
      builder: (_) => FolderPicker(
        start: start,
        browser: session.canBrowseFiles ? session.fileBrowser : null,
        recent: [
          for (final w in _ws.workspaces)
            for (final p in w.projects) p.path,
        ].take(8).toList(),
        home: home,
      ),
    );
  }

  Future<void> _newWorkspace() async {
    final made = await askNameAndFolder(
      context,
      title: 'New workspace',
      nameLabel: 'Workspace name',
      confirmLabel: 'Create',
      pickFolder: _pickFolder,
      startFolder: '~',
    );
    if (made == null || !mounted) return;
    await _guard(() => _ws.create(name: made.name, path: made.path));
  }

  /// The rail's Import Claude sessions…: the launcher, on the sessions.
  Future<void> _importSessions() => _launcher(sessionsOnly: true);

  Future<void> _newProject(String wsId) async {
    final made = await askNameAndFolder(
      context,
      title: 'New project',
      nameLabel: 'Project name (blank: the folder\'s)',
      confirmLabel: 'Add project',
      pickFolder: _pickFolder,
      startFolder: '~',
      nameRequired: false,
    );
    if (made == null || !mounted) return;
    await _guard(() => _ws.addProject(wsId, name: made.name, path: made.path));
  }

  Future<void> _newAgent() => _launcher();

  /// First messages waiting for their agent's chat to be live, by `ws/tab`.
  final _firstMessages = <String, (String, List<AttachedImage>)>{};
  final _firstEfforts = <String, String>{};

  Future<void> _launcher({bool sessionsOnly = false}) async {
    if (_launcherOpen) return;
    final ws = _ws.selected;
    if (ws == null) return;
    if (ws.projects.isEmpty && !sessionsOnly) return _newProject(ws.id);
    _launcherOpen = true;
    try {
      final choice = await showHostLauncher(
        context,
        run: widget.gitRun ?? LiveAgentRemote(widget.session).exec,
        cli: _ws.cli,
        open: widget.searchOpen ?? widget.session.openChannel,
        recent: _recent,
        workspaces: () => _ws.workspaces,
        status: (ws, tab) => _word(statusOf(ws, tab)),
        projects: ws.projects,
        project: _ws.selectedProject,
        sessionsOnly: sessionsOnly,
        machine: widget.session.host.displayName,
        current: switch (_ws.selectedTabId) {
          final id? => (ws.id, id),
          null => null,
        },
      );
      if (choice == null || !mounted) return;
      await _carryOut(ws, choice);
    } finally {
      _launcherOpen = false;
    }
  }

  /// Does what the launcher was answered with, in [ws]; true where there is
  /// now an agent to show. [asked] is the focus that brought the choice, where
  /// one did.
  Future<bool> _carryOut(
    Workspace ws,
    LauncherChoice choice, [
    AgentFocus? asked,
  ]) async {
    final before = _ws.selectedTabId;
    switch (choice) {
      case LaunchNew():
        await _startNew(ws, choice, asked);
      case LaunchSwitch():
        openAgent(choice.ws, choice.tab, null);
        return _ws.selectedTabId == choice.tab;
      case LaunchImport():
        await _importOne(ws, choice.session);
      case LaunchImportSeveral():
        await showImportSessions(context, ws: _ws);
    }
    return _ws.selectedTabId != before;
  }

  bool _launcherOpen = false;

  Future<void> _startNew(
    Workspace ws,
    LaunchNew made,
    AgentFocus? asked,
  ) async {
    final tab = await _guard(
      () => _ws.addTab(
        ws.id,
        made.projectId,
        model: made.model,
        permissionMode: made.permission == 'default' ? null : made.permission,
        // The new agent is the one asked for: opened as soon as it is listed,
        // so that the open joins this start. Opened only afterwards it would
        // send a second one, with --resume.
        onListed: () {
          if (asked != null && identical(asked, _focused)) _picked = asked;
        },
      ),
    );
    if (tab is! AgentTab) return;
    final key = '${ws.id}/${tab.id}';
    if (made.text.isNotEmpty || made.images.isNotEmpty) {
      _firstMessages[key] = (made.text, made.images);
    }
    _giveDefaultEffort(key);
  }

  /// Settings' default effort for an agent just made. jeansh-agent's start
  /// takes none, so it is set on the running agent, ahead of its first
  /// message; the host keeps it with that agent from then on.
  void _giveDefaultEffort(String key) {
    if (!mounted) return;
    if (agentDefaults.effort.value case final level?) {
      _firstEfforts[key] = level;
    }
    _sendFirst(key);
  }

  /// Gives a new agent its effort and sends its first message once its chat
  /// has attached and replayed, which may be after this is first called: it
  /// looks again at every change of the chat until both have gone.
  void _sendFirst(String key) {
    bool waiting() =>
        _firstEfforts.containsKey(key) || _firstMessages.containsKey(key);
    final chat = _chats[key];
    // No chat yet: _attach calls this once there is one.
    if (chat == null || !waiting()) return;
    void tryNow() {
      if (!waiting() || !chat.caughtUp) return;
      if (_firstEfforts[key] case final level?) {
        if (!chat.setEffort(level)) return;
        _firstEfforts.remove(key);
      }
      if (_firstMessages[key] case (final text, final images)?) {
        if (!chat.sendWith(text, images)) return;
        _firstMessages.remove(key);
      }
      chat.removeListener(tryNow);
    }

    chat.addListener(tryNow);
    tryNow();
  }

  /// Imports one session of this machine into the current workspace and opens
  /// it: its project the one with the same folder, or a new one; a session
  /// that runs elsewhere is held as for any agent.
  Future<void> _importOne(Workspace ws, ImportSession s) async {
    final outcome = await _ws.importSessions([s], wsId: ws.id);
    if (!mounted) return;
    final now = _ws.workspaces.where((w) => w.id == ws.id).firstOrNull;
    final tab = now?.allTabs.where((t) => t.session == s.sessionId).firstOrNull;
    if (now == null || tab == null) {
      final why =
          outcome.error ??
          (outcome.failures.isEmpty ? null : outcome.failures.first.reason) ??
          'It did not come in.';
      showToast(context, why, type: TuiToastType.warning);
      return;
    }
    final project = now.projectOfTab(tab.id);
    _setOpen(now.id, true);
    if (project != null) _ws.selectProject(now.id, project.id);
    _ws.selectTab(tab.id);
  }

  /// Runs a change of the workspaces and says what went wrong, rather than
  /// letting the host's refusal reach the framework unhandled.
  Future<Object?> _guard(Future<Object?> Function() change) async {
    try {
      return await change();
    } on AgentCliException catch (e) {
      if (mounted) showToast(context, e.message, type: TuiToastType.warning);
    } catch (_) {
      if (mounted) {
        showToast(
          context,
          'The host did not take that.',
          type: TuiToastType.warning,
        );
      }
    }
    return null;
  }

  Future<void> _renameWorkspace(Workspace w) async {
    final name = await askText(
      context,
      title: 'Rename workspace',
      label: 'Name',
      initial: w.name,
    );
    if (name == null || name.isEmpty || !mounted) return;
    await _guard(() => _ws.rename(w.id, name));
  }

  /// The line a remove or delete of [tabs] adds: the jobs that stopping
  /// their agents stops. '' when none run.
  String _jobsNote(String wsId, Iterable<AgentTab> tabs) {
    var n = 0;
    for (final t in tabs) {
      n += _runningOf(wsId, t.id);
    }
    if (n == 0) return '';
    return n == 1
        ? '\n\n1 running job will stop.'
        : '\n\n$n running jobs will stop.';
  }

  Future<void> _deleteWorkspace(Workspace w) async {
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Delete workspace',
      message: 'Delete ${w.name}?',
      detail:
          'Its agents are stopped and the workspace is removed from the '
          'server, for every device. The folders and their files stay.'
          '${_jobsNote(w.id, w.allTabs)}',
      confirmLabel: 'Delete',
      cancelLabel: 'Keep it',
    );
    if (!ok || !mounted) return;
    _dropChats(w.id);
    await _guard(() => _ws.delete(w.id));
  }

  Future<void> _removeProject(Workspace w, AgentProject p) async {
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Remove project',
      message: 'Remove ${p.name}?',
      detail:
          'Its agents are stopped. The folder and its files stay.'
          '${_jobsNote(w.id, p.tabs)}',
      confirmLabel: 'Remove',
      cancelLabel: 'Keep it',
    );
    if (!ok || !mounted) return;
    for (final t in p.tabs) {
      _dropChat(w.id, t.id);
    }
    await _guard(() => _ws.removeProject(w.id, p.id));
  }

  /// The idle time this device last handed to the host.
  late String _idleSent;

  /// The host keeps one "sleep when idle for" for every device: a device that
  /// finds none there gives the one picked on it, and one where it was changed
  /// in Settings hands it over, at once with this window open and at the next
  /// opening otherwise. A device where none was picked leaves the host to its
  /// own.
  Future<void> _syncIdleDefault() async {
    if (!mounted || !agentDefaults.idleChosen) return;
    final host = await _ws.cli.idleDefault();
    if (host == null || !mounted) return;
    final id = widget.session.host.id;
    final handed = await agentDefaults.idleHandedTo(id);
    if (!mounted) return;
    final value = agentDefaults.idle.value;
    final seq = agentDefaults.idleSeq;
    // A Never picked before picks were counted has never reached a host that
    // had a time already, and keeping agents awake is the safe way round.
    final owed =
        !host.set ||
        seq > (handed ?? 0) ||
        (handed == null && value == 'never' && host.secs != 0);
    await _handIdle(owed ? value : null, seq);
  }

  /// Hands [value] to the host (null: it has nothing to hear) and remembers
  /// that it is up to the pick [seq]; a failed hand-over is tried next time.
  Future<void> _handIdle(String? value, int seq) async {
    final id = widget.session.host.id;
    try {
      if (value != null) await _ws.cli.setIdleDefault(value);
    } catch (_) {
      return;
    }
    await agentDefaults.markIdleHanded(id, seq);
  }

  void _pushIdleDefault() {
    final v = agentDefaults.idle.value;
    if (v == _idleSent) return;
    _idleSent = v;
    unawaited(_handIdle(v, agentDefaults.idleSeq));
  }

  /// "Sleep when idle…" of an agent's menu: its own time, or the host's.
  Future<void> _idleDialog(AgentEntryRef e) async {
    final wsId = _ws.selected!.id;
    final info = _ws.infoOf(wsId, e.tab.id);
    final current = info == null || info.idleSet.isEmpty
        ? 'default'
        : (idleValueFor(info.idleSecs) ?? 'default');
    final hostLabel = idleLabelFor(info?.idleSecs ?? 900);
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) {
        var value = current;
        return StatefulBuilder(
          builder: (ctx, set) => TuiDialog(
            title: 'Sleep when idle for',
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TuiSelect<String>(
                  options: [
                    ('default', 'Same as the host'),
                    for (final c in idleChoices) (c.value, c.label),
                  ],
                  value: value,
                  onChanged: (v) => set(() => value = v),
                ),
                const SizedBox(height: 8),
                TuiText(
                  value == 'default'
                      ? 'Follows the host\'s setting in Settings › Agents '
                            '(now ${info != null && info.idleSet.isEmpty ? hostLabel : 'set there'}).'
                      : value == 'never'
                      ? 'This agent keeps running until it is stopped.'
                      : 'Only this agent. It never sleeps in the middle of '
                            'a turn, with background tasks or scheduled jobs.',
                  tone: TuiTextTone.muted,
                  size: 11,
                ),
              ],
            ),
            actions: [
              TuiButton(
                label: 'Cancel',
                variant: TuiButtonVariant.secondary,
                logName: 'Agent dialog cancel',
                onPressed: () => Navigator.pop(ctx),
              ),
              TuiButton(
                label: 'Save',
                logName: 'Agent dialog confirm',
                onPressed: () => Navigator.pop(ctx, value),
              ),
            ],
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    var tooOld = false;
    var saved = false;
    await _guard(() async {
      try {
        await _ws.setIdle(wsId, e.tab.id, picked);
      } on AgentCliException catch (err) {
        if (err.code != AgentCliException.helperTooOld) rethrow;
        tooOld = true;
        saved = err.saved;
        // So the list and this menu show what was kept, reload or not.
        if (saved) await _ws.refreshStates();
      }
      return null;
    });
    if (tooOld && mounted) {
      await _updateNeeded(wsId, e.tab.id, idle: picked, saved: saved);
    }
  }

  /// "Update needed": the agent's relay is older than the helper on the host,
  /// which an action just found out. [idle] is that action's setting, applied
  /// after the reload, and [saved] says the helper already kept it for that.
  Future<void> _updateNeeded(
    String wsId,
    String tabId, {
    String? idle,
    bool saved = false,
  }) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => TuiDialog(
        title: saved ? 'Takes effect after a reload' : 'Update needed',
        message: saved
            ? 'Saved. This agent runs an older helper, which sleeps by its old '
                  'time until it is reloaded.'
            : 'This agent runs an older helper. Reload agent.',
        actions: [
          TuiButton(
            label: saved ? 'Later' : 'Cancel',
            variant: TuiButtonVariant.secondary,
            logName: 'Agent dialog cancel',
            onPressed: () => Navigator.pop(ctx, false),
          ),
          TuiButton(
            label: 'Reload agent',
            logName: 'Agent dialog confirm',
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await _reloadDialog(wsId, tabId, idle: idle);
  }

  /// What a reload of this agent stops: each shell that is no job, Monitor, sub-agent and
  /// schedule its conversation knows of, and a count of those only the host's
  /// listing does, as an older helper's may be.
  List<String> _stoppedByReload(String wsId, String tabId) {
    final info = _ws.infoOf(wsId, tabId);
    final chat = _chats['$wsId/$tabId'];
    final processes = [
      if (chat != null)
        for (final p in processesOf(chat))
          if (p.running) p,
    ];
    final helpers = [
      if (chat != null)
        for (final t in chat.runningHelpers)
          if (!t.ownedBySubagent) t,
    ];
    final schedules = [
      if (chat != null)
        for (final j in chat.schedules.jobs)
          if (j.active) j,
    ];
    String line(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();
    String? rest(int counted, int listed, String one, String many) {
      final n = counted - listed;
      if (n <= 0) return null;
      final more = listed > 0 ? 'more ' : '';
      return n == 1 ? '1 $more$one' : '$n $more$many';
    }

    return [
      for (final p in processes)
        if (!p.job) line(p.command),
      for (final t in helpers)
        'Sub-agent: ${line(t.name.isEmpty ? t.description : t.name)}',
      for (final j in schedules) 'Schedule: ${line(j.prompt)}',
      ?rest(
        info?.bg ?? 0,
        processes.where((p) => !p.job).length + helpers.length,
        'background task',
        'background tasks',
      ),
      ?rest(
        info?.cron ?? 0,
        schedules.length,
        'scheduled job',
        'scheduled jobs',
      ),
    ];
  }

  /// Says what a reload stops, then stops the agent and starts it again on the
  /// same conversation; [idle] is applied after.
  Future<void> _reloadDialog(String wsId, String tabId, {String? idle}) async {
    final name = [
      for (final p in _ws.selected?.projects ?? const <AgentProject>[])
        for (final t in p.tabs)
          if (t.id == tabId) t.name,
    ].firstOrNull;
    final stops = _stoppedByReload(wsId, tabId);
    final jobs = _ws.infoOf(wsId, tabId)?.jobs ?? 0;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => TuiDialog(
        title: 'Reload ${name ?? 'agent'}?',
        message:
            'These stop. Claude is asked to start them again, which you can '
            'call off; a sub-agent is not started again.',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (stops.isEmpty)
              const TuiText(
                'Nothing listed. An older helper may not report everything.',
                tone: TuiTextTone.muted,
                size: 11,
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final s in stops)
                        TuiText(
                          '• $s',
                          size: 11,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ),
            if (jobs > 0)
              TuiText(
                jobs == 1
                    ? '1 running job keeps running.'
                    : '$jobs running jobs keep running.',
                tone: TuiTextTone.muted,
                size: 11,
              ),
            const SizedBox(height: 10),
            const TuiText(
              'The conversation and its session carry on. A turn in progress '
              'is cut off.',
              tone: TuiTextTone.muted,
              size: 11,
            ),
          ],
        ),
        actions: [
          TuiButton(
            label: 'Cancel',
            variant: TuiButtonVariant.secondary,
            logName: 'Agent dialog cancel',
            onPressed: () => Navigator.pop(ctx, false),
          ),
          TuiButton(
            label: 'Reload',
            logName: 'Agent dialog confirm',
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await _guard(() async {
      // The same view goes on over the reload: what was said stays on show.
      final key = '$wsId/$tabId';
      final chat = _chats[key];
      chat?.pause();
      var started = false;
      try {
        await _ws.cli.stop(wsId, tabId, reload: true);
        if (!mounted) return null;
        final session = await _ws.ensureStarted(wsId, tabId);
        if (session != null) chat?.sessionId = session;
        started = session != null;
      } finally {
        if (_chats[key] == chat && chat != null) {
          if (started) {
            unawaited(chat.reopen());
          } else {
            // Opened anew below, which says why the agent did not start.
            _chats.remove(key)?.dispose();
          }
        }
      }
      if (idle != null) await _ws.setIdle(wsId, tabId, idle);
      await _ws.refreshStates();
      return null;
    });
    if (!mounted) return;
    setState(() {});
    _openSelected();
  }

  /// What the agent list says under a running agent: when it sleeps, what
  /// holds it awake, or that it never does.
  String? noteOf(String wsId, String tabId) {
    // An older helper is said of a sleeping agent too.
    if (_ws.infoOf(wsId, tabId)?.needsReload ?? false) return oldHelperNote;
    if (statusOf(wsId, tabId) != AgentTabStatus.running) return null;
    final chat = _chats['$wsId/$tabId'];
    final jobs = chat != null && chat.caughtUp
        ? [
            for (final j in chat.schedules.jobs)
              if (j.active) j,
          ]
        : null;
    return agentIdleNote(
      _ws.infoOf(wsId, tabId),
      background: _runningOf(wsId, tabId),
      // A conversation that has been told of none says nothing against the
      // host's count.
      schedules: jobs == null || jobs.isEmpty ? null : jobs.length,
      next: jobs
          ?.map((j) => j.next)
          .whereType<DateTime>()
          .fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a),
    );
  }

  /// The schedules of [sel]'s agent, for its project's terminal dock; null
  /// while it has none to come.
  DockSchedules? _schedules(
    Workspace ws,
    ({AgentProject project, AgentTab tab})? sel,
  ) {
    if (sel == null) return null;
    final chat = _chats['${ws.id}/${sel.tab.id}'];
    if (chat == null) return null;
    final all = chat.schedules;
    final jobs = [
      for (final j in all.jobs)
        if (j.active) j,
    ];
    if (jobs.isEmpty) return null;
    return DockSchedules(
      jobs: jobs,
      history: [
        for (final j in [...all.jobs, ...all.past]) ...j.runs,
        ...all.unmatched,
      ]..sort((a, b) => b.at.compareTo(a.at)),
      cancelling: chat.isCancelling,
      onCancel: (id) {
        if (!chat.cancelSchedule(id)) {
          showToast(context, 'Not sent: no link to the agent just now.');
        }
      },
      onRun: (run) => _showRun(chat, ws.id, sel.tab.id, run),
    );
  }

  /// Brings the conversation to the turn a scheduled run began.
  void _showRun(AgentChat chat, String wsId, String tabId, ScheduleRun run) {
    final shown = run.uuid != null && chat.entryOfUuid(run.uuid!) != null;
    // The line that asks a run is not drawn: what the turn said first is.
    final turn = shown ? null : chat.turnOfSeq(run.seq);
    final uuid = turn == null ? run.uuid : chat.idOf(turn);
    if (uuid == null) {
      showToast(context, 'That turn is no longer on show.');
      return;
    }
    // A terminal filling the view would hide where it goes.
    if (agentLayout.terminal == AgentTerminalSize.maximized) {
      unawaited(agentLayout.setTerminal(AgentTerminalSize.normal));
    }
    setState(() {
      _showAgent();
      _phoneTerminal = false;
      _revealKey = '$wsId/$tabId';
      _revealUuid = uuid;
    });
  }

  /// What runs in the background for an agent: its shells, Monitors, jeansh
  /// jobs and background sub-agents. What its conversation says, once it is
  /// read to the end; until then what the host's listing counts. Jobs outlive
  /// Claude, so the host's count of them stands where it is the higher one.
  int _runningOf(String wsId, String tabId) {
    final chat = _chats['$wsId/$tabId'];
    final info = _ws.infoOf(wsId, tabId);
    if (chat == null || !chat.caughtUp) {
      return math.max(info?.bg ?? 0, info?.jobs ?? 0);
    }
    return math.max(
      processesOf(chat).where((p) => p.running).length +
          chat.runningHelpers.where((t) => !t.ownedBySubagent).length,
      info?.jobs ?? 0,
    );
  }

  /// The processes of [sel]'s agent, for its project's terminal dock.
  DockProcesses? _processes(
    Workspace ws,
    ({AgentProject project, AgentTab tab})? sel,
  ) {
    if (sel == null) return null;
    final key = '${ws.id}/${sel.tab.id}';
    final chat = _chats[key];
    if (chat == null) return null;
    return DockProcesses(
      agent: sel.tab.name,
      list: [
        for (final p in processesOf(chat))
          if (!_dismissed.contains('$key/${p.id}')) p,
      ],
      cached: (id) => _tails['$key/$id'] ?? const [],
      read: (p) async {
        final List<String> lines;
        if (p.job) {
          try {
            final out = await _ws.cli.jobTail(ws.id, sel.tab.id, p.id);
            lines = [
              for (final l in const LineSplitter().convert(out))
                stripControls(l),
            ];
          } catch (_) {
            return null;
          }
        } else {
          if (!await chat.refreshTaskOutput(p.id)) return null;
          lines = chat.backgroundTasks
              .where((t) => t.taskId == p.id)
              .expand((t) => t.tail)
              .toList();
        }
        return _tails['$key/${p.id}'] = lines;
      },
      onStop: (p) => unawaited(_stopProcess(chat, ws.id, sel.tab.id, p)),
      onDismiss: (p) => setState(() => _dismissed.add('$key/${p.id}')),
    );
  }

  Future<void> _stopProcess(
    AgentChat chat,
    String wsId,
    String tabId,
    AgentProcess process,
  ) async {
    if (process.job) {
      await _guard(() => _ws.cli.stopJob(wsId, tabId, process.id));
    } else if (!chat.stopBackground(process.id)) {
      showToast(context, 'Not stopped: no link to the agent just now.');
    }
  }

  /// The agent whose name is being edited in place.
  String? _renamingTab;

  _TabNaming _naming_() => _TabNaming(
    renamingId: _renamingTab,
    start: (e) => setState(() => _renamingTab = e.tab.id),
    dialog: _renameTabDialog,
    commit: (e, name) {
      setState(() => _renamingTab = null);
      if (name != e.tab.name) {
        unawaited(
          _guard(() => _ws.renameTab(_ws.selected!.id, e.tab.id, name)),
        );
      }
    },
    cancel: () {
      if (_renamingTab != null) setState(() => _renamingTab = null);
    },
    reset: _resetTabName,
    idle: _idleDialog,
    reload: (e) => _reloadDialog(_ws.selected!.id, e.tab.id),
    outdated: (e) =>
        _ws.infoOf(_ws.selected!.id, e.tab.id)?.needsReload ?? false,
  );

  Future<void> _renameTabDialog(AgentEntryRef e) async {
    final wsId = _ws.selected!.id;
    final name = await askText(
      context,
      title: 'Rename agent',
      label: 'Name',
      initial: e.tab.name,
    );
    if (name == null || name.isEmpty || !mounted) return;
    await _guard(() => _ws.renameTab(wsId, e.tab.id, name));
  }

  Future<void> _resetTabName(AgentEntryRef e) async {
    final wsId = _ws.selected!.id;
    final first = _chats['$wsId/${e.tab.id}']?.firstSaid;
    await _guard(() => _ws.resetTabName(wsId, e.tab.id, firstPrompt: first));
  }

  static const _wakeHooksDetail =
      'Claude Code looks a message\'s receiver up among running sessions, and '
      'a sleeping agent is none, so the sender is told it does not exist. The '
      'hook runs just before a send, wakes the agent it is for and waits a '
      'moment, so the message arrives. It is a line for SendMessage and one '
      'for ListAgents in settings.json; every other setting stays as it is, '
      'the old file is kept as settings.json.jeansh-bak, and it can be '
      'removed again from the alarm button of the top bar. Messages between '
      'sessions of different permission modes may still be held for approval '
      'by Claude Code.';

  /// The first time Agent mode opens on a host: asks once before touching
  /// ~/.claude/settings.json there, and remembers the answer.
  Future<void> _wakeHooksFirstRun() async {
    final host = widget.session.host;
    if (await AgentWakeHooks.answer(host.id) != null || !mounted) return;
    final installed = await _ws.cli.hookStatus();
    if (installed == null || !mounted) return; // no hooks on this host's agent
    if (installed) {
      await AgentWakeHooks.remember(host.id, 'installed');
      return;
    }
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Wake sleeping agents',
      message:
          'Add a hook to ~/.claude/settings.json on ${host.displayName} so a '
          'sleeping agent wakes up when another Claude session sends it a '
          'message?',
      detail: _wakeHooksDetail,
      confirmLabel: 'Install',
      cancelLabel: 'Not now',
      confirmVariant: TuiButtonVariant.primary,
    );
    if (!mounted) return;
    if (!ok) {
      await AgentWakeHooks.remember(host.id, 'declined');
      return;
    }
    await _setWakeHooks(true);
  }

  /// Installs or removes the hooks, and says how it went.
  Future<void> _setWakeHooks(bool on) async {
    final host = widget.session.host;
    try {
      if (on) {
        await _ws.cli.hookInstall();
      } else {
        await _ws.cli.hookUninstall();
      }
      await AgentWakeHooks.remember(host.id, on ? 'installed' : 'declined');
      if (mounted) {
        showToast(
          context,
          on
              ? 'A sleeping agent now wakes for another session\'s message.'
              : 'The wake hooks are removed from settings.json.',
        );
      }
    } on AgentCliException catch (e) {
      if (mounted) showToast(context, e.message, type: TuiToastType.warning);
    } catch (_) {
      if (mounted) {
        showToast(
          context,
          'The host did not take that.',
          type: TuiToastType.warning,
        );
      }
    }
  }

  /// The alarm button: installs or removes the hooks on this host, later.
  Future<void> _wakeHooksDialog() async {
    final installed = await _ws.cli.hookStatus();
    if (!mounted) return;
    if (installed == null) {
      showToast(
        context,
        'This host\'s jeansh-agent has no wake hooks, or its settings.json '
        'is not valid JSON.',
        type: TuiToastType.warning,
      );
      return;
    }
    final host = widget.session.host;
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Wake sleeping agents',
      message: installed
          ? 'The wake hook is in ~/.claude/settings.json on '
                '${host.displayName}. Remove it?'
          : 'Add a hook to ~/.claude/settings.json on ${host.displayName} so '
                'a sleeping agent wakes up when another Claude session '
                'sends it a message?',
      detail: _wakeHooksDetail,
      confirmLabel: installed ? 'Remove' : 'Install',
      cancelLabel: installed ? 'Keep it' : 'Not now',
      confirmVariant: installed
          ? TuiButtonVariant.danger
          : TuiButtonVariant.primary,
    );
    if (ok && mounted) await _setWakeHooks(!installed);
  }

  Future<void> _removeTab(Workspace w, AgentTab t) async {
    final running = _runningOf(w.id, t.id);
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Remove agent',
      message: 'Remove ${t.name}?',
      detail: running == 0
          ? 'The agent is stopped and leaves the workspace on every device.'
          : 'Its conversation leaves this list. $running running '
                '${running == 1 ? 'job' : 'jobs'} will stop.',
      confirmLabel: 'Remove',
      cancelLabel: running == 0 || _phone(context) ? 'Keep it' : 'Cancel',
    );
    if (!ok || !mounted) return;
    _dropChat(w.id, t.id);
    await _guard(() => _ws.removeTab(w.id, t.id));
  }

  void _dropChat(String wsId, String tabId) {
    _holdTimers.remove('$wsId/$tabId')?.cancel();
    _authRetried.remove('$wsId/$tabId');
    _authRetrying.remove('$wsId/$tabId');
    _chats.remove('$wsId/$tabId')?.dispose();
    _dropSubTabs('$wsId/$tabId/');
  }

  void _dropSubTabs(String under) {
    _subTabs.removeWhere((t) => t.key.startsWith(under));
    if (_activeSub?.startsWith(under) ?? false) _activeSub = null;
  }

  void _dropChats(String wsId) {
    for (final key
        in _chats.keys.where((k) => k.startsWith('$wsId/')).toList()) {
      _holdTimers.remove(key)?.cancel();
      _chats.remove(key)?.dispose();
    }
    _dropSubTabs('$wsId/');
  }

  /// Search: every agent of the host, the hits of [first] ahead of the rest.
  Future<void> _palette({({String ws, String tab})? first}) async {
    if (_paletteOpen) return;
    _paletteOpen = true;
    try {
      await _showPalette(first);
    } finally {
      _paletteOpen = false;
    }
  }

  Future<void> _showPalette(({String ws, String tab})? first) async {
    final search = AgentSearch(
      widget.searchOpen ?? widget.session.openChannel,
      // As many as the helper gives, so the agent on show is not crowded out
      // of its own group by newer matches elsewhere.
      limit: first == null ? 50 : 1000,
    );
    final recents = <PaletteRecent>[];
    for (final r in await _recent.load()) {
      final ws = _ws.workspaces.where((w) => w.id == r.ws).firstOrNull;
      final project = ws?.projectOfTab(r.tab);
      final tab = project?.tabs.where((t) => t.id == r.tab).firstOrNull;
      if (ws == null || project == null || tab == null) continue;
      recents.add(
        PaletteRecent(
          ws: ws.id,
          tab: tab.id,
          where: '${ws.name} › ${project.name} › ${tab.name}',
          status: _word(statusOf(ws.id, tab.id)),
        ),
      );
    }
    if (!mounted) {
      search.dispose();
      return;
    }
    final choice = await showAgentPalette(
      context,
      search: search,
      recent: recents,
      first: first,
      page: _phone(context),
    );
    search.dispose();
    if (choice == importChoice) {
      if (mounted) await _importSessions();
    } else if (choice != null && mounted) {
      openAgent(choice.ws, choice.tab, choice.uuid);
    }
  }

  /// Shows an agent found by search or from the recent list: its workspace
  /// and project picked and unfolded, its tab on show, and the message
  /// scrolled to. An agent that is not running stays so.
  @visibleForTesting
  void openAgent(String wsId, String tabId, String? uuid) {
    final ws = _ws.workspaces.where((w) => w.id == wsId).firstOrNull;
    final project = ws?.projectOfTab(tabId);
    if (ws == null || project == null) {
      showToast(context, 'That agent is gone.', type: TuiToastType.warning);
      return;
    }
    final key = '$wsId/$tabId';
    _noWake.add(key);
    _revealKey = uuid == null ? null : key;
    _revealUuid = uuid;
    _setOpen(wsId, true);
    _ws.selectProject(wsId, project.id);
    _ws.selectTab(tabId);
    _leaveSubTab(wsId, tabId);
  }

  @visibleForTesting
  String get selectedForTest => '${_ws.selectedId}/${_ws.selectedTabId}';

  @visibleForTesting
  void startDormantForTest(String wsId, String tabId) =>
      _startDormant(wsId, tabId);

  void _startDormant(String wsId, String tabId) {
    _noWake.remove('$wsId/$tabId');
    unawaited(_attach(wsId, tabId));
  }

  // ---- a phone (D10p) -------------------------------------------------------

  bool _phone(BuildContext context) => agentPhone(context);

  /// The project's terminal shows on a phone only when asked for.
  bool _phoneTerminal = false;

  /// The agent's name and status over its conversation, with the shell's tab
  /// bar under it. The right panel and the dock are behind Details.
  Widget _phoneScreen(TermulPalette p) {
    final ws = _ws.selected;
    final sel = _ws.selectedTab;
    // Gone while the keyboard is up, so the conversation keeps its rows.
    final bar = MediaQuery.viewInsetsOf(context).bottom > 0
        ? null
        : widget.phoneBar?.call(_pill(ws, sel));
    return Focus(
      autofocus: true,
      child: Scaffold(
        backgroundColor: p.bg,
        body: SafeArea(
          bottom: bar == null,
          child: Column(
            children: [
              _phoneHeader(p, ws, sel),
              if (widget.onReconnect != null && !widget.session.isConnected)
                _reconnectBar(),
              Expanded(child: _main(strip: false)),
              ?bar,
            ],
          ),
        ),
      ),
    );
  }

  bool _asking(String wsId, String tabId) {
    final status = statusOf(wsId, tabId);
    return (status == AgentTabStatus.running ||
            status == AgentTabStatus.working) &&
        (_ws.infoOf(wsId, tabId)?.asking ?? 0) > 0;
  }

  /// `Working · svc-auth`.
  String _phoneStatus(
    Workspace ws,
    ({AgentProject project, AgentTab tab}) sel,
  ) {
    final word = _asking(ws.id, sel.tab.id)
        ? 'Needs you'
        : noteOf(ws.id, sel.tab.id) ??
              switch (statusOf(ws.id, sel.tab.id)) {
                AgentTabStatus.working => 'Working',
                AgentTabStatus.running => 'Idle',
                AgentTabStatus.sleeping => 'Sleeping',
                AgentTabStatus.waking => 'Waking',
                AgentTabStatus.exited => 'Stopped',
                AgentTabStatus.notStarted => 'Not started',
              };
    return '$word · ${sel.project.name}';
  }

  /// The agent as the tab bar's pill: the tab that is showing.
  PhoneTab _pill(Workspace? ws, ({AgentProject project, AgentTab tab})? sel) {
    final open = ws != null && sel != null;
    final name = open ? sel.tab.name : widget.session.host.displayName;
    final state = !open
        ? TabState.none
        : _asking(ws.id, sel.tab.id)
        ? TabState.needsYou
        : switch (statusOf(ws.id, sel.tab.id)) {
            AgentTabStatus.working => TabState.working,
            AgentTabStatus.exited => TabState.disconnected,
            _ => TabState.none,
          };
    return PhoneTab(
      icon: Icons.smart_toy_outlined,
      name: () => name,
      closeLabel: () => 'Close agent screen',
      about: () => (open ? _phoneStatus(ws, sel) : 'Agent mode', state),
      changes: _tick,
      selected: true,
      menu: [
        if (open) ('Rename…', () => _renameTabDialog(_refOf(sel))),
        if (open)
          ('Reload agent…', () => unawaited(_reloadDialog(ws.id, sel.tab.id))),
      ],
      onTap: () {},
      onClose: () => unawaited(Navigator.of(context).maybePop()),
    );
  }

  AgentEntryRef _refOf(({AgentProject project, AgentTab tab}) sel) =>
      (project: sel.project, tab: sel.tab);

  Widget _phoneHeader(
    TermulPalette p,
    Workspace? ws,
    ({AgentProject project, AgentTab tab})? sel,
  ) {
    final open = ws != null && sel != null;
    return Container(
      key: const ValueKey('agent-header'),
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                TuiText(
                  open ? sel.tab.name : widget.session.host.displayName,
                  size: 14,
                  bold: true,
                  overflow: TextOverflow.ellipsis,
                ),
                TuiText(
                  open ? _phoneStatus(ws, sel) : 'Agent mode',
                  key: const ValueKey('agent-phone-status'),
                  size: 11,
                  tone: TuiTextTone.muted,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TuiButton(
            key: const ValueKey('agent-details-button'),
            label: 'Details',
            variant: TuiButtonVariant.secondary,
            logName: 'Agent details',
            onPressed: open ? _openDetails : null,
          ),
          TuiMenuButton<String>(
            key: const ValueKey('agent-header-more'),
            tooltip: 'More',
            icon: '⋯',
            entries: const [],
            onPressed: () => unawaited(_openMore(ws, sel)),
          ),
        ],
      ),
    );
  }

  /// The header's ⋮: a sheet headed by the agent's name.
  Future<void> _openMore(
    Workspace? ws,
    ({AgentProject project, AgentTab tab})? sel,
  ) async {
    final open = ws != null && sel != null;
    final naming = _naming_();
    TuiMenuItem<VoidCallback> item(
      String label,
      VoidCallback run, {
      String? logName,
      bool destructive = false,
    }) => TuiMenuItem(
      value: run,
      label: label,
      logName: logName,
      destructive: destructive,
    );
    final run = await showMenuSheet<VoidCallback>(context, [
      item('Workspaces', _openWorkspaces),
      item('New agent', () => unawaited(_newAgent())),
      item(
        'Search',
        () => unawaited(
          _palette(first: open ? (ws: ws.id, tab: sel.tab.id) : null),
        ),
      ),
      if (open)
        item('Show the terminal', () => setState(() => _phoneTerminal = true)),
      if (widget.onOpenTerminal != null)
        item(
          'SSH terminal',
          () => widget.onOpenTerminal?.call(),
          logName: 'Agent ssh terminal',
        ),
      item(
        'Wake sleeping agents…',
        () => unawaited(_wakeHooksDialog()),
        logName: 'Agent wake hooks',
      ),
      if (open) ...[
        item('Sleep when idle…', () => naming.idle(_refOf(sel))),
        item('Rename…', () => naming.dialog(_refOf(sel))),
        item('Reset to automatic name', () => naming.reset(_refOf(sel))),
        if (naming.outdated(_refOf(sel)))
          item('Reload agent…', () => naming.reload(_refOf(sel))),
        item(
          'Remove agent…',
          () => unawaited(_removeTab(ws, sel.tab)),
          destructive: true,
        ),
      ],
    ], title: open ? sel.tab.name : widget.session.host.displayName);
    if (mounted) run?.call();
  }

  /// The workspaces and their projects in a sheet, shut once one is picked.
  void _openWorkspaces() {
    final before = (_ws.selectedId, _ws.selectedProjectId);
    ModalRoute<Object?>? route;
    void picked() {
      if ((_ws.selectedId, _ws.selectedProjectId) != before &&
          (route?.isCurrent ?? false)) {
        route!.navigator?.pop();
      }
    }

    _ws.addListener(picked);
    unawaited(
      showTuiSheet<void>(
        context,
        builder: (sheet) {
          route = ModalRoute.of(sheet);
          return Flexible(
            child: ValueListenableBuilder(
              valueListenable: _tick,
              builder: (_, _, _) => _rail(showAgents: false),
            ),
          );
        },
      ).whenComplete(() => _ws.removeListener(picked)),
    );
  }

  void _openDetails() {
    final sel = _ws.selectedTab;
    if (sel != null) unawaited(_gitFor(sel.project).refresh());
    unawaited(
      showTuiSheet<void>(
        context,
        builder: (sheet) => Flexible(
          child: ValueListenableBuilder(
            valueListenable: _tick,
            builder: (_, _, _) => _details(sheet),
          ),
        ),
      ),
    );
  }

  Widget _details(BuildContext sheet) {
    final ws = _ws.selected;
    final sel = _ws.selectedTab;
    if (ws == null || sel == null) return const SizedBox.shrink();
    void close() => Navigator.of(sheet).pop();
    final schedules = _schedules(ws, sel);
    return AgentDetails(
      working: _panel(closeDetails: close) ?? const SizedBox.shrink(),
      processes: _processes(ws, sel),
      schedules: schedules == null
          ? null
          : DockSchedules(
              jobs: schedules.jobs,
              history: schedules.history,
              cancelling: schedules.cancelling,
              onCancel: schedules.onCancel,
              onRun: (run) {
                close();
                schedules.onRun(run);
              },
            ),
      onProcess: (process) => unawaited(
        Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => ProcessScreen(
              id: process.id,
              listenable: _tick,
              processes: () => _processes(ws, sel),
            ),
          ),
        ),
      ),
    );
  }

  void _openSubScreen(AgentChat chat, String agent, String id) => unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SubAgentScreen(
          agent: agent,
          chat: chat,
          id: id,
          onTapLink: _subLink,
        ),
      ),
    ),
  );

  /// A change's diff as the phone's Git mode shows one.
  void _openPhoneDiff(AgentGit? git, GitFile file) {
    if (git == null) return;
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (page) => GitDiffPage(
            diff: GitDiff(
              key: 'agent:${git.folder}:${file.path}',
              title: file.path.split('/').last,
              subtitle: file.path,
              read: () => git.diff(file.path),
            ),
            onClose: () => unawaited(Navigator.of(page).maybePop()),
          ),
        ),
      ),
    );
  }

  // ---- drawing --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    // What is on show may have just changed.
    agentNotices.look();
    final p = TermulThemeData.of(context).palette;
    if (_phone(context)) return _phoneScreen(p);
    final wide =
        MediaQuery.sizeOf(context).width >= AgentLayoutSetting.narrowBelow;
    final side = wide && agentLayout.place == AgentTabsPlace.side;
    final card = widget.chrome == AgentChrome.card;
    return Focus(
      autofocus: true,
      child: Scaffold(
        backgroundColor: p.bg,
        drawer: card || wide
            ? null
            : Drawer(
                backgroundColor: p.sidebar,
                child: SafeArea(child: _rail(showAgents: false)),
              ),
        // On a desktop the header is the title bar's own row, so nothing is
        // kept clear above it.
        body: SafeArea(
          top: !drawsInTitleBar,
          child: Column(
            children: [
              if (!card) _header(wide),
              if (widget.onReconnect != null && !widget.session.isConnected)
                _reconnectBar(),
              Expanded(
                child: card
                    ? _main(strip: false)
                    : wide
                    ? Row(
                        children: [
                          SizedBox(width: 248, child: _rail(showAgents: side)),
                          VerticalDivider(width: 1, color: p.border),
                          Expanded(child: _main(strip: !side)),
                        ],
                      )
                    : _main(strip: true),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _reconnecting = false;

  Widget _reconnectBar() {
    final p = TermulThemeData.of(context).palette;
    return Container(
      key: const ValueKey('agent-reconnect-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      color: p.sidebar,
      child: Row(
        children: [
          const Expanded(
            child: TuiText(
              'Connection to the host lost. The agents keep running there.',
              tone: TuiTextTone.yellow,
              size: 12,
            ),
          ),
          TuiButton(
            label: 'Reconnect',
            logName: 'Agent reconnect',
            onPressed: _reconnecting
                ? null
                : () async {
                    setState(() => _reconnecting = true);
                    final ok = await widget.onReconnect!();
                    if (!mounted) return;
                    setState(() => _reconnecting = false);
                    if (ok) {
                      await _ws.load();
                    }
                  },
          ),
        ],
      ),
    );
  }

  Widget _header(bool wide) {
    final p = TermulThemeData.of(context).palette;
    final agents = _ws.workspaces.fold<int>(0, (n, w) => n + w.allTabs.length);
    // Compact: ~38 high, in the window's title row on a desktop, clear of the
    // Mac's buttons at the left and the Windows and Linux ones at the right.
    return ValueListenableBuilder(
      valueListenable: titleBar,
      builder: (context, measured, _) => _headerRow(wide, p, agents, measured),
    );
  }

  Widget _headerRow(
    bool wide,
    TermulPalette p,
    int agents,
    ({double inset, double height}) measured,
  ) {
    final band = drawsInTitleBar
        ? (drawsWindowButtons ? windowButtonsHeight : measured.height)
        : 0.0;
    final inset = drawsInTitleBar && !drawsWindowButtons ? measured.inset : 0.0;
    final right = drawsWindowButtons ? WindowButtons.width : 0.0;
    final height = band > 38 ? band : 38.0;
    return Container(
      key: const ValueKey('agent-header'),
      height: height,
      padding: EdgeInsets.fromLTRB(10 + inset, 0, 10 + right, 0),
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final local = widget.session.host.id == localHostId;
          final status = local
              ? 'This machine · ${agentsLabel(agents)}'
              : '${widget.session.host.displayName} · SSH · '
                    '${agentsLabel(agents)}';
          final step = _headerStep(
            context,
            box.maxWidth,
            status,
            wide: wide,
            local: local,
          );
          // The status and the actions are in the ⋮ menu.
          final more = step > 1;
          // A narrow window beside its own buttons: no name, no badge.
          final tight = step > 2;
          final host = TuiText(
            widget.session.host.displayName,
            tone: TuiTextTone.muted,
            overflow: TextOverflow.ellipsis,
          );
          return Row(
            children: [
              if (!wide)
                Builder(
                  builder: (ctx) => IconButton(
                    tooltip: 'Workspaces',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.menu, size: 18),
                    onPressed: () => Scaffold.of(ctx).openDrawer(),
                  ),
                ),
              if (tight)
                Expanded(child: host)
              else ...[
                const TuiText(appName, tone: TuiTextTone.green, bold: true),
                const SizedBox(width: 12),
                Flexible(child: host),
                const SizedBox(width: 10),
                const TuiBadge(label: 'AGENT MODE', tone: TuiTextTone.green),
                const Spacer(),
              ],
              if (!wide)
                IconButton(
                  tooltip: 'Files',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.folder_outlined, size: 18),
                  onPressed: _ws.selectedTab == null ? null : _openFilesPage,
                ),
              if (!more)
                IconButton(
                  key: const ValueKey('agent-wake-hooks'),
                  tooltip: 'Wake sleeping agents for other sessions\' messages',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.alarm, size: 18),
                  onPressed: () => unawaited(_wakeHooksDialog()),
                ),
              if (widget.onOpenTerminal != null && !more)
                wide
                    ? Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: TuiButton(
                          key: const ValueKey('agent-ssh-terminal'),
                          label: 'SSH terminal',
                          variant: TuiButtonVariant.secondary,
                          logName: 'Agent ssh terminal',
                          onPressed: widget.onOpenTerminal,
                        ),
                      )
                    : IconButton(
                        key: const ValueKey('agent-ssh-terminal'),
                        tooltip: 'SSH terminal',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.terminal, size: 18),
                        onPressed: widget.onOpenTerminal,
                      ),
              if (wide && step == 0)
                _SearchButton(
                  shortcut: defaultTargetPlatform == TargetPlatform.macOS
                      ? '⌘P'
                      : 'Ctrl+P',
                  onTap: () => unawaited(_palette()),
                )
              else
                IconButton(
                  tooltip: 'Search agents and conversations',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.search, size: 18),
                  onPressed: () => unawaited(_palette()),
                ),
              if (wide && !more) ...[
                const SizedBox(width: 12),
                TuiBadge(
                  key: const ValueKey('agent-status-chip'),
                  label: status,
                  tone: TuiTextTone.muted,
                ),
              ],
              if (wide && local) const OtherDevicesInfo(),
              if (wide &&
                  agentLayout.panel == AgentPanelState.closed &&
                  _ws.selectedTab != null)
                IconButton(
                  key: const ValueKey('panel-reopen'),
                  tooltip: 'Show the panel',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.view_sidebar_outlined, size: 18),
                  onPressed: _reopenPanel,
                ),
              if (more)
                TuiMenuButton<String>(
                  key: const ValueKey('agent-header-more'),
                  tooltip: 'More',
                  entries: [
                    TuiMenuItem(value: 'status', label: status, enabled: false),
                    const TuiMenuDivider(),
                    const TuiMenuItem(
                      value: 'wake',
                      label: 'Wake sleeping agents…',
                      logName: 'Agent wake hooks',
                    ),
                    if (widget.onOpenTerminal != null)
                      const TuiMenuItem(
                        value: 'ssh',
                        label: 'SSH terminal',
                        logName: 'Agent ssh terminal',
                      ),
                  ],
                  onSelected: (value) => value == 'wake'
                      ? unawaited(_wakeHooksDialog())
                      : widget.onOpenTerminal?.call(),
                ),
            ],
          );
        },
      ),
    );
  }

  /// How much of the top bar gives way so that it fits [width]: 0 nothing,
  /// 1 the search field is its icon, 2 the status and the actions are in the
  /// ⋮ menu too, 3 the app's name and the badge go as well. A narrow window
  /// has no search field and no status chip, so it starts from icons alone.
  int _headerStep(
    BuildContext context,
    double width,
    String status, {
    required bool wide,
    required bool local,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    double text(String s, double size) {
      final painter = TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(
            fontFamily: TermulFonts.mono,
            fontSize: size,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout();
      final w = painter.width;
      painter.dispose();
      return w;
    }

    // The name, enough of the host to tell it by and the badge.
    final name = text(appName, 13) + 12 + 80 + 10 + text('AGENT MODE', 10) + 14;
    if (!wide) {
      // Workspaces, Files and Search, each an icon.
      const icons = 3 * 40.0;
      final actions = 40.0 + (widget.onOpenTerminal == null ? 0 : 40);
      if (name + icons + actions <= width) return 0;
      return name + icons + 40 <= width ? 2 : 3;
    }
    // On this machine, the other devices' icon too.
    final left = name + (local ? 24 : 0);
    final actions =
        40.0 +
        (widget.onOpenTerminal == null ? 0 : text('SSH terminal', 13) + 40);
    final chip = 12 + text(status, 10) + 14;
    if (left + actions + _SearchButton.width + chip <= width) return 0;
    return left + actions + 40 + chip <= width ? 1 : 2;
  }

  // The left column: workspaces, and below them the agents when the tabs
  // are at the side.
  Widget _rail({required bool showAgents}) {
    final p = TermulThemeData.of(context).palette;
    final workspaces = _WorkspaceSection(
      onThisMachine: widget.session.host.id == localHostId,
      ws: _ws,
      expanded: _expanded,
      statusOf: statusOf,
      onToggle: (id) => _setOpen(id, !_expanded.contains(id)),
      onSetOpen: _setOpen,
      onNewWorkspace: _newWorkspace,
      onImport: _importSessions,
      onNewProject: _newProject,
      onRename: _renameWorkspace,
      onDelete: _deleteWorkspace,
      onRemoveProject: _removeProject,
      onChangeFolder: _changeFolder,
      isMissing: _missing,
      onDatabaseAccess: widget.databases == null
          ? null
          : (w) => unawaited(showDbAccess(context, widget.databases!, w)),
    );
    if (!showAgents) {
      return ColoredBox(color: p.sidebar, child: workspaces);
    }
    return ColoredBox(
      color: p.sidebar,
      child: LayoutBuilder(
        builder: (context, box) {
          final top = box.maxHeight * agentLayout.split;
          return Column(
            children: [
              SizedBox(height: top, child: workspaces),
              _SplitHandle(
                onDrag: (dy) => agentLayout.drag((top + dy) / box.maxHeight),
                onEnd: agentLayout.save,
              ),
              Expanded(
                child: _AgentsSection(
                  entries: _entries(),
                  selectedId: _activeFile == null && _activeSub == null
                      ? _ws.selectedTabId
                      : null,
                  showProject: _ws.selectedProjectId == null,
                  statusOf: (e) => statusOf(_ws.selectedId!, e.tab.id),
                  noteOf: (e) => noteOf(_ws.selectedId!, e.tab.id),
                  onSelect: _selectAgentTab,
                  onNew: _newAgent,
                  onRemove: (e) => _removeTab(_ws.selected!, e.tab),
                  naming: _naming_(),
                  extra: [for (final f in _fileTabs) _fileChip(f, side: true)],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  List<AgentEntryRef> _entries() => [
    for (final v in _ws.visibleTabs) (project: v.project, tab: v.tab),
  ];

  /// The picked agent, with the card's sub-agent tabs stacked over it: each
  /// keeps its place, and the hidden conversation takes no typing.
  Widget _main({required bool strip}) {
    final body = _body(strip: strip);
    final subs = widget.subTabs;
    if (widget.chrome != AgentChrome.card || subs == null) return body;
    final at = subs.shown == null ? 0 : subs.open.indexOf(subs.shown!) + 1;
    return IndexedStack(
      index: at,
      sizing: StackFit.expand,
      children: [
        TickerMode(enabled: at == 0, child: body),
        for (final t in subs.open)
          KeyedSubtree(
            key: ValueKey('card-sub-${t.id}'),
            child: _cardSubView(t),
          ),
      ],
    );
  }

  Widget _body({required bool strip}) {
    final ws = _ws.selected;
    if (!_ws.loaded) {
      return const Center(
        child: TuiText('Reading workspaces…', tone: TuiTextTone.muted),
      );
    }
    if (ws == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TuiText(
              _ws.error ?? 'No workspaces on this host yet.',
              tone: TuiTextTone.muted,
            ),
            const SizedBox(height: 12),
            TuiButton(
              label: '+ New workspace',
              logName: 'Agent new workspace',
              onPressed: _newWorkspace,
            ),
          ],
        ),
      );
    }
    final sel = _ws.selectedTab;
    final agentView = sel == null
        ? Center(
            child: TuiButton(
              label: '+ New agent',
              logName: 'Agent new agent',
              onPressed: _newAgent,
            ),
          )
        : KeyedSubtree(
            key: ValueKey('${ws.id}/${sel.tab.id}'),
            child: (widget.tabView ?? _defaultTabView)(
              context,
              AgentTabContext(
                databases: widget.databases,
                onOpenDatabase: widget.onOpenDatabase,
                session: widget.session,
                workspace: ws,
                project: sel.project,
                tab: sel.tab,
                chat: _chats['${ws.id}/${sel.tab.id}'],
                dormant:
                    _noWake.contains('${ws.id}/${sel.tab.id}') &&
                    const {
                          'running',
                          'sleeping',
                        }.contains(_ws.stateOf(ws.id, sel.tab.id)) ==
                        false,
                onStart: () => _startDormant(ws.id, sel.tab.id),
                revealUuid: _revealKey == '${ws.id}/${sel.tab.id}'
                    ? _revealUuid
                    : null,
                onRevealed: () {
                  if (!mounted) return;
                  setState(() {
                    _revealKey = null;
                    _revealUuid = null;
                  });
                },
                onPeek: _peekPath,
                files: _browser,
                run: widget.gitRun ?? LiveAgentRemote(widget.session).exec,
                startError: _startErrors['${ws.id}/${sel.tab.id}'],
                onRetry: () => _retryStart(ws.id, sel.tab.id),
                onChangeFolder: () => _changeFolder(ws, sel.project),
                outdated: () =>
                    _ws.infoOf(ws.id, sel.tab.id)?.needsReload ?? false,
                onUpdateNeeded: () =>
                    unawaited(_updateNeeded(ws.id, sel.tab.id)),
                onHoldWait: () => _holdWait(ws.id, sel.tab.id),
                onHoldFork: () => _holdFork(ws.id, sel.tab.id),
                onHoldStop: () => _holdStop(ws, sel.tab),
                holdWaiting: _holdWaiting.contains('${ws.id}/${sel.tab.id}'),
                signInRetrying: _authRetrying.contains(
                  '${ws.id}/${sel.tab.id}',
                ),
                onTypeInTerminal: (text) =>
                    _typeInTerminal(ws.id, sel.project.id, text),
              ),
            ),
          );
    // 0 is the agent's conversation, then the file tabs, then the sub-agents'.
    // The card has no header to hold the button that brings a closed panel
    // back, so it lies on the conversation.
    final shownView = widget.chrome == AgentChrome.card && !_phone(context)
        ? _withPanelButton(agentView)
        : agentView;
    final fileAt = _activeFile == null
        ? -1
        : _fileTabs.indexWhere((t) => t.path == _activeFile);
    final subAt = _subTabs.indexWhere((t) => t.key == _activeSub);
    final shown = fileAt >= 0
        ? fileAt + 1
        : subAt >= 0
        ? _fileTabs.length + subAt + 1
        : 0;
    final content = _fileTabs.isEmpty && _subTabs.isEmpty
        ? shownView
        : IndexedStack(
            index: shown,
            children: [
              KeyedSubtree(key: const ValueKey('agent-view'), child: shownView),
              for (final f in _fileTabs)
                KeyedSubtree(
                  key: ValueKey('file-${f.path}'),
                  child: _editorFor(
                    context,
                    f.path,
                    f.line,
                    () => _closeFile(f.path),
                  ),
                ),
              for (final t in _subTabs)
                KeyedSubtree(
                  key: ValueKey('subtab-${t.key}'),
                  child: _subView(t),
                ),
            ],
          );
    final wide = _wide(context);
    // A project with no agent has its terminals too.
    final docked = sel?.project ?? _ws.selectedProject;
    if (docked != null) {
      _docks['${ws.id}/${docked.id}'] = (ws: ws, project: docked);
    }
    final tabs = Column(
      children: [
        if (strip)
          _TabStrip(
            entries: _entries(),
            selectedId: _activeFile == null && _activeSub == null
                ? _ws.selectedTabId
                : null,
            showProject: _ws.selectedProjectId == null,
            statusOf: (e) => statusOf(ws.id, e.tab.id),
            noteOf: (e) => noteOf(ws.id, e.tab.id),
            onSelect: _selectAgentTab,
            onNew: _newAgent,
            onRemove: (e) => _removeTab(ws, e.tab),
            modelOf: (e) => e.tab.model,
            naming: _naming_(),
            extra: [
              for (final f in _fileTabs) _fileChip(f, side: false),
              for (final t in _subTabs) _subChip(t),
            ],
          ),
        Expanded(child: _withTerminal(content, ws, sel, wide)),
      ],
    );
    if (!wide) {
      _panelFolded = false;
      return tabs;
    }
    return LayoutBuilder(
      builder: (context, box) {
        final room = box.maxWidth - AgentLayoutSetting.minConversation;
        _panelFolded = agentLayout.panelWidth > room;
        final panel = _panel(room: room);
        return panel == null
            ? tabs
            : Row(
                children: [
                  Expanded(child: tabs),
                  panel,
                ],
              );
      },
    );
  }

  /// [view] with the closed panel's button in its top corner.
  Widget _withPanelButton(Widget view) => LayoutBuilder(
    builder: (context, box) {
      final p = TermulThemeData.of(context).palette;
      return Stack(
        fit: StackFit.expand,
        children: [
          view,
          if (_wide(context) &&
              agentLayout.panel == AgentPanelState.closed &&
              _browser != null &&
              _ws.selectedTab != null)
            Positioned(
              // Under the pinned prompt's arrows where the conversation's
              // column reaches this corner.
              top: box.maxWidth < agentColumnWidth + 88 ? 34 : 17,
              right: 12,
              child: IconButton(
                key: const ValueKey('panel-reopen'),
                tooltip: 'Show the panel',
                iconSize: 16,
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.standard,
                style: IconButton.styleFrom(
                  fixedSize: const Size(32, 30),
                  minimumSize: const Size(32, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  backgroundColor: p.sidebar,
                  side: BorderSide(color: p.border),
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.all(Radius.circular(6)),
                  ),
                ),
                icon: const Icon(Icons.view_sidebar_outlined),
                onPressed: _reopenPanel,
              ),
            ),
        ],
      );
    },
  );

  /// The agent's view with the project's terminal under it, at the size this
  /// device keeps it: folded to its bar, its own height, or nearly all of the
  /// area with the conversation as a thin bar.
  Widget _withTerminal(
    Widget content,
    Workspace ws,
    ({AgentProject project, AgentTab tab})? sel,
    bool wide,
  ) {
    final docked = sel?.project ?? _ws.selectedProject;
    final current = docked == null ? null : '${ws.id}/${docked.id}';
    final chosen = agentLayout.terminalChosen;
    final phone = _phone(context);
    if (phone && !_phoneTerminal) return content;
    final size = phone
        ? AgentTerminalSize.maximized
        : !wide && !chosen
        ? AgentTerminalSize.folded
        : agentLayout.terminal;
    final run = widget.terminalRun ?? LiveAgentRemote(widget.session).exec;
    final open =
        widget.openPty ??
        (command, cols, rows) =>
            widget.session.openPty(command, columns: cols, rows: rows);
    return LayoutBuilder(
      builder: (context, box) {
        const bar = 40.0;
        // The bar and the hairline over it.
        const head = 33.0;
        final maximized = size == AgentTerminalSize.maximized;
        final height = switch (size) {
          AgentTerminalSize.folded => head,
          AgentTerminalSize.normal => agentLayout.terminalHeight.clamp(
            head + 60,
            (box.maxHeight * 0.75).clamp(head + 60, 1e9),
          ),
          AgentTerminalSize.maximized => (box.maxHeight - bar).clamp(head, 1e9),
        };
        final p = TermulThemeData.of(context).palette;
        return Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Kept while the terminal is maximized: the conversation is
                  // where it was when it comes back.
                  Offstage(offstage: maximized, child: content),
                  if (maximized)
                    Container(
                      key: const ValueKey('conversation-bar'),
                      color: p.sidebar,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
                        children: [
                          Expanded(
                            child: TuiText(
                              sel == null
                                  ? 'Conversation'
                                  : '${sel.tab.name} · ${_word(statusOf(ws.id, sel.tab.id))}',
                              tone: TuiTextTone.muted,
                              size: 12,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          TuiButton(
                            label: 'Show conversation',
                            variant: TuiButtonVariant.secondary,
                            logName: 'Agent restore terminal',
                            onPressed: () => phone
                                ? setState(() => _phoneTerminal = false)
                                : unawaited(
                                    agentLayout.setTerminal(
                                      AgentTerminalSize.normal,
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (size == AgentTerminalSize.normal)
              MouseRegion(
                cursor: SystemMouseCursors.resizeRow,
                child: GestureDetector(
                  key: const ValueKey('terminal-resize'),
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragUpdate: (d) => agentLayout.dragTerminalHeight(
                    agentLayout.terminalHeight - d.delta.dy,
                  ),
                  onVerticalDragEnd: (_) => agentLayout.saveTerminalHeight(),
                  child: const SizedBox(height: 5, width: double.infinity),
                ),
              ),
            SizedBox(
              height: height,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  for (final e in _docks.entries)
                    Offstage(
                      offstage: e.key != current,
                      child: AgentTerminalDock(
                        key: ValueKey('dock-${e.key}'),
                        workspace: e.value.ws,
                        project: e.value.project,
                        run: run,
                        open: open,
                        // A normal tab's own tmux, in control mode; a test that
                        // hands in a pty keeps plain tmux in it.
                        openCommand:
                            widget.openCommand ??
                            (widget.openPty == null &&
                                    !widget.session.agentOnWindows
                                ? widget.session.openChannel
                                : null),
                        windows:
                            widget.session.agentOnWindows &&
                            widget.terminalRun == null,
                        folded: size == AgentTerminalSize.folded,
                        folderMissing: _missing(e.value.project),
                        active: e.key == current,
                        hostId: widget.session.host.id,
                        hostName: widget.session.host.displayName,
                        upload: widget.session.canUploadFiles
                            ? (file, {onProgress, cancel}) =>
                                  widget.session.uploadToTmp(
                                    localPath: file.path,
                                    fileName: file.name,
                                    onProgress: onProgress,
                                    cancel: cancel,
                                  )
                            : null,
                        openLink: _openTerminalLink,
                        processes: e.key == current
                            ? _processes(ws, sel)
                            : null,
                        schedules: e.key == current
                            ? _schedules(ws, sel)
                            : null,
                        focus:
                            _focused?.workspace == e.value.ws.id &&
                                _focused?.project == e.value.project.id
                            ? _focused
                            : null,
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// A file open in full, as a chip of the tab strip or a row of the side
  /// list: a name, a file mark and a close.
  /// A sub-agent's tab in the strip.
  Widget _subChip(_SubTab t) {
    final p = TermulThemeData.of(context).palette;
    final selected = _activeSub == t.key;
    final chat = _chats['${t.ws}/${t.tab}'];
    final name = chat == null ? 'agent' : subNameOf(chat, t.chain.last);
    return Semantics(
      button: true,
      selected: selected,
      label: 'Sub-agent $name',
      child: InkWell(
        key: ValueKey('sub-tab-${t.key}'),
        onTap: () => setState(() {
          _activeFile = null;
          _activeSub = t.key;
        }),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: selected ? p.bg : null,
            border: Border(
              top: BorderSide(
                color: selected ? p.green : Colors.transparent,
                width: 2,
              ),
              right: BorderSide(color: p.border),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.smart_toy_outlined, size: 13, color: p.muted),
              const SizedBox(width: 6),
              TuiText(name, size: 12),
              IconButton(
                tooltip: 'Close $name',
                visualDensity: VisualDensity.compact,
                iconSize: 13,
                icon: const Icon(Icons.close),
                onPressed: () => _closeSubTab(t.key),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fileChip(_FileTab f, {required bool side}) {
    final p = TermulThemeData.of(context).palette;
    final selected = _activeFile == f.path;
    return TuiContextMenuRegion<String>(
      entries: const [TuiMenuItem(value: 'close', label: 'Close file')],
      onSelected: (_) => _askThenCloseFile(f.path),
      child: Semantics(
        button: true,
        selected: selected,
        label: 'File ${f.name}',
        child: InkWell(
          key: ValueKey('file-tab-${f.path}'),
          onTap: () => setState(() => _activeFile = f.path),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: side ? 10 : 12,
              vertical: side ? 6 : 0,
            ),
            decoration: BoxDecoration(
              color: selected ? (side ? p.selection : p.bg) : null,
              border: side
                  ? Border(
                      left: BorderSide(
                        color: selected ? p.green : Colors.transparent,
                        width: 3,
                      ),
                    )
                  : Border(
                      top: BorderSide(
                        color: selected ? p.green : Colors.transparent,
                        width: 2,
                      ),
                      right: BorderSide(color: p.border),
                    ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.description_outlined, size: 13, color: p.muted),
                const SizedBox(width: 6),
                if (side)
                  Expanded(
                    child: TuiText(f.name, overflow: TextOverflow.ellipsis),
                  )
                else
                  TuiText(f.name),
                IconButton(
                  tooltip: 'Close ${f.name}',
                  visualDensity: VisualDensity.compact,
                  iconSize: 13,
                  icon: const Icon(Icons.close),
                  onPressed: () => _askThenCloseFile(f.path),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _defaultTabView(BuildContext context, AgentTabContext tab) =>
      AgentTabView(tabContext: tab);
}

/// The + of the agent list, with the key that does the same.
String get newAgentTooltip =>
    'New agent (${defaultTargetPlatform == TargetPlatform.macOS ? '⌘T' : 'Ctrl+T'})';

typedef AgentEntryRef = ({AgentProject project, AgentTab tab});

String? _noNote(AgentEntryRef _) => null;

String _glyph(AgentTabStatus s) => switch (s) {
  AgentTabStatus.working => '◐',
  AgentTabStatus.running => '●',
  AgentTabStatus.sleeping => '☾',
  AgentTabStatus.waking => '◌',
  AgentTabStatus.exited => '×',
  AgentTabStatus.notStarted => '○',
};

TuiTextTone _tone(AgentTabStatus s) => switch (s) {
  AgentTabStatus.working => TuiTextTone.yellow,
  AgentTabStatus.running => TuiTextTone.green,
  AgentTabStatus.sleeping => TuiTextTone.dim,
  AgentTabStatus.waking => TuiTextTone.yellow,
  AgentTabStatus.exited => TuiTextTone.red,
  AgentTabStatus.notStarted => TuiTextTone.dim,
};

String _word(AgentTabStatus s) => switch (s) {
  AgentTabStatus.working => 'working',
  AgentTabStatus.running => 'running',
  AgentTabStatus.sleeping => 'sleeping',
  AgentTabStatus.waking => 'waking',
  AgentTabStatus.exited => 'stopped',
  AgentTabStatus.notStarted => 'not started',
};

/// A phone, where the agent's screen is D10p's.
bool agentPhone(BuildContext context) =>
    !isDesktop &&
    MediaQuery.sizeOf(context).width < AgentLayoutSetting.narrowBelow;

/// The host's place on a phone's tab bar while no agent is on the screen.
PhoneTab agentPill(String name, VoidCallback onClose, {Listenable? changes}) =>
    PhoneTab(
      icon: Icons.smart_toy_outlined,
      name: () => name,
      closeLabel: () => 'Close agent screen',
      about: () => ('Agent mode', TabState.none),
      changes: changes,
      selected: true,
      menu: const [],
      onTap: () {},
      onClose: onClose,
    );

/// What the tab strip and the agents list do to an agent's name: the menu's
/// Rename… (a dialog, also what a phone's long press reaches), a double-click
/// that edits it in place, and Reset to automatic name.
class _TabNaming {
  const _TabNaming({
    required this.renamingId,
    required this.start,
    required this.dialog,
    required this.commit,
    required this.cancel,
    required this.reset,
    required this.idle,
    required this.reload,
    required this.outdated,
  });

  /// The agent whose name is being edited in place, if any.
  final String? renamingId;
  final void Function(AgentEntryRef) start;
  final void Function(AgentEntryRef) dialog;
  final void Function(AgentEntryRef, String) commit;
  final VoidCallback cancel;
  final void Function(AgentEntryRef) reset;
  final void Function(AgentEntryRef) idle;

  /// Stops an agent whose helper is out of date and starts it again, offered
  /// only for one that is.
  final void Function(AgentEntryRef) reload;
  final bool Function(AgentEntryRef) outdated;

  List<TuiMenuEntry<String>> menu(AgentEntryRef e) => [
    const TuiMenuItem(value: 'rename', label: 'Rename…'),
    const TuiMenuItem(value: 'reset', label: 'Reset to automatic name'),
    const TuiMenuItem(value: 'idle', label: 'Sleep when idle…'),
    if (outdated(e)) const TuiMenuItem(value: 'reload', label: 'Reload agent…'),
    const TuiMenuItem(
      value: 'remove',
      label: 'Remove agent…',
      destructive: true,
    ),
  ];

  void select(String v, AgentEntryRef e, VoidCallback remove) {
    switch (v) {
      case 'rename':
        dialog(e);
      case 'reset':
        reset(e);
      case 'idle':
        idle(e);
      case 'reload':
        reload(e);
      default:
        remove();
    }
  }
}

/// Calls [onDouble] on a second click within 300 ms, and leaves the first
/// click to [child] at once (an InkWell's own double-tap would hold it back).
class _DoubleClick extends StatefulWidget {
  const _DoubleClick({required this.child, required this.onDouble});

  final Widget child;
  final VoidCallback onDouble;

  @override
  State<_DoubleClick> createState() => _DoubleClickState();
}

class _DoubleClickState extends State<_DoubleClick> {
  Timer? _window;

  @override
  void dispose() {
    _window?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerUp: (e) {
      if (_window?.isActive ?? false) {
        _window!.cancel();
        _window = null;
        widget.onDouble();
      } else {
        _window = Timer(const Duration(milliseconds: 300), () {});
      }
    },
    child: widget.child,
  );
}

/// A name edited where it is shown: Enter saves, Escape cancels, an empty
/// name cancels, and leaving the field cancels too.
class _InlineName extends StatefulWidget {
  const _InlineName({
    required this.initial,
    required this.onDone,
    required this.onCancel,
  });

  final String initial;
  final ValueChanged<String> onDone;
  final VoidCallback onCancel;

  @override
  State<_InlineName> createState() => _InlineNameState();
}

class _InlineNameState extends State<_InlineName> {
  late final _controller = TextEditingController(text: widget.initial)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initial.length,
    );
  final _focus = FocusNode();
  var _finished = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _finish(null);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _finish(String? name) {
    if (_finished) return;
    _finished = true;
    final v = name?.trim() ?? '';
    // After the frame: leaving the field must not rebuild a tree mid-focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (v.isEmpty) {
        widget.onCancel();
      } else {
        widget.onDone(v);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return SizedBox(
      width: 160,
      child: Focus(
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _finish(null);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: TextField(
          key: const ValueKey('agent-rename-field'),
          controller: _controller,
          focusNode: _focus,
          autofocus: true,
          maxLength: 64,
          style: TextStyle(color: p.text, fontSize: 13),
          decoration: const InputDecoration(
            isDense: true,
            counterText: '',
            contentPadding: EdgeInsets.symmetric(vertical: 4),
          ),
          onSubmitted: _finish,
        ),
      ),
    );
  }
}

// ---- the tab strip ----------------------------------------------------------

class _TabStrip extends StatelessWidget {
  const _TabStrip({
    required this.entries,
    required this.selectedId,
    required this.showProject,
    required this.statusOf,
    required this.onSelect,
    required this.onNew,
    required this.onRemove,
    required this.modelOf,
    required this.naming,
    this.noteOf = _noNote,
    this.extra = const [],
  });

  final String? Function(AgentEntryRef) noteOf;

  final _TabNaming naming;

  /// More chips after the agents': the files open in full.
  final List<Widget> extra;

  final List<AgentEntryRef> entries;
  final String? selectedId;
  final bool showProject;
  final AgentTabStatus Function(AgentEntryRef) statusOf;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;
  final void Function(AgentEntryRef) onRemove;
  final String? Function(AgentEntryRef) modelOf;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      height: 40,
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final e in entries)
                  _TabChip(
                    key: ValueKey('agent-tab-${e.tab.id}'),
                    label: showProject
                        ? '${e.project.name} · ${e.tab.name}'
                        : e.tab.name,
                    model: modelOf(e),
                    status: statusOf(e),
                    note: noteOf(e),
                    selected: e.tab.id == selectedId,
                    onTap: () => onSelect(e.tab.id),
                    onRemove: () => onRemove(e),
                    entry: e,
                    naming: naming,
                  ),
                ...extra,
                // Right of the last tab, as a browser puts it.
                IconButton(
                  key: const ValueKey('agent-new'),
                  tooltip: newAgentTooltip,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.add, size: 18),
                  onPressed: onNew,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({
    super.key,
    required this.label,
    required this.model,
    required this.status,
    required this.selected,
    required this.onTap,
    required this.onRemove,
    required this.entry,
    required this.naming,
    this.note,
  });

  /// Under a running agent: when it sleeps, what holds it, or that it never
  /// does; of any agent, that its helper is older.
  final String? note;

  final AgentEntryRef entry;
  final _TabNaming naming;
  final String label;
  final String? model;
  final AgentTabStatus status;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final renaming = naming.renamingId == entry.tab.id;
    return TuiContextMenuRegion<String>(
      entries: naming.menu(entry),
      onSelected: (v) => naming.select(v, entry, onRemove),
      child: Semantics(
        button: true,
        selected: selected,
        label: '$label, ${_word(status)}',
        child: _DoubleClick(
          onDouble: () => naming.start(entry),
          child: InkWell(
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: selected ? p.bg : null,
                border: Border(
                  top: BorderSide(
                    color: selected ? p.green : Colors.transparent,
                    width: 2,
                  ),
                  right: BorderSide(color: p.border),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TuiText(_glyph(status), tone: _tone(status), size: 12),
                  const SizedBox(width: 8),
                  if (renaming)
                    _InlineName(
                      initial: entry.tab.name,
                      onDone: (v) => naming.commit(entry, v),
                      onCancel: naming.cancel,
                    )
                  else
                    TuiText(
                      label,
                      tone: status == AgentTabStatus.sleeping
                          ? TuiTextTone.muted
                          : TuiTextTone.normal,
                    ),
                  if (model != null) ...[
                    const SizedBox(width: 6),
                    TuiText(model!, tone: TuiTextTone.muted, size: 10),
                  ],
                  if (status == AgentTabStatus.working ||
                      status == AgentTabStatus.waking ||
                      status == AgentTabStatus.sleeping &&
                          (note == null || note == oldHelperNote)) ...[
                    const SizedBox(width: 6),
                    TuiText(_word(status), tone: _tone(status), size: 10),
                  ],
                  if (note == oldHelperNote) ...[
                    const SizedBox(width: 6),
                    Tooltip(
                      message: oldHelperNote,
                      child: Icon(Icons.info_outline, size: 12, color: p.dim),
                    ),
                  ] else if (note != null) ...[
                    const SizedBox(width: 6),
                    TuiText(note!, tone: TuiTextTone.muted, size: 10),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---- the rail's two sections ------------------------------------------------

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 12, 8, 6),
    child: Row(
      children: [
        Expanded(child: TuiText(text, tone: TuiTextTone.muted, size: 11)),
      ],
    ),
  );
}

class _SplitHandle extends StatelessWidget {
  const _SplitHandle({required this.onDrag, required this.onEnd});
  final void Function(double dy) onDrag;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeRow,
      child: GestureDetector(
        key: const ValueKey('agent-split-handle'),
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: (d) => onDrag(d.delta.dy),
        onVerticalDragEnd: (_) => onEnd(),
        child: SizedBox(
          height: 9,
          child: Center(child: Container(height: 1, color: p.border)),
        ),
      ),
    );
  }
}

/// The search as a field-like button: what it searches and how to reach it.
class _SearchButton extends StatelessWidget {
  const _SearchButton({required this.shortcut, required this.onTap});

  final String shortcut;
  final VoidCallback onTap;

  static const width = 320.0;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Tooltip(
      message: 'Search agents and conversations',
      child: InkWell(
        key: const ValueKey('agent-search'),
        onTap: onTap,
        child: Container(
          width: width,
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            border: Border.all(color: p.border),
            color: p.bg,
          ),
          child: Row(
            children: [
              const Icon(Icons.search, size: 14),
              const SizedBox(width: 6),
              const Expanded(
                child: TuiText(
                  'Search agents and conversations…',
                  tone: TuiTextTone.muted,
                  size: 11,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TuiText(shortcut, tone: TuiTextTone.dim, size: 11),
            ],
          ),
        ),
      ),
    );
  }
}

/// A row that takes the focus when it is pressed, so the keys that follow
/// (← and →) go to it, and tells them to its [onKeyEvent].
class _RowFocus extends StatefulWidget {
  const _RowFocus({required this.onKeyEvent, required this.child});
  final KeyEventResult Function(FocusNode node, KeyEvent event) onKeyEvent;
  final Widget child;

  @override
  State<_RowFocus> createState() => _RowFocusState();
}

class _RowFocusState extends State<_RowFocus> {
  final _node = FocusNode(debugLabel: 'workspace row');

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _node,
    onKeyEvent: widget.onKeyEvent,
    child: Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _node.requestFocus(),
      child: widget.child,
    ),
  );
}

class _WorkspaceSection extends StatelessWidget {
  const _WorkspaceSection({
    required this.ws,
    required this.expanded,
    required this.statusOf,
    required this.onToggle,
    required this.onSetOpen,
    required this.onNewWorkspace,
    required this.onImport,
    required this.onNewProject,
    required this.onRename,
    required this.onDelete,
    required this.onRemoveProject,
    required this.onChangeFolder,
    required this.isMissing,
    this.onThisMachine = false,
    this.onDatabaseAccess,
  });

  /// The Local shell's agents: the rail says "on this machine".
  final bool onThisMachine;
  final void Function(Workspace, AgentProject) onChangeFolder;
  final bool Function(AgentProject) isMissing;
  final AgentWorkspaces ws;
  final Set<String> expanded;
  final AgentTabStatus Function(String wsId, String tabId) statusOf;
  final ValueChanged<String> onToggle;
  final void Function(String id, bool open) onSetOpen;
  final VoidCallback onNewWorkspace;
  final VoidCallback onImport;
  final ValueChanged<String> onNewProject;
  final ValueChanged<Workspace> onRename;
  final ValueChanged<Workspace> onDelete;
  final void Function(Workspace, AgentProject) onRemoveProject;

  /// "Database access…"; null where there are no databases to give.
  final ValueChanged<Workspace>? onDatabaseAccess;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionHeader(
          onThisMachine
              ? 'WORKSPACES · on this machine'
              : 'WORKSPACES · on the server',
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: [
              for (final w in ws.workspaces) ...[
                _workspaceRow(context, w),
                if (expanded.contains(w.id)) ...[
                  for (final project in w.projects)
                    _projectRow(context, w, project),
                  _plainRow(
                    context,
                    '+ Project',
                    TuiTextTone.green,
                    () => onNewProject(w.id),
                    indent: 24,
                    key: ValueKey('new-project-${w.id}'),
                  ),
                ],
              ],
              const SizedBox(height: 6),
              InkWell(
                key: const ValueKey('new-workspace'),
                onTap: onNewWorkspace,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    border: Border.all(color: p.border),
                  ),
                  child: const TuiText(
                    '+ New workspace',
                    tone: TuiTextTone.green,
                    size: 12,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              InkWell(
                key: const ValueKey('import-sessions'),
                onTap: onImport,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    border: Border.all(color: p.border),
                  ),
                  child: const TuiText(
                    'Import Claude sessions…',
                    tone: TuiTextTone.muted,
                    size: 12,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 10, 6, 6),
                child: TuiText(
                  onThisMachine ? 'Workspaces live on this machine.' : 'Workspaces live on the server, so every device sees them.',
                  tone: TuiTextTone.muted,
                  size: 11,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _plainRow(
    BuildContext context,
    String text,
    TuiTextTone tone,
    VoidCallback onTap, {
    double indent = 10,
    Key? key,
  }) => InkWell(
    key: key,
    onTap: onTap,
    child: Padding(
      padding: EdgeInsets.fromLTRB(indent, 7, 8, 7),
      child: TuiText(text, tone: tone, size: 12),
    ),
  );

  Widget _workspaceRow(BuildContext context, Workspace w) {
    final p = TermulThemeData.of(context).palette;
    final selected = ws.selectedId == w.id && ws.selectedProjectId == null;
    final open = expanded.contains(w.id);
    final agents = w.allTabs.length;
    return TuiContextMenuRegion<String>(
      entries: [
        const TuiMenuItem(value: 'rename', label: 'Rename…'),
        if (onDatabaseAccess != null)
          const TuiMenuItem(value: 'database', label: 'Database access…'),
        const TuiMenuItem(value: 'delete', label: 'Delete…', destructive: true),
      ],
      onSelected: (v) => switch (v) {
        'rename' => onRename(w),
        'database' => onDatabaseAccess?.call(w),
        _ => onDelete(w),
      },
      child: Semantics(
        button: true,
        selected: selected,
        label: 'Workspace ${w.name}',
        child: _RowFocus(
          onKeyEvent: (node, event) {
            if (event is! KeyDownEvent) return KeyEventResult.ignored;
            if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
              onSetOpen(w.id, false);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
              onSetOpen(w.id, true);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: InkWell(
            key: ValueKey('workspace-${w.id}'),
            // The name selects (all its agents) and opens it; on the one already
            // picked it opens and shuts it. The chevron always toggles.
            onTap: () {
              final picked =
                  ws.selectedId == w.id && ws.selectedProjectId == null;
              if (picked) {
                onToggle(w.id);
              } else {
                ws.selectWorkspace(w.id);
                onSetOpen(w.id, true);
              }
            },
            child: Container(
              padding: const EdgeInsets.fromLTRB(4, 8, 8, 8),
              decoration: BoxDecoration(
                color: selected ? p.selection : null,
                border: Border(
                  left: BorderSide(
                    color: selected ? p.green : Colors.transparent,
                    width: 3,
                  ),
                ),
              ),
              child: Row(
                children: [
                  InkWell(
                    onTap: () => onToggle(w.id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: AnimatedRotation(
                        key: ValueKey('chevron-${w.id}'),
                        turns: open ? 0.25 : 0,
                        duration: const Duration(milliseconds: 120),
                        child: Icon(
                          Icons.chevron_right,
                          size: 16,
                          color: p.muted,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TuiText(
                          w.name,
                          bold: selected,
                          overflow: TextOverflow.ellipsis,
                        ),
                        TuiText(
                          '${w.projects.length} projects · ${agentsLabel(agents)}',
                          tone: TuiTextTone.muted,
                          size: 11,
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
    );
  }

  Widget _projectRow(BuildContext context, Workspace w, AgentProject project) {
    final p = TermulThemeData.of(context).palette;
    final selected =
        ws.selectedId == w.id && ws.selectedProjectId == project.id;
    final counts = ws.counts(w.id, project);
    final missing = isMissing(project);
    return TuiContextMenuRegion<String>(
      entries: const [
        TuiMenuItem(value: 'folder', label: 'Change folder…'),
        TuiMenuItem(
          value: 'remove',
          label: 'Remove project…',
          destructive: true,
        ),
      ],
      onSelected: (v) => v == 'folder'
          ? onChangeFolder(w, project)
          : onRemoveProject(w, project),
      child: Semantics(
        button: true,
        selected: selected,
        label: missing
            ? 'Project ${project.name}, folder missing'
            : 'Project ${project.name}',
        child: InkWell(
          key: ValueKey('project-${w.id}-${project.id}'),
          onTap: () => ws.selectProject(w.id, project.id),
          child: Container(
            padding: const EdgeInsets.fromLTRB(24, 7, 8, 7),
            decoration: BoxDecoration(
              color: selected ? p.selection : null,
              border: Border(
                left: BorderSide(
                  color: selected ? p.green : Colors.transparent,
                  width: 3,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TuiText(
                  missing ? '⚠ ${project.name}' : project.name,
                  tone: missing ? TuiTextTone.yellow : TuiTextTone.normal,
                  overflow: TextOverflow.ellipsis,
                ),
                if (missing)
                  TuiText(
                    key: ValueKey('project-missing-${project.id}'),
                    'folder missing: change it from the menu',
                    tone: TuiTextTone.yellow,
                    size: 11,
                    overflow: TextOverflow.ellipsis,
                  ),
                TuiText(
                  '${project.path} · ${agentsLabel(counts.agents)}'
                  '${counts.sleeping > 0 ? ' · ${counts.sleeping} sleeping' : ''}',
                  tone: TuiTextTone.muted,
                  size: 11,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AgentsSection extends StatelessWidget {
  const _AgentsSection({
    required this.entries,
    required this.selectedId,
    required this.showProject,
    required this.statusOf,
    required this.onSelect,
    required this.onNew,
    required this.onRemove,
    required this.naming,
    this.noteOf = _noNote,
    this.extra = const [],
  });

  final String? Function(AgentEntryRef) noteOf;

  final _TabNaming naming;

  /// More rows after the agents': the files open in full.
  final List<Widget> extra;

  final List<AgentEntryRef> entries;
  final String? selectedId;
  final bool showProject;
  final AgentTabStatus Function(AgentEntryRef) statusOf;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;
  final void Function(AgentEntryRef) onRemove;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeader('AGENTS'),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: [
              for (final e in entries)
                Builder(
                  builder: (context) {
                    final status = statusOf(e);
                    final note = noteOf(e);
                    final selected = e.tab.id == selectedId;
                    final label = showProject
                        ? '${e.project.name} · ${e.tab.name}'
                        : e.tab.name;
                    final renaming = naming.renamingId == e.tab.id;
                    return TuiContextMenuRegion<String>(
                      entries: naming.menu(e),
                      onSelected: (v) => naming.select(v, e, () => onRemove(e)),
                      child: Semantics(
                        button: true,
                        selected: selected,
                        label: '$label, ${_word(status)}',
                        child: _DoubleClick(
                          onDouble: () => naming.start(e),
                          child: InkWell(
                            key: ValueKey('agent-tab-${e.tab.id}'),
                            onTap: () => onSelect(e.tab.id),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: selected ? p.selection : null,
                                border: Border(
                                  left: BorderSide(
                                    color: selected
                                        ? p.green
                                        : Colors.transparent,
                                    width: 3,
                                  ),
                                ),
                              ),
                              child: Row(
                                children: [
                                  TuiText(
                                    _glyph(status),
                                    tone: _tone(status),
                                    size: 12,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (renaming)
                                          _InlineName(
                                            initial: e.tab.name,
                                            onDone: (v) => naming.commit(e, v),
                                            onCancel: naming.cancel,
                                          )
                                        else
                                          TuiText(
                                            label,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        // Under the name: it can be longer
                                        // than what is beside one.
                                        if (note != null)
                                          TuiText(
                                            note,
                                            tone: TuiTextTone.muted,
                                            size: 10,
                                            maxLines: note == oldHelperNote
                                                ? 2
                                                : 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (status != AgentTabStatus.running)
                                    TuiText(
                                      _word(status),
                                      tone: _tone(status),
                                      size: 10,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ...extra,
              // At the end of the list, where the next one goes.
              Align(
                alignment: Alignment.centerLeft,
                child: IconButton(
                  key: const ValueKey('agent-new'),
                  tooltip: newAgentTooltip,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.add, size: 16),
                  onPressed: onNew,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A file opened in full beside the agents.
/// A sub-agent in a tab: its agent, and the sub-agents down to it.
class _SubTab {
  _SubTab(this.ws, this.tab, this.chain);
  final String ws;
  final String tab;
  final List<String> chain;

  String get key => '$ws/$tab/${chain.last}';
}

class _FileTab {
  _FileTab(this.path, this.line);
  final String path;
  int? line;
  String get name => path.split('/').last;
}
