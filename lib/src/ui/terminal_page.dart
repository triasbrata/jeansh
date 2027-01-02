import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:xterm2/xterm.dart';

import '../data/secret_store.dart';
import '../files/file_browser.dart';
import '../git/git_diff.dart';
import '../net/wol.dart';
import '../platform.dart';
import '../session/local_transport.dart' show localHostId;
import '../session/session_manager.dart';
import '../session/tailnet_forwarder.dart';
import '../session/tmux.dart';
import 'connect_sheet.dart';
import 'ctrl_click.dart';
import 'file_browser_page.dart';
import 'file_download.dart';
import 'pane_ops.dart';
import 'right_click.dart';
import 'settings_page.dart';
import 'terminal_link.dart';
import 'terminal_pane_host.dart';
import 'terminal_paste.dart';
import 'text_size.dart';
import 'tmux_panes.dart';
import 'toast.dart';
import 'tui.dart';
import 'v2/shell_scope.dart';
import 'v2/sidebar_mode.dart';
import 'v2/terminal_bars.dart';
import 'v2/terminal_find.dart';
import 'v2/terminal_git.dart';

/// Shows a [LiveSession]. Deliberately owns nothing that must survive
/// navigation — the terminal, its scrollback and the SSH connection all belong
/// to the session, so leaving this page keeps them alive and coming back
/// re-attaches to the same shell.
class TerminalPage extends StatefulWidget {
  const TerminalPage({
    super.key,
    required this.session,
    required this.secrets,
    required this.onOpenFile,
    required this.onOpenWeb,
    required this.onOpenChat,
    required this.onOpenGit,
    required this.onOpenDiff,
    required this.onSaveFileRoot,
    this.onOpenHtml,
  });

  final LiveSession session;
  final SecretStore secrets;

  /// Shows an HTML file picked in the drawer in a web tab; null where there
  /// are none.
  final void Function(String path)? onOpenHtml;

  /// Opens a file picked in the drawer as a tab of its own, next to this one;
  /// with [line], a search result's, at that line.
  final void Function(String path, {int? line}) onOpenFile;

  /// Opens a web link from this session in a tab of its own, next to this
  /// one — see [openUrl].
  final void Function(Uri url) onOpenWeb;

  /// Opens this session's chat with Claude in a tab beside this one.
  final VoidCallback onOpenChat;

  /// Opens this session's git panel in a tab beside this one.
  final VoidCallback onOpenGit;

  /// Opens a diff from the git panel in a file tab beside this one.
  final void Function(GitDiff diff) onOpenDiff;

  /// Writes the file tree's root into this host's saved config.
  final Future<void> Function(String root) onSaveFileRoot;

  @override
  State<TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends State<TerminalPage> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// What every terminal on the page shares with the terminal under an agent:
  /// the selection and its menu, a paste or a drop, links, the key bar and the
  /// magic key. This page adds the host's files, chat and git to it.
  late final _panes = TerminalPaneController(
    owner: this,
    hostId: _session.host.id,
    hostName: _session.host.displayName,
    sendRaw: _session.sendRaw,
    pasteTerminal: () => _session.terminal,
    openWeb: (url) => openUrl(context, url, inTab: widget.onOpenWeb),
    upload: (file, {onProgress, cancel}) => _session.uploadToTmp(
      localPath: file.path,
      fileName: file.name,
      onProgress: onProgress,
      cancel: cancel,
    ),
    canUpload: () => _session.canUploadFiles,
    openPath: (link, {longer = const []}) => _openPath(link, longer: longer),
    download: _download,
    canDownload: () => _session.isConnected && _session.canBrowseFiles,
    viaTmux: () => _session.tmux != null,
    clearHistory: (terminal) {
      final tmux = _session.tmux;
      final pane = tmux?.panes.where((p) => p.terminal == terminal).firstOrNull;
      if (pane != null) tmux!.clearHistory(pane).ignore();
    },
    onChanged: () => setState(() {}),
    localMachine: _session.host.id == localHostId,
  );

  /// What the file browser is allowed to do to this shell.
  late final _terminalLink = TerminalLink(
    typePath: _typePath,
    changeDirectory: _cdTo,
  );

  /// Kept for the width of a tablet session rather than per visit, because the
  /// drawer holding it is rebuilt every time it opens and reconnecting SFTP on
  /// each open would be felt.
  FileBrowser? _browser;

  /// Where the drawer's tree was last rooted and which folders were open in
  /// it, so reopening it does not fold the tree shut and throw the user back
  /// to the host's root.
  String? _browseRoot;
  Set<String> _browseExpanded = const {};

  /// And how far down it was scrolled, kept with the root it was scrolled
  /// under: a drawer sent to open at another folder starts at the top of it,
  /// not at an offset measured in a different tree.
  ({String? root, double offset}) _browseScroll = (root: null, offset: 0);

  LiveSession get _session => widget.session;

  /// While the host is asked which Claude Code it has, so a second tap does
  /// not ask again.
  bool _checkingClaude = false;

  /// S17 find-in-terminal state.
  bool _finding = false;
  final _findController = TextEditingController();
  final _findFocus = FocusNode();
  final _finder = TerminalFinder();

  /// Whether the phone's "Couldn't reconnect" dialog has already been shown
  /// for the current reconnect failure.
  bool _reconnectDialogShown = false;

  Terminal get _activeTerminal =>
      _session.tmux?.focused?.terminal ?? _session.terminal;

  Future<void> _autoReconnect() => _session.reconnect(secrets: widget.secrets);

