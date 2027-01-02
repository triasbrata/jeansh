import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse, FlutterView;

import 'app_name.dart';
import 'session/open_command.dart' show localHome, writeOpenSecret;

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm2/xterm.dart' show TerminalView;

import 'chat/outbox.dart';
import 'agent/agent_draft_store.dart';
import 'agent/agent_focus.dart';
import 'agent/agent_search.dart' show AgentRecent;
import 'agent/agent_terminals.dart' show TerminalTypeGuard;
import 'agent/workspace.dart' show AgentTab;
import 'perf/perf.dart';
import 'perf/perf_monitor.dart';
import 'profiling/profiling.dart';
import 'data/draft_store.dart';
import 'data/host_repository.dart';
import 'data/profile_delete.dart';
import 'data/profile_store.dart';
import 'data/secret_store.dart';
import 'db/db_session.dart';
import 'files/file_browser.dart' show RemotePath;
import 'files/transfers.dart';
import 'models/host_profile.dart';
import 'notifications/agent_notices.dart';
import 'notifications/notification_gateway.dart';
import 'notifications/notify_key.dart';
import 'notifications/push_messaging.dart';
import 'platform.dart';
import 'session/duplicate_command.dart' show duplicateInput;
import 'session/local_transport.dart';
import 'session/port_forwards.dart';
import 'session/session_keepalive.dart';
import 'session/session_log.dart';
import 'session/session_manager.dart';
import 'sync/moved_gate.dart';
import 'sync/reload_synced.dart';
import 'sync/settings_sync.dart';
import 'telemetry/crash_reporting.dart';
import 'telemetry/telemetry.dart';
import 'security/app_lock.dart';
import 'ui/perf_overlay.dart';
import 'ui/bug_report.dart';
import 'ui/lock_screen.dart';
import 'ui/connect_sheet.dart';
import 'ui/host_actions.dart';
import 'ui/host_edit_page.dart';
import 'ui/duplicate_tab.dart';
import 'ui/setup/profile_named.dart';
import 'ui/setup/setup_wizard.dart';
import 'ui/file_editor_page.dart'
    show confirmDiscardFiles, flushDrafts, hasUnsavedEdits, unkeptFiles;
import 'ui/html_outside.dart';
import 'ui/markdown_rich_editor.dart' show MarkdownRichEditor;
import 'ui/pane_ops.dart' show closeChord, cycleWindowsChord, isCycleKey;
import 'ui/settings_page.dart';
import 'ui/agent/agent_launcher.dart'
    show LaunchDatabase, LaunchTerminal, LauncherChoice;
import 'ui/agent/agent_shell.dart' show agentPhone;
import 'ui/agent_card.dart';
import 'ui/agent_window.dart';
import 'ui/db_tab_pages.dart' show openStatement;
import 'ui/tabs_shell.dart';
import 'git/git_diff.dart';
import 'ui/v2/followed_shell.dart';
import 'ui/v2/home_store.dart';
import 'ui/v2/phone_tabs.dart';
import 'ui/v2/shell.dart';
import 'ui/v2/shell_launcher.dart';
import 'ui/text_size.dart';
import 'ui/title_bar.dart';
import 'ui/tui.dart';
import 'telemetry/input_log.dart' show LogRoutes;
import 'ui/toast.dart';
import 'ui/update_dialog.dart';
import 'update/updater.dart';
import 'windows/windows.dart';
import 'telemetry/app_log.dart';

/// What puts a local shell's secret for `jeansh` where its script reads it,
/// or null where there is no such script: a Mac or Linux desktop alone. The
/// arguments are for a test; the app passes none.
@visibleForTesting
void Function(String)? localOpenSecretWriter({
  String? home,
  bool? desktop,
  bool? windows,
}) {
  home ??= localHome();
  if (!(desktop ?? isDesktop) ||
      (windows ?? Platform.isWindows) ||
      home == null ||
      home.isEmpty) {
    return null;
  }
  final folder = home;
  return (secret) => writeOpenSecret(folder, secret);
}

class SshboxApp extends StatefulWidget {
  const SshboxApp({
    super.key,
    @visibleForTesting this.transport,
    this.windows,
    this.multiWindow = false,
    @visibleForTesting this.viewOf,
    @visibleForTesting this.agentEnsure,
  });

  /// How an agent page looks for jeansh-agent; a test's own.
  final AgentEnsure? agentEnsure;

  /// The Flutter view with an id, where a test has views the platform does
  /// not. Null, and the platform's own.
  final FlutterView? Function(int id)? viewOf;

  /// What opens the app's windows: main gives a desktop its runner's.
  /// Null, and the app has the one window.
  final WindowBackend? windows;

  /// Whether the app is the root of several views, one a window, as
  /// `runWidget` makes it: set by `main` when the runner can open more than
  /// one. Otherwise it is the one view `runApp` gives it.
  final bool multiWindow;

  /// What every host's tabs connect through: SSH's own, or this machine's
  /// for a local or WSL shell, unless a test brings a stand-in, as
  /// [SessionManager.create] takes one.
  final TransportMaker? transport;

  @override
  State<SshboxApp> createState() => _SshboxAppState();
}

class _SshboxAppState extends State<SshboxApp> with WidgetsBindingObserver {
  /// Files another app handed us, waiting for a session to send them to.
  static const _shareChannel = MethodChannel('sshbox/share');

  /// Every window of the app. Whatever is not one window's, the hosts, keys,
  /// settings, chat, the notifications and the update check, is here once.
  late final WindowSet _windowSet = WindowSet(
    // main hands over the runner's backend on a desktop; nothing else asks
    // a platform channel that a widget test never answers.
    backend: widget.windows ?? const SingleWindow(),
    multi: widget.multiWindow,
    first: _makeWindow(SessionManager.defaultSavedKey, null),
    make: _makeWindow,
    restore: _restoreWindow,
    settle: _viewGone,
  )..mayClose = _mayCloseWindow;

  /// The window the user is in: where a link, a share, a notification tap
  /// and a key land, and what [openHost] opens a connect sheet from. Each
  /// runs above the app's own navigator, with no context under it.
  AppWindow get _window => _windowSet.focused;
  GlobalKey<NavigatorState> get _navigator => _window.navigator;
  SessionManager get _sessions => _window.sessions;

  final SecretStore _secrets = KeystoreSecretStore();
  final AgentDraftStore _agentDrafts = AgentDraftStore();
  late final NotifyKeys _notifyKeys = NotifyKeys(_secrets);
  late final _resume = ResumeObserver(() {
    // The window has the focus again: read what other devices wrote.
    unawaited(settingsSync.syncNow());
    for (final window in _windowSet.windows) {
      window.sessions.resyncTmuxModes();
    }
  });

  /// A window with its own tabs. The tab managers are one a window; the
  /// callbacks they take say things in the window the user is in.
  AppWindow _makeWindow(String key, WindowFrame? frame) {
    final sessions = SessionManager(
      notifyKeys: _notifyKeys,
      onNotify: _notifications.showForHost,
      onOpenRefused: _openRefused,
      onOpenDropped: _openDropped,
      onOpenProblem: _openProblem,
      writeLocalOpenSecret: localOpenSecretWriter(),
      savedKey: key,
    );
    sessionLog.follow(sessions);
    return AppWindow(id: -1, key: key, sessions: sessions, frame: frame);
  }

  /// A window taken out of the set leaves the tree in the next frame, and only
  /// then may the runner take its window down: the engine was seen to take the
  /// app with it when a view it was still drawing was removed. A frame that
  /// never comes, as with nothing on screen, is not waited for past a second.
  Future<void> _viewGone() {
    final binding = WidgetsBinding.instance;
    final done = Completer<void>();
    final limit = Timer(const Duration(seconds: 1), () {
      if (!done.isCompleted) done.complete();
    });
    binding.scheduleFrame();
    unawaited(
      binding.endOfFrame.then((_) {
        if (!done.isCompleted) done.complete();
      }),
    );
    return done.future.whenComplete(limit.cancel);
  }

  /// The windows other than [from], each named by the tab it is showing,
  /// numbered where two share a name.
  List<MoveTarget> _moveTargets(AppWindow from) {
    final others = [
      for (final window in _windowSet.windows)
        if (!identical(window, from)) window,
    ];
    final names = windowNames([
      for (final window in others) activeTabName(window.sessions),
    ]);
    return [
      for (final (i, window) in others.indexed)
        (window: window, name: names[i]),
    ];
  }

  /// Closing a window that is not the last: asked when a tab of it holds a
  /// live session, whose shell would end with it.
  Future<bool> _mayCloseWindow(AppWindow window) async {
    // A locked app's window stays: closing it would end its sessions, and
    // the question could not be answered under the lock. The OS can still
    // quit the app.
    if (appLock.locked) return false;
    final live = window.sessions.liveCount;
    final context = window.navigator.currentContext;
    if (context == null || !context.mounted) return true;
    final ends = live == 0
        ? null
        : '$live live ${live == 1 ? 'session' : 'sessions'} in it will end.';
    // Edits the window would take with it are the one thing asked about.
    final unkept = unkeptFiles(under: context);
    if (unkept.isNotEmpty) return _askDiscard(context, unkept, also: ends);
    if (live == 0 && !askBeforeClosing.value) return true;
    return showTuiConfirmDialog(
      context,
      title: 'Close window',
      message: 'Close this window?',
      detail: ends,
      confirmLabel: 'Close window',
      cancelLabel: 'Keep it',
    );
  }

  bool _askingDiscard = false;

  /// The question for [files], one at a time: a close or a quit asked for while
  /// it is up is refused, leaving it to be answered.
  Future<bool> _askDiscard(
    BuildContext context,
    List<String> files, {
    String? also,
  }) async {
    if (_askingDiscard) return false;
    _askingDiscard = true;
    try {
      return await confirmDiscardFiles(context, files, also: also);
    } finally {
      _askingDiscard = false;
    }
  }

  /// Before the app goes: one question for every file in any window whose edits
  /// no draft keeps.
  Future<bool> _mayQuit() async {
    final files = unkeptFiles();
    if (files.isEmpty) return true;
    // Locked, nothing can be asked: the app stays until it is unlocked.
    if (appLock.locked) return false;
    final context = _navigator.currentContext;
    if (context == null || !context.mounted) return true;
    // Asked from the Dock, the window may be out of sight.
    unawaited(_windowSet.backend.activate(_window.id));
    return _askDiscard(context, files);
  }

  /// ⌘Q, the menu's Quit, and what the runner sends as its last window goes.
  @override
  Future<AppExitResponse> didRequestAppExit() async {
    if (!_windowSet.quitting && !await _mayQuit()) {
      return AppExitResponse.cancel;
    }
    await flushDrafts();
    LocalTransport.endControlClients();
    return AppExitResponse.exit;
  }

  /// A second ⌘Q while the question is up would quit with no answer: the Mac's
  /// engine takes a quit asked twice as told to go. The key stops here.
  KeyEventResult _onQuitKey(KeyEvent event) =>
      _askingDiscard &&
          defaultTargetPlatform == TargetPlatform.macOS &&
          event.logicalKey == LogicalKeyboardKey.keyQ &&
          HardwareKeyboard.instance.isMetaPressed
      ? KeyEventResult.handled
      : KeyEventResult.ignored;

  /// Requests `jeansh` made that were right and could not be opened.
  void _openDropped(int count, String reason) {
    final context = _navigator.currentContext;
    if (context == null) return;
    showToast(
      context,
      count == 1
          ? '1 jeansh file was not opened: $reason.'
          : '$count jeansh files were not opened: $reason.',
      type: TuiToastType.warning,
      duration: const Duration(seconds: 5),
    );
  }

