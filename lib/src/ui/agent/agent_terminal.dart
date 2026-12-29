// ignore_for_file: sort_child_properties_last

import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:xterm2/xterm.dart';

import '../../agent/agent_focus.dart';
import '../../agent/agent_layout.dart';
import '../../agent/agent_processes.dart';
import '../../agent/agent_program.dart' show windowsShellCommand;
import '../../agent/agent_terminals.dart';
import '../../agent/workspace.dart';
import '../../session/clipboard_terminal.dart';
import '../../session/tmux.dart' show TmuxSession;
import '../../session/tmux_stuck.dart';
import '../../session/terminal_session.dart'
    show CommandChannel, resizeTerminalChannel;
import '../../platform.dart';
import '../ctrl_click.dart' show LinkCandidate;
import '../../terminal_prefs.dart';
import '../settings_page.dart' show terminalSettings;
import '../terminal_page.dart' show openUrl;
import '../terminal_pane_host.dart';
import '../pane_ops.dart' show closeTmuxPane, runPaneCommand;
import '../right_click.dart' show TabActions, disabledAction;
import '../tmux_panes.dart' show TmuxPaneLayout;
import '../text_size.dart' show ContentText;
import '../tui.dart';
import 'agent_dialogs.dart';
import 'process_view.dart';
import 'schedules_view.dart';

/// How long the terminal waits after its view's size last changed before it
/// tells the pty (a test makes it short).
@visibleForTesting
Duration agentTerminalResizeDelay = const Duration(milliseconds: 120);

/// Opens a command on the host with no pty: what tmux's control mode runs on.
typedef OpenCommand = Future<CommandChannel> Function(String command);

typedef OpenPty = Future<CommandChannel> Function(
  String command,
  int columns,
  int rows,
);

/// One real terminal: tmux session [name] on the host, made in [folder] or
/// joined where it exists, so every device lands in the same shell. It opens
/// its pty when it is first laid out, at that size, and closing it only hangs
/// this client up: the session and what runs in it stay.
/// Text to type into a project's terminal for the person, never followed by
/// Enter: they read it and press it. The sign-in card uses it, so that a
/// password is typed in the terminal and never seen by the app.
class AgentTerminalInput {
  const AgentTerminalInput({
    required this.wsId,
    required this.projectId,
    required this.text,
  });
  final String wsId;
  final String projectId;
  final String text;
}

/// The one request waiting to be typed; the terminal on show for that project
/// takes it and clears it.
final agentTerminalInput = ValueNotifier<AgentTerminalInput?>(null);

class AgentTerminalView extends StatefulWidget {
  const AgentTerminalView({
    super.key,
    required this.name,
    required this.folder,
    required this.open,
    this.typeInto,
    this.accepts,
    this.shell = '',
    this.shown = true,
    this.hostId = 'agent',
    this.hostName = 'the host',
    this.upload,
    this.openWeb,
    this.openPath,
    this.openCommand,
    this.onClose,
    this.run,
    this.onWithoutTmux,
  });

  /// Runs a command on the host: how a server that is stuck is looked at.
  final TerminalRun? run;

  /// Makes this terminal a plain shell; offered where tmux would not serve it.
  final VoidCallback? onWithoutTmux;

  /// Where tmux runs in control mode, as a normal tab's does: Jeansh draws
  /// the session's panes itself, so tmux's own status bar never shows. Null
  /// attaches plain tmux inside a pty ([open]) instead.
  final OpenCommand? openCommand;

  /// Closes this terminal (the dock's own close, which asks first); what a
  /// pane's menu calls Close tab.
  final VoidCallback? onClose;

  /// This terminal is the one on screen: only that one is typed into, and
  /// only that one takes the typing from the window coming back to the front.
  final bool shown;

  /// The host it runs on, for what a program on it asks to do (copy to this
  /// device's clipboard) and for the Transfers tab.
  final String hostId;
  final String hostName;

  /// Sends a file to the host, for a pasted picture, a dropped file or the
  /// key bar's upload; null where the host takes none.
  final HostUpload? upload;

  /// Opens a web address; a web tab or the browser by default.
  final FutureOr<void> Function(Uri url)? openWeb;

  /// Opens a path named in the terminal's output, from a Ctrl+tap or the
  /// menu; null opens none.
  final Future<void> Function(LinkCandidate link, {List<String> longer})?
  openPath;

  final String name;
  final String folder;
  final OpenPty open;

  /// Where text to type arrives, given only to the terminal on show, and the
  /// test of whether a request is for this one's project.
  final ValueNotifier<AgentTerminalInput?>? typeInto;
  final bool Function(AgentTerminalInput input)? accepts;

  /// A shell of its own instead of a tmux session: see [TerminalTab.shell].
  final String shell;

  @override
  State<AgentTerminalView> createState() => AgentTerminalViewState();
}