  void _toggleFind() {
    setState(() {
      _finding = !_finding;
      if (_finding) {
        _finder.attach(_activeTerminal);
        if (_findController.text.isNotEmpty) {
          _finder.search(_findController.text, terminal: _activeTerminal);
          _jumpToCurrentMatch();
        }
      } else {
        _panes.clearFind(_activeTerminal);
      }
    });
    if (_finding) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _finding) _findFocus.requestFocus();
      });
    }
  }

  void _closeFind() {
    if (!_finding) return;
    setState(() {
      _finding = false;
      _panes.clearFind(_activeTerminal);
    });
  }

  void _onFindChanged(String query) {
    _finder.search(query, terminal: _activeTerminal);
    _jumpToCurrentMatch();
  }

  void _findNext() {
    _finder.attach(_activeTerminal);
    if (_finder.next() != null) _jumpToCurrentMatch();
  }

  void _findPrevious() {
    _finder.attach(_activeTerminal);
    if (_finder.previous() != null) _jumpToCurrentMatch();
  }

  void _jumpToCurrentMatch() {
    final match = _finder.current;
    if (match == null) return;
    _panes.jumpToMatch(_activeTerminal, match.line, match.start, match.end);
  }

  void _closeTab() => TabMenu.of(context)?.actions?.call()?.close();

  Future<void> _wakeAndNotify() async {
    final host = _session.host;
    final result = await wakeNow(host.displayName, host.wolMac);
    if (!mounted) return;
    showToast(
      context,
      result.message,
      type: result.sent ? TuiToastType.success : TuiToastType.warning,
    );
  }

  String _paneLabel(TmuxPane pane, ShellNowRead now) {
    final osc = pane.oscTitle?.trim();
    if (osc != null && osc.isNotEmpty) return osc;
    if (pane == _session.tmux?.focused && now.program != null) {
      return now.program!;
    }
    return 'pane %${pane.id}';
  }

  void _showPaneMenu(TmuxPane pane, Offset at) {
    final tmux = _session.tmux;
    if (tmux == null) return;
    tmux.focus(pane);
    final tab = TabMenu.of(context)?.actions?.call();
    TuiMenuItem<VoidCallback> item(
      String label,
      VoidCallback? run, {
      bool destructive = false,
    }) => TuiMenuItem(
      label: label,
      logName: label,
      value: run ?? () {},
      enabled: run != null,
      destructive: destructive,
    );
    unawaited(
      showActionsAt(context, at, [
        item('Split right', tab?.splitSideBySide),
        item('Split down', tab?.splitStacked),
        item('Swap with next pane', tab?.swap),
        const TuiMenuDivider(),
        item(
          'Close pane',
          () => unawaited(closeTmuxPane(context, tmux, pane)),
          destructive: true,
        ),
      ]),
    );
  }

  Future<void> _showPhonePanesSheet(TmuxSession tmux, ShellNowRead now) async {
    final panes = tmux.panes;
    final focused = tmux.focused;
    final tab = TabMenu.of(context)?.actions?.call();
    await showTuiSheet<void>(
      context,
      builder: (ctx) => TuiSheet(
        title: 'Panes',
        padding: EdgeInsets.zero,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, pane) in panes.indexed)
              TuiSheetOption(
                leading: const Icon(Icons.terminal),
                label: '${i + 1} · ${_paneLabel(pane, now)}',
                selected: pane == focused,
                onTap: () {
                  Navigator.pop(ctx);
                  tmux.focus(pane);
                },
              ),
            TuiSheetOption(
              leading: const Icon(Icons.add),
              label: 'Split pane',
              enabled: tab?.splitSideBySide != null || tab?.splitStacked != null,
              onTap: () {
                Navigator.pop(ctx);
                (tab?.splitStacked ?? tab?.splitSideBySide)?.call();
              },
            ),
            if (focused != null)
              TuiSheetOption(
                leading: const Icon(Icons.close),
                label: 'Close pane',
                destructive: true,
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(closeTmuxPane(context, tmux, focused));
                },
              ),
          ],
        ),
      ),
    );
  }

  /// Opens the chat once the host's Claude Code is one chat works with, and
  /// otherwise says why and opens nothing.
  Future<void> _openChat() async {
    setState(() => _checkingClaude = true);
    final why = await _session.chatRefusal();
    if (!mounted) return;
    setState(() => _checkingClaude = false);
    if (why == null) return widget.onOpenChat();
    // Five seconds, as an error has: a refusal asks the user to go and do
    // something about the host's Claude Code, which a second is too short to
    // read, let alone act on.
    showToast(
      context,
      why,
      type: TuiToastType.warning,
      duration: const Duration(seconds: 5),
    );
  }

  /// Forwards and problems already announced, so each is said once. Held by
  /// identity: a server that restarts is a new forward, and says so.
  final _announced = <Object>{};

  @override
  void initState() {
    super.initState();

    // Only meaningful while this page is on screen, so it is installed and
    // removed with the widget rather than held by the session.
    _session.outputTransform = _panes.outgoing;
    _session.addListener(_onSessionChanged);
    _session.setReconnectHandler(_autoReconnect);
    _panes.init();

    // The session connected in its sheet before this page was built — its
    // PTY at a guessed size, which the terminal's first layout corrects —
    // so what came of that is taken in after the first frame: a tmux
    // problem to say, forwards already up, files shared into it.
    WidgetsBinding.instance.addPostFrameCallback((_) => _onSessionChanged());
  }

  void _onSessionChanged() {
    if (!mounted) return;
    // A browser is carried by the connection that made it, so when the session
    // goes, so does the browser and anything opened through it. Holding on
    // would leave the pane showing a file nothing can save.
    if (!_session.isConnected && _browser != null) {
      _browser!.close();
      _browser = null;
      // Forgotten with the connection, so the first tree after logging in
      // again opens where the host's config says rather than where the last
      // session wandered off to.
      _browseRoot = null;
      _browseExpanded = const {};
      _browseScroll = (root: null, offset: 0);
    }
    setState(() {});
    if (_session.isConnected || _session.reconnecting) {
      _reconnectDialogShown = false;
    }
    if (_session.takeReconnected()) {
      showToast(
        context,
        _session.tmux != null
            ? 'Reconnected · tmux session restored'
            : 'Reconnected',
        type: TuiToastType.success,
        logAs: 'reconnected',
      );
    }
    if (_session.reconnectFailed &&
        !_reconnectDialogShown &&
        !isDesktop &&
        ShellScope.phone(context)) {
      _reconnectDialogShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_session.reconnectFailed) return;
        unawaited(
          showTuiReconnectDialog(
            context,
            hostName: _session.host.displayName,
            attempts: LiveSession.reconnectMaxAttempts,
            hasTmux: _session.tmux != null,
            onRetry: _session.retryReconnect,
            onWake: _session.host.wolMac.isNotEmpty
                ? () => unawaited(_wakeAndNotify())
                : null,
            onCloseTab: _closeTab,
          ),
        );
      });
    }
    _announceForwards();
    final tmuxProblem = _session.takeTmuxProblem();
    if (tmuxProblem != null) {
      showToast(
        context,
        'Not using tmux: $tmuxProblem',
        type: TuiToastType.error,
        logAs: 'tmux not used',
      );
    }
    if (_session.takeStartedAgain()) {
      showToast(
        context,
        'The earlier session ended, and what ran in it is not running any '
        'more. This is a new one.',
        // Five seconds: something that was running is not.
        duration: const Duration(seconds: 5),
        logAs: 'session started again',
      );
    }
    final pasteProblem = _session.takePasteProblem();
    if (pasteProblem != null) {
      showToast(context, pasteProblem, type: TuiToastType.warning);
    }
    // A file shared from another app may have been queued before this page
    // existed, or before the shell came up. Either way the session notifies,
    // and this is where it lands.
    unawaited(_drainShared());
    // Input held while the shell was connecting that never went in.
    final inputProblem = _session.takeInputProblem();
    if (inputProblem != null) {
      showToast(context, inputProblem, type: TuiToastType.warning);
    }
  }

  /// Says so when a server lands on the tailnet, or cannot, with a way
  /// straight to it — whichever tab is showing, because the moment it lands
  /// is when the address is wanted.
  ///
  /// One that cannot land says so in the same place, in red, with the reason
  /// under it — tailscale's own words, `--operator` and all — and stays long
  /// enough to read them. As a snack bar it came at the other end of the
  /// screen from the toast the user was waiting for.
  void _announceForwards() {
    // Held now rather than read when Open is pressed: the toast can outlive
    // this page, and a page that has gone has no context to read.
    final page = context;
    final inTab = widget.onOpenWeb;
    final forwarder = _session.forwarder;
    void failed(String what, String why) => showToast(
      context,
      '$what\n$why',
      type: TuiToastType.error,
      duration: const Duration(seconds: 8),
      logAs: 'port forward failed',
    );
    for (final forward in forwarder.forwards) {
      final address = forward.address;
      if (address == null && forward.error == null) continue;
      if (!_announced.add(forward)) continue;
      if (address != null) {
        showToast(
          context,
          'Port ${forward.port} is on $address',
          // Five seconds rather than a remark's one: time to reach for Open.
          duration: const Duration(seconds: 5),
          action: (
            label: 'Open',
            onPressed: () =>
                openUrl(page, Uri.parse('http://$address'), inTab: inTab),
          ),
        );
      } else {
        failed('Port ${forward.port} not forwarded', forward.error!);
      }
    }
    // One that goes — its server stopped, or forwarding did — says so in
    // passing, if it was ever on the tailnet to go from.
    final current = forwarder.forwards.toSet();
    for (final gone in _announced.whereType<PortForward>().toList()) {
      if (current.contains(gone)) continue;
      _announced.remove(gone);
      if (gone.address != null) showToast(context, 'Port ${gone.port} closed');
    }
    final problem = forwarder.problem;
    if (problem != null && _announced.add(problem)) {
      failed('Not forwarding ports', problem);
    }
  }

  /// Uploads a file handed to the session from outside the terminal page, and
  /// pastes a text, in the order they came.
  Future<void> _drainShared() async {
    if (_panes.sending != null ||
        !_session.isConnected ||
        !_session.hasPendingUploads) {
      return;
    }
    // Opening a session replaces this page with a fresh one; only whichever is
    // actually on screen takes the queue, so the progress bar is visible and
    // no file is uploaded twice.
    if (ModalRoute.of(context)?.isCurrent != true) return;
    for (final share in _session.takePendingUploads()) {
      switch (share) {
        case SharedFile file:
          await _panes.uploadFile(file);
        case String text:
          final refused = await pasteShared(
            _session.terminal,
            text,
            paneCommand: _session.tmux?.focusedCommand,
          );
          if (refused != null && mounted) {
            showToast(context, refused, type: TuiToastType.warning);
          }
      }
    }
  }

  @override
  void dispose() {
    _session.removeListener(_onSessionChanged);
    _session.clearReconnectHandler(_autoReconnect);
    if (_session.outputTransform == _panes.outgoing) {
      _session.outputTransform = null;
    }
    _findController.dispose();
    _findFocus.dispose();
    _finder.dispose();
    _panes.dispose();
    // Ours to close: the drawer and the editor pane are handed this rather
    // than owning it.
    _browser?.close();
    // The session itself is intentionally left running.
    super.dispose();
  }

  /// Opens the remote filesystem as a native listing.
  ///
  /// The browser is built here and handed over; the page it goes to closes it
  /// when the user leaves. Which transport is behind it is decided by
  /// [LiveSession.openFileBrowser] and is not this page's business.
  /// The listing is a drawer on every size.
  ///
  /// Tapping outside it puts you back in the terminal in one gesture, from
  /// however deep in the tree you had wandered — which a full screen of its
  /// own could not do.
  Future<void> _openFiles() async {
    setState(() {
      _gitDrawer = false;
      _browser ??= _session.openFileBrowser();
    });
    _scaffoldKey.currentState?.openEndDrawer();
  }

  /// Which panel the one end drawer holds: the file tree, or the git panel
  /// where Settings says the git button opens a drawer. A [Scaffold] has one
  /// drawer, so the button tapped last is what is in it — asking for the other
  /// one swaps the content of the drawer already open.
  bool _gitDrawer = false;

  /// Beside a sidebar that is on this host's project, its Git mode is where
  /// the repositories show. Else Settings decides: a tab beside the shell, as
  /// they always did, or this page's own drawer over the terminal. It is read
  /// at the tap, so a change in Settings needs nothing reopened and leaves a
  /// git tab already open alone.
  void _openGit() {
    if (ShellScope.showSidebarGit(context, _session.host.id)) return;
    if (!gitInDrawer.value) {
      widget.onOpenGit();
      return;
    }
    setState(() => _gitDrawer = true);
    _scaffoldKey.currentState?.openEndDrawer();
  }

  /// The key bar's Files and Git: on a phone the mode screen on the folder this
  /// terminal is in, where the sidebar knows its project; else [panel], which
  /// that screen opens too.
  Future<void> _onFolder(SidebarMode mode, VoidCallback panel) async {
    void open() {
      if (mounted) panel();
    }

    final shown = await ShellScope.showSidebarFolder(
      context,
      mode,
      _session.host.id,
      _folder,
      open,
    );
    if (!shown) open();
  }

  /// The folder of the program the terminal runs, or of its prompt; null
  /// where the host cannot say.
  Future<String?> _folder() async {
    try {
      final now = await _session.foregroundCommand().timeout(
        const Duration(seconds: 3),
      );
      final cwd = now?.cwd;
      return cwd == null || cwd.isEmpty ? null : cwd;
    } catch (_) {
      return null;
    }
  }

  /// The git panel in the drawer: the same [TerminalGit] the tab holds, at the
  /// file tree's width, with a button to shut the drawer since there is no tab
  /// ✕ here to do it.
  Widget _buildGitDrawer() => Drawer(
    width: math.min(360, MediaQuery.sizeOf(context).width * 0.85),
    child: TerminalGit(
      session: _session,
      secrets: widget.secrets,
      onClose: _closeDrawer,
      onShowTerminal: _closeDrawer,
      onOpenWeb: widget.onOpenWeb,
      // The diff goes to a tab beside this page, which the drawer would sit
      // over: shut it, so the tab that just opened is what the user sees.
      onOpenDiff: (diff) {
        _closeDrawer();
        widget.onOpenDiff(diff);
      },
    ),
  );

  Widget _buildFilesDrawer() {
    final browser = _browser;
    if (browser == null) return const Drawer(child: SizedBox.shrink());

    return Drawer(
      // Wider than Material's 304dp default, because every row here is a path
      // and the default truncates most of them — but never so wide on a phone
      // that there is no terminal left to tap back onto.
      width: math.min(360, MediaQuery.sizeOf(context).width * 0.85),
      child: FileBrowserPage(
        browser: browser,
        title: _session.host.displayName,
        initialRoot: _browseRoot ?? _session.host.fileRoot,
        initialExpanded: _browseExpanded,
        initialScrollOffset: _browseScroll.root == _browseRoot
            ? _browseScroll.offset
            : 0,
        ownsBrowser: false,
        onRootChanged: (root) => _browseRoot = root,
        onExpandedChanged: (expanded) => _browseExpanded = expanded,
        onScrollChanged: (offset) =>
            _browseScroll = (root: _browseRoot, offset: offset),
        onSaveRoot: widget.onSaveFileRoot,
        terminal: _terminalLink,
        onClose: _closeDrawer,
        onFileSelected: _openFileTab,
        onOpenHtml: widget.onOpenHtml == null
            ? null
            : (path) {
                _closeDrawer();
                widget.onOpenHtml!(path);
              },
      ),
    );
  }

  void _closeDrawer() => _scaffoldKey.currentState?.closeEndDrawer();

  /// A picked file becomes a tab of its own, beside this session's — the same
  /// answer on every size, so there is one place a file is ever opened.
  void _openFileTab(String path, {int? line}) {
    _closeDrawer();
    widget.onOpenFile(path, line: line);
  }

  /// A folder becomes the files drawer's root, and a file opens in a tab the
  /// way one picked in the drawer does. A URL is the shared panes' own: see
  /// [TerminalPaneController.openLink].
  ///
  /// A relative path starts from the program that printed it, the terminal's
  /// foreground process on the host, and from home when the host cannot say.
  ///
  /// ponytail: the line number is read and dropped; the editor cannot open at
  /// a line yet.
  Future<void> _openPath(
    LinkCandidate link, {
    List<String> longer = const [],
  }) async {
    var target = link.target;
    if (!_session.isConnected || !_session.canBrowseFiles) return;

    final browser = _session.fileBrowser;
    final relative = !target.startsWith('/') && !target.startsWith('~');
    try {
      var (:path, :cwd) = await _hostPath(target);
      var kind = await browser.stat(path);
      // Nothing at the first word: a longer name the program printed with
      // bare spaces may be the file.
      for (final name in kind == null ? longer : const <String>[]) {
        final found = await _hostPath(name);
        final foundKind = await browser.stat(found.path);
        if (foundKind != null) {
          (path, cwd, kind, target) = (found.path, found.cwd, foundKind, name);
          break;
        }
      }
      if (!mounted) return;
      switch (kind) {
        case RemoteEntryKind.directory:
          _browseRoot = path;
          await _openFiles();
        case RemoteEntryKind.file:
          _openFileTab(path);
        case RemoteEntryKind.other || RemoteEntryKind.symlink:
          showToast(
            context,
            'Not a file or a folder: $path',
            type: TuiToastType.error,
          );
        case null:
          // A bare name only counted if it was there, so a miss on one is
          // nothing under the tap.
          if (link.kind == LinkKind.name) return;
          showToast(
            context,
            relative && cwd == null
                ? 'Not found: $path\nTaken from home: the host did not '
                      'say where the terminal is.'
                : 'Not found: $path',
            type: TuiToastType.error,
          );
      }
    } on FileBrowserException catch (error) {
      if (mounted) {
        showToast(context, error.message, type: TuiToastType.error);
      }
    }
  }

  /// Where [target], a path as the terminal shows it, is on the host. A
  /// relative one starts from the program that printed it, the terminal's
  /// foreground process, and from home when the host cannot say; [cwd] is
  /// where it started, or null when it did not start from there.
  Future<({String path, String? cwd})> _hostPath(String target) async {
    final relative = !target.startsWith('/') && !target.startsWith('~');
    final cwd = relative ? (await _session.foreground())?.cwd : null;
    final path = RemotePath.normalize(
      cwd != null
          ? RemotePath.join(cwd, target)
          : RemotePath.resolve(
              target,
              target.startsWith('/')
                  ? '/'
                  : await _session.fileBrowser.resolveHome(),
            ),
    );
    return (path: path, cwd: cwd);
  }

  /// [target], a path on the host as the terminal shows it, down to this
  /// device, as the files drawer's Download brings one.
  Future<void> _download(String target) async {
    try {
      final (:path, cwd: _) = await _hostPath(target);
      if (!mounted) return;
      await downloadFile(
        context,
        _session.fileBrowser,
        path,
        host: _session.fileTabHost,
        onTransfer: (_) {},
      );
    } on FileBrowserException catch (error) {
      if (mounted) showToast(context, error.message, type: TuiToastType.error);
    }
  }

  /// Wraps a path so the shell sees exactly these characters.
  ///
  /// A path picked out of a listing can hold spaces, or anything else the
  /// shell would act on rather than pass along.
  static String _shellQuote(String path) => LiveSession.shellQuote(path);

  /// Puts a path at the prompt, ready for a command to be written around it.
  /// Never one holding a control character, which the shell would act on as
  /// a key: see [LiveSession.hasControl].
  void _typePath(String path) {
    if (LiveSession.hasControl(path)) {
      showToast(
        context,
        LiveSession.controlRefusal,
        type: TuiToastType.warning,
      );
      return;
    }
    _session.sendRaw('${_shellQuote(path)} ');
  }

  /// Sends the shell to a directory through [LiveSession.changeDirectory],
  /// which types nothing unless the shell is at its prompt, and says why.
  Future<void> _cdTo(String path) async {
    final why = await _session.changeDirectory(path);
    if (why != null && mounted) {
      showToast(context, why, type: TuiToastType.warning);
    }
  }

  /// What this page can do with its session, each null where it cannot: the
  /// key bar's buttons, or the header menu's entries.
  ({
    VoidCallback? chat,
    VoidCallback? git,
    VoidCallback? files,
    VoidCallback? upload,
  })
  _sessionActions() => (
    chat: (_session.isConnected && _session.canChat && !_checkingClaude)
        ? _openChat
        : null,
    git: (_session.isConnected && _session.canGit)
        ? () => unawaited(_onFolder(SidebarMode.git, _openGit))
        : null,
    files: (_session.isConnected && _session.canBrowseFiles)
        ? () => unawaited(
            _onFolder(SidebarMode.files, () => unawaited(_openFiles())),
          )
        : null,
    upload:
        (_session.isConnected &&
            _session.canUploadFiles &&
            _panes.sending == null)
        ? _panes.attachFile
        : null,
  );

  /// The header's ⋮: the session's own actions, then the tab's menu.
  void _showHeaderMenu(Offset at) {
    final actions = _sessionActions();
    final tab = TabMenu.of(context)?.entries() ?? const [];
    TuiMenuItem<VoidCallback> entry(String label, VoidCallback? run) =>
        TuiMenuItem(
          label: label,
          logName: label,
          value: run ?? () {},
          enabled: run != null,
        );
    unawaited(
      showActionsAt(context, at, [
        entry('Chat with Claude', actions.chat),
        entry('Git', actions.git),
        entry('Browse files', actions.files),
        entry('Upload a file to /tmp', actions.upload),
        if (tab.isNotEmpty) ...[const TuiMenuDivider(), ...tab],
      ]),
    );
  }

  /// The header's splits, as the tab's own menu does them; null where there
  /// is no menu to ask or nothing up to split.
  void Function(bool stacked)? _headerSplit() {
    final actions = TabMenu.of(context)?.actions;
    if (actions == null || !_session.isConnected) return null;
    return (stacked) {
      final tab = actions();
      (stacked ? tab?.splitStacked : tab?.splitSideBySide)?.call();
    };
  }

  @override
  Widget build(BuildContext context) {
    final phone = !isDesktop && ShellScope.phone(context);
    final typing = KeyboardUp.of(context);
    // Beside the sidebar the tab has S17's header and status bar, and a
    // desktop's buttons are under the header's ⋮ rather than in a bar.
    final beside = ShellScope.besideSidebar(context);
    final actions = _sessionActions();
    final chatButton = IconButton(
      tooltip: 'Chat with Claude',
      onPressed: actions.chat,
      icon: const Icon(Icons.forum_outlined),
    );
    final gitButton = IconButton(
      tooltip: 'Git',
      onPressed: actions.git,
      icon: const Icon(Icons.account_tree_outlined),
    );
    final filesButton = IconButton(
      tooltip: 'Browse files',
      onPressed: actions.files,
      icon: const Icon(Icons.folder_outlined),
    );
    final uploadButton = IconButton(
      tooltip: 'Upload a file to /tmp',
      onPressed: actions.upload,
      icon: const Icon(Icons.attach_file),
    );
    final keyBar = _panes.keyBarWidget(
      showKeys: _session.isConnected && !isDesktop,

      leading: [
        // A phone's order, as its design has them.
        if (phone) ...[
          filesButton,
          uploadButton,
          gitButton,
          chatButton,
        ] else ...[
          chatButton,
          gitButton,
          filesButton,
          uploadButton,
        ],
        // The only way back to the soft keyboard once a hardware key has
        // shut it: a tap on the terminal cannot reopen it without making
        // the next key arrive twice. Always here, so a tablet out of its
        // keyboard case is never left without one — but a desktop has
        // no soft keyboard for it to bring back.
        // Nor on a phone while the soft keyboard is up: there is nothing to
        // bring back, and the bar's second row puts it away.
        if (!isDesktop && !typing)
          IconButton(
            tooltip: 'Show the keyboard',
            onPressed: _panes.showKeyboard,
            icon: const Icon(Icons.keyboard_outlined),
          ),
      ],
    );
    return Scaffold(
      key: _scaffoldKey,
      endDrawer: _gitDrawer ? _buildGitDrawer() : _buildFilesDrawer(),
      // Never by edge swipe: the terminal owns horizontal gestures, and having
      // the file list slide over the shell mid-command would be maddening.
      endDrawerEnableOpenDragGesture: false,
      // No app bar: the tab strip above already names the session. The
      // header and status bar keep their places in the column whether or not
      // they are drawn, so a window resized keeps its terminals.
      body: ShellNow(
        session: _session,
        active: beside,
        builder: (context, now) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (beside)
              TerminalHeader(
                session: _session,
                now: now,
                onSplit: _headerSplit(),
                onFind: _toggleFind,
                findOpen: _finding,
                onMenu: _showHeaderMenu,
              )
            else
              const SizedBox.shrink(),
            if (beside && _finding)
              ListenableBuilder(
                listenable: _finder,
                builder: (context, _) => TuiTerminalFindBar(
                  controller: _findController,
                  focusNode: _findFocus,
                  countLabel: _finder.countLabel,
                  hasMatches: _finder.matches.isNotEmpty,
                  onChanged: _onFindChanged,
                  onNext: _findNext,
                  onPrevious: _findPrevious,
                  onClose: _closeFind,
                  onClear: () {
                    _findController.clear();
                    _finder.clear();
                    _panes.clearFind(_activeTerminal);
                  },
                ),
              ),
            Expanded(
              child: _panes.dropTarget(
                enabled: _session.isConnected,
                ValueListenableBuilder(
                  valueListenable: terminalSettings,
                  builder: (context, style, _) => _buildBody(
                    style,
                    now: now,
                    beside: beside,
                    phone: phone,
                  ),
                ),
              ),
            ),
            if (beside)
              ValueListenableBuilder(
                valueListenable: terminalSettings,
                builder: (context, style, _) => TerminalStatusBar(
                  session: _session,
                  now: now,
                  terminal:
                      _session.tmux?.focused?.terminal ?? _session.terminal,
                  style: style,
                ),
              )
            else
              const SizedBox.shrink(),
          ],
        ),
      ),
      // In the Scaffold's own slot rather than the body so it rides above the
      // soft keyboard and the button below floats clear of it. Its keys are
      // the ones Settings arranged, redrawn the moment they change there.
      //
      // A desktop beside the sidebar has no bar: its keyboard has the keys,
      // and the header's ⋮ the buttons. Narrower, with no header, it keeps
      // the bar for the buttons alone.
      bottomNavigationBar: beside && isDesktop
          ? null
          : phone
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TerminalConnectionLine(session: _session),
                keyBar,
              ],
            )
          : keyBar,
    );
  }

  /// [style] is what every terminal on the page draws with. tmux's panes are
  /// laid out in cells of it, so it is one value rather than one per view.
  Widget _buildBody(
    TerminalStyle style, {
    ShellNowRead now = (program: null, folder: null),
    bool beside = false,
    bool phone = false,
  }) {
    final error = _session.error;
    final showOverlayReconnect =
        beside && !phone && (_session.reconnecting || _session.reconnectFailed);
    if (error != null && !_session.isConnected && !showOverlayReconnect) {
      // Not while a sheet is over the page, saying it itself.
      if (ModalRoute.of(context)?.isCurrent == false) {
        return const SizedBox.expand();
      }
      return ConnectionError(
        message: error,
        // A tab brought back after its tmux session went: trying again finds
        // the same, so it offers a new one.
        retryLabel: _session.tmuxGone
            ? 'Start a new session'
            : _session.needsSecret?.action,
        onRetry: () {
          if (_session.tmuxGone) _session.startNewTmux();
          unawaited(
            connectInSheet(
              context,
              _session,
              secrets: widget.secrets,
              inTab: widget.onOpenWeb,
            ),
          );
        },
      );
    }

    final tmux = _session.tmux;
    final shown = tmux == null
        ? {_session.terminal}
        : {for (final pane in tmux.panes) pane.terminal};
    _panes.keepOnly(shown);

    return Stack(
      children: [
        // Both kinds of terminal take their size from here, the soft
        // keyboard's slide included: see _SettledHeight. At the content
        // size alone, so the UI size never changes a cell: see ContentText.
        ContentText(
          scale: false,
          child: _SettledHeight(
            child: tmux == null
                ? _panes.paneView(
                    _session.terminal,
                    style,
                    focused: true,
                    padding: _padding,
                    where: 'session ${_session.id}',
                  )
                : TmuxPaneLayout(
                    tmux: tmux,
                    textStyle: style,
                    padding: _padding,
                    showTitleBars: beside && !phone,
                    paneTitle: (pane) => _paneLabel(pane, now),
                    disconnectedText: _session.isConnected
                        ? null
                        : (pane) =>
                              '${_paneLabel(pane, now)} · '
                              '${_session.host.displayName} disconnected',
                    onReconnect: _session.retryReconnect,
                    onPaneMenu: _showPaneMenu,
                    // Touching a pane is what focuses it, and the session sends
                    // the bar's keys to the focused pane, so every pane sends
                    // through it.
                    pane: (pane, focused) => _panes.paneView(
                      pane.terminal,
                      style,
                      focused: focused,
                      autoResize: false,
                      where: 'session ${_session.id} pane %${pane.id}',
                      hostSize: () => (pane.cells.width, pane.cells.height),
                    ),
                  ),
          ),
        ),
        if (phone && tmux != null && tmux.panes.length > 1)
          Positioned(
            top: 8,
            right: 8,
            child: TuiPaneChip(
              current: (tmux.focused == null
                      ? 0
                      : tmux.panes.indexOf(tmux.focused!)) +
                  1,
              total: tmux.panes.length,
              onTap: () => unawaited(_showPhonePanesSheet(tmux, now)),
            ),
          ),
        if (showOverlayReconnect)
          Positioned.fill(
            child: TuiReconnectCard(
              hostName: _session.host.displayName,
              reconnecting: _session.reconnecting,
              onCancel: _session.cancelReconnect,
              onReconnect: _session.retryReconnect,
              onCloseTab: _closeTab,
            ),
          ),
        // Still at a sign-in once the connect sheet has sent it to a web
        // tab: the way back to that tab, rather than a blank terminal. Not
        // while a sheet is over the page, showing its own.
        if (_session.authUrl case final url?
            when _session.connecting &&
                ModalRoute.of(context)?.isCurrent != false)
          ColoredBox(
            // The page's own surface, which the prompt's text reads on in
            // either brightness.
            color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.8),
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: AuthCheckPrompt(
                  url: url,
                  onOpen: () => widget.onOpenWeb(url),
                ),
              ),
            ),
          ),
        ?_panes.uploadBar(),
        // In the body rather than the Scaffold's button slot so it can be
        // parked anywhere, and so its ring is free to open over the terminal.
        // Not on a desktop: it is a thumb's Enter key, and a mouse dragging it
        // around over the output is only in the way.
        if (_session.isConnected && !isDesktop)
          Positioned.fill(child: _panes.magicKey()),
      ],
    );
  }
}

