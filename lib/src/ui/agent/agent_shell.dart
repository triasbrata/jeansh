// ignore_for_file: sort_child_properties_last

import 'dart:async';
import 'dart:convert' show LineSplitter;
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../agent/sub_message.dart';
import '../../agent/agent_attach.dart' show AttachedImage;
import '../../agent/agent_background.dart' show stripControls;
import '../../agent/agent_chat.dart';
import '../../agent/agent_processes.dart';
import '../../agent/agent_schedules.dart' show ScheduleRun;
import '../../chat/claude_chat.dart' show ChatPermission, ChatSaid;
import '../../chat/claude_models.dart' show hostModelCatalog;
import '../../agent/agent_cli.dart';
import '../../agent/agent_draft_store.dart';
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
import '../../screen_poll.dart';
import '../../session/local_transport.dart' show localHostId;
import '../../session/session_manager.dart';
import '../chat_page.dart' show FolderPicker;
import '../ctrl_click.dart' show LinkCandidate, LinkKind;
import '../right_click.dart' show disabledAction;
import '../terminal_page.dart' show openUrl;
import '../toast.dart';
import '../tui.dart';
import '../../windows/windows.dart' show WindowKey;
import '../title_bar.dart';
import '../git_diff_page.dart';
import '../model_menu.dart' show startEffort;
import '../v2/agent_tab.dart';
import '../v2/menu_sheet.dart';
import '../v2/phone_tabs.dart';
import '../v2/shell_scope.dart';
import 'agent_bus_controls.dart';
import 'agent_defaults.dart';
import 'agent_details.dart';
import 'machine_pictures.dart';
import 'agent_dialogs.dart';
import 'close_agent.dart';
import '../../agent/agent_import.dart';
import 'agent_import.dart';
import 'agent_launcher.dart';
import 'agent_palette.dart';
import 'bring_session.dart';
import 'peer_view.dart';
import 'process_view.dart';
import 'schedules_view.dart';
import 'sub_agent_view.dart';
import 'wake_hooks.dart';
import '../../files/file_browser.dart'
    show FileBrowser, FileBrowserException, RemoteEntryKind, RemotePath;
import '../../files/local_file_browser.dart' show windowsLocalBrowser;
import '../file_editor_page.dart' show FileEditorPage;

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

/// Shows the agent's tab, named [title], on the sub-agent at the end of
/// [chain], or with an empty chain on its conversation.
typedef OpenSubTab = void Function(
  String workspaceId,
  String tabId,
  List<String> chain,
  String title,
);