  /// `jeansh` could not be set up, or was left alone: said in words.
  void _openProblem(String message) {
    final context = _navigator.currentContext;
    if (context == null) return;
    showToast(
      context,
      message,
      type: TuiToastType.warning,
      duration: const Duration(seconds: 5),
    );
  }

  /// A `jeansh` request a terminal refused. Never says which check, nor that
  /// it was one: a program's output can cause this too.
  void _openRefused() {
    final context = _navigator.currentContext;
    if (context == null) return;
    showToast(
      context,
      'A jeansh request was refused. If you typed jeansh, open a new pane or '
      'tab and try again.',
      type: TuiToastType.warning,
    );
  }

  late final HostRepository _repository = HostRepository(_secrets);

  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSubscription;
  late final NotificationGateway _notifications = NotificationGateway(
    onOpenLink: _handleOwnLink,
  );
  late final PushMessaging _push = PushMessaging(
    notifications: _notifications,
    onOpenLink: _handleOwnLink,
    notifyKeys: _notifyKeys,
  );

  /// Android has one window, whose sessions it counts.
  late final SessionKeepAlive _keepAlive = SessionKeepAlive(
    _windowSet.windows.first.sessions,
    portForwards,
  );

  @override
  void initState() {
    super.initState();
    // First, so that no chord below runs while the app is locked.
    FocusManager.instance.addEarlyKeyEventHandler(_lockGuard);
    _keepAlive.attach();
    _notifications.contentHidden = () => appLock.locked;
    agentNotices.gateway = _notifications;
    // The app lock: a forgotten PIN deletes the saved secrets, and each lock
    // drops the ones held in memory.
    appLock.wipeSecrets = () async {
      for (final host in await _repository.load()) {
        await _secrets.purgeHost(host.id);
      }
    };
    appLock.onLock = () {
      final store = _secrets;
      if (store is KeystoreSecretStore) store.dropKept();
    };
    WidgetsBinding.instance.addObserver(_resume);
    WidgetsBinding.instance.addObserver(this);
    _windowSet.alwaysAsk = (window) {
      final context = window.navigator.currentContext;
      return askBeforeClosing.value ||
          context != null && unkeptFiles(under: context).isNotEmpty;
    };
    // Restart to update quits too, and by a road no exit request travels.
    mayRestart = () async {
      if (!await _mayQuit()) return false;
      await flushDrafts();
      return true;
    };
    LiveSession.keepTmuxOnClose = () => closeKeepsTmux.value;
    LiveSession.tmuxSessionLimit = () => tmuxSessionLimit.value;
    LiveSession.onManyTmuxSessions = _tellManyTmux;
    editSavedHost = _editSavedHost;
    unawaited(_windowSet.start());
    unawaited(_startNotifications());
    // Asked in the window in front, over whatever began the connect.
    movedGate.ask = (message) async {
      final context = _window.navigator.currentContext;
      if (context == null || !context.mounted) return false;
      return showTuiConfirmDialog(
        context,
        title: 'Changed on another Mac',
        message: message,
        confirmLabel: 'Use it',
      );
    };
    settingsSync.onApplied = (keys) =>
        reloadSynced(keys, hosts: () => _repository.changes.value++);
    unawaited(settingsSync.start());
    unawaited(_listenForLinks());
    unawaited(_listenForShares());
    unawaited(_checkForUpdate());
    unawaited(_countThisInstall());
    unawaited(_sayIfFontMissing());
    unawaited(_sayIfOpenCommandMissing());
    lastFault.addListener(_offerToReport);
    secretNotice.addListener(_saySecretNotice);
    localTmux.addListener(_askTmuxAgain);
    if (isDesktop) {
      FocusManager.instance.addEarlyKeyEventHandler(_onSettingsKey);
      FocusManager.instance.addEarlyKeyEventHandler(_onNewWindowKey);
      FocusManager.instance.addEarlyKeyEventHandler(_onCloseKey);
      FocusManager.instance.addEarlyKeyEventHandler(_onCycleKey);
      FocusManager.instance.addEarlyKeyEventHandler(_onQuitKey);
    }
    FocusManager.instance.addEarlyKeyEventHandler(_onSidebarKey);
    if (perfBuild) {
      FocusManager.instance.addEarlyKeyEventHandler(_onPerfKey);
      unawaited(perfOverlay.load());
      unawaited((_perf = PerfMonitor(app: _perfApp)).start());
      _profiling = startProfiling(_perf!, taken: _saidProfile);
    }
    if (defaultTargetPlatform != TargetPlatform.iOS) {
      FocusManager.instance.addEarlyKeyEventHandler(_zoomKeys.handle);
    }
    if (isDesktop) {
      _menuChannel.setMethodCallHandler((call) async {
        // The native menu does nothing while the app is locked.
        if (appLock.locked) return;
        if (call.method == 'openSettings') _toggleSettings();
        if (call.method == 'cycleWindows') unawaited(_windowSet.cycle());
        if (call.method == 'cycleWindowsBack') {
          unawaited(_windowSet.cycle(reverse: true));
        }
        if (call.method == 'checkForUpdates') _checkFromMenu();
        if (call.method == 'zoomIn') _zoom(1);
        if (call.method == 'zoomOut') _zoom(-1);
        if (call.method == 'zoomReset') _zoom(0);
      });
    }
    // Desktop apps stay open for days: the daily check is asked again every
    // hour, and still reaches the network once a day.
    if (updater.enabled) {
      _updateTimer = Timer.periodic(
        const Duration(hours: 1),
        (_) => unawaited(_checkDaily()),
      );
    }
  }

  Timer? _updateTimer;

  late final _lockGuard = lockKeyGuard(appLock);

  /// The Mac's native menu, its Settings… and Check for Updates… clicked,
  /// arrives here — see `AppDelegate`. Windows and Linux have no menu bar
  /// any more: their Help is drawn beside the window's buttons
  /// (`WindowButtons`), and runs the same check.
  static const _menuChannel = MethodChannel('sshbox/menu');

  late final _zoomKeys = UiZoomKeys(_zoom);

  void _zoom(int direction) => zoomUiText(_navigator.currentContext, direction);

  void _checkFromMenu() {
    final context = _navigator.currentContext;
    if (context != null) unawaited(checkForUpdates(context));
  }

  void _openSettings() {
    final navigator = _navigator.currentState;
    if (navigator != null) openSettings(navigator, notifyKeys: _notifyKeys);
  }

  /// The key and the Mac's menu item: open Settings, or, with it showing,
  /// go back to the page it was opened from.
  void _toggleSettings() {
    final navigator = _navigator.currentState;
    if (navigator != null) {
      toggleSettings(navigator, notifyKeys: _notifyKeys);
    }
  }

  /// Whether this ⌘, went down here, so its key-up is taken too.
  bool _settingsKeyDown = false;