const _padding = EdgeInsets.all(6);

/// Gives the terminal a new height only once the room for it has stopped
/// changing, and until then keeps it at the height it had, its bottom row on
/// the key bar and whatever no longer fits cut off at the top.
///
/// The soft keyboard does not arrive in one step. Android slides it in over a
/// few hundred milliseconds and Flutter hands the app the inset of every
/// frame of that slide, so the room under the tab strip shrinks a little each
/// frame, and each time it loses a row the terminal was resized: xterm2 laid
/// the buffer out again and repainted it whole, and the host was sent a
/// window change — tmux a `refresh-client -C` — so the program in it redrew
/// for a size that was gone a frame later. One keyboard, a dozen resizes and
/// more, for every terminal tab at once, since the hidden ones sit laid out
/// in the same IndexedStack. On the tablet that ran at a handful of frames a
/// second, and Claude Code's redraws, each for a size already gone, arrived
/// out of step with the rows under them and mangled its input box until the
/// last one landed, half a second after the keyboard had stopped.
///
/// Held, the terminal is not laid out or painted again while the keyboard
/// moves: xterm2's view is a repaint boundary, so it is only moved, and the
/// one resize, the one window change and the one redraw come when the slide
/// is over. The bottom stays pinned above the key bar, as it will be after
/// the resize, so the prompt rides up with the keyboard rather than
/// vanishing under it. Growing — the keyboard going away — takes the height
/// with no keyboard as the slide starts, so the rows are uncovered as the
/// keyboard leaves rather than a band of background showing until the resize.
///
/// Height only: the keyboard never changes the width, and what does —
/// turning the tablet, a tab group's divider — keeps resizing as it goes.
class _SettledHeight extends StatefulWidget {
  const _SettledHeight({required this.child});