class AgentTerminalViewState extends State<AgentTerminalView> {
  /// Splits the focused pane in two, as a tab's menu does; says so in a toast
  /// when tmux will not. Nothing where this terminal is not tmux's own.
  Future<void> split({required bool sideBySide}) async {
    final tmux = _tmux;
    if (tmux == null) return;
    await runPaneCommand(context, () => tmux.split(sideBySide: sideBySide));
  }

  /// Closes the focused pane, asking first when something runs in it; the
  /// last pane is the terminal, which the dock closes.
  Future<void> closePane() async {
    final tmux = _tmux;
    final pane = tmux?.focused;
    if (tmux == null || pane == null || tmux.panes.length < 2) return;
    await closeTmuxPane(context, tmux, pane);
  }

  /// Whether this terminal has panes to split: tmux's own control mode.
  bool get canSplit => _control;

  /// Whether this terminal is tmux's own control mode, panes and all, rather
  /// than a pty with plain tmux in it.
  bool get _control => widget.openCommand != null && widget.shell.isEmpty;

  TmuxSession? _tmux;

  /// Where the typing can go: the pty is open, or tmux has attached.
  bool get _ready => _control ? _tmux != null : _channel != null;

  Terminal get _pasteTarget =>
      (_control ? _tmux?.focused?.terminal : null) ??
      (_terminal ??= ClipboardTerminal(maxLines: terminalScrollback.value));

  Terminal? _terminal;
  CommandChannel? _channel;
  StreamSubscription<Uint8List>? _sub;
  String? _error;
  bool _opening = false;
  String _queued = '';

  /// Everything around the terminal it shares with the main terminal page:
  /// selection, menu, paste, drop, links, the key bar and the magic key. A
  /// text field — the agent's composer — shares the screen, so the terminal
  /// never takes the typing from it.
  late final TerminalPaneController _panes = TerminalPaneController(
    owner: this,
    hostId: widget.hostId,
    hostName: widget.hostName,
    sendRaw: _write,
    pasteTerminal: () => _pasteTarget,
    openWeb: (url) => widget.openWeb?.call(url) ?? openUrl(context, url),
    upload: widget.upload,
    openPath: widget.openPath,
    onChanged: () => setState(() {}),
    grabsFocus: false,
    viaTmux: () => _control,
    tabActions: () => TabActions(
      splitSideBySide: _control
          ? () => unawaited(split(sideBySide: true))
          : null,
      splitStacked: _control ? () => unawaited(split(sideBySide: false)) : null,
      closePane: (_tmux?.panes.length ?? 0) > 1
          ? () => unawaited(closePane())
          : null,
      close: widget.onClose ?? disabledAction,
    ),
  );

  /// Raw bytes to the pty, as typed; nothing while it is not open.
  void _write(String data) {
    if (_control) {
      _tmux?.send(data);
      return;
    }
    _channel?.write(Uint8List.fromList(utf8.encode(data)));
  }

  /// The sign-in card's text and what was typed before the pty opened go in
  /// as they are: a key-bar modifier armed meanwhile is not theirs.
  bool _typingFor = false;

  void _typeAsIs(String text) {
    _typingFor = true;
    try {
      (_control ? _tmux?.focused?.terminal : _terminal)?.textInput(text);
    } finally {
      _typingFor = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _panes.init();
    widget.typeInto?.addListener(_typeWanted);
    WidgetsBinding.instance.addPostFrameCallback((_) => _typeWanted());
    // Not after a frame: an app at rest draws none, and this must not wait
    // for one.
    if (_control) scheduleMicrotask(_connectControl);
  }

  @override
  void didUpdateWidget(AgentTerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.typeInto != widget.typeInto) {
      oldWidget.typeInto?.removeListener(_typeWanted);
      widget.typeInto?.addListener(_typeWanted);
      _typeWanted();
    }
  }

  /// Takes the text waiting to be typed, if it is for this terminal: now when
  /// the pty is open, else as soon as it is.
  void _typeWanted() {
    final input = widget.typeInto?.value;
    if (input == null || !(widget.accepts?.call(input) ?? true)) return;
    widget.typeInto!.value = null;
    if (_ready) {
      _typeAsIs(input.text);
    } else {
      _queued += input.text;
    }
  }

  (int, int)? _wanted;
  (int, int)? _sent;
  Timer? _resizeTimer;

  void _sendSize() {
    final want = _wanted, channel = _channel;
    if (want == null || channel == null || want == _sent) return;
    _sent = want;
    resizeTerminalChannel(channel, want.$1, want.$2);
  }

  @override
  void dispose() {
    _resizeTimer?.cancel();
    widget.typeInto?.removeListener(_typeWanted);
    _panes.dispose();
    _tmux?.dispose();
    unawaited(_sub?.cancel());
    _channel?.close();
    super.dispose();
  }