/// The agent page once jeansh-agent is on the host: the picked agent's
/// conversation, its panel and the dock, the agent named by the view's focus.
/// A focus naming only a project shows the agent last seen in it, else its
/// first, and makes one where it has none. On a phone it is the whole screen;
/// elsewhere it is a tab of a window, whose sidebar and strip do the rest.
class AgentWorkspaceView extends StatefulWidget {
  const AgentWorkspaceView({
    super.key,
    required this.session,
    required this.onClose,
    this.onReconnect,
    this.onOpenTerminal,
    this.onOpenTerminalTab,
    this.onLaunch,
    this.onOpenGit,
    this.phoneBar,
    this.onOpenPanel,
    this.focus,
    this.active = true,
    this.onShowAgent,
    this.onAgentRemoved,
    this.subTabs,
    this.openTabs,
    this.onOpenSubTab,
    this.onOpenFile,
    this.onOpenDiff,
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

  /// The panel's "Open as tab": opens a tab on the tmux session, which is one
  /// of its own by now. Null leaves the menu entry out.
  final void Function(String session)? onOpenTerminalTab;

  /// The launcher's terminal or database, which are the app's to open; null
  /// and it offers neither.
  final void Function(String workspaceId, LauncherChoice choice)? onLaunch;

  /// Shows a project of this host in Git mode, with a file's diff if one is
  /// named. Null leaves "Open in Git" out.
  final void Function(String workspaceId, String projectId, String? file)?
  onOpenGit;

  /// The shell's tab bar under a phone's agent screen, [pill] on it; null
  /// where there is none.
  final Widget? Function(PhoneTab pill)? phoneBar;

  /// Opens the panel's page over this view on a phone, which its Details
  /// button asks for, and answers when the page is gone; null leaves the
  /// button off.
  final Future<void> Function(AgentPanelAsk ask)? onOpenPanel;

  /// What the sidebar asks this window to show, then and later.
  final ValueListenable<AgentFocus?>? focus;

  /// False while the view is kept but not on show, so its chords are left to
  /// whatever is.
  final bool active;

  /// The view shows another agent than before, whatever picked it: the card's
  /// tabs follow.
  final void Function(String workspaceId, AgentTab tab)? onShowAgent;

  /// An agent went with what a sidebar menu asked for.
  final void Function(String workspaceId, String tabId)? onAgentRemoved;

  /// In the card: the host's sub-agent views, drawn here since the agents'
  /// conversations are read here.
  final AgentSubTabs? subTabs;

  /// In the card: the `ws/tab` keys that currently have a tab open in the
  /// strip (including sub-agent tabs for that agent). When a key leaves this
  /// set, its chat is released immediately. Null outside a tabbed card.
  final Set<String>? openTabs;

  /// In the card a sub-agent is shown in its agent's tab, and a file opened in
  /// full is a tab of the window's strip, this view having none.
  final OpenSubTab? onOpenSubTab;
  final void Function(String path, int? line)? onOpenFile;

  /// In the card a diff of the agent's edits is a tab too.
  final void Function(GitDiff diff)? onOpenDiff;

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
    with WidgetsBindingObserver
    implements AgentPaneSource {
  late final AgentWorkspaces _ws =
      widget.workspaces ??
      AgentWorkspaces(
        AgentCli(
          LiveAgentRemote(widget.session).exec,
          device: agentDeviceName(),
          host: widget.session.host.id,
          open: widget.session.openChannel,
        ),
      );
  final Map<String, AgentChat> _chats = {};

  /// Number of recently shown hidden agent tabs kept attached alongside the
  /// currently visible tab.
  static const int _maxHiddenChats = 3;

  /// `ws/tab` keys in order of when they were last shown; end is most recent.
  final List<String> _shownOrder = [];

  /// `ws/tab` keys whose chat was released by the hidden-tab cap so switching
  /// back re-attaches without calling `start` on the host.
  final Set<String> _released = {};

  /// Monotonic counter bumped when a tab's chat is explicitly dropped, used to
  /// ignore in-flight `_attach` completions for tabs closed mid-attach.
  final Map<String, int> _dropGen = {};
  bool _trimScheduled = false;
  AgentDraftStore? _ownDrafts;
  AgentDraftStore get _drafts =>
      AgentDraftScope.maybeOf(context) ?? (_ownDrafts ??= AgentDraftStore());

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

  /// The session whose messages stand in an agent's conversation's place, by
  /// `workspace/tab`.
  final _peerOpen = <String, AgentPeer>{};
  ScreenPoll? _poll;

  bool _paletteOpen = false;

  /// The projects whose terminal has been shown: each keeps its own dock, so
  /// going back to one finds its tabs as they were.
  final Map<String, ({Workspace ws, AgentProject project})> _docks = {};

  // What the right panel and a phone's Details list of an agent: its git
  // changes, the files it opened and, with no panel to keep them, the lists
  // folded shut.
  final Map<String, AgentGit> _gits = {};
  final Map<String, List<String>> _recentFiles = {};
  final Map<String, bool> _wasWorking = {};

  /// The panel's pages up over this view: while one is, the view is a
  /// phone's, however wide the window has become.
  int _pages = 0;

  /// The turns ended, by `ws/tab`, for the page over that agent.
  final _turns = <String, ValueNotifier<int>>{};

  /// The paths on their way to a tab: a second tap meanwhile opens no second.
  final _opening = <String>{};
  final _tick = ValueNotifier<int>(0);

  /// Null where the connection cannot browse files: then none is listed.
  FileBrowser? get _browser =>
      widget.browser ??
      (widget.session.canBrowseFiles
          ? widget.session.fileBrowser
          : widget.session.agentExe != null
          ? _windowsFiles ??= windowsLocalBrowser()
          : null);

  /// This Windows machine's own files: there is no shell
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

  /// The window's right panel, a page over the view in a narrow window; null
  /// on a phone, whose page is asked for with [AgentWorkspaceView.onOpenPanel].
  AgentPanes? _panes;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    final panes = ShellScope.agentPanesOf(context);
    if (panes != _panes) _panes?.remove(this);
    _panes = panes;
    panes?.add(widget.session.host.id, this);
  }

  @override
  Listenable get paneChanges => _tick;

  @override
  AgentPane? agentPane(String wsId, String tabId) =>
      mounted ? _paneOf(wsId, tabId) : null;

  @override
  bool hasAgent(String wsId, String tabId) =>
      mounted &&
      _ws.workspaces
              .where((w) => w.id == wsId)
              .firstOrNull
              ?.projectOfTab(tabId) !=
          null;

  /// Takes away what lies over a phone's agent screen: the panel's page.
  void _toConversation() {
    final own = ModalRoute.of(context);
    Navigator.of(context).popUntil((r) => r == own);
  }

  /// The page and, where it is one over the shell, the agent screen.
  void _leaveScreen() {
    _toConversation();
    final own = ModalRoute.of(context);
    if (own != null && !own.isFirst) Navigator.of(context).removeRoute(own);
  }

  /// The lists of one agent, for the right panel or a phone's page over the
  /// view.
  AgentPane? _paneOf(String wsId, String tabId) {
    final project = _ws.workspaces
        .where((w) => w.id == wsId)
        .firstOrNull
        ?.projectOfTab(tabId);
    if (project == null) return null;
    final key = '$wsId/$tabId';
    final chat = _chats[key];
    final agent = _agentName(wsId, tabId);
    final history = chat?.fileHistory ?? const [];
    final browses = _browser != null;
    // The agent gone to is under a phone's page.
    void leavePage() {
      if (!_inCard) _toConversation();
    }

    return AgentPane(
      needsYou: (chat?.waitsForAnswer ?? false) || _asking(wsId, tabId),
      busControls: chat == null
          ? null
          : AgentBusControls(
              paused: chat.busPaused,
              pendingGates: chat.pendingBusAsks,
              pauseReason: chat.busPauseReason,
              onPause: chat.pauseBus,
              onResume: chat.resumeBus,
              onStopAllWorkers: chat.stopAllBusWorkers,
            ),
      subAgents: chat == null ? const [] : panelSubAgents(chat),
      peers: chat == null ? const [] : _peersOf(chat, (ws: wsId, tab: tabId)),
      changed: changedFiles(history, root: project.path),
      read: [
        if (browses)
          for (final f in sessionFiles(history, root: project.path))
            if (!f.edited) f.path,
      ],
      recent: browses ? _recentOf(wsId, tabId) : const [],
      root: project.path,
      gitFiles: browses ? _gitFor(project).status?.files ?? const [] : const [],
      onOpenSub: (sub) {
        // Over the panel's page, so that the way back is to the page.
        if (chat != null && (_panes?.paged ?? false)) {
          _openSubScreen(wsId, tabId, chat, agent, sub.id);
          return;
        }
        _openSub(wsId, tabId, sub.id);
      },
      onStop: (sub) {
        if (chat != null) unawaited(_stopSubAgent(chat, agent, sub));
      },
      onOpenAgent: (other) {
        leavePage();
        _openAgent(other);
      },
      onOpenPeer: (peer) {
        if (chat == null) return;
        if (!_inCard) {
          _openPeerScreen(chat, wsId, tabId, peer);
          return;
        }
        _showPeer(wsId, tabId, peer);
      },
      onBringPeer: (peer) => unawaited(_bringPeer(wsId, tabId, peer)),
      onDiff: (file) => _openEdits(key, agent, project, file.path),
      onOpen: (path) => unawaited(_openFrom(wsId, tabId, path)),
      onOpenInGit: widget.onOpenGit == null
          ? null
          : (file) => widget.onOpenGit!(wsId, project.id, file),
      tail: _inCard ? null : _background(wsId, tabId),
    );
  }

  /// What a window has in its dock, at the end of a phone's Agent tab.
  Widget? _background(String wsId, String tabId) {
    final ws = _ws.workspaces.where((w) => w.id == wsId).firstOrNull;
    final project = ws?.projectOfTab(tabId);
    final tab = project?.tabs.where((t) => t.id == tabId).firstOrNull;
    if (ws == null || project == null || tab == null) return null;
    final sel = (project: project, tab: tab);
    final processes = _processes(ws, sel);
    final schedules = _schedules(ws, sel);
    return AgentBackground(
      processes: processes,
      schedules: schedules == null
          ? null
          : DockSchedules(
              jobs: schedules.jobs,
              history: schedules.history,
              cancelling: schedules.cancelling,
              onCancel: schedules.onCancel,
              onRun: (run) {
                _toConversation();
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

  /// What the agent did to [path], as a diff tab of its own.
  void _openEdits(String key, String agent, AgentProject project, String path) {
    final chat = _chats[key];
    final root = '${project.path}/';
    final name = path.startsWith(root) ? path.substring(root.length) : path;
    _openDiffTab(
      GitDiff(
        key: 'agent-edits:${widget.session.host.id}/$key:$path',
        title: path.split('/').last,
        subtitle: '$name · edited by $agent',
        // Read again on Reload: the agent may have edited it since.
        read: () async => editsDiff(
          name,
          changedFiles(
                chat?.fileHistory ?? const [],
                root: project.path,
              ).where((c) => c.path == path).firstOrNull?.edits ??
              const [],
        ),
      ),
    );
  }

  /// A tab in the card, else a page, as on a phone.
  void _openDiffTab(GitDiff diff) {
    if (widget.onOpenDiff case final open?) return open(diff);
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (page) => GitDiffPage(
            diff: diff,
            onClose: () => unawaited(Navigator.of(page).maybePop()),
          ),
        ),
      ),
    );
  }

  /// The agent whose tab is on show here, for its notification.
  ShownAgent? _shownAgent() {
    final ws = _ws.selected;
    final sel = _ws.selectedTab;
    if (!_visible || ws == null || sel == null) return null;
    return (host: widget.session.host.id, ws: ws.id, tab: sel.tab.id);
  }

  List<String> _recentOf(String wsId, String tabId) {
    final key = '$wsId/$tabId';
    final known = _recentFiles[key];
    if (known != null) return known;
    _recentFiles[key] = const [];
    unawaited(
      AgentRecentFiles(widget.session.host.id, wsId, tabId).load().then((list) {
        if (!mounted) return;
        setState(() => _recentFiles[key] = list);
        _tick.value++;
      }),
    );
    return const [];
  }

  /// [path] joins the files opened from this agent lately.
  void _remember(String wsId, String tabId, String path) {
    unawaited(
      AgentRecentFiles(widget.session.host.id, wsId, tabId).touch(path).then((
        list,
      ) {
        if (!mounted) return;
        setState(() => _recentFiles['$wsId/$tabId'] = list);
        _tick.value++;
      }),
    );
  }

  /// A file this agent named, in a tab at [line]: a path tapped in its
  /// conversation, or a row of its lists.
  Future<void> _openFrom(
    String wsId,
    String tabId,
    String path, {
    int? line,
    VoidCallback? before,
  }) async {
    final project = _ws.workspaces
        .where((w) => w.id == wsId)
        .firstOrNull
        ?.projectOfTab(tabId);
    if (project == null) return;
    final opened = await _openChecked(
      project.path,
      path,
      line: line,
      before: before,
    );
    if (opened != null) _remember(wsId, tabId, opened);
  }

  /// Opens [target], absolute or from [folder], once the host says it is a
  /// file: a missing one or a folder is said, and no empty tab opens. Answers
  /// with the path opened.
  Future<String?> _openChecked(
    String folder,
    String target, {
    int? line,
    // Said of nothing that is not there.
    bool quiet = false,
    VoidCallback? before,
  }) async {
    final browser = _browser;
    if (browser == null || !_opening.add(target)) return null;
    try {
      var path = resolveAgentPath(target, folder);
      if (path.startsWith('~')) {
        path = RemotePath.resolve(path, await browser.resolveHome());
      }
      final kind = await browser.stat(path);
      if (!mounted) return null;
      switch (kind) {
        case RemoteEntryKind.file:
          before?.call();
          _openFull(path, line);
          return path;
        case null:
          if (!quiet) {
            showToast(context, 'Not found: $path', type: TuiToastType.error);
          }
        default:
          showToast(context, 'Not a file: $path', type: TuiToastType.error);
      }
    } on FileBrowserException catch (error) {
      if (mounted) {
        showToast(context, error.message, type: TuiToastType.error);
      }
    } finally {
      _opening.remove(target);
    }
    return null;
  }

  /// Whether the view is a tab of a window: everywhere but on a phone, whose
  /// agent screen keeps its pages, and under such a page.
  bool get _inCard => _pages == 0 && !_phone(context);

  bool _wide(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= AgentLayoutSetting.narrowBelow;

  /// The file in Jeansh's editor, a tab of the window's strip.
  /// On a phone it is the editor's own page.
  void _openFull(String path, int? line, {String? highlight}) {
    if (widget.onOpenFile case final open? when _inCard) {
      return open(path, line);
    }
    if (_browser == null && widget.editor == null) return;
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (ctx) => _editorFor(
            ctx,
            path,
            line,
            () => Navigator.of(ctx).pop(),
            highlight: highlight,
          ),
        ),
      ),
    );
  }

  /// A path a terminal printed, opened with a Ctrl+tap or its menu, a relative
  /// one from the project's folder. Web addresses are the terminal's own.
  Future<void> _openTerminalLink(
    AgentProject project,
    LinkCandidate link, {
    List<String> longer = const [],
  }) => _openChecked(
    project.path,
    link.target,
    // A bare name only counted if it was there.
    quiet: link.kind == LinkKind.name,
  );

  Widget _editorFor(
    BuildContext context,
    String path,
    int? line,
    VoidCallback close, {
    String? highlight,
  }) =>
      widget.editor?.call(context, path, line, close) ??
      FileEditorPage(
        browser: _browser!,
        path: path,
        line: line,
        highlight: highlight,
        onClose: close,
        draftKey: '${widget.session.host.id}:$path',
        host: widget.session.host.displayName,
      );

  /// A sub-agent of an agent's: in the agent's tab, or a screen on a phone.
  void _openSub(String wsId, String tabId, String id) {
    final chat = _chats['$wsId/$tabId'];
    if (_inCard) {
      _openSubTab(wsId, tabId, [id]);
    } else if (chat != null) {
      _openSubScreen(wsId, tabId, chat, _agentName(wsId, tabId), id);
    }
  }

  void _openSubTab(String wsId, String tabId, List<String> chain) {
    // It takes the place of whatever lies over the conversation, so the way
    // back leads to the conversation.
    _peerOpen.remove('$wsId/$tabId');
    widget.onOpenSubTab?.call(wsId, tabId, chain, _agentName(wsId, tabId));
  }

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
      // It may have ended while the question was open.
      final runs = chat.backgroundTasks.any(
        (t) => t.taskId == sub.taskId && t.running,
      );
      showToast(
        context,
        runs
            ? 'Not stopped: no link to the agent just now.'
            : 'Not stopped: it has ended already.',
      );
    }
  }

  /// The card shows a sub-agent of [wsId]/[tabId] and its conversation is
  /// wanted: its conversation takes the sub-agent's place.
  void _leaveSubTab(String wsId, String tabId) {
    final shown = widget.subTabs?.shown;
    if (shown == null ||
        shown.workspaceId != wsId ||
        shown.agentTabId != tabId) {
      return;
    }
    widget.onOpenSubTab?.call(wsId, tabId, const [], _agentName(wsId, tabId));
  }

  /// A sub-agent in its agent's tab.
  Widget _cardSubView(OpenAgentTab t) {
    final key = '${t.workspaceId}/${t.agentTabId}';
    final chat = _chats[key];
    final agent = _agentName(t.workspaceId, t.agentTabId);
    if (chat == null) {
      // Its agent has no conversation here, as one that was moved while it was
      // not running: said as the conversation's place says it, with a way back.
      final ws = _ws.workspaces.where((w) => w.id == t.workspaceId).firstOrNull;
      final project = ws?.projectOfTab(t.agentTabId);
      final tab = project?.tabs.where((x) => x.id == t.agentTabId).firstOrNull;
      return SubAgentAwayView(
        agent: agent,
        onAgent: () => _leaveSubTab(t.workspaceId, t.agentTabId),
        child:
            (tab == null
                ? null
                : agentNotStarted(_tabContext(ws!, project!, tab))) ??
            const Center(
              child: TuiText('Reading the agent…', tone: TuiTextTone.muted),
            ),
      );
    }
    void open(List<String> chain) =>
        _openSubTab(t.workspaceId, t.agentTabId, chain);
    return _pictured(
      t.workspaceId,
      t.agentTabId,
      chat,
      SubAgentTabView(
        hostId: widget.session.host.id,
        chat: chat,
        agent: agent,
        chain: t.chain,
        onAgent: () => _leaveSubTab(t.workspaceId, t.agentTabId),
        onLevel: (i) => open(t.chain.sublist(0, i + 1)),
        onStop: (sub) => unawaited(_stopSubAgent(chat, agent, sub)),
        onTapLink: (text, href, title) {
          final file = parseFileLink(href);
          if (file == null) return _subLink(text, href, title);
          unawaited(
            _openFrom(t.workspaceId, t.agentTabId, file.path, line: file.line),
          );
        },
        onOpenSub: (id) => open([...t.chain, id]),
      ),
    );
  }

  /// A link in a conversation: a path opens as a file tab, the web in the
  /// browser.
  void _subLink(String text, String? href, String title) {
    final file = parseFileLink(href);
    if (file != null) return _openPicked(file.path, file.line);
    final url = Uri.tryParse(href ?? '');
    if (url != null && url.hasScheme) unawaited(openUrl(context, url));
  }

  /// The agent's name; before the host was read, the one its tab has.
  String _agentName(String wsId, String tabId) =>
      _ws.workspaces
          .where((w) => w.id == wsId)
          .firstOrNull
          ?.allTabs
          .where((t) => t.id == tabId)
          .firstOrNull
          ?.name ??
      widget.subTabs?.open
          .where((t) => t.workspaceId == wsId && t.agentTabId == tabId)
          .firstOrNull
          ?.title ??
      'agent';

  /// A path in the picked agent's conversation.
  void _openPicked(String path, int? line) {
    final ws = _ws.selected;
    final sel = _ws.selectedTab;
    if (ws == null || sel == null) return;
    unawaited(_openFrom(ws.id, sel.tab.id, path, line: line));
  }

  /// The sidebar's agents, by name.
  List<({AgentRef ref, String name})> _namedAgents() => [
    for (final w in _ws.workspaces)
      for (final t in w.allTabs) (ref: (ws: w.id, tab: t.id), name: t.name),
  ];

  /// The sessions [chat] talks with, each with the sidebar's agent it is.
  List<PanelPeer> _peersOf(AgentChat chat, AgentRef own) {
    final agents = _namedAgents();
    return [for (final peer in chat.peers) _peerRow(peer, agents, own)];
  }

  PanelPeer _peerRow(
    AgentPeer peer,
    List<({AgentRef ref, String name})> agents,
    AgentRef own,
  ) {
    final ref = agentOfPeer(peer, agents, own: own);
    if (ref == null) {
      final outside = agentsNamed(peer.name, agents, own: own).isEmpty;
      return PanelPeer(peer: peer, outside: outside);
    }
    final status = statusOf(ref.ws, ref.tab);
    final asking =
        (status == AgentTabStatus.running ||
            status == AgentTabStatus.working) &&
        (_ws.infoOf(ref.ws, ref.tab)?.asking ?? 0) > 0;
    return PanelPeer(
      peer: peer,
      agent: ref,
      status: asking
          ? 'needs you'
          : status == AgentTabStatus.exited
          ? 'ended'
          : _word(status),
      needsYou: asking,
    );
  }

  Widget _peerView(
    AgentChat chat,
    String wsId,
    String tabId,
    AgentPeer peer, {
    required VoidCallback onBack,
    VoidCallback? onAgent,
    required void Function(String uuid) onShow,
  }) {
    final outside = agentsNamed(
      peer.name,
      _namedAgents(),
      own: (ws: wsId, tab: tabId),
    ).isEmpty;
    final brings =
        outside && _projectOf(wsId, tabId) != null && peer.name != peersUnnamed;
    return PeerView(
      key: ValueKey('peer-view-$wsId/$tabId/${peer.uuid}/${peer.name}'),
      chat: chat,
      name: peer.name,
      load: () => _ws.cli.peerMessages(
        wsId,
        tabId,
        of: peer.uuid ?? '',
        name: peer.name,
      ),
      onBack: onBack,
      onAgent: onAgent ?? onBack,
      outside: outside,
      onShow: onShow,
      check: brings ? () => _ws.checkBring(wsId, tabId, peer.name) : null,
      onBring: brings
          ? (working) => _bringPeer(wsId, tabId, peer, onWorking: working)
          : null,
      onTapLink: (text, href, title) {
        final file = parseFileLink(href);
        if (file == null) return _subLink(text, href, title);
        unawaited(_openFrom(wsId, tabId, file.path, line: file.line));
      },
    );
  }

  String? _projectOf(String wsId, String tabId) => _ws.workspaces
      .where((w) => w.id == wsId)
      .firstOrNull
      ?.projectOfTab(tabId)
      ?.id;

  /// The sessions being brought in, so that one is not taken twice.
  final _bringing = <String>{};

  /// Brings the session [peer] into Wren as an agent beside [tabId] and opens
  /// it (#1147).
  Future<void> _bringPeer(
    String wsId,
    String tabId,
    AgentPeer peer, {
    ValueChanged<bool>? onWorking,
  }) async {
    if (_projectOf(wsId, tabId) == null || !_bringing.add(peer.name)) return;
    try {
      final agent = await bringSession(
        context,
        _ws,
        wsId: wsId,
        tabId: tabId,
        name: peer.name,
        host: widget.session.host.displayName,
        onWorking: onWorking,
      );
      if (agent == null || !mounted) return;
      _peerOpen.remove('$wsId/$tabId');
      if (!_inCard) {
        // Down to the agent's screen, past the panel's page and the messages.
        _toConversation();
        _phoneTerminal = false;
      }
      _openAgent(agent);
      setState(() {});
    } finally {
      _bringing.remove(peer.name);
    }
  }

  /// The messages with [peer] in the place of the agent's conversation, in its
  /// own tab. The conversation stays as it is under them.
  void _showPeer(String wsId, String tabId, AgentPeer peer) {
    _openAgent((ws: wsId, tab: tabId));
    widget.onOpenSubTab?.call(wsId, tabId, const [], _agentName(wsId, tabId));
    // A terminal filling the view would hide them.
    if (agentLayout.terminal == AgentTerminalSize.maximized) {
      unawaited(agentLayout.setTerminal(AgentTerminalSize.normal));
    }
    setState(() => _peerOpen['$wsId/$tabId'] = peer);
  }

  /// Whether the conversation can go to the line [uuid], reading it if it must.
  Future<bool> _canShow(AgentChat chat, String uuid) async {
    final shown = await chat.reveal(uuid);
    if (!shown && mounted) {
      showToast(context, 'That message is not in the conversation.');
    }
    return shown && mounted;
  }

  /// The same on a phone, a screen of its own, as a sub-agent's is.
  void _openPeerScreen(
    AgentChat chat,
    String wsId,
    String tabId,
    AgentPeer peer,
  ) => unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (screen) => Scaffold(
          body: SafeArea(
            top: false,
            child: _peerView(
              chat,
              wsId,
              tabId,
              peer,
              onBack: () => Navigator.of(screen).pop(),
              // Down to the agent's screen, past the page it came from.
              onAgent: () {
                final own = ModalRoute.of(context);
                Navigator.of(screen).popUntil((r) => r == own);
                setState(() => _phoneTerminal = false);
              },
              onShow: (uuid) async {
                // Down to the agent's screen, past the page it came from.
                final own = ModalRoute.of(context);
                if (!await _canShow(chat, uuid)) return;
                if (screen.mounted) {
                  Navigator.of(screen).popUntil((r) => r == own);
                }
                setState(() {
                  _phoneTerminal = false;
                  _revealKey = '$wsId/$tabId';
                  _revealUuid = uuid;
                });
              },
            ),
          ),
        ),
      ),
    ),
  );

  /// [conversation], or over it the messages with a session, the conversation
  /// kept with what was typed and where it was scrolled to.
  Widget _withPeer(String wsId, String tabId, Widget conversation) {
    final key = '$wsId/$tabId';
    final peer = _peerOpen[key];
    final chat = _chats[key];
    final open = peer != null && chat != null;
    return IndexedStack(
      index: open ? 1 : 0,
      sizing: StackFit.expand,
      children: [
        TickerMode(
          enabled: !open,
          child: ExcludeFocus(excluding: open, child: conversation),
        ),
        if (open)
          _peerView(
            chat,
            wsId,
            tabId,
            peer,
            onBack: () => setState(() => _peerOpen.remove(key)),
            onShow: (uuid) async {
              if (!await _canShow(chat, uuid)) return;
              setState(() {
                _peerOpen.remove(key);
                _revealKey = key;
                _revealUuid = uuid;
              });
            },
          ),
      ],
    );
  }

  /// Shows an agent of this host, in whatever workspace and project it is.
  void _openAgent(AgentRef agent) {
    final w = _ws.workspaces.where((w) => w.id == agent.ws).firstOrNull;
    final project = w?.projects
        .where((p) => p.tabs.any((t) => t.id == agent.tab))
        .firstOrNull;
    if (project == null) return;
    // Its conversation, with what waits for an answer in it.
    _peerOpen.remove('${agent.ws}/${agent.tab}');
    _setOpen(agent.ws, true);
    _ws.selectProject(agent.ws, project.id);
    _ws.selectTab(agent.tab);
    _leaveSubTab(agent.ws, agent.tab);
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
        .where((e) => e.mine && parseSubMessage(e.text) == null)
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
      _turns[key]?.value++;
    }
  }

  bool _terminalFocused() {
    final focus = FocusManager.instance.primaryFocus?.context;
    return focus?.findAncestorWidgetOfExactType<AgentTerminalView>() != null;
  }

  /// Cmd+K (Ctrl+K elsewhere), heard whatever has the focus: a shortcut
  /// bound under the page's focus is lost the moment the focused widget goes
  /// (an agent that stops takes its composer along) and the focus falls to
  /// the route's own scope. Only this window's, only its topmost page.
  bool _onKey(KeyEvent event) {
    if (!widget.active || event is! KeyDownEvent) return false;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.keyK &&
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
    // K is the palette, Shift+B the panel, J and Shift+J the terminal; the
    // other pairs are not ours.
    final panel = key == LogicalKeyboardKey.keyB;
    final terminal = key == LogicalKeyboardKey.keyJ;
    if (!terminal && panel != keys.isShiftPressed) return false;
    // Where Ctrl+K is the shell's own (kill to the line's end).
    if (key == LogicalKeyboardKey.keyK && !mac && _terminalFocused()) {
      return false;
    }
    // A sub-agent's view has neither.
    if ((panel || terminal) && widget.subTabs?.shown != null) return false;
    if (!mounted || !WindowKey.of(context)) return false;
    if (ModalRoute.of(context)?.isCurrent == false) return false;
    if (_phone(context)) {
      if (terminal) {
        setState(() => _phoneTerminal = !_phoneTerminal);
        return true;
      }
      if (panel) {
        _openPanelPage();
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
      _panes?.toggle();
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
    closedAgent.addListener(_closedElsewhere);
    unawaited(agentLayout.load());
    unawaited(_loadRail());
    unawaited(
      _ws.load().then((_) async {
        // The view may be gone by the time the host answers.
        if (!mounted) return;
        _focusAsked();
        _openSelected();
        unawaited(_ws.ensureBackends());
        await _syncIdleDefault();
      }),
    );
    _idleSent = agentDefaults.idle.value;
    agentDefaults.idle.addListener(_pushIdleDefault);
    _dropHookLink = AgentWakeHooks.register(
      AgentHookLink(
        host: widget.session.host,
        cli: _ws.cli,
        isConnected: () => widget.session.isConnected,
        changes: widget.session,
      ),
    );
    unawaited(_wakeHooksFirstRun());
    _poll = ScreenPoll(widget.pollEvery, () {
      if (widget.session.isConnected) unawaited(_look());
    }, whileHidden: () => agentNotices.listening);
  }

  /// The poll's reading. One that says nothing new tells nobody, so what was
  /// left to the next reading is done here.
  Future<void> _look() async {
    if (!await _ws.refreshStates() || !mounted) return;
    // A folder that could not be asked about, an agent that did not start.
    _probeFolders();
    _openSelected();
    // The phone's status line counts down to the agent's sleep.
    final sel = _ws.selectedTab;
    final ws = _ws.selected;
    if (_drawnNote != null &&
        ws != null &&
        sel != null &&
        noteOf(ws.id, sel.tab.id) != _drawnNote) {
      _tick.value++;
      setState(() {});
    }
  }

  /// The note the phone's status line last drew; null when it drew none.
  String? _drawnNote;

  late final VoidCallback _dropHookLink;

  @override
  void didUpdateWidget(covariant AgentWorkspaceView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.openTabs;
    final after = widget.openTabs;
    if (before == null || after == null) return;
    for (final key in before.difference(after)) {
      final slash = key.indexOf('/');
      if (slash <= 0 || slash >= key.length - 1) continue;
      _dropChat(key.substring(0, slash), key.substring(slash + 1));
    }
  }

  @override
  void dispose() {
    _dropHookLink();
    HardwareKeyboard.instance.removeHandler(_onKey);
    WidgetsBinding.instance.removeObserver(this);
    for (final g in _gits.values) {
      g.dispose();
    }
    _tick.dispose();
    for (final turns in _turns.values) {
      turns.dispose();
    }
    _poll?.cancel();
    agentDefaults.idle.removeListener(_pushIdleDefault);
    widget.focus?.removeListener(_focusAsked);
    closedAgent.removeListener(_closedElsewhere);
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
    _panes?.remove(this);
    _ownDrafts?.clear();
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
    return mounted && _inCard && asked != null && !identical(asked, _picked);
  }

  void _focusAsked() => unawaited(_showFocus());

  Future<void> _showFocus() async {
    final asked = widget.focus?.value;
    if (asked == null || identical(asked, _focused) || !_ws.loaded) return;
    _focused = asked;
    // Picked again, an agent shows its conversation. Before any wait: a
    // session opened right after its agent is picked stays.
    if (asked.action == null) {
      if (asked.tab case final tab?) {
        _peerOpen.remove('${asked.workspace}/$tab');
      }
    }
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
      if (_inCard) {
        _noWake.add('${_ws.selectedId}/${_ws.selectedTabId}');
      }
      _picked = asked;
      // Nothing to carry the launcher's choice out on: its tab goes.
      if (asked.launch != null) asked.done?.call();
      return;
    }
    setState(() {});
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
    final card = _inCard;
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
    // A project picked over a sub-agent's view shows its agent.
    if (tab == null && _ws.selectedTab != null) {
      final shown = _ws.selectedTab!.tab.id;
      setState(() => _peerOpen.remove('${asked.workspace}/$shown'));
      _leaveSubTab(asked.workspace, shown);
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
    final project = _ws.selected?.project(projectId);
    final backend = AgentBackend.normalize(project?.defaultBackend);
    final isClaude = backend == AgentBackend.defaultId;
    final defaultPermission = agentDefaults.value.permission;
    final permissionMode = isClaude
        ? defaultPermission
        : BackendInfo.defaultsFor(backend).modes
              .contains(ChatPermission.reported(defaultPermission))
        ? defaultPermission
        : null;
    final tab = await _guard(
      () => _ws.addTab(
        wsId,
        projectId,
        model: isClaude ? agentDefaults.value.model : null,
        permissionMode: permissionMode,
        backend: backend,
        onlyIfShown: true,
      ),
    );
    _makingFirst.remove(key);
    if (tab is AgentTab && isClaude) {
      _giveEffort(
        '$wsId/${tab.id}',
        startEffort(
          hostModelCatalog(widget.session.host.id, backend: tab.backend),
          agentDefaults.value.model,
          agentDefaults.effort.value,
        ),
      );
    }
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
      case AgentMenuAction.forkAgent:
        if (tab != null) await _forkAgent(w, project!, tab);
      case AgentMenuAction.sleepWhenIdle:
        if (tab != null) await _idleDialog((project: project!, tab: tab));
      case AgentMenuAction.restartAgent:
        if (tab != null) await _restartAgent(w.id, tab.id);
      case AgentMenuAction.reloadAgent:
        if (tab != null) await _reloadDialog(w.id, tab.id);
    }
  }

  final _restarting = <String>{};

  bool get _hostDisconnected =>
      widget.onReconnect != null && !widget.session.isConnected;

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
            // Only a missing folder shows.
            if (mounted && _folderOk[path] == false) setState(() {});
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
    _scheduleTrimChats();
  }

  String? get _currentShownKey {
    final sel = _ws.selectedTab;
    final ws = _ws.selected;
    if (sel == null || ws == null) return null;
    return '${ws.id}/${sel.tab.id}';
  }

  void _touchShown(String key) {
    if (_shownOrder.isNotEmpty && _shownOrder.last == key) return;
    _shownOrder
      ..remove(key)
      ..add(key);
  }

  void _scheduleTrimChats() {
    if (_trimScheduled || !mounted) return;
    _trimScheduled = true;
    scheduleMicrotask(() {
      _trimScheduled = false;
      if (mounted) _trimChats();
    });
  }

  bool _canReleaseChat(String key, AgentChat chat) {
    final slash = key.indexOf('/');
    if (slash <= 0 || slash >= key.length - 1) return false;
    final wsId = key.substring(0, slash);
    final tabId = key.substring(slash + 1);
    if (chat.hold != null ||
        _holdTimers.containsKey(key) ||
        _holdWaiting.contains(key)) {
      return false;
    }
    if (chat.link != AgentLink.live || !chat.caughtUp) return false;
    if (chat.working) return false;
    if (chat.waitsForAnswer || chat.hasPendingAsk || chat.pendingBusAsks > 0) {
      return false;
    }
    if (chat.hasQueuedOrUndelivered) return false;
    if (_firstMessages.containsKey(key) || _firstEfforts.containsKey(key)) {
      return false;
    }
    final hostState = _ws.stateOf(wsId, tabId);
    if (chat.exited ||
        hostState == 'exited' ||
        (hostState != 'running' && hostState != 'sleeping')) {
      return false;
    }
    if (_restarting.contains(key) ||
        _authRetrying.contains(key) ||
        chat.notSignedIn ||
        _bgSwitching.contains(key)) {
      return false;
    }
    if (chat.stopping ||
        chat.takingBack ||
        chat.switchingBackend ||
        chat.drainingForSwitch) {
      return false;
    }
    return true;
  }

  void _trimChats() {
    final current = _currentShownKey;
    final keep = <String>{?current};
    var hiddenKept = 0;
    for (var i = _shownOrder.length - 1; i >= 0; i--) {
      final k = _shownOrder[i];
      if (k == current || !_chats.containsKey(k)) continue;
      if (hiddenKept < _maxHiddenChats) {
        keep.add(k);
        hiddenKept++;
      } else {
        break;
      }
    }
    for (final entry in _chats.entries.toList()) {
      final key = entry.key;
      if (keep.contains(key)) continue;
      if (!_canReleaseChat(key, entry.value)) continue;
      _releaseChat(key);
    }
  }

  void _releaseChat(String key) {
    _holdTimers.remove(key)?.cancel();
    _wasWorking.remove(key);
    _shownOrder.remove(key);
    final chat = _chats.remove(key);
    if (chat != null) {
      if (identical(_authFirst[key], chat)) _authFirst.remove(key);
      _released.add(key);
      chat.dispose();
    }
  }

  /// Starts and attaches the picked agent, once.
  void _openSelected() {
    if (_picking) return;
    final sel = _ws.selectedTab;
    final ws = _ws.selected;
    if (sel == null || ws == null) return;
    final key = '${ws.id}/${sel.tab.id}';
    _lastSeen['${ws.id}/${sel.project.id}'] = sel.tab.id;
    if (!_acting) _touchShown(key);
    if (_touched != key) {
      _touched = key;
      unawaited(_recent.touch(ws.id, sel.tab.id));
      if (!_acting) widget.onShowAgent?.call(ws.id, sel.tab);
    }
    _scheduleTrimChats();
    if (_chats.containsKey(key) || _starting.containsKey(key)) return;
    if (_noWake.contains(key)) {
      final state = _ws.stateOf(ws.id, sel.tab.id);
      if (state != 'running' && state != 'sleeping') return;
    }
    final reattach = _released.remove(key);
    _starting[key] = _attach(ws.id, sel.tab.id, reattach: reattach)
        .whenComplete(() {
          _starting.remove(key);
        });
  }

  Future<void> _attach(
    String wsId,
    String tabId, {
    String? permission,
    bool fork = false,
    bool recheck = false,
    bool reattach = false,
  }) async {
    final key = '$wsId/$tabId';
    if (_chats.containsKey(key)) return;
    final dropGen = _dropGen[key] ?? 0;
    try {
      final initialTab = _ws.workspaces
          .where((w) => w.id == wsId)
          .expand((w) => w.allTabs)
          .where((t) => t.id == tabId)
          .firstOrNull;
      final initialPendingFork =
          initialTab != null &&
          (initialTab.session == null || initialTab.session!.isEmpty) &&
          (initialTab.forkOf?.isNotEmpty ?? false);
      final hostState = _ws.stateOf(wsId, tabId);
      final skipStart =
          reattach &&
          !fork &&
          !initialPendingFork &&
          permission == null &&
          initialTab != null &&
          const {'running', 'sleeping', 'exited'}.contains(hostState);
      final String? session;
      if (skipStart) {
        session = initialTab.session;
      } else {
        // A session that still runs in the background elsewhere is not resumed:
        // claude refuses, and the tab would say only that the agent exited.
        if (!fork && !initialPendingFork) {
          final hold = await _holdOf(wsId, tabId, recheck: recheck);
          if (!mounted ||
              _chats.containsKey(key) ||
              (_dropGen[key] ?? 0) != dropGen) {
            return;
          }
          if (hold != null) {
            _enterHold(wsId, tabId, hold);
            return;
          }
        }
        final beforeTab = _ws.workspaces
            .where((w) => w.id == wsId)
            .expand((w) => w.allTabs)
            .where((t) => t.id == tabId)
            .firstOrNull;
        final pendingFork =
            beforeTab != null &&
            (beforeTab.session == null || beforeTab.session!.isEmpty) &&
            (beforeTab.forkOf?.isNotEmpty ?? false);
        session = await _ws.ensureStarted(
          wsId,
          tabId,
          permissionMode: permission,
          fork: fork || pendingFork,
        );
      }
      if (!mounted ||
          _chats.containsKey(key) ||
          (_dropGen[key] ?? 0) != dropGen) {
        return;
      }
      final currentTab = _ws.workspaces
          .where((w) => w.id == wsId)
          .expand((w) => w.allTabs)
          .where((t) => t.id == tabId)
          .firstOrNull;
      if (currentTab == null) return;
      final chat =
          widget.chatFor?.call(wsId, currentTab, session ?? '') ??
          AgentChat(
            open: widget.session.openChannel,
            ws: wsId,
            tab: tabId,
            device: agentDeviceName(),
            cli: _ws.cli,
            sessionId: (session != null && session.isNotEmpty) ? session : null,
            forkOf: currentTab.forkOf,
            hostKey: widget.session.host.id,
            backend: currentTab.backend,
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
        ..addListener(() => _sessionWatch(wsId, tabId, chat))
        ..addListener(() => _backendWatch(wsId, tabId, chat));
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
  final _savingBackend = <String>{};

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
      final status = await _ws.cli.sessionStatus(
        session,
        backend: tab?.backend == AgentBackend.defaultId ? null : tab?.backend,
      );
      if (!status.live) return null;
      return BackgroundHold(session: session, id: status.id, busy: status.busy);
    } catch (_) {
      return null;
    }
  }

  void _enterHold(String wsId, String tabId, BackgroundHold hold) {
    final key = '$wsId/$tabId';
    final tab = _ws.workspaces
        .where((w) => w.id == wsId)
        .expand((w) => w.allTabs)
        .where((t) => t.id == tabId)
        .firstOrNull;
    final chat = AgentChat(
      open: widget.session.openChannel,
      ws: wsId,
      tab: tabId,
      device: agentDeviceName(),
      cli: _ws.cli,
      sessionId: hold.session,
      hostKey: widget.session.host.id,
      backend: tab?.backend ?? AgentBackend.defaultId,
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
    final tab = _ws.workspaces
        .where((w) => w.id == wsId)
        .expand((w) => w.allTabs)
        .where((t) => t.id == tabId)
        .firstOrNull;
    try {
      final status = await _ws.cli.sessionStatus(
        held.session,
        backend: tab?.backend == AgentBackend.defaultId ? null : tab?.backend,
      );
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
        backend: t.backend == AgentBackend.defaultId ? null : t.backend,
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
        // A restart, not the person's stop: what they allowed for this
        // agent stays (#1205).
        await _ws.cli.stop(wsId, tabId, reload: true);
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
    if (sid == null ||
        sid.isEmpty ||
        tab == null ||
        (tab.session == sid && tab.forkOf == null)) {
      return;
    }
    final key = '$wsId/$tabId';
    if (!_savingSession.add(key)) return;
    unawaited(
      _ws
          .setTabSession(wsId, tabId, sid)
          .whenComplete(() => _savingSession.remove(key)),
    );
  }

  /// Keeps the tab's persisted backend in sync after a live switch.
  void _backendWatch(String wsId, String tabId, AgentChat chat) {
    final next = chat.backend;
    final tab = _ws.workspaces
        .where((w) => w.id == wsId)
        .expand((w) => w.allTabs)
        .where((t) => t.id == tabId)
        .firstOrNull;
    if (tab == null || tab.backend == next) return;
    final key = '$wsId/$tabId';
    if (!_savingBackend.add(key)) return;
    unawaited(
      _ws
          .setTabBackend(wsId, tabId, next)
          .whenComplete(() => _savingBackend.remove(key)),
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
    // A sub-agent's view lies over the terminal.
    if (_ws.selectedTab case final sel?) _leaveSubTab(wsId, sel.tab.id);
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

  /// The wait for the plan's usage limit, where an agent that is not at work
  /// waits for it.
  String? _limitNote(String wsId, String tabId) =>
      switch (statusOf(wsId, tabId)) {
        AgentTabStatus.running ||
        AgentTabStatus.sleeping => agentLimitNote(_ws.infoOf(wsId, tabId)),
        _ => null,
      };

  /// [statusOf] as the agent lists say it.
  String _statusWord(String wsId, String tabId) =>
      _limitNote(wsId, tabId) ?? _word(statusOf(wsId, tabId));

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
        status: _statusWord,
        projects: ws.projects,
        colours: {
          for (final MapEntry(:key, :value) in projectColours(
            ws.projects,
          ).entries)
            key: value.picked,
        },
        project: _ws.selectedProject,
        backends: _ws.backendsLoaded ? _ws.backends : null,
        sessionsOnly: sessionsOnly,
        openers: widget.onLaunch != null,
        files: () => _browser,
        connected: () => widget.session.isConnected,
        machine: widget.session.host.displayName,
        host: widget.session.host.id,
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
      case LaunchTerminal():
      case LaunchDatabase():
        widget.onLaunch?.call(ws.id, choice);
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
        backend: made.backend,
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
    _giveEffort(key, made.effort);
  }

  /// The effort of an agent just made. jeansh-agent's start takes none, so it
  /// is set on the running agent, ahead of its first message; the host keeps
  /// it with that agent from then on.
  void _giveEffort(String key, String? effort) {
    if (!mounted) return;
    if (effort case final level?) {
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
    final deleted = await _guard(() => _ws.delete(w.id));
    if (deleted == true) {
      _drafts.dropWorkspace(widget.session.host.id, w.id);
      _dropChats(w.id);
    }
  }

  Future<void> _removeProject(Workspace w, AgentProject p) async {
    final ok = await showTuiConfirmDialog(
      context,
      title: 'Remove project',
      message: 'Remove ${p.name}?',
      detail:
          'Its agents are stopped. Its terminals stay open, without a '
          'project. The folder and its files stay.'
          '${_jobsNote(w.id, p.tabs)}',
      confirmLabel: 'Remove',
      cancelLabel: 'Keep it',
    );
    if (!ok || !mounted) return;
    final removed = await _guard(() => _ws.removeProject(w.id, p.id));
    if (removed == true) {
      for (final t in p.tabs) {
        _drafts.dropAgent(widget.session.host.id, w.id, t.id);
        _dropChat(w.id, t.id);
      }
    }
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

  /// Restarts the agent's child process cleanly while preserving its session.
  ///
  /// Uses the live relay's `jeansh_restart` when attached and running; for
  /// sleeping, waking, detached, stopped, or background agents, stops with
  /// `--reload` (keeping rules/jobs) and restarts/wakes via `ensureStarted`.
  /// Whether [tab] has any conversation to fork yet.
  bool _canFork(String wsId, AgentTab tab) {
    if (tab.forkOf != null && tab.forkOf!.isNotEmpty) return true;
    final chat = _chats['$wsId/${tab.id}'];
    final info = _ws.infoOf(wsId, tab.id);
    if (chat != null) {
      if (chat.hasSpoken || chat.working) return true;
      if (info?.turn == true || info?.spoken == true) return true;
      if (chat.loading) return info?.spoken ?? false;
      return false;
    }
    if (info?.turn == true || info?.spoken == true) return true;
    if (info?.spoken == false) return false;
    return tab.session != null && tab.session!.isNotEmpty;
  }

  /// Forks [tab] as a new sibling agent right after it, inheriting model,
  /// effort, permission mode, backend, and folder. Opens the fork immediately
  /// without stopping or altering the source.
  Future<void> _forkAgent(
    Workspace w,
    AgentProject project,
    AgentTab tab,
  ) async {
    if (!_canFork(w.id, tab)) {
      if (mounted) {
        showToast(context, forkDisabledEmptyReason, type: TuiToastType.warning);
      }
      return;
    }
    final chat = _chats['${w.id}/${tab.id}'];
    final info = _ws.infoOf(w.id, tab.id);
    final midTurn = (chat?.working ?? false) || (info?.turn == true);
    final model = chat?.pickedModel ?? tab.model;
    final permission = chat?.permission?.flag ?? tab.permission;
    final effort = chat?.effort ?? tab.effort;
    final forked = await _guard(
      () => _ws.forkTab(
        w.id,
        tab.id,
        model: model,
        permissionMode: permission,
        effort: effort,
        midTurn: midTurn,
        onListed: () {
          if (mounted) setState(() {});
        },
      ),
    );
    if (!mounted || forked is! AgentTab) return;
    if (!_acting) widget.onShowAgent?.call(w.id, forked);
    unawaited(_attach(w.id, forked.id, fork: true));
  }

  Future<void> _restartAgent(String wsId, String tabId) async {
    if (_hostDisconnected) {
      if (mounted) {
        showToast(
          context,
          'Host is disconnected. Reconnect to restart the agent.',
          type: TuiToastType.warning,
        );
      }
      return;
    }
    final key = '$wsId/$tabId';
    if (!_restarting.add(key)) return;
    try {
      final ws = _ws.workspaces.where((w) => w.id == wsId).firstOrNull;
      final tab = ws?.allTabs.where((t) => t.id == tabId).firstOrNull;
      if (ws == null || tab == null) {
        if (mounted) {
          showToast(context, 'That agent is gone.', type: TuiToastType.warning);
        }
        return;
      }
      _noWake.remove(key);
      _startErrors.remove(key);

      final chat = _chats[key];
      if (chat != null && chat.hold != null) {
        await _holdStop(ws, tab);
        return;
      }

      if (chat == null) {
        await _ws.refreshStates();
        if (!mounted) return;
      }

      final status = statusOf(wsId, tabId);
      final canRelayRestart =
          chat != null &&
          chat.link == AgentLink.live &&
          (status == AgentTabStatus.running ||
              status == AgentTabStatus.working);
      if (canRelayRestart && chat.restart()) {
        if (mounted) {
          showToast(context, 'Restarting ${tab.name}…');
        }
        return;
      }

      var started = false;
      var stopped = false;
      chat?.pause();
      try {
        await _ws.cli.stop(
          wsId,
          tabId,
          reload: true,
          ifIdle:
              status == AgentTabStatus.running ||
              status == AgentTabStatus.working ||
              status == AgentTabStatus.sleeping ||
              status == AgentTabStatus.waking,
        );
        stopped = true;
        if (!mounted) return;
        final session = await _ws.ensureStarted(wsId, tabId);
        if (session != null) chat?.sessionId = session;
        started = session != null;
        await _ws.refreshStates();
        if (mounted && started) {
          showToast(context, 'Restarted ${tab.name}.');
        }
      } on AgentCliException catch (e) {
        if (stopped || chat == null) {
          _startFailed(wsId, tabId, e.message);
        } else if (mounted) {
          showToast(context, e.message, type: TuiToastType.warning);
        }
      } catch (e) {
        final message = stopped || chat == null
            ? 'Could not restart ${tab.name}: $e'
            : 'The host did not take that.';
        if (stopped || chat == null) {
          _startFailed(wsId, tabId, message);
        } else if (mounted) {
          showToast(context, message, type: TuiToastType.warning);
        }
      } finally {
        if (_chats[key] == chat && chat != null) {
          if (started || !stopped) {
            unawaited(chat.reopen());
          } else {
            _chats.remove(key)?.dispose();
          }
        }
      }
      if (!mounted) return;
      setState(() {});
      if (started) _openSelected();
    } finally {
      _restarting.remove(key);
    }
  }

  /// What the agent list says under a running agent: when it sleeps, what
  /// holds it awake, or that it never does.
  String? noteOf(String wsId, String tabId) {
    // An older helper is said of a sleeping agent too.
    if (_ws.infoOf(wsId, tabId)?.needsReload ?? false) return oldHelperNote;
    final limit = _limitNote(wsId, tabId);
    if (limit != null) return limit;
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
      _phoneTerminal = false;
      _peerOpen.remove('$wsId/$tabId');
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
    final ok = await confirmWakeHooks(
      context,
      hostName: host.displayName,
      installed: false,
    );
    if (!mounted) return;
    if (!ok) {
      await AgentWakeHooks.remember(host.id, 'declined');
      return;
    }
    await changeWakeHooks(context, _ws.cli, host.id, install: true);
  }

  /// The alarm button: installs or removes the hooks on this host, later.
  Future<void> _wakeHooksDialog() async {
    final installed = await _ws.cli.hookStatus();
    if (!mounted) return;
    if (installed == null) {
      showToast(context, noWakeHooks, type: TuiToastType.warning);
      return;
    }
    final host = widget.session.host;
    final ok = await confirmWakeHooks(
      context,
      hostName: host.displayName,
      installed: installed,
    );
    if (ok && mounted) {
      await changeWakeHooks(context, _ws.cli, host.id, install: !installed);
    }
  }

  /// Close agent, from a phone's ⋮; the sidebar's ✕ goes the same way.
  Future<void> _removeTab(Workspace w, AgentTab t) async {
    final shown = _ws.selectedTabId == t.id;
    final project = w.projectOfTab(t.id);
    final at = project?.tabs.indexWhere((x) => x.id == t.id) ?? 0;
    final closed = await closeAgent(
      context,
      _ws,
      hostId: widget.session.host.id,
      workspace: w.id,
      tab: t,
      running: _runningOf(w.id, t.id),
      drafts: _drafts,
      undone: () {
        if (mounted) unawaited(_ws.load());
      },
    );
    if (!closed || !shown || !mounted) return;
    // The next in the list takes its place.
    final left = _ws.selected?.project(project?.id ?? '')?.tabs ?? const [];
    if (left.isNotEmpty) _ws.selectTab(left[math.min(at, left.length - 1)].id);
  }

  /// An agent closed here or from the sidebar leaves this window: its chat,
  /// and its row in what was read.
  void _closedElsewhere() {
    final gone = closedAgent.value;
    if (gone == null || gone.hostId != widget.session.host.id) return;
    _drafts.dropAgent(gone.hostId, gone.workspace, gone.tab);
    _dropChat(gone.workspace, gone.tab);
    _ws.forget(gone.workspace, gone.tab);
  }

  void _dropChat(String wsId, String tabId) {
    final key = '$wsId/$tabId';
    _dropGen[key] = (_dropGen[key] ?? 0) + 1;
    _holdTimers.remove(key)?.cancel();
    _holdWaiting.remove(key);
    _authRetried.remove(key);
    _authRetrying.remove(key);
    _wasWorking.remove(key);
    _shownOrder.remove(key);
    _released.remove(key);
    final chat = _chats.remove(key);
    if (identical(_authFirst[key], chat)) _authFirst.remove(key);
    chat?.dispose();
  }

  void _dropChats(String wsId) {
    final prefix = '$wsId/';
    for (final key in _chats.keys.where((k) => k.startsWith(prefix)).toList()) {
      _dropChat(wsId, key.substring(prefix.length));
    }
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
          status: _statusWord(ws.id, tab.id),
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
    // What is gone to lies in the conversation.
    _peerOpen.remove(key);
    _noWake.add(key);
    _revealKey = uuid == null ? null : key;
    _revealUuid = uuid;
    _setOpen(wsId, true);
    _ws.selectProject(wsId, project.id, tabId: tabId);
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
  /// bar under it. The right panel and the dock are behind Details, a page.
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
              Expanded(child: _main()),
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
    final asking = _asking(ws.id, sel.tab.id);
    _drawnNote = asking ? null : noteOf(ws.id, sel.tab.id);
    final word = asking
        ? 'Needs you'
        : _drawnNote ??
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
        if (open && widget.subTabs?.shown == null)
          (
            'Fork',
            _canFork(ws.id, sel.tab)
                ? () => unawaited(_forkAgent(ws, sel.project, sel.tab))
                : disabledAction,
          ),
        if (open)
          (
            'Restart agent',
            _hostDisconnected
                ? disabledAction
                : () => unawaited(_restartAgent(ws.id, sel.tab.id)),
          ),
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
            onPressed: open && widget.onOpenPanel != null
                ? _openPanelPage
                : null,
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
    TuiMenuItem<VoidCallback> item(
      String label,
      VoidCallback run, {
      String? logName,
      bool destructive = false,
      bool enabled = true,
    }) => TuiMenuItem(
      value: run,
      label: label,
      logName: logName,
      destructive: destructive,
      enabled: enabled,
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
        item('Sleep when idle…', () => _idleDialog(_refOf(sel))),
        item(
          'Restart agent',
          () => unawaited(_restartAgent(ws.id, sel.tab.id)),
          logName: 'Restart agent',
          enabled: !_hostDisconnected,
        ),
        item('Rename…', () => _renameTabDialog(_refOf(sel))),
        item('Reset to automatic name', () => _resetTabName(_refOf(sel))),
        if (widget.subTabs?.shown == null)
          TuiMenuItem(
            value: () => unawaited(_forkAgent(ws, sel.project, sel.tab)),
            label: 'Fork',
            logName: 'Fork agent',
            enabled: _canFork(ws.id, sel.tab),
            tooltip: _canFork(ws.id, sel.tab)
                ? null
                : forkDisabledEmptyReason,
            line: _canFork(ws.id, sel.tab) ? null : forkDisabledEmptyReason,
          ),
        if (_ws.infoOf(ws.id, sel.tab.id)?.needsReload ?? false)
          item('Reload agent…', () => _reloadDialog(ws.id, sel.tab.id)),
        item(
          'Close agent',
          () => unawaited(_removeTab(ws, sel.tab)),
          destructive: true,
          enabled: !isClosingAgent(widget.session.host.id, ws.id, sel.tab.id),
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
              builder: (_, _, _) => _workspaceList(),
            ),
          );
        },
      ).whenComplete(() => _ws.removeListener(picked)),
    );
  }

  /// The panel's page over the conversation: Files, Git and Agent.
  void _openPanelPage() {
    final open = widget.onOpenPanel;
    final ws = _ws.selected;
    final sel = _ws.selectedTab;
    if (open == null || ws == null || sel == null) return;
    // What git says is read for the marks on the changed files.
    unawaited(_gitFor(sel.project).refresh());
    _pages++;
    final gone = open((
      context: context,
      hostId: widget.session.host.id,
      workspaceId: ws.id,
      tabId: sel.tab.id,
      title: () => _agentName(ws.id, sel.tab.id),
      source: this,
      session: widget.session,
      turns: _turns.putIfAbsent(
        '${ws.id}/${sel.tab.id}',
        () => ValueNotifier(0),
      ),
      openFile: (path, {line, highlight}) =>
          _openFull(path, line, highlight: highlight),
      openDiff: _openDiffTab,
      leave: _leaveScreen,
    ));
    unawaited(gone.whenComplete(() => _pages--));
  }

  void _openSubScreen(
    String wsId,
    String tabId,
    AgentChat chat,
    String agent,
    String id,
  ) => unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AgentDraftScope(
          store: _drafts,
          child: _pictured(
            wsId,
            tabId,
            chat,
            SubAgentScreen(
              hostId: widget.session.host.id,
              agent: agent,
              chat: chat,
              id: id,
              onTapLink: _subLink,
            ),
          ),
        ),
      ),
    ),
  );

  /// [child] with the pictures of that agent's conversation: its machine's,
  /// from its project's folder.
  Widget _pictured(String wsId, String tabId, AgentChat chat, Widget child) {
    final folder = _ws.workspaces
        .where((w) => w.id == wsId)
        .firstOrNull
        ?.projectOfTab(tabId)
        ?.path;
    return ConversationPictures(
      chat: chat,
      files: folder == null ? null : _browser,
      folder: folder ?? '',
      child: child,
    );
  }

  // ---- drawing --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    // What is on show may have just changed.
    agentNotices.look();
    final p = TermulThemeData.of(context).palette;
    final outerDrafts = AgentDraftScope.maybeOf(context);
    final drafts = outerDrafts ?? (_ownDrafts ??= AgentDraftStore());
    Widget wrap(Widget child) => outerDrafts != null
        ? child
        : AgentDraftScope(store: drafts, child: child);
    if (_phone(context)) return wrap(_phoneScreen(p));
    return wrap(
      Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: p.bg,
          // On a desktop the header is the title bar's own row, so nothing is
          // kept clear above it.
          body: SafeArea(
            top: !drawsInTitleBar,
            child: Column(
              children: [
                if (widget.onReconnect != null && !widget.session.isConnected)
                  _reconnectBar(),
                Expanded(child: _main()),
              ],
            ),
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

  /// The workspaces and their projects, in a phone's Workspaces sheet.
  Widget _workspaceList() => ColoredBox(
    color: TermulThemeData.of(context).palette.sidebar,
    child: _WorkspaceSection(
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
    ),
  );

  /// The picked agent, with the card's sub-agent views stacked over it: each
  /// keeps its place, and the hidden conversation takes no typing.
  Widget _main() {
    final body = _body();
    final subs = widget.subTabs;
    if (subs == null) return body;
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

  /// What the view of [tab]'s conversation is told.
  AgentTabContext _tabContext(
    Workspace ws,
    AgentProject project,
    AgentTab tab,
  ) => AgentTabContext(
    databases: widget.databases,
    onOpenDatabase: widget.onOpenDatabase,
    backends: _ws.backendsLoaded ? _ws.backends : null,
    session: widget.session,
    workspace: ws,
    project: project,
    tab: tab,
    chat: _chats['${ws.id}/${tab.id}'],
    dormant:
        _noWake.contains('${ws.id}/${tab.id}') &&
        const {'running', 'sleeping'}.contains(_ws.stateOf(ws.id, tab.id)) ==
            false,
    onStart: () => _startDormant(ws.id, tab.id),
    revealUuid: _revealKey == '${ws.id}/${tab.id}' ? _revealUuid : null,
    onRevealed: () {
      if (!mounted) return;
      setState(() {
        _revealKey = null;
        _revealUuid = null;
      });
    },
    onOpenPath: _openPicked,
    onOpenSub: (id) => _openSub(ws.id, tab.id, id),
    files: _browser,
    run: widget.gitRun ?? LiveAgentRemote(widget.session).exec,
    startError: _startErrors['${ws.id}/${tab.id}'],
    onRetry: () => _retryStart(ws.id, tab.id),
    onChangeFolder: () => _changeFolder(ws, project),
    outdated: () => _ws.infoOf(ws.id, tab.id)?.needsReload ?? false,
    onUpdateNeeded: () => unawaited(_updateNeeded(ws.id, tab.id)),
    onHoldWait: () => _holdWait(ws.id, tab.id),
    onHoldFork: () => _holdFork(ws.id, tab.id),
    onHoldStop: () => _holdStop(ws, tab),
    holdWaiting: _holdWaiting.contains('${ws.id}/${tab.id}'),
    onDismissForkNotice: () => unawaited(_ws.dismissForkNotice(ws.id, tab.id)),
    signInRetrying: _authRetrying.contains('${ws.id}/${tab.id}'),
    onTypeInTerminal: (text) => _typeInTerminal(ws.id, project.id, text),
    onOpenTerminal: widget.onOpenTerminal,
  );

  Widget _body() {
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
              _tabContext(ws, sel.project, sel.tab),
            ),
          );
    // A window's tab has no header to hold a button, so it lies on the
    // conversation.
    final covered = sel == null
        ? agentView
        : _withPeer(ws.id, sel.tab.id, agentView);
    final wide = _wide(context);
    // A project with no agent has its terminals too.
    final docked = sel?.project ?? _ws.selectedProject;
    if (docked != null) {
      _docks['${ws.id}/${docked.id}'] = (ws: ws, project: docked);
    }
    return _withTerminal(covered, ws, sel, wide);
  }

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
                        onOpenAsTab: widget.onOpenTerminalTab,
                        agentTab: e.key == current ? sel?.tab.id : null,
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

  Widget _defaultTabView(BuildContext context, AgentTabContext tab) =>
      AgentTabView(tabContext: tab);
}

typedef AgentEntryRef = ({AgentProject project, AgentTab tab});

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