  final Widget child;

  /// How long the height must stay put to count as settled. A frame of the
  /// slide is 16 ms apart at most, so this is several frames of stillness,
  /// and short enough that the resize seems to come with the keyboard.
  static const settle = Duration(milliseconds: 150);

  @override
  State<_SettledHeight> createState() => _SettledHeightState();
}

class _SettledHeightState extends State<_SettledHeight> {
  double? _height;
  Timer? _settling;

  /// The keyboard's inset when [_height] was taken: above nothing, a
  /// keyboard was up and growing is it going away.
  double _heldInset = 0;

  /// The room seen with no keyboard at [_width], where a keyboard going away
  /// leaves the terminal.
  double? _open;
  double? _width;

  @override
  void dispose() {
    _settling?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: terminalThemeOf(context).background,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final room = constraints.maxHeight;
        final inset = View.of(context).viewInsets.bottom;
        if (constraints.maxWidth != _width) {
          _width = constraints.maxWidth;
          _open = null;
        }
        if (inset == 0) _open = room;
        // The first height is taken as it comes: there is nothing to hold.
        var held = _height ??= room;
        // The keyboard going away: take the height it will leave at once,
        // the room the page had with no keyboard, rather than hold the
        // smaller one and show a band of background above it for the slide
        // and the settle. The terminal is laid out and resized once, as the
        // slide starts, its top cut off until the keyboard has gone, so the
        // rows are there as they come into view and the host has redrawn by
        // then. A desktop's window, with no keyboard, still waits to settle.
        if (room > held && _heldInset > 0 && (_open ?? 0) > held) {
          held = _height = math.max(_open!, room);
        }
        if (held == room) _heldInset = inset;
        _settling?.cancel();
        // Back at the held height before it settled, a keyboard shown and
        // put away again at once, and nothing needs resizing at all.
        if (room != held) {
          _settling = Timer(_SettledHeight.settle, () {
            if (mounted) {
              setState(() {
                _height = room;
                _heldInset = inset;
              });
            }
          });
        }
        return ClipRect(
          child: OverflowBox(
            alignment: Alignment.bottomCenter,
            minHeight: held,
            maxHeight: held,
            child: widget.child,
          ),
        );
      },
    ),
  );
}