  /// Attaches in control mode, as a tab does, and waits for tmux to say it is
  /// there; typing waits for that. A server that is ending is looked at, and
  /// the attach tried once more where it was cleared.
  Future<void> _connectControl() async {
    if (_opening || _tmux != null || !mounted) return;
    _opening = true;
    try {
      var (tmux, problem) = await _attach();
      final run = widget.run;
      if (tmux == null && mounted && tmuxServerEnding(problem)) {
        if (run != null && await clearStuckTmux(run) && mounted) {
          (tmux, problem) = await _attach();
        }
        if (tmux == null && tmuxServerEnding(problem)) problem = tmuxStuck;
      }
      if (!mounted) {
        tmux?.dispose();
        return;
      }
      if (tmux == null) {
        setState(() => _error = problem);
        return;
      }
      setState(() => _tmux = tmux);
      if (_queued.isNotEmpty) {
        final text = _queued;
        _queued = '';
        _typeAsIs(text);
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      _opening = false;
    }
  }

  /// The session, attached, or why it was not.
  Future<(TmuxSession?, String?)> _attach() async {
    final tmux = TmuxSession(
      name: widget.name,
      channel: await widget.openCommand!(
        TmuxSession.agentCommand(widget.name, widget.folder),
      ),
      newTerminal: () => ClipboardTerminal(maxLines: terminalScrollback.value),
      transform: (data) => _typingFor ? data : _panes.outgoing(data),
      onChanged: () {
        if (mounted) setState(() {});
      },
      onEnded: () {
        if (mounted) setState(() => _error = 'The terminal ended.');
      },
      record: null,
    );
    final attached = await tmux.attached.timeout(
      const Duration(seconds: 20),
      onTimeout: () => false,
    );
    if (attached) return (tmux, null);
    final problem = tmux.problem ?? 'tmux did not answer.';
    tmux.dispose();
    return (null, problem);
  }

  /// Lets go of what failed and opens the terminal afresh.
  void _retry() {
    _tmux?.dispose();
    unawaited(_sub?.cancel());
    _channel?.close();
    setState(() {
      _tmux = null;
      _sub = null;
      _channel = null;
      _terminal = null;
      _sent = null;
      _error = null;
    });
    // The pty path opens when its new terminal is laid out.
    if (_control) unawaited(_connectControl());
  }

  Future<void> _connect(int columns, int rows) async {
    if (_opening || _channel != null) return;
    _opening = true;
    try {
      final channel = await widget.open(
        switch (widget.shell) {
          '' => terminalAttachCommand(widget.name, widget.folder),
          TerminalTab.plain => terminalPlainCommand(widget.folder),
          final shell => windowsShellCommand(shell, widget.folder),
        },
        columns,
        rows,
      );
      if (!mounted) {
        channel.close();
        return;
      }
      // Built again: the key bar's keys, the magic key and the drop target
      // wait for the pty.
      setState(() => _channel = channel);
      _sent = (columns, rows);
      final terminal = _terminal!;
      terminal.onOutput = (data) =>
          _write(_typingFor ? data : _panes.outgoing(data));
      if (_queued.isNotEmpty) {
        final text = _queued;
        _queued = '';
        _typeAsIs(text);
      }
      _sub = channel.output.listen(
        (bytes) => terminal.write(utf8.decode(bytes, allowMalformed: true)),
        onDone: () {
          if (mounted) setState(() => _error = 'The terminal ended.');
        },
      );
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      _opening = false;
    }
  }

  /// The terminal of the pty path, made once, whose size the pty follows.
  Terminal _plainTerminal() =>
      _terminal ??= ClipboardTerminal(maxLines: terminalScrollback.value)
        ..onResize = (cols, rows, _, _) {
          if (cols <= 2 || rows <= 1) return;
          // The pty opens at the size the view first had.
          if (_channel == null) {
            unawaited(_connect(cols, rows));
            return;
          }
          // Then it follows the view: a dock dragged taller, folded and opened,
          // maximised, a window resized, a tab shown again. Dragging fires it
          // often, so the last size alone is sent, a moment after it settles.
          _wanted = (cols, rows);
          _resizeTimer?.cancel();
          _resizeTimer = Timer(agentTerminalResizeDelay, _sendSize);
        };

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return TerminalFailed(
        _error!,
        onRetry: _retry,
        onWithoutTmux: widget.shell.isEmpty ? widget.onWithoutTmux : null,
      );
    }
    final terminal = _control ? null : _plainTerminal();
    // The key bar and the magic key stand in for a phone's missing keyboard;
    // a desktop has a real one.
    final phone = !isDesktop;
    return Column(
      children: [
        Expanded(
          child: _panes.dropTarget(
            enabled: _ready && widget.shown,
            Stack(
              fit: StackFit.expand,
              children: [
                ValueListenableBuilder(
                  valueListenable: terminalSettings,
                  builder: (context, style, _) => ContentText(
                    scale: false,
                    child: terminal != null
                        ? _panes.paneView(
                            terminal,
                            style,
                            focused: widget.shown,
                            padding: const EdgeInsets.all(6),
                            where: 'agent terminal',
                          )
                        : _tmux == null
                        ? const SizedBox.expand()
                        : TmuxPaneLayout(
                            tmux: _tmux!,
                            textStyle: style,
                            padding: const EdgeInsets.all(6),
                            // Every pane sends through the session, which sends
                            // to the focused one.
                            pane: (pane, focused) => _panes.paneView(
                              pane.terminal,
                              style,
                              focused: focused && widget.shown,
                              autoResize: false,
                              where: 'agent terminal pane %${pane.id}',
                              hostSize: () =>
                                  (pane.cells.width, pane.cells.height),
                            ),
                          ),
                  ),
                ),
                ?_panes.uploadBar(),
                if (phone && _ready) Positioned.fill(child: _panes.magicKey()),
              ],
            ),
          ),
        ),
        if (phone)
          _panes.keyBarWidget(
            showKeys: _ready,
            leading: [
              if (widget.upload != null)
                IconButton(
                  tooltip: 'Upload a file to /tmp',
                  onPressed: _ready && _panes.sending == null
                      ? _panes.attachFile
                      : null,
                  icon: const Icon(Icons.attach_file),
                ),
              IconButton(
                tooltip: 'Show the keyboard',
                onPressed: _panes.showKeyboard,
                icon: const Icon(Icons.keyboard_outlined),
              ),
            ],
          ),
      ],
    );
  }
}