  /// ⌘, on a Mac, Ctrl+, on Linux and Windows, opens Settings, as it does in
  /// every Mac app, wherever the focus is; pressed again it closes it.
  ///
  /// An early handler rather than a shortcut at the root: the focus chain
  /// runs from the focused widget up, so a terminal holding the focus would
  /// see the key first, and xterm2 sends ⌘ keys on to a program that asked
  /// for the kitty keyboard protocol, as Claude Code does. Taken here, the
  /// key reaches no widget, and not the menu either, which Flutter asks only
  /// with what it leaves unhandled — so Settings opens once.
  KeyEventResult _onSettingsKey(KeyEvent event) {
    // Locked: the app's chords do nothing; lockKeyGuard takes the key.
    if (appLock.locked) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.comma) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      if (!_settingsKeyDown) return KeyEventResult.ignored;
      _settingsKeyDown = false;
      return KeyEventResult.handled;
    }
    final keys = HardwareKeyboard.instance;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final chord = mac
        ? keys.isMetaPressed && !keys.isControlPressed
        : keys.isControlPressed && !keys.isMetaPressed;
    if (!chord || keys.isAltPressed || keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    _settingsKeyDown = true;
    if (event is KeyDownEvent) _toggleSettings();
    return KeyEventResult.handled;
  }

  /// Reads the app for the dev build's overlay and log; null in any other.
  PerfMonitor? _perf;

  PerfApp _perfApp() => perfApp(
    [for (final window in _windowSet.windows) window.sessions],
    focused: _sessions,
    covered: _navigator.currentState?.canPop() ?? false,
  );

  /// Takes profiles to a Pyroscope on this machine; null in a build with
  /// nowhere to push them (#1307).
  Profiling? _profiling;

  /// Says how "Save the last minute" went. One taken by itself says nothing:
  /// the log has its line.
  void _saidProfile(Take take, Asked asked) {
    final context = _navigator.currentContext;
    if (asked != Asked.hand || context == null) return;
    final error = take.error;
    showToast(
      context,
      error == null ? 'Saved the last minute' : 'Not saved: $error',
      type: error == null ? TuiToastType.success : TuiToastType.error,
    );
  }

  final _perfKeysTaken = <PhysicalKeyboardKey>{};

  /// ⌘⌥P on a Mac, Ctrl+Alt+P elsewhere, shows and hides the overlay; with S
  /// it saves the last minute, where there is somewhere to save it. By the
  /// key's place: Option makes another character of it.
  KeyEventResult _onPerfKey(KeyEvent event) {
    if (appLock.locked) return KeyEventResult.ignored;
    final key = event.physicalKey;
    final save = key == PhysicalKeyboardKey.keyS && _profiling != null;
    if (key != PhysicalKeyboardKey.keyP && !save) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      return _perfKeysTaken.remove(key)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    if (!(mac ? keys.isMetaPressed : keys.isControlPressed) ||
        !(mac ? !keys.isControlPressed : !keys.isMetaPressed) ||
        !keys.isAltPressed ||
        keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    _perfKeysTaken.add(key);
    if (event is KeyDownEvent) {
      unawaited(
        save
            ? _profiling!.saveLastMinute()
            : perfOverlay.choose(!perfOverlay.value),
      );
    }
    return KeyEventResult.handled;
  }

  /// Whether this chord went down here, so its key-up is taken too.
  bool _newWindowKeyDown = false;

  /// ⌘N on a Mac, Ctrl+Shift+N on Linux and Windows opens an empty window.
  /// Not Ctrl+N there: that is a shell's next-history key, and a terminal
  /// has to hear it. Taken early, as Settings' key is, so a terminal holding
  /// the focus never sees it. Where the runner opens no second window the
  /// key is not taken at all.
  KeyEventResult _onNewWindowKey(KeyEvent event) {
    // Locked: the app's chords do nothing; lockKeyGuard takes the key.
    if (appLock.locked) return KeyEventResult.ignored;
    if (!_windowSet.multi || event.logicalKey != LogicalKeyboardKey.keyN) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      if (!_newWindowKeyDown) return KeyEventResult.ignored;
      _newWindowKeyDown = false;
      return KeyEventResult.handled;
    }
    final keys = HardwareKeyboard.instance;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final chord = mac
        ? keys.isMetaPressed &&
              !keys.isControlPressed &&
              !keys.isAltPressed &&
              !keys.isShiftPressed
        : keys.isControlPressed &&
              keys.isShiftPressed &&
              !keys.isMetaPressed &&
              !keys.isAltPressed;
    if (!chord) return KeyEventResult.ignored;
    _newWindowKeyDown = true;
    if (event is KeyDownEvent) {
      appLog.add('action new window');
      unawaited(_windowSet.openNew());
    }
    return KeyEventResult.handled;
  }

  bool _cycleKeyTaken = false;

  /// ⌘` on a Mac brings the next Jeansh window in front, ⌘⇧` the one before
  /// (see [cycleWindowsChord]). Taken here for the reason ⌘N is: Flutter
  /// hears a ⌘ key before the menu does, and a terminal would take it as a
  /// key of its own and type the backtick. With one window it does nothing,
  /// and still types nothing.
  KeyEventResult _onCycleKey(KeyEvent event) {
    // Locked: the app's chords do nothing; lockKeyGuard takes the key.
    if (appLock.locked) return KeyEventResult.ignored;
    if (!isCycleKey(event.logicalKey, event.physicalKey)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      if (!_cycleKeyTaken) return KeyEventResult.ignored;
      _cycleKeyTaken = false;
      return KeyEventResult.handled;
    }
    final keys = HardwareKeyboard.instance;
    final back = cycleWindowsChord(
      control: keys.isControlPressed,
      shift: keys.isShiftPressed,
      alt: keys.isAltPressed,
      meta: keys.isMetaPressed,
      platform: defaultTargetPlatform,
    );
    if (back == null) return KeyEventResult.ignored;
    _cycleKeyTaken = true;
    if (event is KeyDownEvent) {
      appLog.add('action cycle windows');
      unawaited(_windowSet.cycle(reverse: back));
    }
    return KeyEventResult.handled;
  }

  /// [tabs], [window]'s, with the sidebar beside them.
  Widget _withSidebar(AppWindow window, Widget tabs) => V2Shell(
    repository: _repository,
    secrets: _secrets,
    sessions: window.sessions,
    controller: _sidebarOf(window).shell,
    tabs: _sidebarOf(window).tabs,
    onDeleteProfile: _deleteProfile,
    onOpenHost: (hostId) =>
        openHost(hostId, restoredFirst: true, window: window),
    onAddHost: () => _addHost(window),
    home: _home,
    onOpenAgent: (host, focus) => unawaited(_openAgent(window, host, focus)),
    onOpenTerminal: (hostId) =>
        unawaited(openHost(hostId, terminal: true, window: window)),
    onNewTab: (host) => unawaited(_launchAgent(window, host)),
    onNewTerminal: (host) => unawaited(_newLooseTerminal(window, host)),
    onOpenSession: (host, session) =>
        unawaited(_openLooseTerminal(window, host, session)),
    // Only where the runner can open a second window.
    onAgentWindow: _windowSet.multi
        ? (host, focus) => unawaited(_openAgentInNewWindow(host, focus))
        : null,
    onOpenFile: (host, path, {line, highlight}) => unawaited(
      _openSidebarFile(window, host, path, line: line, highlight: highlight),
    ),
    onOpenDiff: (host, diff) => unawaited(_openSidebarDiff(window, host, diff)),
    onOpenGitTerminal: (host, folder, tab) =>
        _openGitTerminal(window, host, folder, tab),
    fileActions: (
      openTerminal: (host, folder) =>
          unawaited(_openSidebarTerminal(window, host, folder)),
      typePath: (host, path) => unawaited(_typeSidebarPath(window, host, path)),
      openHtml: (host, path) => unawaited(_openSidebarHtml(window, host, path)),
      removed: (host, path) => _sidebarRemoved(window, host, path),
      renamed: (host, from, to) => _sidebarRenamed(window, host, from, to),
      saveRoot: _saveSidebarRoot,
    ),
    child: tabs,
  );

  /// What the sidebar's Home shows, one for every window.
  late final _home = HomeStore(
    openTerminal: (host) => unawaited(openHost(host.id, terminal: true)),
    connect: homeConnect(
      () => _window.sessions,
      _secrets,
      transportFor: _agentTransport,
      ensure: widget.agentEnsure,
    ),
    connectUi: homeConnectUi(
      () => _window.sessions,
      _secrets,
      transportFor: _agentTransport,
      ensure: widget.agentEnsure,
    ),
    connectQuietly: homeConnectQuiet(
      () => _window.sessions,
      _secrets,
      transportFor: _agentTransport,
      ensure: widget.agentEnsure,
    ),
    // Named for the sidebar, not for a tab.
    machine: (id) {
      if (!isDesktop) return null;
      final distro = wslDistroOf(id);
      return distro == null ? localAgentHost() : wslHost(distro);
    },
  );

  /// What the sidebar asked each host's Agent mode window to show last.
  final _agentFocus = <String, ValueNotifier<AgentFocus?>>{};

  ValueNotifier<AgentFocus?> _focusOf(String hostId) =>
      _agentFocus.putIfAbsent(hostId, () => ValueNotifier(null));

  /// The same for a card: each window's is asked on its own.
  ValueNotifier<AgentFocus?> _cardFocusOf(AppWindow window, String hostId) =>
      _cardFocus.putIfAbsent((window, hostId), () => ValueNotifier(null));
  final _cardFocus = <(AppWindow, String), ValueNotifier<AgentFocus?>>{};

  /// Each window's sidebar, as the keys and the strip reach it.
  final _sidebars =
      Expando<({V2ShellController shell, TabsShellController tabs})>();

  ({V2ShellController shell, TabsShellController tabs}) _sidebarOf(
    AppWindow window,
  ) => _sidebars[window] ??= (
    shell: V2ShellController(),
    tabs: TabsShellController(),
  );

  final _sidebarKeysTaken = <LogicalKeyboardKey>{};

  /// ⌘P and ⌘O open the machine and workspace picker, ⌘K the palette, ⌘T on
  /// a desktop the agent launcher, ⌘⇧F searches the files, in the window in
  /// front while no page is over its tabs. On Linux and Windows a focused
  /// terminal keeps Ctrl+P, Ctrl+K, Ctrl+O and Ctrl+T, a shell's own keys,
  /// and Ctrl+Shift+P opens the palette from anywhere.
  KeyEventResult _onSidebarKey(KeyEvent event) {
    // Locked: the app's chords do nothing; lockKeyGuard takes the key.
    if (appLock.locked) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final search = key == LogicalKeyboardKey.keyF;
    final launch = key == LogicalKeyboardKey.keyT && isDesktop;
    final bar = key == LogicalKeyboardKey.keyB;
    if (!search &&
        !bar &&
        !launch &&
        key != LogicalKeyboardKey.keyO &&
        key != LogicalKeyboardKey.keyP &&
        key != LogicalKeyboardKey.keyK) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      return _sidebarKeysTaken.remove(key)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent) {
      return _sidebarKeysTaken.contains(key)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final shift = keys.isShiftPressed;
    // ⌘K in Rich text is the editor's own: the link. So is ⌘B: bold.
    final editors =
        (key == LogicalKeyboardKey.keyK || bar) &&
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<MarkdownRichEditor>() !=
            null;
    // The sidebar is ⌘B on a Mac and Ctrl+Shift+B elsewhere, where a
    // terminal keeps Ctrl+B.
    // ⌘⇧B is the right panel's, an agent's own. On a tab with none it goes
    // to one that has it.
    final panel = mac && bar && shift;
    final chord = mac
        ? keys.isMetaPressed &&
              !keys.isControlPressed &&
              (panel || shift == search)
        : bar
        ? keys.isControlPressed && !keys.isMetaPressed && shift
        : keys.isControlPressed &&
              !keys.isMetaPressed &&
              (search
                  ? shift
                  : shift
                  ? key == LogicalKeyboardKey.keyP
                  : FocusManager.instance.primaryFocus?.context
                            ?.findAncestorWidgetOfExactType<TerminalView>() ==
                        null);
    final window = _window;
    // A page over the tabs keeps its keys.
    if (!chord ||
        editors ||
        keys.isAltPressed ||
        (window.navigator.currentState?.canPop() ?? true)) {
      return KeyEventResult.ignored;
    }
    final shell = _sidebarOf(window).shell;
    // On an agent's tab ⌘K is the view's: the conversation search. So is ⌘T:
    // its own launcher.
    if ((key == LogicalKeyboardKey.keyK || launch) &&
        !shift &&
        window.sessions.activeAgent != null &&
        !shell.tabsCovered) {
      return KeyEventResult.ignored;
    }
    // On an agent's tab Ctrl+Shift+B folds the agent's own panel.
    if (bar &&
        !mac &&
        window.sessions.activeAgent != null &&
        !shell.tabsCovered) {
      return KeyEventResult.ignored;
    }
    if (panel) {
      if (!shell.askPanel()) return KeyEventResult.ignored;
      appLog.add('action panel key');
    } else if (bar) {
      if (!shell.toggleSidebar()) return KeyEventResult.ignored;
      appLog.add('action sidebar key');
    } else if (launch) {
      final host = _home.host;
      if (host == null) return KeyEventResult.ignored;
      unawaited(_launchAgent(window, host));
      appLog.add('action new agent key');
    } else if (key == LogicalKeyboardKey.keyO ||
        (key == LogicalKeyboardKey.keyP && !shift)) {
      if (!shell.openPicker()) return KeyEventResult.ignored;
      appLog.add('action picker key');
    } else {
      if (!(search ? shell.searchFiles() : shell.openPalette())) {
        return KeyEventResult.ignored;
      }
      appLog.add(search ? 'action search files key' : 'action palette key');
    }
    _sidebarKeysTaken.add(key);
    return KeyEventResult.handled;
  }

  /// Removes a profile from the sidebar: its tabs closed in every window, its
  /// hosts' notification keys revoked, then everything it saved.
  Future<void> _deleteProfile(String id) async {
    for (final window in _windowSet.windows) {
      for (final session in window.sessions.sessions.toList()) {
        // This machine's shells are no saved host's.
        if (isLocalHostId(session.host.id) && session.host.profile == id) {
          await window.sessions.close(session.id);
        }
      }
      for (final tab in window.sessions.agentTabs) {
        if (isLocalHostId(tab.hostId) && tab.host.profile == id) {
          window.sessions.closeAgent(tab);
        }
      }
    }
    await deleteProfile(
      id,
      repository: _repository,
      secrets: _secrets,
      forwards: portForwards,
      onHost: (host) async {
        for (final window in _windowSet.windows) {
          await window.sessions.closeHost(host.id);
        }
        unawaited(_notifyKeys.revoke(host.id));
      },
      onDatabase: (db) {
        for (final window in _windowSet.windows) {
          for (final tab in window.sessions.dbTabs.toList()) {
            if (tab.db.id == db.id) window.sessions.closeDb(tab);
          }
        }
      },
    );
  }

  bool _closeKeyTaken = false;

  /// The close chord (see [closeChord]) closes the smallest thing the user is
  /// in, in the window in front: the focused pane, the tab, then the window,
  /// the last of which is the app quitting. Taken here for the reason ⌘N is:
  /// Flutter hears a ⌘ key before the menu does.
  KeyEventResult _onCloseKey(KeyEvent event) {
    // Locked: the app's chords do nothing; lockKeyGuard takes the key.
    if (appLock.locked) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.keyW) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      if (!_closeKeyTaken) return KeyEventResult.ignored;
      _closeKeyTaken = false;
      return KeyEventResult.handled;
    }
    final keys = HardwareKeyboard.instance;
    if (!closeChord(
      event.logicalKey,
      control: keys.isControlPressed,
      shift: keys.isShiftPressed,
      alt: keys.isAltPressed,
      meta: keys.isMetaPressed,
      platform: defaultTargetPlatform,
    )) {
      return KeyEventResult.ignored;
    }
    _closeKeyTaken = true;
    if (event is KeyDownEvent) {
      appLog.add('action close key');
      final window = _window;
      final step = window.sessions.closeSmallest;
      unawaited(step != null ? step() : _windowSet.closeWindow(window));
    }
    return KeyEventResult.handled;
  }

  /// The app's lifecycle, as the runner's windows drive it, in the app log:
  /// with several windows it is what says whether frames are drawn at all, and
  /// a state left hidden by a window closing would stop them in every window.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_windowSet.multi) return;
    appLog.add(
      'lifecycle ${state.name}, frames '
      '${WidgetsBinding.instance.framesEnabled ? 'on' : 'off'}, '
      '${_windowSet.windows.length} windows',
    );
  }

  /// A window's view has come up, or gone: the views to draw are read again.
  @override
  void didChangeMetrics() {
    if (_windowSet.multi && mounted) setState(() {});
  }

  /// The `jeansh` command the Settings switch keeps on this computer, when
  /// putting it back at start failed: said once the app is on screen.
  Future<void> _sayIfOpenCommandMissing() async {
    if (localOpenCommand.startupProblem == null) return;
    await WidgetsBinding.instance.endOfFrame;
    final message = localOpenCommand.startupProblem;
    if (message != null) _openProblem(message);
  }

  /// The font the saved choice named, when this computer no longer has it:
  /// said once the app is on screen — see [TerminalSettings.sayIfMissing].
  /// A host with more tmux sessions than Settings allows, said once after a
  /// connect: a toast with a way to the Resume list, where each can be
  /// resumed or ended. The text names the host and the count and no session.
  void _tellManyTmux(LiveSession session, int count) {
    final context = _window.navigator.currentContext;
    if (context == null || !context.mounted) return;
    final host = session.host;
    showToast(
      context,
      '${host.displayName} has $count tmux sessions running',
      logAs: 'many tmux sessions',
      duration: const Duration(seconds: 10),
      action: (
        label: 'Show them',
        onPressed: () {
          final shown = _window.navigator.currentContext;
          if (shown == null || !shown.mounted) return;
          unawaited(
            openInSheet(
              shown,
              _window.sessions,
              host,
              secrets: _secrets,
              transport: session.transport,
              pickTmux: true,
            ),
          );
        },
      ),
    );
  }

  Future<void> _sayIfFontMissing() async {
    if (terminalSettings.missing == null) return;
    await WidgetsBinding.instance.endOfFrame;
    final context = _navigator.currentContext;
    if (context != null && context.mounted) {
      terminalSettings.sayIfMissing(context);
    }
  }

  /// Once a day, and only while telemetry is on: the install id, the version,
  /// the platform and the OS version, and nothing else. It says nothing here
  /// whatever happens — see [Telemetry.pingDaily].
  ///
  /// The first run of a new install also gets a word about it, since the
  /// switch is on to begin with and a count goes before the user has said
  /// anything. A toast rather than a dialog: it is a thing to know, not a
  /// thing to answer.
  ///
  /// A fresh install opens on the profile card, and the word waits until that
  /// is done rather than covering it.
  Future<void> _countThisInstall() async {
    unawaited(telemetry.pingDaily());
    if (_firstRun) await _firstRunDone();
    await _sayTelemetryOn();
  }

  /// Whether the profile card still stands before Home.
  bool get _firstRun => !profileNamed.value;

  /// Completes once the profile card is done.
  Future<void> _firstRunDone() {
    final done = Completer<void>();
    void once() {
      if (_firstRun) return;
      profileNamed.removeListener(once);
      done.complete();
    }

    profileNamed.addListener(once);
    return done.future;
  }

  Future<void> _sayTelemetryOn() async {
    if (!telemetryOn.value) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!await telemetry.claimFirstRunNotice()) return;
    final context = _navigator.currentContext;
    if (context == null || !context.mounted) return;
    showToast(
      context,
      '$appName reports crashes\nIt also counts this install once a day. '
      'Neither report carries a hostname, login, path or command. You can '
      'turn both off in Settings.',
      action: (label: 'Settings', onPressed: _openSettings),
      // Low, clear of Home's header and title, which it lands on, and of
      // its Add.
      low: true,
    );
  }

  /// The one offer a run makes: something went wrong, and here is a way to
  /// say so. Shown whether or not telemetry is on, because reporting a bug is
  /// the user's own act — see `showBugReport`.
  /// What the secret store had to say: a secret not moved to a signed
  /// build's keychain, or one moved where this build cannot reach.
  void _saySecretNotice() {
    final notice = secretNotice.value;
    if (notice == null) return;
    final context = _navigator.currentContext;
    if (context == null || !context.mounted) return;
    showToast(
      context,
      notice.message,
      type: TuiToastType.warning,
      duration: const Duration(seconds: 8),
      logAs: 'secret notice',
    );
  }

  void _offerToReport() {
    final fault = lastFault.value;
    if (fault == null) return;
    final context = _navigator.currentContext;
    if (context == null || !context.mounted) return;
    showToast(
      context,
      '$appName hit an error',
      type: TuiToastType.error,
      action: (
        label: 'Report',
        onPressed: () => showBugReport(context, about: fault),
      ),
    );
  }

  /// What the last update left beside this copy goes first, then
  /// [_checkDaily].
  Future<void> _checkForUpdate() async {
    // What the last update left beside this copy — the copy it replaced, or
    // a build it never swapped in — goes first, and the second is said.
    if (updater.enabled && (updater.install?.cleanUp() ?? false)) {
      await WidgetsBinding.instance.endOfFrame;
      final context = _navigator.currentContext;
      if (context != null && context.mounted) {
        showToast(
          context,
          'The last update did not go in, so this is still $appName '
          '${updater.version}.',
          type: TuiToastType.warning,
        );
      }
    }
    await _checkDaily();
  }

  /// Once a day, on a desktop build with an update host baked in: a newer
  /// release offers itself, and anything else — no update, a feed out of
  /// reach, a release with no build for this platform — says nothing here.
  /// Settings' Check for updates, and the menu's, always answer.
  Future<void> _checkDaily() async {
    final Update? update;
    try {
      update = await updater.checkDaily();
    } catch (_) {
      return;
    }
    if (update == null) return;
    final context = _navigator.currentContext;
    if (context == null || !context.mounted) return;
    await showUpdate(context, update);
  }

  /// A window's tabs open when the app last went away, back as they were:
  /// see [SessionManager.restoreTabs]. Only this, the one running copy, gets
  /// here: a second hands its intent over before Dart starts.
  Future<void> _restoreWindow(AppWindow window) async {
    final hosts = await _repository.load();
    // Unsent chat messages of a host deleted while the app was closed.
    unawaited(OutboxStore.shared.sweep({for (final host in hosts) host.id}));
    // Drafts an earlier build left in plain preferences move to the keychain.
    unawaited(DraftStore.shared.migrateLegacy());
    return window.sessions.restoreTabs(
      hosts: hosts,
      databases: await loadDatabases(),
      transport: widget.transport,
      localShell: _localShell,
    );
  }

  /// This machine's own shells: [localShellFor], as Settings has it now, over
  /// a test's transport when it brings one.
  ///
  /// A machine or distro whose tmux could not be used earlier in this run is
  /// not asked again until the setting changes: the page has said so once,
  /// and each shell after it is a plain one straight away, rather than one
  /// more toast and one more search.
  LocalShell? _localShell(String hostId) {
    final shell = localShellFor(
      hostId,
      tmux: localTmux.value,
      tmuxMissing: _noTmux.contains(hostId),
    );
    if (shell == null) return null;
    return (
      host: shell.host.copyWith(profileId: profileStore.stamp),
      transport: widget.transport ?? shell.transport,
    );
  }

  /// What an Agent window connects through: this machine's own transport for
  /// [localAgentHost], else SSH's (or a test's stand-in).
  TransportMaker? _agentTransport(HostProfile host) => isLocalHostId(host.id)
      ? _localShell(host.id)?.transport
      : widget.transport;

  /// The machines and distros whose tmux could not be used since the setting
  /// last changed: see [_localShell].
  final _noTmux = <String>{};

  /// The tmux setting changed: new tabs and plain ones reconnecting try it.
  void _askTmuxAgain() {
    _noTmux.clear();
    for (final window in _windowSet.windows) {
      for (final session in window.sessions.sessions) {
        session.tryTmuxAgain();
      }
    }
  }

  /// A fresh install waits for the profile card to be done: starting asks
  /// Android for leave to post, and its dialog would lie over it.
  Future<void> _startNotifications() async {
    if (_firstRun) await _firstRunDone();
    // Local notifications first: FCM only delivers messages, the display and
    // tap routing below it are shared.
    await _notifications.initialize();
    await _notifications.followTransfers(transfers);
    await _push.initialize();
  }

  Future<void> _listenForLinks() async {
    // Cold start: the tap on the notification is what launched us, so the link
    // is waiting rather than arriving on the stream. Missing this case is the
    // usual reason a notification works only when the app was already open.
    final initial = await _appLinks.getInitialLink();
    if (initial != null) unawaited(_handleLink(initial));

    // Warm start: app was already running.
    _linkSubscription = _appLinks.uriLinkStream.listen(_handleLink);
  }

  /// `sshbox://host/<hostId>` opens a host; `sshbox://notify/<hostId>` posts a
  /// notification that opens it when tapped.
  ///
  /// The second exists so the whole notify → tap → resume path can be
  /// exercised end to end without any push infrastructure — adb can fire the
  /// URI directly. Once FCM is wired it calls the same
  /// [NotificationGateway.showForHost]. Debug builds only: any web page or
  /// app can fire the link, and in a release build that would let it post a
  /// notification saying whatever it likes, under the app's name.
  ///
  /// A link from outside, the system's or another app's, can be fired by any
  /// web page or app, and `host` would connect with the stored credentials:
  /// it asks first, naming the host. [own] is a link this app made itself, a
  /// notification's payload, which does not.
  Future<void> _handleLink(Uri uri, {bool own = false}) async {
    if (uri.scheme != 'sshbox') return;
    if (uri.pathSegments.isEmpty) return;
    final hostId = uri.pathSegments.first;

    switch (uri.host) {
      // `sshbox://transfers/<id>`: a transfer's notification, tapped or
      // cancelled from.
      case 'transfers':
        _sessions.showTransfers(select: true);
      // An agent's notification, tapped. Never from outside: it would
      // connect with the saved credentials, unasked.
      case 'agent' when own && uri.pathSegments.length == 3:
        final [_, ws, tab] = uri.pathSegments;
        await _openWaitingAgent(hostId, ws, tab);
      case 'host':
        if (!own && !await _confirmLink(hostId)) return;
        await openHost(hostId);
      case 'notify' when kDebugMode:
        await _notifications.showForHost(
          hostId: hostId,
          title: uri.queryParameters['title'] ?? appName,
          body: uri.queryParameters['body'] ?? 'Tap to return to your session',
        );
    }
  }

  /// The agent a notification spoke of, where it is already open, else where
  /// agents open.
  Future<void> _openWaitingAgent(String hostId, String ws, String tab) async {
    final distro = wslDistroOf(hostId);
    final host = isLocalHostId(hostId)
        ? (distro == null ? localAgentHost() : wslHost(distro))
        : (await _repository.load()).where((h) => h.id == hostId).firstOrNull;
    if (host == null) {
      final context = _navigator.currentContext;
      if (context != null && context.mounted) {
        showToast(
          context,
          'That host is no longer saved',
          type: TuiToastType.warning,
        );
      }
      return;
    }
    var window = _window;
    for (final open in _windowSet.windows) {
      if (open.sessions.agentTabs.any(
        (t) => t.hostId == hostId && t.agentTabId == tab,
      )) {
        window = open;
        await _windowSet.backend.activate(open.id);
        break;
      }
    }
    await _openAgent(window, host, AgentFocus(workspace: ws, tab: tab));
  }

  /// A link this app made itself: see [_handleLink].
  Future<void> _handleOwnLink(Uri uri) => _handleLink(uri, own: true);

  /// "Connect to `host`?" for a link that came from outside. A host that is
  /// not saved needs no question: [openHost] says it is gone.
  Future<bool> _confirmLink(String hostId) async {
    String? name;
    if (hostId == 'local' || hostId.startsWith('wsl:')) {
      name = hostId == 'local' ? 'this computer' : hostId.substring(4);
    } else {
      for (final host in await _repository.load()) {
        if (host.id == hostId) name = host.displayName;
      }
    }
    if (name == null) return true;
    final context = _navigator.currentContext;
    if (context == null || !context.mounted) return false;
    return showTuiConfirmDialog(
      context,
      title: 'Connect to $name?',
      message: 'A link outside $appName asked to open $name.',
      confirmLabel: 'Connect',
      confirmVariant: TuiButtonVariant.primary,
    );
  }

  /// "Take me back to my session, or start a new one": what a notification
  /// tap wants. [SessionManager.resume] shows a terminal already open on this
  /// host, and only when there is none does a new one connect, in its sheet.
  ///
  /// [newSession] is Duplicate session instead: another shell on the host,
  /// however many it already has. Either way the tab strip, a view of the
  /// session registry, shows the session once it is up: nothing else is
  /// pushed on the navigator.
  ///
  /// [restoredFirst] is a tap on the host's card, or on its row in Logs:
  /// another shell too, unless a tab of the host brought back from an earlier
  /// run has not connected since — see [SessionManager.restoredTab]. Then
  /// that tab is shown and connected in its sheet instead, because after
  /// Android killed the app the user most likely wants the work they had,
  /// and a new tab would leave it beside the new one, unconnected. On a tmux
  /// host that is the session and whatever runs in it, and a session gone
  /// since says so in the sheet and offers a new one in the same tab; on a
  /// plain host the shell died with the app, but the tab still has its files
  /// to bring back, and is one tab rather than two.
  ///
  /// A tap that opens nothing says why. A host no longer saved is the one
  /// case that can: a notification posted for it before it was deleted, or a
  /// link naming it. The other two ways out stay quiet on purpose. No
  /// navigator cannot happen while the app runs — it is mounted in the same
  /// build as this state, before any await here resumes — and there would be
  /// nothing to say it on. A sheet closed before it connected was closed by
  /// the user, who watched it go.
  Future<void> openHost(
    String hostId, {
    bool newSession = false,
    bool restoredFirst = false,
    AppWindow? window,
    bool terminal = false,
  }) async {
    // The window it was asked in, or the one the user is in.
    window ??= _window;
    final sessions = window.sessions;
    final navigator = window.navigator;
    _home.opened(hostId);
    // This machine's own shells are saved nowhere, so the repository has no
    // host to find for them — and none has gone missing either. Otherwise
    // they go as a saved host's do: back to one already open unless another
    // was asked for, and a card's tap connects a tab of theirs brought back
    // from an earlier run before it opens another.
    final local = _localShell(hostId);
    if (local != null) {
      final restored = restoredFirst ? sessions.restoredTab(hostId) : null;
      if (restored != null) {
        await _connectRestored(window, restored);
      } else if (newSession || sessions.resume(hostId) == null) {
        await _openLocal(window, local);
      }
      return;
    }

    final hosts = await _repository.load();
    HostProfile? host;
    for (final candidate in hosts) {
      if (candidate.id == hostId) {
        host = candidate;
        break;
      }
    }
    if (host == null) {
      final context = navigator.currentContext;
      if (context != null && context.mounted) {
        showToast(
          context,
          'That host is no longer saved',
          type: TuiToastType.warning,
        );
      }
      return;
    }

    // Agent mode hosts open their agents, not a shell of their own.
    if (host.agentMode && !terminal) {
      await _openAgent(window, host);
      return;
    }

    var session = newSession ? null : sessions.resume(host.id);
    if (session == null) {
      final context = navigator.currentContext;
      if (context == null || !context.mounted) return;
      final restored = restoredFirst ? sessions.restoredTab(host.id) : null;
      if (restored != null) {
        if (!await _connectRestored(window, restored)) return;
        session = restored;
      } else {
        session = await openInSheet(
          context,
          sessions,
          host,
          secrets: _secrets,
          transport: widget.transport,
        );
      }
      // Closed before it connected: the files wait for the next host opened.
      if (session == null) return;
    }

    // Handed over after the session has just been made the showing tab — so
    // the upload runs on the page the user is looking at.
    session.queueUploads(_pendingShares);
    _pendingShares.clear();
  }

  /// "Add host" in [window]: the editor, and the connect that keeps the host.
  Future<void> _addHost(AppWindow window) async {
    final context = window.navigator.currentContext;
    if (context == null || !context.mounted) return;
    await addHostAndConnect(
      context,
      repository: _repository,
      secrets: _secrets,
      sessions: window.sessions,
      transport: widget.transport,
      open: (hostId) => openHost(hostId, window: window),
    );
  }

  /// The first start's setup is done: Home, and the host editor where a server
  /// is to be added.
  void _setUp(AppWindow window, bool addServer) {
    unawaited(profileNamed.complete());
    if (!addServer) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_addHost(window)),
    );
  }

  /// "Edit host" on a phone's failed connect: [host] as it is saved now, in
  /// its editor, and every open tab of it follows what is saved.
  Future<void> _editSavedHost(BuildContext context, HostProfile host) async {
    final saved = (await _repository.load())
        .where((h) => h.id == host.id)
        .firstOrNull;
    if (!context.mounted) return;
    if (saved == null) {
      showToast(
        context,
        'That host is no longer saved',
        type: TuiToastType.warning,
      );
      return;
    }
    await showHostEditor(
      context,
      HostEditPage(
        repository: _repository,
        secrets: _secrets,
        existing: saved,
        notifyKeys: _notifyKeys,
        onSaved: (edited) {
          for (final window in _windowSet.windows) {
            window.sessions.updateHost(edited);
          }
        },
      ),
    );
  }

  /// The SSH terminal of an Agent mode host, from a phone's agent screen: the
  /// page is left and the tab opens under it.
  Future<void> _openTerminalOf(AppWindow from, HostProfile host) async {
    await _leaveAgentPage(from);
    await openHost(host.id, terminal: true, window: from);
  }

  /// Takes the agent page off the tabs. From a card there is no page, and a
  /// back would be the sidebar's.
  Future<void> _leaveAgentPage(AppWindow window) async {
    final navigator = window.navigator.currentState;
    if (navigator != null && navigator.canPop()) await navigator.maybePop();
  }

  /// "Open in Database tab" on an agent's card, in its window's tabs.
  Future<void> _openDatabaseOf(
    AppWindow from,
    DbConnection db,
    String statement, {
    required bool run,
  }) async {
    final host = (await HostRepository(
      _secrets,
    ).load()).where((h) => h.id == db.hostId).firstOrNull;
    final target = await _tabsWindowOf(from);
    if (target == null) return;
    final filled = openStatement(
      target.sessions,
      db,
      statement,
      hostName: db.hostName(host),
      run: run,
    );
    if (filled) return;
    await Clipboard.setData(ClipboardData(text: statement));
    final context = target.navigator.currentContext;
    if (context != null && context.mounted) {
      showToast(context, 'Statement copied: paste it into the query box');
    }
  }

  /// [from]'s tabs, a phone's agent page taken off them.
  Future<AppWindow?> _tabsWindowOf(AppWindow from) async {
    final context = from.navigator.currentContext;
    if (context == null || !context.mounted) return null;
    await _leaveAgentPage(from);
    return from;
  }

  /// "Open in Git" in an agent's panel: its window's Git mode.
  Future<void> _openGitOf(
    AppWindow from,
    HostProfile host,
    String workspaceId,
    String projectId,
    String? file,
  ) async {
    // Asked from the panel's page over a phone's agent: its Git tab shows it.
    final target = _sidebarOf(from).shell.agentPanelUp
        ? from
        : await _tabsWindowOf(from);
    if (target == null) return;
    final shown = await _sidebarOf(target).shell
        .openGit(host.id, workspaceId, projectId, file);
    final context = target.navigator.currentContext;
    if (!shown && context != null && context.mounted) {
      showToast(
        context,
        'Could not open that project in Git.',
        type: TuiToastType.warning,
      );
    }
  }

  /// The Agent mode page of [host], on [from]'s sessions.
  Widget _agentPage(
    AppWindow from,
    HostProfile host,
    VoidCallback onClose, {
    Widget? Function(PhoneTab pill)? phoneBar,
    ValueNotifier<AgentFocus?>? focus,
    bool active = true,
    void Function(String workspaceId, AgentTab tab)? onShowAgent,
    void Function(String workspaceId, String tabId)? onAgentRemoved,
    AgentSubTabs? subTabs,
    Set<String>? openTabs,
  }) => AgentWindowPage(
    host: host,
    sessions: from.sessions,
    secrets: _secrets,
    transport: _agentTransport(host),
    ensure: widget.agentEnsure,
    onOpenTerminal: () => unawaited(_openTerminalOf(from, host)),
    onOpenTerminalTab: (name) =>
        unawaited(_openPanelTerminal(from, host, name)),
    onLaunch: (workspace, choice) =>
        unawaited(_launchOther(from, host, workspace, choice)),
    onOpenGit: (workspace, project, file) =>
        unawaited(_openGitOf(from, host, workspace, project, file)),
    onOpenDatabase: (db, statement, {required run}) =>
        unawaited(_openDatabaseOf(from, db, statement, run: run)),
    focus: focus ?? _focusOf(host.id),
    active: active,
    onShowAgent: onShowAgent,
    onAgentRemoved: onAgentRemoved,
    subTabs: subTabs,
    openTabs: openTabs,
    // In the card a sub-agent shows in its agent's tab, and a file is a tab
    // of the window's own.
    onOpenSubTab: subTabs == null
        ? null
        : (workspace, tab, chain, title) => from.sessions.openAgent(
            host,
            workspaceId: workspace,
            agentTabId: tab,
            title: title,
            chain: chain,
          ),
    onOpenFile: subTabs == null
        ? null
        : (path, line) =>
              unawaited(_openSidebarFile(from, host, path, line: line)),
    onOpenDiff: subTabs == null
        ? null
        : (diff) => unawaited(_openSidebarDiff(from, host, diff)),
    onClose: onClose,
    phoneBar: phoneBar,
    onOpenPanel: (ask) => _sidebarOf(from).shell.openAgentPanel(ask),
  );

  /// The page all of [host]'s agent tabs in [window] share.
  Widget _agentCard(AppWindow window, HostProfile host) => AgentCard(
    sessions: window.sessions,
    host: host,
    focus: _cardFocusOf(window, host.id),
    builder: (context, active, subs, openTabs, onShow, onRemoved) => _agentPage(
      window,
      host,
      // Closing the page closes the host's tabs; the agents stay on the host.
      () {
        for (final tab in window.sessions.agentTabs) {
          if (tab.hostId == host.id) window.sessions.closeAgent(tab);
        }
      },
      focus: _cardFocusOf(window, host.id),
      active: active,
      onShowAgent: onShow,
      onAgentRemoved: onRemoved,
      subTabs: subs,
      openTabs: openTabs,
    ),
  );

  /// Where the app's agents open: on a phone the agent's screen, else a tab
  /// in the card of the window asked in.
  Future<void> _openAgent(
    AppWindow from,
    HostProfile host, [
    AgentFocus? focus,
  ]) async {
    final context = from.navigator.currentContext;
    if (focus != null && focus.newAgent) {
      await _launchAgent(from, host, project: focus.project);
    } else if (context == null ? !isDesktop : agentPhone(context)) {
      await _openAgentPage(from, host, focus);
    } else if (focus == null) {
      await _openHostAgents(from, host);
    } else {
      _openAgentTab(from, host, focus);
    }
  }

  bool _launching = false;

  /// The launcher over what [window] shows, on [host]. What is picked is
  /// carried out by the host's agent view: a tab in the card on a desktop,
  /// its page on a phone.
  Future<void> _launchAgent(
    AppWindow window,
    HostProfile host, {
    String? project,
  }) async {
    final context = window.navigator.currentContext;
    // Asked again while it is still coming up, it is the one launcher.
    if (_launching || context == null || !context.mounted) return;
    _launching = true;
    final AgentFocus? picked;
    try {
      final shown = window.sessions.activeAgent;
      picked = await launchFromShell(
        context,
        _home,
        host,
        project: project,
        current: shown?.hostId == host.id
            ? (shown!.workspaceId, shown.agentTabId)
            : null,
      );
    } finally {
      _launching = false;
    }
    if (picked == null) return;
    final choice = picked.launch;
    if (choice is LaunchTerminal || choice is LaunchDatabase) {
      await _launchOther(window, host, picked.workspace, choice!);
    } else {
      await _openAgent(window, host, picked);
    }
  }

  /// The strip's +: the launcher on the sidebar's host, where it has one with
  /// a project to launch in.
  bool _plus(AppWindow window) {
    final host = _home.host;
    if (host == null || _home.workspace == null || _home.projects.isEmpty) {
      return false;
    }
    unawaited(_launchAgent(window, host));
    return true;
  }

  /// What the launcher offers besides agents, in [workspace] of [host].
  Future<void> _launchOther(
    AppWindow window,
    HostProfile host,
    String workspace,
    LauncherChoice choice,
  ) async {
    // Asked from a phone's agent page: what is picked shows under it.
    await _leaveAgentPage(window);
    if (choice is LaunchDatabase) {
      return _sidebarOf(window).shell.pickDatabase();
    }
    if (choice is! LaunchTerminal) return;
    await _home.load();
    if (_home.host?.id != host.id) _home.reveal(host.id);
    if (_home.workspace?.id != workspace) _home.pickWorkspace(workspace);
    final project = _home.projects
        .where((p) => p.id == choice.projectId)
        .firstOrNull;
    if (project == null) {
      return _newLooseTerminal(window, host, run: choice.command);
    }
    _home.showProject(project.id);
    final context = window.navigator.currentContext;
    if (context == null || !context.mounted) return;
    // A Windows host's terminals live in its window: show that.
    if (_home.connected && !_home.tmux) {
      await _openAgent(
        window,
        host,
        AgentFocus(workspace: workspace, project: project.id, terminal: 1),
      );
      return;
    }
    final guard = choice.command.isEmpty ? null : TerminalTypeGuard();
    final session = await _home.newProjectTerminal(
      context,
      project,
      run: choice.command,
      guard: guard,
    );
    if (session != null) {
      await _openLooseTerminal(window, host, session, typeGuard: guard);
    }
  }

  /// The panel's "Open as tab": the tmux session [name] is a tab of its own
  /// now, so the sidebar lists it and it opens.
  Future<void> _openPanelTerminal(
    AppWindow from,
    HostProfile host,
    String name,
  ) async {
    unawaited(_home.refreshTerminals(host.id));
    await _leaveAgentPage(from);
    await _openLooseTerminal(from, host, name);
  }

  /// A terminal of no project: a tmux session in the host's home, and a tab
  /// on it, running [run] where one is given.
  Future<void> _newLooseTerminal(
    AppWindow window,
    HostProfile host, {
    String run = '',
  }) async {
    final context = window.navigator.currentContext;
    if (context == null || !context.mounted) return;
    if (!await _home.ensureConnected(context)) return;
    // With no tmux there is the host's plain shell.
    if (!_home.tmux) {
      await _newTerminal(window, host);
      return;
    }
    if (!context.mounted) return;
    final guard = run.isEmpty ? null : TerminalTypeGuard();
    final terminal = await _home.newLooseTerminal(
      context,
      run: run,
      guard: guard,
    );
    if (terminal != null) {
      await _openLooseTerminal(
        window,
        host,
        terminal.session,
        typeGuard: guard,
      );
    }
  }

  /// The tab on [host]'s tmux session [name], opened where there is none.
  Future<void> _openLooseTerminal(
    AppWindow window,
    HostProfile host,
    String name, {
    TerminalTypeGuard? typeGuard,
  }) async {
    final open = window.sessions
        .sessionsFor(host.id)
        .where((s) => s.tmuxName == name)
        .firstOrNull;
    if (open != null) return window.sessions.select(open.id);
    await _newTerminal(window, host, tmuxName: name, typeGuard: typeGuard);
  }

  /// A host's Agent mode as a whole: its workspace in the sidebar and the
  /// agent last used there as a tab. With no workspace, the setup card first.
  Future<void> _openHostAgents(AppWindow window, HostProfile host) async {
    final context = window.navigator.currentContext;
    if (context == null || !context.mounted) return;
    await _home.load();
    if (!context.mounted) return;
    // A host read before with a workspace is only connected.
    if (_home.hadWorkspaces(host.id) &&
        !await _home.connectHost(context, host)) {
      return;
    }
    if (!context.mounted) return;
    await _home.createWorkspaceFor(context, host, onlyIfNone: true);
    // Given up on, or the host did not answer.
    if (!_home.isLive(host.id)) return;
    _home.reveal(host.id);
    _sidebarOf(window).shell.showPlace();
    final ws = _home.workspace;
    if (ws == null) return;
    final recent = await AgentRecent(host.id).load();
    final workspaces = _home.workspaces;
    for (final r in recent) {
      final there = workspaces.where((w) => w.id == r.ws).firstOrNull;
      if (there?.allTabs.any((t) => t.id == r.tab) ?? false) {
        _home.pickWorkspace(r.ws);
        _openAgentTab(window, host, AgentFocus(workspace: r.ws, tab: r.tab));
        return;
      }
    }
    // No project is named where there is no agent: naming one makes one.
    _openAgentTab(
      window,
      host,
      AgentFocus(workspace: ws.id, tab: ws.allTabs.firstOrNull?.id),
    );
  }

  /// Opens or picks the tab [asked] is for, and tells the card.
  void _openAgentTab(AppWindow window, HostProfile host, AgentFocus asked) {
    final sessions = window.sessions;
    final focus = _cardFocusOf(window, host.id);
    OpenAgentTab open(String tab, String title) => sessions.openAgent(
      host,
      workspaceId: asked.workspace,
      agentTabId: tab,
      title: title,
    );
    final mine = [
      for (final t in sessions.agentTabs)
        if (t.hostId == host.id) t,
    ];
    // The launcher's choice: a tab stands in for what it makes or picks, and
    // goes again where that came to nothing, back to what showed before.
    if (asked.launch case final choice?) {
      final standIn = open('', 'New agent');
      focus.value = AgentFocus(
        workspace: asked.workspace,
        launch: choice,
        done: () => sessions.closeAgent(standIn),
      );
      return;
    }
    // A tab that only stands in until the view says which agent it shows.
    OpenAgentTab? standIn;
    if (asked.tab case final tab? when asked.action == null) {
      final shown = sessions.activeAgent;
      final back =
          asked.terminal == null &&
          !asked.newAgent &&
          shown != null &&
          shown.showsSubAgent &&
          shown.hostId == host.id &&
          shown.workspaceId == asked.workspace &&
          shown.agentTabId == tab;
      open(tab, _home.agentOn(host.id, asked.workspace, tab).name ?? 'Agent');
      // The row of the agent whose sub-agent shows is the way back to its
      // conversation: nothing is asked of the view, and nothing started.
      if (back) return;
    } else if (mine.isNotEmpty) {
      if (sessions.activeAgent?.hostId != host.id) {
        sessions.select(null, agent: mine.last);
      }
    } else {
      standIn = open('', 'New agent');
    }
    if (asked.action == null) {
      focus.value = asked;
      return;
    }
    focus.value = AgentFocus(
      workspace: asked.workspace,
      project: asked.project,
      tab: asked.tab,
      action: asked.action,
      imported: asked.imported,
      done: () {
        asked.done?.call();
        // The dialog is gone: back to the tab's own agent.
        final now = sessions.activeAgent;
        if (standIn != null) {
          sessions.closeAgent(standIn);
        } else if (asked.action != AgentMenuAction.forkAgent &&
            now != null &&
            now.hostId == host.id &&
            now.agentTabId.isNotEmpty) {
          focus.value = AgentFocus(
            workspace: now.workspaceId,
            tab: now.agentTabId,
          );
        }
      },
    );
  }

  /// "Open in new window" on an agent with no tab: a window like any other,
  /// with that agent's tab in its card.
  Future<void> _openAgentInNewWindow(HostProfile host, AgentFocus focus) async {
    final window = await _windowSet.openNew();
    if (window != null) _openAgentTab(window, host, focus);
  }

  /// A phone's agent screen, over the tabs.
  Future<void> _openAgentPage(
    AppWindow from,
    HostProfile host, [
    AgentFocus? focus,
  ]) async {
    // Set before the page shows, and seen by one already up. None clears
    // what an earlier visit asked.
    _focusOf(host.id).value = focus;
    // A page of this host is up already: the pages
    // over it close, unless one holds on. A dialog or sheet stays, which
    // closing would answer (the connect sheet as giving up).
    final up = _agentRoutes[host.id];
    if (up != null && up.isActive) {
      up.navigator?.popUntil(
        (r) =>
            r == up ||
            r is PopupRoute ||
            r.popDisposition == RoutePopDisposition.doNotPop,
      );
      return;
    }
    final context = from.navigator.currentContext;
    if (context == null || !context.mounted) return;
    late final MaterialPageRoute<void> route;
    // Closes this page, whatever is over it.
    void leave() {
      if (route.isActive) route.navigator?.removeRoute(route);
    }

    route = MaterialPageRoute(
      builder: (page) => _agentPage(
        from,
        host,
        () => Navigator.of(page).maybePop(),
        // On a phone, the tabs' own bar under the screen.
        phoneBar: (pill) {
          final sidebar = _sidebarOf(from);
          return sidebar.tabs.phoneBar(
            pill,
            leave: leave,
            onBack: () {
              leave();
              sidebar.shell.showModes();
            },
          );
        },
      ),
    );
    _agentRoutes[host.id] = route;
    await Navigator.of(context).push<void>(route);
  }

  /// The Agent page last pushed for each host.
  final _agentRoutes = <String, Route<void>>{};

  /// Resume session… on this machine's own shell or a WSL distro's: the tmux
  /// sessions already running there, in the connect sheet, one joined in a
  /// tab of its own — no session of the app's is made first.
  Future<void> resumeLocal(String hostId, {AppWindow? window}) async {
    window ??= _window;
    final shell = _localShell(hostId);
    final context = window.navigator.currentContext;
    if (shell == null || context == null || !context.mounted) return;
    _home.opened(hostId);
    await openInSheet(
      context,
      window.sessions,
      shell.host,
      secrets: _secrets,
      transport: shell.transport,
      pickTmux: true,
    );
  }

  /// Shows [restored], a tab brought back from an earlier run, and connects
  /// it in its sheet. False when the sheet was closed before it connected.
  /// A file picked in the sidebar's Files mode: its own tab, and no shell's.
  Future<void> _openSidebarFile(
    AppWindow window,
    HostProfile host,
    String path, {
    int? line,
    String? highlight,
  }) async {
    final session = await _sidebarSession(window, host);
    if (session == null) return;
    window.sessions.openFile(
      session.id,
      path,
      line: line,
      highlight: highlight,
    );
    // Still at its sign-in: that shows, and the file once it is through.
    if (session.connecting && session.webTabs.isNotEmpty) {
      window.sessions.openWeb(session.id, session.webTabs.last.url);
    }
  }

  /// A change or a commit picked in the sidebar's Git mode, likewise.
  Future<void> _openSidebarDiff(
    AppWindow window,
    HostProfile host,
    GitDiff diff,
  ) async {
    final session = await _sidebarSession(window, host);
    if (session != null) window.sessions.openDiff(session.id, diff);
  }

  /// The connections [_sidebarSession] is still making, by window and host.
  final _sidebarConnecting = <(AppWindow, String), Future<LiveSession?>>{};

  /// A connection to [host] for what the sidebar opens: a tab's that is up,
  /// else one brought back from an earlier run, else one for the files alone,
  /// which has no terminal tab. Null when none came up.
  ///
  /// Asked again before it is up, as by a double-click whose second press
  /// lands on "Open full", the same one answers: two would give the file two
  /// tabs.
  Future<LiveSession?> _sidebarSession(AppWindow window, HostProfile host) {
    final key = (window, host.id);
    // A block body: the future removed is the one this would then wait on.
    return _sidebarConnecting[key] ??= _connectSidebar(window, host)
        .whenComplete(() {
          _sidebarConnecting.remove(key);
        });
  }

  Future<LiveSession?> _connectSidebar(
    AppWindow window,
    HostProfile host,
  ) async {
    final sessions = window.sessions;
    var session = sessions
        .sessionsFor(host.id)
        .where((s) => s.isConnected)
        .lastOrNull;
    if (session == null) {
      final restored = sessions.restoredTab(host.id);
      if (restored != null) {
        if (!await _connectRestored(window, restored)) return null;
        session = restored;
      } else if (_localShell(host.id) case final shell?) {
        session = await _openLocal(window, shell);
      } else {
        final context = window.navigator.currentContext;
        if (context == null || !context.mounted) return null;
        // One whose connection dropped, or has yet to be made, is made again.
        final idle = sessions
            .sessionsFor(host.id)
            .where((s) => s.filesOnly)
            .lastOrNull;
        if (idle != null) {
          idle.takeAutoConnect();
          final up =
              idle.connecting ||
              await connectInSheet(
                context,
                idle,
                secrets: _secrets,
                inTab: (url) => sessions.openWeb(idle.id, url),
              );
          return up ? idle : null;
        }
        session = await openInSheet(
          context,
          sessions,
          host,
          secrets: _secrets,
          transport: widget.transport,
          filesOnly: true,
        );
      }
      if (session == null) return null;
    }
    return session;
  }

  Future<LiveSession?> _newTerminal(
    AppWindow window,
    HostProfile host, {
    String? tmuxName,
    TerminalTypeGuard? typeGuard,
  }) async {
    if (_localShell(host.id) case final shell?) {
      return _openLocal(
        window,
        shell,
        tmuxName: tmuxName,
        typeGuard: typeGuard,
      );
    }
    final context = window.navigator.currentContext;
    if (context == null || !context.mounted) return null;
    return openInSheet(
      context,
      window.sessions,
      host,
      secrets: _secrets,
      transport: widget.transport,
      tmuxName: tmuxName,
      typeGuard: typeGuard,
    );
  }

  /// Files' Open in terminal: a new shell, which starts by going there.
  Future<LiveSession?> _openSidebarTerminal(
    AppWindow window,
    HostProfile host,
    String folder,
  ) async {
    final input = duplicateInput(cwd: folder);
    if (input == null) {
      _refusePath(window);
      return null;
    }
    final session = await _newTerminal(window, host);
    // Held until the shell is up, where it is still at a sign-in.
    session?.sendRaw(input);
    return session;
  }

  /// The sidebar Git's Open in terminal: [tab], the shell it opened before,
  /// taken to [folder] as the Git panel does it (nothing typed while a program
  /// holds the shell), else a new one. The tab's id.
  Future<int?> _openGitTerminal(
    AppWindow window,
    HostProfile host,
    String folder,
    int? tab,
  ) async {
    final open = window.sessions
        .sessionsFor(host.id)
        .where((s) => s.id == tab && s.isConnected)
        .firstOrNull;
    if (open == null) {
      return (await _openSidebarTerminal(window, host, folder))?.id;
    }
    window.sessions.select(open.id);
    final why = await open.changeDirectory(folder);
    final context = window.navigator.currentContext;
    if (why != null && context != null && context.mounted) {
      showToast(context, why, type: TuiToastType.warning);
    }
    return open.id;
  }

  /// Files' Type path: at the prompt of the shell showing, else of the
  /// host's newest, else of a new one.
  Future<void> _typeSidebarPath(
    AppWindow window,
    HostProfile host,
    String path,
  ) async {
    if (LiveSession.hasControl(path)) return _refusePath(window);
    final session =
        followedShell(window.sessions, host) ??
        await _newTerminal(window, host);
    if (session == null) return;
    window.sessions.select(session.id);
    session.sendRaw('${LiveSession.shellQuote(path)} ');
  }

  /// Files' Save root: into the saved host, and to every window's sessions on
  /// it, so their next reconnect starts there.
  Future<void> _saveSidebarRoot(HostProfile host, String root) async {
    final updated = await _repository.saveFileRoot(host.id, root);
    for (final window in _windowSet.windows) {
      window.sessions.updateHost(updated);
    }
  }

  void _refusePath(AppWindow window) {
    final context = window.navigator.currentContext;
    if (context == null || !context.mounted) return;
    showToast(context, LiveSession.controlRefusal, type: TuiToastType.warning);
  }

  /// Rendered in a web tab, or in the machine's own browser where there is
  /// no web view.
  Future<void> _openSidebarHtml(
    AppWindow window,
    HostProfile host,
    String path,
  ) async {
    final session = await _sidebarSession(window, host);
    if (session == null) return;
    if (hasWebView) return window.sessions.openHtml(session.id, path);
    final context = window.navigator.currentContext;
    if (context != null && context.mounted) {
      // Served while its notice is up.
      await openHtmlOutside(context, session.fileBrowser, path);
    }
    // A connection made only to serve it has no tab to be closed by.
    window.sessions.closeIfTabless(session.id);
  }

  /// Every open file of [host] at [path] or under it, in every window.
  Iterable<(SessionManager, LiveSession, String)> _openUnder(
    HostProfile host,
    String path,
  ) => [
    for (final window in _windowSet.windows)
      for (final session in window.sessions.sessionsFor(host.id))
        for (final file in session.openFiles)
          if (file == path || file.startsWith('$path/'))
            (window.sessions, session, file),
  ];

  /// What is said for tabs left as they were because closing them would
  /// have lost what was typed in them.
  void _keptUnsaved(AppWindow window, List<String> kept) {
    final context = window.navigator.currentContext;
    if (kept.isEmpty || context == null || !context.mounted) return;
    showToast(
      context,
      'Left open with unsaved edits: ${kept.join(', ')}',
      type: TuiToastType.warning,
    );
  }

  /// Gone from the host: the tabs showing it close, those with unsaved edits
  /// aside, whose text is all that is left of the file.
  void _sidebarRemoved(AppWindow from, HostProfile host, String path) {
    final kept = <String>[];
    for (final (sessions, session, file) in _openUnder(host, path)) {
      if (hasUnsavedEdits('${host.id}:$file')) {
        kept.add(RemotePath.basename(file));
      } else {
        sessions.closeFile(session.id, file);
      }
    }
    _keptUnsaved(from, kept);
    for (final window in _windowSet.windows) {
      for (final session in window.sessions.sessionsFor(host.id)) {
        for (final tab in session.webTabs) {
          final html = tab.htmlPath;
          if (html != null && (html == path || html.startsWith('$path/'))) {
            window.sessions.closeWeb(session.id, tab);
          }
        }
      }
    }
  }

  /// Renamed on the host: the tabs showing it follow, those with unsaved
  /// edits aside, which keep the name they were read under.
  void _sidebarRenamed(
    AppWindow window,
    HostProfile host,
    String from,
    String to,
  ) {
    final kept = <String>[];
    for (final (sessions, session, file) in _openUnder(host, from)) {
      if (hasUnsavedEdits('${host.id}:$file')) {
        kept.add(RemotePath.basename(file));
      } else {
        sessions.renameFile(
          session.id,
          file,
          '$to${file.substring(from.length)}',
        );
      }
    }
    _keptUnsaved(window, kept);
  }

  Future<bool> _connectRestored(AppWindow window, LiveSession restored) async {
    final context = window.navigator.currentContext;
    if (context == null || !context.mounted) return false;
    // Taken, so its tab showing opens no sheet of its own over this one.
    restored.takeAutoConnect();
    window.sessions.select(restored.id);
    // One still connecting is at its sign-in, in the web tab beside it:
    // shown, and left to finish.
    return restored.connecting ||
        await connectInSheet(
          context,
          restored,
          secrets: _secrets,
          inTab: (url) => window.sessions.openWeb(restored.id, url),
        );
  }

  /// A shell on this machine: the login shell, PowerShell or a WSL distro's
  /// — see [LocalTransport] and [_localShell].
  ///
  /// No connect sheet: there is no address to reach, no host key to rule on
  /// and no sign-in to finish, so the tab opens straight away and whatever the
  /// shell has to say about itself it says in the terminal. A tap when one is
  /// already open adds another, as a tap on a host's card does.
  Future<LiveSession> _openLocal(
    AppWindow window,
    LocalShell shell, {
    String? tmuxName,
    TerminalTypeGuard? typeGuard,
  }) async {
    // A tmux session named is joined whatever the tmux setting says.
    final forced = tmuxName != null && !shell.host.useTmux;
    final session = window.sessions.create(
      forced ? shell.host.copyWith(useTmux: true) : shell.host,
      transport: shell.transport,
      tmuxName: tmuxName,
      typeGuard: typeGuard,
    )..tmuxForced = forced;
    window.sessions.add(session);
    await session.connect(secrets: _secrets);
    // tmux asked for and not had, which the page says: see [_localShell].
    if (session.host.useTmux && session.isConnected && session.tmux == null) {
      _noTmux.add(session.host.id);
    }
    return session;
  }

  /// Files and texts shared into the app before there was anywhere to put
  /// them: see [LiveSession.queueUploads].
  final List<Object> _pendingShares = [];

  /// "Share with Jeansh" from another app.
  ///
  /// Same two arrival paths as a link: a cold start leaves the files waiting on
  /// the Android side until we ask, a warm one pushes them at us.
  Future<void> _listenForShares() async {
    // Android alone answers this channel — MainActivity is what takes the
    // files and copies them somewhere SFTP can read. Asking anywhere else
    // throws MissingPluginException as the app starts, which is what the Mac
    // did; the guard is the same one `clipboardImage` and `saveAs` use.
    if (defaultTargetPlatform != TargetPlatform.android) return;
    _shareChannel.setMethodCallHandler((call) async {
      if (call.method == 'shared') _handleShared(call.arguments);
    });
    _handleShared(
      await _shareChannel.invokeMethod<List<dynamic>>('takeShared'),
    );
  }

  void _handleShared(Object? payload) {
    if (payload is! List) return;
    _pendingShares.addAll(
      payload.cast<Map<dynamic, dynamic>>().map(
        (share) =>
            share['text'] as String? ??
            (path: share['path'] as String, name: share['name'] as String),
      ),
    );
    if (_pendingShares.isEmpty) return;

    final active = _sessions.active;
    // A chat showing takes the share into its box, and nothing is sent.
    if (active != null && _sessions.activeKind == TabKind.chat) {
      active.queueChatShares(_pendingShares);
      _pendingShares.clear();
      // A phone's mode screen may be over it: asked for again, it comes over.
      _sessions.select(active.id, kind: TabKind.chat);
      return;
    }

    // Straight to the session the user was last in. With no session there is
    // nowhere to upload to yet, so the files wait for the next host they open.
    // A terminal, whatever the host: that is where the files' paths are typed,
    // and an Agent mode host's window takes none.
    if (active != null) {
      unawaited(openHost(active.host.id, terminal: true));
      return;
    }
    final context = _navigator.currentContext;
    if (context == null) return;
    // Three seconds rather than a remark's one: it is said as the app comes
    // back from the one the files were shared from.
    final files = _pendingShares.whereType<SharedFile>().length;
    showToast(
      context,
      files == 0
          ? 'Open a host to paste the shared text'
          : 'Open a host to upload $files shared file(s)',
      duration: const Duration(seconds: 3),
    );
  }

  @override
  void dispose() {
    _agentDrafts.clear();
    _updateTimer?.cancel();
    agentNotices.gateway = null;
    lastFault.removeListener(_offerToReport);
    secretNotice.removeListener(_saySecretNotice);
    localTmux.removeListener(_askTmuxAgain);
    FocusManager.instance.removeEarlyKeyEventHandler(_lockGuard);
    FocusManager.instance.removeEarlyKeyEventHandler(_onSettingsKey);
    FocusManager.instance.removeEarlyKeyEventHandler(_onNewWindowKey);
    FocusManager.instance.removeEarlyKeyEventHandler(_onCloseKey);
    FocusManager.instance.removeEarlyKeyEventHandler(_onSidebarKey);
    FocusManager.instance.removeEarlyKeyEventHandler(_onQuitKey);
    if (perfBuild) {
      FocusManager.instance.removeEarlyKeyEventHandler(_onPerfKey);
      _profiling?.dispose();
      _perf?.dispose();
    }
    mayRestart = null;
    WidgetsBinding.instance.removeObserver(this);
    FocusManager.instance.removeEarlyKeyEventHandler(_zoomKeys.handle);
    unawaited(_linkSubscription?.cancel());
    WidgetsBinding.instance.removeObserver(_resume);
    _keepAlive.detach();
    unawaited(_keepAlive.shutdown());
    // Not closeAll: that would end every tmux session, and save no tabs to
    // come back to.
    for (final window in _windowSet.windows) {
      unawaited(window.sessions.shutdown());
    }
    _windowSet.dispose();
    _home.dispose();
    for (final focus in [..._agentFocus.values, ..._cardFocus.values]) {
      focus.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _windowSet,
      builder: (context, _) {
        final windows = _windowSet.windows;
        if (!_windowSet.multi) return _windowApp(windows.first);
        // One view a window, each with an app of its own: they share what
        // the process holds once. A window whose view the engine has not
        // announced yet waits for it.
        final dispatcher = WidgetsBinding.instance.platformDispatcher;
        FlutterView? viewOf(int id) =>
            (widget.viewOf ?? (id) => dispatcher.view(id: id))(id);
        return ViewCollection(
          views: [
            for (final window in windows)
              if (window.viewId != null && viewOf(window.viewId!) != null)
                // No key of its own: a View is keyed by its FlutterView, which
                // Flutter relies on, so a window moved into another view, as
                // the first window's is when another closes, is a new window
                // in that view and not a View given another view to draw in.
                View(
                  view: viewOf(window.viewId!)!,
                  child: KeyedSubtree(
                    key: ObjectKey(window),
                    child: _windowApp(window),
                  ),
                ),
          ],
        );
      },
    );
  }

  Widget _withPerf(Widget child) {
    final perf = _perf;
    return perfBuild && perf != null
        ? PerfLayer(
            monitor: perf,
            onSave: _profiling?.saveLastMinute,
            child: child,
          )
        : child;
  }

  /// One window's app: its navigator, its tabs.
  Widget _windowApp(AppWindow window) {
    // Toasts (see `showToast`), stacked the way `toastConfig` says.
    return ListenableBuilder(
      listenable: Listenable.merge([
        appTheme,
        terminalSettings,
        uiTextSize,
        uiFont,
      ]),
      builder: (context, _) {
        final look = appTheme.value;
        // Wren's own look, whatever terminal theme is picked: see `jeanshTheme`.
        ThemeData themeOf(Brightness brightness) =>
            jeanshTheme(termulPaletteOf(null, brightness));

        final app = MaterialApp(
          title: appName,
          debugShowCheckedModeBanner: false,
          scrollBehavior: const ZoomScrollBehavior(),
          navigatorKey: window.navigator,
          navigatorObservers: [LogRoutes()],
          themeMode: look.mode,
          theme: themeOf(Brightness.light),
          darkTheme: themeOf(Brightness.dark),
          // Under the status bar is the tab strip, with no app bar to set
          // the bar's icons, so they follow the theme from here: the
          // system's white ones would vanish on a light theme.
          //
          // Every text in the app at the UI size Settings picked, on top of
          // the system's own: a tab's content takes it back out, see
          // ContentText.
          builder: (context, child) => AgentDraftScope(
            store: _agentDrafts,
            child: WindowKey(
              isKey: _windowSet.focused == window,
              turns: _windowSet,
              isKeyNow: () => _windowSet.focused == window,
              child: UiZoomWheel(
                onZoom: _zoom,
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    textScaler: UiTextScaler(
                      MediaQuery.textScalerOf(context),
                      uiTextSize.value,
                    ),
                  ),
                  child: AnnotatedRegion<SystemUiOverlayStyle>(
                    value: SystemUiOverlayStyle(
                      statusBarIconBrightness:
                          Theme.of(context).brightness == Brightness.dark
                          ? Brightness.light
                          : Brightness.dark,
                    ),
                    // On a desktop, every page and toast clear of the window's
                    // buttons; the profile card, before the tabs, covers them
                    // too.
                    child: TitleBarSpace(
                      navigator: window.navigator,
                      covered: () =>
                          _firstRun ||
                          (window.navigator.currentState?.canPop() ?? false),
                      // Toasts over every page, taking only the touches that land
                      // on one.
                      // Under the app lock: locked, nothing of the app, a toast
                      // included, shows.
                      child: AppLockGate(
                        lock: appLock,
                        child: _withPerf(
                          ToastLayer(
                            child: TerminalColoursScope(child: child!),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // The setup before Home, on a fresh install alone: see
          // ProfileNamed.
          home: ListenableBuilder(
            listenable: profileNamed,
            builder: (context, _) => !profileNamed.value
                ? SetupWizard(onDone: (addServer) => _setUp(window, addServer))
                : _withSidebar(
                    window,
                    TabsShell(
                      controller: _sidebarOf(window).tabs,
                      repository: _repository,
                      secrets: _secrets,
                      sessions: window.sessions,
                      agents: _home,
                      agentCard: (host) => _agentCard(window, host),
                      onForkAgent: (tab) => _openAgentTab(
                        window,
                        tab.host,
                        AgentFocus(
                          workspace: tab.workspaceId,
                          tab: tab.agentTabId,
                          action: AgentMenuAction.forkAgent,
                          done: () => unawaited(_home.refresh()),
                          imported: (wsId, tabId) =>
                              unawaited(_home.showImported(tab.hostId, wsId, tabId)),
                        ),
                      ),
                      onCloseWindow: () => _windowSet.closeWindow(window),
                      onPlus: () => _plus(window),
                      groups: window.groups,
                      // Only where the runner can open a second window.
                      onMove: _windowSet.multi
                          ? (move, to) async {
                              await _windowSet.moveTabs(
                                window,
                                move,
                                to: to?.window,
                              );
                            }
                          : null,
                      moveTargets: () => _moveTargets(window),
                      onOpenHost: (hostId) => openHost(
                        hostId,
                        newSession: true,
                        restoredFirst: true,
                        window: window,
                      ),
                      onAddHost: () => _addHost(window),
                      onOpenHostTerminal: (hostId) => openHost(
                        hostId,
                        terminal: true,
                        restoredFirst: true,
                        window: window,
                      ),
                      onDuplicate: (hostId) {
                        appLog.add('action tab duplicate');
                        return openHost(
                          hostId,
                          newSession: true,
                          window: window,
                        );
                      },
                      onDuplicateTab: (source) {
                        final context = window.navigator.currentContext;
                        if (context == null || !context.mounted) {
                          return Future.value();
                        }
                        appLog.add('action tab duplicate');
                        return duplicateWithProgram(
                          context: context,
                          source: source,
                          open: () async {
                            final before = {
                              for (final s in window.sessions.sessions) s.id,
                            };
                            await openHost(
                              source.host.id,
                              newSession: true,
                              window: window,
                            );
                            return window.sessions.sessions
                                .where((s) => !before.contains(s.id))
                                .firstOrNull;
                          },
                        );
                      },
                      // Home draws the Local card on a desktop alone.
                      onOpenLocal: () => openHost(
                        localHostId,
                        newSession: true,
                        restoredFirst: true,
                        window: window,
                      ),
                      onOpenLocalAgent: () =>
                          _openAgent(window, localAgentHost()),
                      onResumeLocal: () =>
                          resumeLocal(localHostId, window: window),
                      onResumeWsl: Platform.isWindows
                          ? (distro) =>
                                resumeLocal(wslHost(distro).id, window: window)
                          : null,
                      onOpenWsl: Platform.isWindows
                          ? (distro) => openHost(
                              wslHost(distro).id,
                              newSession: true,
                              restoredFirst: true,
                              window: window,
                            )
                          : null,
                    ),
                  ),
          ),
        );
        return SetupActions(
          addServer: () => unawaited(_addHost(window)),
          child: app,
        );
      },
    );
  }
}

/// This machine's own shells, saved nowhere: the host a tab of [hostId] runs
/// on and what it connects through, or null for a saved host's id. What a
/// Local or WSL card opens, and what a tab of one saved by an earlier run
/// comes back on.
///
/// In tmux as [tmux] says — see [localTmux] — where there is a tmux to run:
/// never PowerShell, and not where [tmuxMissing]. The binary given goes to
/// this machine's own shell alone, a distro finding its own. No pane record:
/// one is read through a file browser, which these shells have none of.
///
/// Where this build can have no such shell — a tab of one brought back on a
/// phone, or a WSL one off Windows — it still comes back, and its connect
/// says why it cannot open.
@visibleForTesting
LocalShell? localShellFor(
  String hostId, {
  required ({bool on, String path}) tmux,
  bool tmuxMissing = false,
}) {
  final distro = wslDistroOf(hostId);
  if (!isLocalHostId(hostId)) return null;
  final windows = defaultTargetPlatform == TargetPlatform.windows;
  final refused = !isDesktop
      ? 'A shell on this machine needs a desktop build of $appName.'
      : distro != null && !windows
      ? 'A WSL shell needs the Windows build of $appName.'
      : null;
  final binary = distro == null && tmux.path.isNotEmpty ? tmux.path : null;
  return (
    host: (distro == null ? localHost() : wslHost(distro)).copyWith(
      useTmux: tmux.on && (distro != null || !windows) && !tmuxMissing,
      recordPanes: false,
    ),
    transport: (_, _) => refused != null
        ? RefusedTransport(refused)
        : LocalTransport(wslDistro: distro, tmux: binary),
  );
}