/// The schemes [openUrl] opens: a web page, and a mail or a call, which the
/// phone hands to a composer or a dialer that sends nothing until the user
/// says so there.
///
/// Everything else is refused, because nearly every link that reaches here
/// was written by somebody else: a program's output in the terminal, which
/// can hide any address behind any label with an OSC 8 hyperlink, a Markdown
/// file on the host, a reply in a chat that quotes what Claude read, a web
/// page in a tab, which can navigate with no tap at all. Handed to the phone,
/// an `intent:` names an activity to start, a `file:` a file on the phone,
/// and this app's own `sshbox://host/<id>` connects to a saved host — and the
/// label beside it could have said "open the docs". An allowlist rather than
/// a list of the bad ones, since any app installed can answer to a scheme of
/// its own.
const _opens = {'http', 'https', 'mailto', 'tel'};

/// Opens a link without leaving the app. Every link the app opens goes
/// through here — a Ctrl+tap, a forwarded port, a sign-in check, the Markdown
/// preview, a chat, a web tab handing on what it will not show — so this is
/// the one place that decides what may be opened at all: see [_opens]. What
/// is refused says so, and its address can still be copied, so a link the
/// user does mean to follow is one paste away rather than lost — by the
/// toast's Copy and never unasked, since a web page gets here with no tap and
/// must not be able to fill the clipboard.
///
/// A web page opens in a tab of our own beside the shell it came from:
/// [inTab] puts it there. With no shell to put it beside — the web tab's own
/// Open in browser, or a toast that outlived its page — it goes to a Custom
/// Tab instead, which the phone's default browser draws over this app with
/// its own engine, cookies and sign-ins, and Back returns from.
///
/// A browser that cannot draw a Custom Tab takes the link as a page of its
/// own instead; a `mailto:` or `tel:` goes wherever the phone sends it. When
/// nothing takes it the user is told, rather than left tapping a dead link.
///
/// [context] is only read while it is still mounted: a toast's Open can
/// outlive the page that showed it, and the session with it.
Future<void> openUrl(
  BuildContext context,
  Uri url, {
  void Function(Uri url)? inTab,
}) async {
  // Dart keeps a scheme in lower case, so `HTTPS:` and `Tel:` are here too.
  if (!_opens.contains(url.scheme)) {
    if (!context.mounted) return;
    showToast(
      context,
      url.hasScheme
          ? 'Not opened: a ${url.scheme}: link is not a web, mail or phone link'
          : 'Not opened: $url is not a web, mail or phone link',
      type: TuiToastType.warning,
      // Time to read why, and to reach for Copy.
      duration: const Duration(seconds: 5),
      action: (
        label: 'Copy',
        onPressed: () =>
            unawaited(Clipboard.setData(ClipboardData(text: '$url'))),
      ),
    );
    return;
  }
  // A desktop has a browser of its own, with the user's own extensions,
  // sessions and bookmarks; a web tab drawn by the system web view has none of
  // them, and no address bar worth the name. So every link there goes out to
  // that browser and no web tab is ever opened.
  final web = url.isScheme('http') || url.isScheme('https');
  if (web && inTab != null && !isDesktop && context.mounted) {
    inTab(url);
    return;
  }
  for (final mode in [
    if (web) LaunchMode.inAppBrowserView,
    web ? LaunchMode.externalApplication : LaunchMode.platformDefault,
  ]) {
    try {
      if (await launchUrl(url, mode: mode)) return;
    } on PlatformException {
      // How Android says no app took it, rather than returning false.
    }
  }
  if (context.mounted) {
    showToast(context, 'No app can open $url', type: TuiToastType.error);
  }
}