/// A terminal that is not there: why, and what to do about it.
class TerminalFailed extends StatelessWidget {
  const TerminalFailed(
    this.message, {
    super.key,
    required this.onRetry,
    this.onWithoutTmux,
  });

  final String message;
  final VoidCallback onRetry;

  /// Null where there is no tmux to do without.
  final VoidCallback? onWithoutTmux;

  @override
  Widget build(BuildContext context) => Center(
    // A dock dragged low scrolls rather than overflows.
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TuiText(message, tone: TuiTextTone.red),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              TuiButton(
                label: 'Try again',
                variant: TuiButtonVariant.secondary,
                logName: 'Agent terminal try again',
                onPressed: onRetry,
              ),
              if (onWithoutTmux != null)
                TuiButton(
                  label: 'Open without tmux',
                  variant: TuiButtonVariant.secondary,
                  logName: 'Agent terminal without tmux',
                  onPressed: onWithoutTmux,
                ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// The terminal under the conversation, bound to a PROJECT: every agent of
/// the project shows it, and it keeps its tabs when the agent changes. Its
/// tabs are tmux sessions `ade-<workspace>-<project>-<n>` read from the host,
/// so each device sees the same ones; `+` makes another in the project's
/// folder, a tab can be renamed or closed (which ends its session).
///
/// How tall it is — folded to its bar, [AgentTerminalSize.normal] or
/// maximized — is [agentLayout]'s, and its parent gives it that height.
class AgentTerminalDock extends StatefulWidget {
  const AgentTerminalDock({
    super.key,
    required this.workspace,
    required this.project,
    required this.run,
    required this.open,
    this.openCommand,
    this.pollEvery = const Duration(seconds: 5),
    this.folded,
    this.folderMissing = false,
    this.windows = false,
    this.active = true,
    this.hostId = 'agent',
    this.hostName = 'the host',
    this.upload,
    this.openWeb,
    this.openLink,
    this.focus,
    this.processes,
    this.schedules,
  });

  /// The selected agent's schedules, when it has any: a tab of their own.
  final DockSchedules? schedules;

  /// The selected agent's processes, when it is one of this project's: read
  /// only tabs after the terminals.
  final DockProcesses? processes;

  /// A terminal asked for from outside, by its number.
  final AgentFocus? focus;

  /// This project's dock is the one on screen: its terminals are the only
  /// ones typed into.
  final bool active;

  /// The host the terminals run on: see [AgentTerminalView.hostId].
  final String hostId;
  final String hostName;

  /// Sends a file to the host; null where it takes none.
  final HostUpload? upload;
  final FutureOr<void> Function(Uri url)? openWeb;

  /// Opens a path a terminal names, for the project it is in.
  final Future<void> Function(
    AgentProject project,
    LinkCandidate link, {
    List<String> longer,
  })?
  openLink;

  /// The project's folder is not on the host: the terminal opens in the
  /// login folder, and the header says so rather than showing the path.
  final bool folderMissing;

  /// Windows: no tmux, so each tab is a plain shell that ends with the
  /// window, and `+` offers PowerShell or Git Bash.
  final bool windows;

  final Workspace workspace;
  final AgentProject project;
  final TerminalRun run;
  final OpenPty open;

  /// Control mode's channel for each terminal: see
  /// [AgentTerminalView.openCommand].
  final OpenCommand? openCommand;
  final Duration pollEvery;

  /// Overrides the layout's size where this device decides otherwise (a
  /// phone's terminal starts folded).
  final bool? folded;

  @override
  State<AgentTerminalDock> createState() => _AgentTerminalDockState();
}

class _AgentTerminalDockState extends State<AgentTerminalDock> {
  /// Each terminal's view, to split the one on show from the bar.
  final _views = <String, GlobalKey<AgentTerminalViewState>>{};

  late final AgentTerminals _terminals = widget.windows
      ? AgentTerminals.memory(
          widget.workspace.id,
          widget.project.id,
          widget.project.path,
        )
      : AgentTerminals(
          widget.run,
          widget.workspace.id,
          widget.project.id,
          widget.project.path,
        );
  final Set<int> _visited = {};
  Timer? _poll;
  bool _ensured = false;

  /// The process whose output is on show over the terminals, or
  /// [_schedulesTab].
  String? _proc;

  // No task or job id holds a colon.
  static const _schedulesTab = ':schedules';

  bool get _onSchedules => _proc == _schedulesTab && widget.schedules != null;

  AgentProcess? get _process =>
      widget.processes?.list.where((p) => p.id == _proc).firstOrNull;

  /// Whether the mouse is on the tabs, which processes had one then, and which
  /// of them ran.
  bool _onTabs = false;
  final _hadTab = <String, bool>{};

  /// What has a tab: whatever runs, failed or was stopped. One that ended well
  /// leaves by itself, once it is not the one on show; and not while the mouse
  /// is on the tabs, which would move under it.
  List<AgentProcess> get _processTabs => [
    for (final p in widget.processes?.list ?? const <AgentProcess>[])
      if (!p.over || p.id == _proc || (_onTabs && _hadTab.containsKey(p.id))) p,
  ];

  void _overTabs(bool on) => setState(() {
    _hadTab
      ..clear()
      ..addAll({
        if (on)
          for (final p in _processTabs) p.id: p.running,
      });
    _onTabs = on;
  });

  /// A terminal comes to the front again.
  void _toTerminal() {
    if (_proc != null && mounted) setState(() => _proc = null);
  }

  @visibleForTesting
  AgentTerminals testTerminals() => _terminals;

  bool get _folded =>
      widget.folded ?? agentLayout.terminal == AgentTerminalSize.folded;

  @override
  void initState() {
    super.initState();
    _terminals.addListener(_changed);
    _terminals.selected = widget.focus?.terminal;
    agentLayout.addListener(_layoutChanged);
    agentTerminalInput.addListener(_typed);
    unawaited(_terminals.refresh().then((_) => _maybeEnsure()));
    if (!widget.windows) {
      _poll = Timer.periodic(widget.pollEvery, (_) {
        unawaited(_terminals.refresh());
      });
    }
  }

  @override
  void didUpdateWidget(AgentTerminalDock old) {
    super.didUpdateWidget(old);
    final asked = widget.focus?.terminal;
    if (!identical(widget.focus, old.focus) && asked != null) {
      _proc = null;
      _terminals.selected = asked;
      // One just made elsewhere may not be listed yet.
      unawaited(_terminals.refresh());
    }
    _maybeEnsure();
  }

  @override
  void dispose() {
    _poll?.cancel();
    agentLayout.removeListener(_layoutChanged);
    agentTerminalInput.removeListener(_typed);
    _terminals.removeListener(_changed);
    _terminals.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Text sent to the terminal from the conversation shows where it lands.
  void _typed() {
    final i = agentTerminalInput.value;
    if (i != null &&
        i.wsId == widget.workspace.id &&
        i.projectId == widget.project.id) {
      _toTerminal();
    }
  }

  void _layoutChanged() {
    if (!mounted) return;
    setState(() {});
    _maybeEnsure();
  }

  /// A project that has no terminal gets its first one once its terminal is
  /// shown, not while it is folded.
  void _maybeEnsure() {
    if (_ensured || _folded || !_terminals.loaded) return;
    _ensured = true;
    unawaited(_terminals.ensureOne());
  }

  String get _jKey =>
      defaultTargetPlatform == TargetPlatform.macOS ? '⌘J' : 'Ctrl+J';

  /// Folds the dock to its bar, or opens it again: the one thing the arrow,
  /// the bar's empty part and the minimize button all do.
  void _toggleFold() => unawaited(
    agentLayout.setTerminal(
      _folded ? AgentTerminalSize.normal : AgentTerminalSize.folded,
    ),
  );

  Future<void> _add([String shell = 'powershell']) async {
    _toTerminal();
    // Adding is asking to see it.
    if (agentLayout.terminal == AgentTerminalSize.folded) {
      await agentLayout.setTerminal(AgentTerminalSize.normal);
    }
    await _terminals.add(shell: shell);
  }

  /// The host's list once more, and a terminal made where it has none: one
  /// made meanwhile is shown rather than made twice.
  Future<void> _again() async {
    await _terminals.refresh();
    if (mounted && _terminals.tabs.isEmpty) await _add();
  }

  Future<void> _rename(TerminalTab tab) async {
    final title = await askText(
      context,
      title: 'Rename terminal',
      label: 'Name (blank: ${'Terminal ${tab.number}'})',
      initial: tab.title,
    );
    if (title == null || !mounted) return;
    await _terminals.rename(tab, title);
  }

  Future<void> _close(TerminalTab tab) async {
    final busy = await _terminals.busy(tab);
    if (!mounted) return;
    if (busy) {
      final ok = await showTuiConfirmDialog(
        context,
        title: 'Close terminal',
        message: 'Close ${tab.label}?',
        detail: 'Something is running in it. Closing ends it.',
        confirmLabel: 'Close',
        cancelLabel: 'Keep it',
      );
      if (!ok || !mounted) return;
    }
    _visited.remove(tab.n);
    await _terminals.close(tab);
  }

  /// No terminal to show: still reading the host's, or none yet, or the last
  /// one was closed. Said, with a way to make one, never a bare mark.
  Widget _emptyDock() {
    if (!_terminals.loaded) {
      return const Center(
        child: TuiText('Reading the terminals…', tone: TuiTextTone.muted),
      );
    }
    return Center(
      key: const ValueKey('terminal-empty'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const TuiText(
            'No terminal in this project yet.',
            tone: TuiTextTone.muted,
          ),
          const SizedBox(height: 8),
          TuiButton(
            label: 'New terminal',
            variant: TuiButtonVariant.secondary,
            logName: 'Agent new terminal',
            onPressed: () => unawaited(_add()),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final size = agentLayout.terminal;
    final folded = _folded;
    final current = _terminals.current;
    if (current != null) _visited.add(current.n);
    final process = _process;
    final schedules = _onSchedules;
    // Gone with its agent, or with its ×: it does not come back by itself.
    if (process == null && !schedules) _proc = null;
    final over = process != null || schedules;
    // The terminal on show, unless something is shown over it.
    final front = over ? null : current?.n;
    // A tmux tab and the plain shell put in its place are two views.
    String viewOf(TerminalTab t) => '${t.session}${t.shell}';
    final shown = [
      for (final t in _terminals.tabs)
        if (_visited.contains(t.n)) t,
    ];
    return Container(
      key: ValueKey(
        'terminal-dock-${widget.workspace.id}-${widget.project.id}',
      ),
      decoration: BoxDecoration(
        color: p.bg,
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: Column(
        children: [
          _header(p, size, folded, process, schedules),
          Expanded(
            // Kept while folded: a terminal that was open is still there.
            child: Offstage(
              offstage: folded,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Offstage(
                    offstage: over,
                    child: _terminals.error != null && _terminals.tabs.isEmpty
                        ? TerminalFailed(
                            _terminals.error!,
                            onRetry: () => unawaited(_again()),
                            onWithoutTmux: _terminals.openPlain,
                          )
                        : shown.isEmpty
                        ? _emptyDock()
                        // Not an IndexedStack: it keys its own wrappers by place, so
                        // a view moving up the list (a lower number visited later, or
                        // one closed) would be made again and its pty reopened.
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              for (final t in shown)
                                Offstage(
                                  key: ValueKey('term-${viewOf(t)}'),
                                  offstage: t.n != current?.n,
                                  child: ExcludeFocus(
                                    excluding: t.n != front,
                                    child: AgentTerminalView(
                                      key: _views.putIfAbsent(
                                        viewOf(t),
                                        GlobalKey<AgentTerminalViewState>.new,
                                      ),
                                      onClose: () => unawaited(_close(t)),
                                      run: widget.run,
                                      onWithoutTmux: widget.windows
                                          ? null
                                          : () => _terminals.openPlain(t.n),
                                      name: t.session,
                                      folder: widget.project.path,
                                      open: widget.open,
                                      openCommand: widget.openCommand,
                                      typeInto: t.n == current?.n
                                          ? agentTerminalInput
                                          : null,
                                      accepts: (i) =>
                                          i.wsId == widget.workspace.id &&
                                          i.projectId == widget.project.id,
                                      shell: t.shell,
                                      shown:
                                          widget.active &&
                                          !folded &&
                                          t.n == front,
                                      hostId: widget.hostId,
                                      hostName: widget.hostName,
                                      upload: widget.upload,
                                      openWeb: widget.openWeb,
                                      openPath: widget.openLink == null
                                          ? null
                                          : (link, {longer = const []}) =>
                                                widget.openLink!(
                                                  widget.project,
                                                  link,
                                                  longer: longer,
                                                ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                  ),
                  if (process != null)
                    ProcessOutput(
                      key: ValueKey('process-${process.id}'),
                      process: process,
                      processes: widget.processes!,
                      active: widget.active && !folded,
                    ),
                  if (schedules) SchedulesView(schedules: widget.schedules!),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Splits the terminal on show; one folded away opens first.
  void _split({required bool sideBySide}) {
    final current = _terminals.current;
    // A plain shell has no view under its session's name, so is not split.
    final view = current == null ? null : _views[current.session]?.currentState;
    if (view == null || !view.canSplit) return;
    if (agentLayout.terminal == AgentTerminalSize.folded) {
      unawaited(agentLayout.setTerminal(AgentTerminalSize.normal));
    }
    unawaited(view.split(sideBySide: sideBySide));
  }

  Widget _header(
    TermulPalette p,
    AgentTerminalSize size,
    bool folded,
    AgentProcess? process,
    bool schedules,
  ) {
    final over = process != null || schedules;
    return Container(
      height: 32,
      color: p.sidebar,
      child: Row(
        children: [
          InkWell(
            key: const ValueKey('terminal-fold'),
            onTap: _toggleFold,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  TuiText(folded ? '▸' : '▾', size: 12),
                  const SizedBox(width: 8),
                  const TuiText('Terminal', bold: true, size: 12),
                ],
              ),
            ),
          ),
          // All the room between the fold and the buttons, so that they stay
          // at the right end. The tabs take what they need of it first.
          Expanded(
            child: LayoutBuilder(
              builder: (context, middle) => Row(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: math.max(0, middle.maxWidth - _blank),
                    ),
                    child: MouseRegion(
                      onEnter: (_) => _overTabs(true),
                      onExit: (_) => _overTabs(false),
                      child: TuiScrollStrip(
                        shown: ValueKey(
                          schedules
                              ? 'schedules-tab'
                              : process != null
                              ? 'process-tab-${process.id}'
                              : 'terminal-tab-${_terminals.selected}',
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final t in _terminals.tabs)
                              _tab(p, t, over: over),
                            if (widget.windows)
                              PopupMenuButton<String>(
                                key: const ValueKey('terminal-add'),
                                tooltip: 'New terminal',
                                iconSize: 16,
                                icon: const Icon(Icons.add),
                                onSelected: _add,
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                    value: 'powershell',
                                    child: Text('New PowerShell terminal'),
                                  ),
                                  PopupMenuItem(
                                    value: 'gitbash',
                                    child: Text('New Git Bash terminal'),
                                  ),
                                ],
                              )
                            else
                              IconButton(
                                key: const ValueKey('terminal-add'),
                                tooltip: 'New terminal',
                                visualDensity: VisualDensity.compact,
                                iconSize: 16,
                                icon: const Icon(Icons.add),
                                onPressed: _add,
                              ),
                            if (widget.processes case final DockProcesses all
                                when _processTabs.isNotEmpty) ...[
                              Container(
                                key: const ValueKey('processes-of'),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  border: Border(
                                    left: BorderSide(color: p.border),
                                    right: BorderSide(color: p.border),
                                  ),
                                ),
                                child: TuiText(
                                  'Processes of ${all.agent}',
                                  tone: TuiTextTone.muted,
                                  size: 11,
                                ),
                              ),
                              for (final proc in _processTabs)
                                _processTab(p, all, proc),
                            ],
                            if (widget.schedules != null) _schedulesChip(p),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Expanded(child: _headerRest(process, schedules)),
                ],
              ),
            ),
          ),
          if (process != null && process.running)
            TuiButton(
              key: const ValueKey('process-stop'),
              label: 'Stop process',
              variant: TuiButtonVariant.secondary,
              logName: 'Agent stop process',
              onPressed: process.stopping
                  ? null
                  : () => widget.processes!.onStop(process),
            ),
          if (!over &&
              !widget.windows &&
              _terminals.current?.shell.isEmpty == true) ...[
            IconButton(
              key: const ValueKey('terminal-split-right'),
              tooltip: 'Split the terminal side by side',
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              icon: const Icon(Icons.vertical_split_outlined),
              onPressed: () => _split(sideBySide: true),
            ),
            IconButton(
              key: const ValueKey('terminal-split-down'),
              tooltip: 'Split the terminal one above the other',
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              icon: const Icon(Icons.horizontal_split_outlined),
              onPressed: () => _split(sideBySide: false),
            ),
          ],
          IconButton(
            key: const ValueKey('terminal-minimize'),
            tooltip: folded
                ? 'Show the terminal ($_jKey)'
                : 'Hide the terminal ($_jKey)',
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            icon: Icon(
              folded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
            ),
            onPressed: _toggleFold,
          ),
          IconButton(
            key: const ValueKey('terminal-maximize'),
            tooltip: size == AgentTerminalSize.maximized
                ? 'Restore the terminal ($_jKey with Shift)'
                : 'Maximize the terminal ($_jKey with Shift)',
            visualDensity: VisualDensity.compact,
            iconSize: 15,
            icon: Icon(
              size == AgentTerminalSize.maximized
                  ? Icons.close_fullscreen
                  : Icons.open_in_full,
            ),
            onPressed: () => agentLayout.setTerminal(
              size == AgentTerminalSize.maximized
                  ? AgentTerminalSize.normal
                  : AgentTerminalSize.maximized,
            ),
          ),
        ],
      ),
    );
  }

  /// What the empty part never goes below, so there is always some to tap.
  static const double _blank = 32;

  /// The bar's empty part, which folds and opens it as a title bar does, with
  /// what is said over its right end.
  Widget _headerRest(AgentProcess? process, bool schedules) => LayoutBuilder(
    builder: (context, box) => Stack(
      children: [
        Positioned.fill(
          child: InkWell(
            key: const ValueKey('terminal-header-blank'),
            onTap: _toggleFold,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: _blank),
          child: Align(
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (process != null)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: ProcessOutcome(process),
                    ),
                  ),
                if ((widget.windows ||
                        _terminals.current?.shell.isNotEmpty == true) &&
                    process == null &&
                    !schedules)
                  ConstrainedBox(
                    key: const ValueKey('terminal-ends-note'),
                    constraints: BoxConstraints(
                      maxWidth: math.min(
                        200,
                        math.max(0, box.maxWidth - _blank),
                      ),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: TuiText(
                        'These end when this window closes',
                        tone: TuiTextTone.muted,
                        size: 11,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                // The one that gives way: the folder is cut short first.
                if (process == null &&
                    !schedules &&
                    MediaQuery.sizeOf(context).width > 700)
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 260),
                      child: TuiText(
                        widget.folderMissing
                            ? 'folder missing, opened in ~'
                            : widget.project.path,
                        tone: widget.folderMissing
                            ? TuiTextTone.red
                            : TuiTextTone.muted,
                        size: 11,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _schedulesChip(TermulPalette p) {
    final selected = _onSchedules;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        key: const ValueKey('schedules-tab'),
        onTap: () {
          setState(() => _proc = _schedulesTab);
          if (agentLayout.terminal == AgentTerminalSize.folded) {
            unawaited(agentLayout.setTerminal(AgentTerminalSize.normal));
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? p.bg : null,
            border: Border(
              top: BorderSide(
                color: selected ? p.green : Colors.transparent,
                width: 2,
              ),
              left: BorderSide(color: p.border),
              right: BorderSide(color: p.border),
            ),
          ),
          child: const TuiText('Schedules', size: 12),
        ),
      ),
    );
  }

  Widget _processTab(TermulPalette p, DockProcesses all, AgentProcess proc) {
    final selected = proc.id == _proc;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Process ${proc.title}, ${proc.status.name}',
      child: InkWell(
        key: ValueKey('process-tab-${proc.id}'),
        onTap: () {
          setState(() => _proc = proc.id);
          if (agentLayout.terminal == AgentTerminalSize.folded) {
            unawaited(agentLayout.setTerminal(AgentTerminalSize.normal));
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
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
              Container(
                key: ValueKey('process-dot-${proc.id}'),
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: processDot(p, proc.status),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: TuiText(
                  proc.title.replaceAll('\n', ' '),
                  size: 12,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              // Its × would push the tabs after it from under the mouse.
              if (!proc.running && !(_onTabs && _hadTab[proc.id] == true))
                IconButton(
                  key: ValueKey('process-close-${proc.id}'),
                  tooltip: 'Close this process',
                  visualDensity: VisualDensity.compact,
                  iconSize: 13,
                  icon: const Icon(Icons.close),
                  onPressed: () => all.onDismiss(proc),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// [over] says a process is shown, so no terminal is the one on show.
  Widget _tab(TermulPalette p, TerminalTab t, {bool over = false}) {
    final selected = !over && t.n == _terminals.selected;
    return TuiContextMenuRegion<String>(
      entries: const [
        TuiMenuItem(value: 'rename', label: 'Rename…'),
        TuiMenuItem(value: 'close', label: 'Close…', destructive: true),
      ],
      onSelected: (v) => v == 'rename' ? _rename(t) : _close(t),
      child: InkWell(
        key: ValueKey('terminal-tab-${t.n}'),
        onTap: () {
          _toTerminal();
          _terminals.select(t.n);
          if (agentLayout.terminal == AgentTerminalSize.folded) {
            unawaited(agentLayout.setTerminal(AgentTerminalSize.normal));
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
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
          child: TuiText(t.label, size: 12),
        ),
      ),
    );
  }
}

/// `running · 41s`, counting while it runs.