/// Why the shell is not up, with Try again, and in the connect sheet a Close
/// beside it, which gives the connect up.
class ConnectionError extends StatelessWidget {
  const ConnectionError({
    super.key,
    required this.message,
    required this.onRetry,
    this.onClose,
    this.retryLabel,
    this.onWake,
    this.onEdit,
    this.onSave,
    this.closeLabel,
    this.note,
  });

  /// Offered for a host just added: back to its editor, and keeping it
  /// without a connect.
  final VoidCallback? onEdit;
  final VoidCallback? onSave;

  /// What Close says, when closing does more than close.
  final String? closeLabel;

  /// A line under the buttons saying what closing does.
  final String? note;

  final String message;
  final VoidCallback onRetry;

  /// Wake-on-LAN's "Wake and retry", offered when the host has a MAC, this
  /// device is on a local network and the failure is one a sleeping machine
  /// gives. Null draws no button.
  final VoidCallback? onWake;
  final VoidCallback? onClose;

  /// What the retry button says instead of Try again, when trying again as
  /// it was would not help.
  final String? retryLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.link_off, size: 40, color: theme.colorScheme.error),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (onClose != null)
                  TuiButton(
                    label: closeLabel ?? 'Close',
                    logName: closeLabel ?? 'Close',
                    variant: TuiButtonVariant.secondary,
                    onPressed: onClose,
                  ),
                if (onSave != null)
                  TuiButton(
                    label: 'Save without connecting',
                    logName: 'Save without connecting',
                    variant: TuiButtonVariant.secondary,
                    onPressed: onSave,
                  ),
                if (onEdit != null)
                  TuiButton(
                    label: 'Edit host',
                    logName: 'Edit host',
                    variant: TuiButtonVariant.secondary,
                    onPressed: onEdit,
                  ),
                if (onWake != null)
                  TuiButton(
                    key: const ValueKey('wake-retry'),
                    label: 'Wake and retry',
                    logName: 'Wake and retry',
                    onPressed: onWake,
                  ),
                TuiButton(
                  label: retryLabel ?? 'Try again',
                  prefix: '↻',
                  onPressed: onRetry,
                ),
              ],
            ),
            if (note != null) ...[
              const SizedBox(height: 12),
              Text(
                note!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
