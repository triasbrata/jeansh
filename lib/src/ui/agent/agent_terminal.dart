// ignore_for_file: sort_child_properties_last

import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart'
    show GestureBinding, PointerDownEvent, PointerEvent, kPrecisePointerPanSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm2/xterm.dart';

import '../../agent/agent_focus.dart';
import '../../agent/agent_layout.dart';
import '../../agent/agent_processes.dart';
import '../../agent/agent_program.dart' show windowsShellCommand;
import '../../agent/agent_terminals.dart';
import '../../agent/terminal_names.dart';
import '../../agent/workspace.dart';
import '../../screen_poll.dart';
import '../../session/clipboard_terminal.dart';
import '../../session/tmux.dart' show TmuxSession;
import '../../session/tmux_stuck.dart';
import '../../session/terminal_session.dart'
    show CommandChannel, resizeTerminalChannel;
import '../../platform.dart';
import '../ctrl_click.dart' show LinkCandidate;
import '../own_keys.dart';
import '../../terminal_prefs.dart';
import '../settings_page.dart' show terminalSettings;
import '../terminal_page.dart' show openUrl;
import '../terminal_pane_host.dart';
import '../pane_ops.dart' show closeTmuxPane, runPaneCommand;
import '../right_click.dart' show TabActions, disabledAction;
import '../tmux_panes.dart' show TmuxPaneLayout;
import '../text_size.dart' show ContentText;
import '../toast.dart';
import '../tui.dart';
import '../v2/sidebar_row.dart';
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
    this.takesKeyboard = true,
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

  /// False where coming on screen must not bring the keyboard with it.
  final bool takesKeyboard;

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

  /// Hands the typing to the focused pane, as a tap on it does: now, or once
  /// there is one, holding the keyboard till then so that nothing else reads
  /// it.
  void focus() {
    if (!_typeNow()) _until.requestFocus();
  }

  bool _typeNow() {
    final terminal = _control ? _tmux?.focused?.terminal : _terminal;
    return terminal != null && _panes.typeInto(terminal);
  }

  /// Holds the keyboard for a pane not there yet.
  final _until = FocusNode(debugLabel: 'agent terminal', skipTraversal: true);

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
  StreamSubscription<String>? _sub;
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
    _until.dispose();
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
      // One decoder for the stream: a letter may be cut between two pieces.
      _sub = const Utf8Decoder(allowMalformed: true)
          .bind(channel.output)
          .listen(
            terminal.write,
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
    if (_until.hasPrimaryFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _until.hasPrimaryFocus) _typeNow();
      });
    }
    return Focus(
      focusNode: _until,
      child: _body(context, terminal, phone: phone),
    );
  }

  Widget _body(
    BuildContext context,
    Terminal? terminal, {
    required bool phone,
  }) {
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
                            focused: widget.shown && widget.takesKeyboard,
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
                              focused:
                                  focused &&
                                  widget.shown &&
                                  widget.takesKeyboard,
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
/// the project shows it, and it keeps its terminals when the agent changes.
/// They are tmux sessions `ade-<workspace>-<project>-<n>` read from the host,
/// so each device sees the same ones; `+` makes another in the project's
/// folder, one can be renamed or closed (which ends its session).
///
/// Laid out as an editor's bottom panel: the kinds of thing at the top left
/// (terminals, the agent's processes, its schedules), the picked kind's items
/// in a column at the left edge, what can be done with the picked one at the
/// top right. A dock too narrow for the column has the list under the picked
/// one's name instead.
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
    this.agentTab,
    this.onOpenAsTab,
  });

  /// The selected agent's id, when it is one of this project's.
  final String? agentTab;

  /// "Open as tab" in a terminal's menu: the session is a tab of its own by
  /// now, to be opened as one. Null leaves the entry out.
  final void Function(String session)? onOpenAsTab;

  /// The selected agent's schedules, when it has any: a kind of their own.
  final DockSchedules? schedules;

  /// The selected agent's processes, when it is one of this project's: a kind
  /// of their own, read only.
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

/// What the panel shows: one kind at a time, as its tabs pick.
enum _Kind { terminal, processes, schedules }

/// A terminal or a process as the column and the narrow list show it.
typedef _Item = ({
  String id,
  Key key,
  String name,

  /// A process's state, in words and as a mark; null for a terminal.
  String? state,
  ProcessMark? mark,
  bool picked,
  VoidCallback pick,

  /// Its ✕, and what Delete does; null for what cannot be taken away.
  VoidCallback? remove,
  Key removeKey,
  String removeTip,

  /// The terminal itself, for its menu; null for a process.
  TerminalTab? tab,
});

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
          panel: true,
          names: TerminalNames.of(widget.hostId),
          open: widget.openCommand,
          host: widget.hostId,
        );
  final Set<int> _visited = {};
  ScreenPoll? _poll;
  bool _ensured = false;

  _Kind _kind = _Kind.terminal;

  /// The process picked last, on show while its kind is.
  String? _proc;

  /// The column's rows while the mouse is on it, in their order: none of them
  /// moves from under it, and one gone since keeps its place, greyed.
  List<_Item>? _held;
  _Kind? _heldKind;

  /// The mouse is on the column, whether or not it has rows to hold yet, and
  /// where it was last heard.
  bool _onColumn = false;
  Offset? _pointerAt;

  /// Where the mouse was when the column became another kind's under it: a ✕
  /// there takes no press until the mouse has moved.
  Offset? _stillAt;

  /// The terminal came back by itself: it does not bring the keyboard.
  bool _resting = false;

  /// The terminals being closed, by number: no second close and no second
  /// question for one, and a host that hangs over it holds up no other.
  final _closing = <int>{};

  /// Runs after a press of the header's ✕, which by the next press names
  /// another terminal.
  Timer? _headerClosed;

  /// Where the keyboard goes when its row is gone and no row is left: nothing
  /// that a stray Delete or Enter acts on. Letters and Esc are the composer's
  /// there, as elsewhere.
  final _rest = FocusNode(debugLabel: 'agent dock rest', skipTraversal: true);

  /// The column's ids as last built, to know which row is next to one gone.
  List<String> _order = const [];

  /// What has a row: whatever runs, failed or was stopped. One that ended well
  /// leaves by itself, once it is not the one on show; and not while the mouse
  /// is on the column, which would move under it.
  List<AgentProcess> get _processRows => [
    for (final p in widget.processes?.list ?? const <AgentProcess>[])
      if (!p.over ||
          (_kind == _Kind.processes && p.id == _proc) ||
          (_held?.any((h) => h.id == 'p${p.id}') ?? false))
        p,
  ];

  void _overColumn(bool on) => setState(() {
    _heldKind = _kind;
    _held = on ? _items(_processRows) : null;
  });

  /// A terminal comes to the front again.
  void _toTerminal() {
    if (_kind != _Kind.terminal && mounted) {
      setState(() => _kind = _Kind.terminal);
    }
  }

  /// Picking something is asking to see it.
  void _unfold() {
    if (_folded) {
      unawaited(agentLayout.setTerminal(AgentTerminalSize.normal));
    }
  }

  void _pickKind(_Kind kind) {
    if (kind == _Kind.processes) {
      final rows = _processRows;
      if (!rows.any((p) => p.id == _proc)) {
        _proc =
            (rows.where((p) => p.running).firstOrNull ?? rows.firstOrNull)?.id;
      }
    }
    setState(() {
      _kind = kind;
      _resting = false;
    });
    _unfold();
  }

  void _pickProcess(String id) {
    setState(() {
      _proc = id;
      _kind = _Kind.processes;
    });
    _unfold();
  }

  /// A terminal picked by a click or a tap, from the list or with Enter: on
  /// show, and typed into at once.
  void _pickTerminal(TerminalTab tab) {
    setState(() => _resting = false);
    _toTerminal();
    _terminals.select(tab.n);
    _unfold();
    // After the frame: one not seen yet has no view before it.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _views['${tab.session}${tab.shell}']?.currentState?.focus(),
    );
  }

  /// The row after [id] in [ids], or before the last; null for the only one.
  String? _neighbour(String id, List<String> ids) {
    final i = ids.indexOf(id);
    if (i < 0 || ids.length < 2) return null;
    return ids[i + 1 < ids.length ? i + 1 : i - 1];
  }

  /// Takes an ended process away. The one on show hands over to the next.
  void _dismiss(AgentProcess proc) {
    final next = _neighbour('p${proc.id}', [
      for (final p in _processRows) 'p${p.id}',
    ]);
    if (proc.id == _proc) setState(() => _proc = next?.substring(1));
    widget.processes!.onDismiss(proc);
  }

  /// Gives up the keyboard where a row or [_rest] holds it.
  void _free() {
    for (final node in [_rest, ..._nodes.values]) {
      if (node.hasFocus) node.unfocus();
    }
  }

  /// Any press, anywhere, is the user gone elsewhere. In a microtask, after
  /// whatever the press gives the keyboard to has taken it.
  void _pressed(PointerEvent event) {
    if (event is! PointerDownEvent) return;
    scheduleMicrotask(() {
      if (mounted) _free();
    });
  }

  /// A row that holds the keyboard is about to go: closed, dismissed, ended
  /// on another device, or gone with the column. Left alone, Flutter gives the
  /// keyboard to whatever had it before, a terminal or the composer, so it is
  /// given to the next of the [rows] there will be, or to nothing that types.
  void _handOn(Set<String> rows) {
    final lost = _nodes.entries
        .where((e) => e.value.hasFocus && !rows.contains(e.key))
        .firstOrNull
        ?.key;
    if (lost == null) return;
    // No terminal takes it either.
    _resting = true;
    final at = _order.indexOf(lost);
    final next = at < 0
        ? null
        : [
            ..._order.skip(at + 1),
            ..._order.take(at).toList().reversed,
          ].where(rows.contains).firstOrNull;
    // After the frame, which has taken the row away.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) (_nodes[next] ?? _rest).requestFocus();
    });
  }

  @visibleForTesting
  Iterable<String> testRowNodes() => _nodes.keys;

  /// Lets go of the nodes whose rows are gone.
  void _sweep() => _nodes.removeWhere((_, node) {
    if (node.context?.mounted ?? false) return false;
    node.dispose();
    return true;
  });

  /// Each row's place for the keyboard, by its item.
  final _nodes = <String, FocusNode>{};

  /// The picked row last brought into sight in the column.
  String? _inSight;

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
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pressed);
    unawaited(_terminals.refresh().then((_) => _maybeEnsure()));
    if (!widget.windows) {
      _poll = ScreenPoll(widget.pollEvery, () {
        unawaited(_terminals.refresh());
      });
    }
  }

  @override
  void didUpdateWidget(AgentTerminalDock old) {
    super.didUpdateWidget(old);
    // Another agent, or another project's dock in front.
    if (old.agentTab != widget.agentTab || (old.active && !widget.active)) {
      _free();
    }
    final asked = widget.focus?.terminal;
    if (!identical(widget.focus, old.focus) && asked != null) {
      _kind = _Kind.terminal;
      _resting = false;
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
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pressed);
    _terminals.removeListener(_changed);
    _terminals.dispose();
    for (final node in _nodes.values) {
      node.dispose();
    }
    _rest.dispose();
    _headerClosed?.cancel();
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
    // A key folds it without a press: ⌘J.
    if (agentLayout.terminal == AgentTerminalSize.folded) _free();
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

  /// Folds the dock to its bar, or opens it again: the one thing the arrow and
  /// the bar's empty part both do.
  void _toggleFold() => unawaited(
    agentLayout.setTerminal(
      _folded ? AgentTerminalSize.normal : AgentTerminalSize.folded,
    ),
  );

  Future<void> _add([String shell = 'powershell']) async {
    _resting = false;
    _toTerminal();
    // Adding is asking to see it.
    if (_folded) {
      await agentLayout.setTerminal(AgentTerminalSize.normal);
    }
    if (!mounted) return;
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
      label: tab.renameLabel,
      initial: tab.title,
    );
    if (title == null || !mounted) return;
    await _terminals.rename(tab, title);
  }

  Future<void> _close(TerminalTab tab) async {
    if (!_closing.add(tab.n)) return;
    try {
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
    } finally {
      _closing.remove(tab.n);
    }
  }

  /// [tab] gets a sidebar row and a tab of its own, and leaves the panel. Its
  /// shell is not touched.
  Future<void> _asTab(TerminalTab tab) async {
    final open = widget.onOpenAsTab!;
    if (await _terminals.move(tab, widget.project.id)) {
      open(tab.session);
    } else if (mounted) {
      showToast(
        context,
        'The terminal could not be opened as a tab.',
        type: TuiToastType.warning,
      );
    }
  }

  /// Whether [tab] is a tmux session a tab can be opened on.
  bool _opensAsTab(TerminalTab tab) =>
      widget.onOpenAsTab != null && !widget.windows && tab.shell.isEmpty;

  /// The header's ✕. Pressed again at once, it would end the terminal that
  /// has just taken the closed one's place.
  void _closeShown(TerminalTab tab) {
    if (_headerClosed?.isActive ?? false) return;
    _headerClosed = Timer(const Duration(milliseconds: 500), () {});
    unawaited(_close(tab));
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
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => _panel(
      context,
      width: box.maxWidth,
      narrow: box.maxWidth < AgentLayoutSetting.narrowBelow,
    ),
  );

  Widget _panel(
    BuildContext context, {
    required double width,
    required bool narrow,
  }) {
    final p = TermulThemeData.of(context).palette;
    final size = agentLayout.terminal;
    final folded = _folded;
    final current = _terminals.current;
    if (current != null) _visited.add(current.n);
    final rows = _processRows;
    final process = _kind == _Kind.processes
        ? rows.where((p) => p.id == _proc).firstOrNull
        : null;
    // Gone with its agent, or with its ×: it does not come back by itself.
    if ((_kind == _Kind.processes && process == null) ||
        (_kind == _Kind.schedules && widget.schedules == null)) {
      if (_kind == _Kind.processes && widget.processes != null) {
        _resting = true;
      }
      _kind = _Kind.terminal;
    }
    // Rows held for one kind are not another's. Where it changed under the
    // mouse, the new kind's hold still at once and its ✕ waits for a move.
    if (_kind != _heldKind) {
      _held = null;
      if (_onColumn) _stillAt = _pointerAt;
    }
    final over = _kind != _Kind.terminal;
    // The terminal on show, unless something is shown over it.
    final front = over ? null : current?.n;
    // A tmux tab and the plain shell put in its place are two views.
    String viewOf(TerminalTab t) => '${t.session}${t.shell}';
    final shown = [
      for (final t in _terminals.tabs)
        if (_visited.contains(t.n)) t,
    ];
    final items = _items(rows);
    final picked = items.where((i) => i.picked).firstOrNull;
    final live = {for (final i in items) i.id: i};
    var listed = items;
    if (_onColumn && _held == null) {
      _held = items;
      _heldKind = _kind;
    }
    final held = _held;
    if (held != null) {
      final ids = {for (final h in held) h.id};
      _held = listed = [
        for (final h in held) live[h.id] ?? h,
        ...items.where((i) => !ids.contains(i.id)),
      ];
    }
    final column =
        !narrow &&
        switch (_kind) {
          // One terminal alone takes the width.
          _Kind.terminal => listed.length > 1,
          _Kind.processes => true,
          _Kind.schedules => false,
        };
    final icons =
        agentLayout.terminalColumn == AgentLayoutSetting.terminalColumnIcons;
    // A column that is not there has no mouse on it, and says no leaving.
    if (!column) {
      _onColumn = false;
      _held = null;
      _stillAt = null;
    }
    _handOn({
      if (column)
        for (final i in listed)
          if (live.containsKey(i.id)) i.id,
    });
    _order = [for (final i in listed) i.id];
    _reveal(column && !folded ? picked?.id : null);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sweep());
    // What the bar has no room for stands over the body.
    final barSays = !narrow && MediaQuery.sizeOf(context).width > 700;
    final Widget? said = narrow && process != null
        ? ProcessOutcome(process)
        : !barSays && _kind == _Kind.terminal && widget.folderMissing
        ? const TuiText(
            'folder missing, opened in ~',
            tone: TuiTextTone.red,
            size: 11,
            overflow: TextOverflow.ellipsis,
          )
        : null;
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
          Focus(
            focusNode: _rest,
            skipTraversal: true,
            child: const SizedBox.shrink(),
          ),
          _header(
            p,
            size,
            folded,
            process: process,
            rows: rows,
            items: items,
            // Named up here where no row on screen names it.
            named: narrow || !column || icons || folded ? picked : null,
            narrow: narrow,
          ),
          Expanded(
            // Kept while folded: a terminal that was open is still there.
            child: Offstage(
              offstage: folded,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (column)
                    // Folded out of sight, no row takes keys.
                    ExcludeFocus(
                      excluding: folded,
                      child: TuiSideColumn(
                        key: const ValueKey('terminal-column'),
                        width: math.min(agentLayout.terminalColumn, width / 2),
                        onResize: agentLayout.dragTerminalColumn,
                        onResizeEnd: () =>
                            unawaited(agentLayout.saveTerminalColumn()),
                        child: _column(listed, live.keys.toSet(), icons),
                      ),
                    ),
                  Expanded(
                    key: const ValueKey('terminal-body'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (said != null)
                          Padding(
                            key: const ValueKey('terminal-said'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            child: said,
                          ),
                        Expanded(
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Offstage(
                                offstage: over,
                                child:
                                    _terminals.error != null &&
                                        _terminals.tabs.isEmpty
                                    ? TerminalFailed(
                                        _terminals.error!,
                                        onRetry: () => unawaited(_again()),
                                        onWithoutTmux: _terminals.openPlain,
                                      )
                                    : shown.isEmpty
                                    ? _emptyDock()
                                    // Not an IndexedStack: it keys its own wrappers by
                                    // place, so a view moving up the list (a lower
                                    // number visited later, or one closed) would be
                                    // made again and its pty reopened.
                                    : Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          for (final t in shown)
                                            Offstage(
                                              key: ValueKey(
                                                'term-${viewOf(t)}',
                                              ),
                                              offstage: t.n != current?.n,
                                              child: ExcludeFocus(
                                                excluding: t.n != front,
                                                // A press is a choice: the
                                                // typing is this one's.
                                                child: Listener(
                                                  onPointerDown: (_) {
                                                    if (_resting) {
                                                      setState(
                                                        () => _resting = false,
                                                      );
                                                    }
                                                  },
                                                  child: AgentTerminalView(
                                                    key: _views.putIfAbsent(
                                                      viewOf(t),
                                                      GlobalKey<
                                                            AgentTerminalViewState
                                                          >
                                                          .new,
                                                    ),
                                                    onClose: () =>
                                                        unawaited(_close(t)),
                                                    run: widget.run,
                                                    onWithoutTmux:
                                                        widget.windows
                                                        ? null
                                                        : () => _terminals
                                                              .openPlain(t.n),
                                                    name: t.session,
                                                    folder: widget.project.path,
                                                    open: widget.open,
                                                    openCommand:
                                                        widget.openCommand,
                                                    typeInto: t.n == current?.n
                                                        ? agentTerminalInput
                                                        : null,
                                                    accepts: (i) =>
                                                        i.wsId ==
                                                            widget
                                                                .workspace
                                                                .id &&
                                                        i.projectId ==
                                                            widget.project.id,
                                                    shell: t.shell,
                                                    shown:
                                                        widget.active &&
                                                        !folded &&
                                                        t.n == front,
                                                    takesKeyboard: !_resting,
                                                    hostId: widget.hostId,
                                                    hostName: widget.hostName,
                                                    upload: widget.upload,
                                                    openWeb: widget.openWeb,
                                                    openPath:
                                                        widget.openLink == null
                                                        ? null
                                                        : (
                                                            link, {
                                                            longer = const [],
                                                          }) =>
                                                              widget.openLink!(
                                                                widget.project,
                                                                link,
                                                                longer: longer,
                                                              ),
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
                              if (_kind == _Kind.schedules)
                                SchedulesView(schedules: widget.schedules!),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The picked kind's items: the terminals, or the processes of [rows].
  List<_Item> _items(List<AgentProcess> rows) => switch (_kind) {
    _Kind.terminal => [
      for (final t in _terminals.tabs)
        (
          id: 't${t.n}',
          key: ValueKey('terminal-row-${t.n}'),
          name: t.label,
          state: null,
          mark: null,
          picked: t.n == _terminals.selected,
          pick: () => _pickTerminal(t),
          remove: () => unawaited(_close(t)),
          removeKey: ValueKey('terminal-row-close-${t.n}'),
          removeTip: 'Close terminal',
          tab: t,
        ),
    ],
    _Kind.processes => [
      for (final proc in rows)
        (
          id: 'p${proc.id}',
          key: ValueKey('process-row-${proc.id}'),
          name: proc.title.replaceAll('\n', ' '),
          state: proc.status.name,
          mark: ProcessMark(
            proc.status,
            key: ValueKey('process-mark-${proc.id}'),
          ),
          picked: proc.id == _proc,
          pick: () => _pickProcess(proc.id),
          remove: proc.running ? null : () => _dismiss(proc),
          removeKey: ValueKey('process-close-${proc.id}'),
          removeTip: 'Close this process',
          tab: null,
        ),
    ],
    _Kind.schedules => const [],
  };

  /// Brings the newly picked row [id] into the column's sight.
  void _reveal(String? id) {
    if (id == _inSight) return;
    _inSight = id;
    if (id == null) return;
    // After the frame: one just added has no place yet.
    WidgetsBinding.instance.addPostFrameCallback((_) => _show(id));
  }

  void _show(String id) {
    final row = _nodes[id]?.context;
    if (!mounted || row == null || !row.mounted) return;
    for (final edge in [
      ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    ]) {
      unawaited(Scrollable.ensureVisible(row, alignmentPolicy: edge));
    }
  }

  /// [live] are the items still there; a held one that is not stays, greyed.
  Widget _column(List<_Item> items, Set<String> live, bool icons) {
    final processes = _kind == _Kind.processes;
    final list = SingleChildScrollView(
      key: const ValueKey('terminal-column-list'),
      // The column's edge is 5 wide on the right, its line the last of them.
      padding: const EdgeInsets.fromLTRB(4, 4, 0, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (processes && !icons)
            Padding(
              key: const ValueKey('processes-of'),
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
              child: TuiText(
                'Processes of ${widget.processes!.agent}',
                tone: TuiTextTone.muted,
                size: 11,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          for (final (i, item) in items.indexed)
            _row(items, live, i, item, icons),
        ],
      ),
    );
    return OwnKeys(
      child: MouseRegion(
        onEnter: (e) {
          _onColumn = true;
          _pointerAt = e.position;
          _overColumn(true);
        },
        onHover: (e) {
          _pointerAt = e.position;
          final still = _stillAt;
          if (still != null &&
              (e.position - still).distance > kPrecisePointerPanSlop) {
            _stillAt = null;
          }
        },
        onExit: (_) {
          _onColumn = false;
          _stillAt = null;
          _overColumn(false);
        },
        child: list,
      ),
    );
  }

  Widget _row(
    List<_Item> items,
    Set<String> live,
    int i,
    _Item item,
    bool icons,
  ) {
    final gone = !live.contains(item.id);
    final node = gone ? null : _nodes.putIfAbsent(item.id, FocusNode.new);
    final remove = gone ? null : item.remove;
    final dim = TermulThemeData.of(context).palette.dim;
    Widget row = SidebarRow(
      key: gone ? ValueKey('row-gone-${item.id}') : item.key,
      focusNode: node,
      label: item.name,
      iconOnly: icons,
      icon: item.mark == null ? Icons.terminal : null,
      iconColor: gone ? dim : null,
      tone: gone ? dim : null,
      leading: item.mark,
      selected: !gone && item.picked,
      logName: item.tab == null ? 'Agent process' : 'Agent terminal',
      // A click is not how a row comes to hold the keyboard: a terminal picked
      // takes it, and no row keeps it.
      onTap: gone
          ? null
          : () {
              for (final n in _nodes.values) {
                if (n.hasFocus) n.unfocus();
              }
              item.pick();
            },
      hoverActions: icons || remove == null
          ? null
          : SidebarAction(
              key: item.removeKey,
              icon: Icons.close,
              tooltip: item.removeTip,
              logName: 'Agent close row',
              onPressed: () {
                if (_stillAt == null) remove();
              },
            ),
    );
    row = _withMenu(gone ? null : item.tab, row);
    // Outside the menu, so that a long press is the menu's.
    if (icons || item.mark != null) {
      row = TuiTooltip(
        // A process's state too, so it is not said by colour alone.
        message: switch (item.mark) {
          null => item.name,
          final mark => '${item.name}, ${processState(mark.status)}',
        },
        // Icons alone: beside, clear of the rows below. The row and its mark
        // say this themselves.
        beside: icons,
        excludeFromSemantics: true,
        child: row,
      );
    }
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) => _rowKey(event, items, live, i),
      child: row,
    );
  }

  /// A terminal's own menu, on [child]'s right-click or long press.
  Widget _withMenu(TerminalTab? tab, Widget child) => tab == null
      ? child
      : TuiContextMenuRegion<String>(
          entries: [
            const TuiMenuItem(value: 'rename', label: 'Rename…'),
            if (_opensAsTab(tab))
              const TuiMenuItem(value: 'tab', label: 'Open as tab'),
            const TuiMenuItem(
              value: 'close',
              label: 'Close…',
              destructive: true,
            ),
          ],
          onSelected: (v) => switch (v) {
            'rename' => _rename(tab),
            'tab' => _asTab(tab),
            _ => _close(tab),
          },
          child: child,
        );

  /// The column's own keys: the arrows move, Enter picks and hands the typing
  /// to the terminal, Delete (⌘⌫ on a Mac) is the row's ✕.
  KeyEventResult _rowKey(
    KeyEvent event,
    List<_Item> items,
    Set<String> live,
    int i,
  ) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final step = key == LogicalKeyboardKey.arrowDown
        ? 1
        : key == LogicalKeyboardKey.arrowUp
        ? -1
        : 0;
    if (step != 0) {
      var j = i + step;
      while (j >= 0 && j < items.length && !live.contains(items[j].id)) {
        j += step;
      }
      if (j >= 0 && j < items.length) {
        _nodes[items[j].id]?.requestFocus();
        _show(items[j].id);
      }
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      // On a ✕ reached with Tab these press it.
      if (!(_nodes[items[i].id]?.hasPrimaryFocus ?? false)) {
        return KeyEventResult.ignored;
      }
      items[i].pick();
    } else if (key == LogicalKeyboardKey.delete ||
        (defaultTargetPlatform == TargetPlatform.macOS &&
            key == LogicalKeyboardKey.backspace &&
            HardwareKeyboard.instance.isMetaPressed)) {
      // Held down, it must not go on to the rows after.
      if (event is KeyDownEvent) items[i].remove?.call();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// A dock too narrow for the column lists the items under the picked one.
  Future<void> _list(BuildContext anchor, List<_Item> items) async {
    final title = _kind == _Kind.processes
        ? 'Processes of ${widget.processes!.agent}'
        : 'Terminals';
    final was = items.where((i) => i.picked).firstOrNull?.id;
    final id = isDesktop
        ? await showTuiDropdownMenu<String>(
            anchor,
            anchor: anchor,
            value: was,
            options: [
              for (final i in items)
                TuiDropdownOption(
                  value: i.id,
                  label: i.name,
                  subtitle: i.state,
                ),
            ],
          )
        : await showTuiChoiceSheet<String>(
            context,
            title: title,
            selected: was,
            options: [
              for (final i in items)
                (value: i.id, label: i.name, meta: i.state),
            ],
          );
    final at = items.indexWhere((i) => i.id == id);
    if (!mounted || at < 0) return;
    // One gone while the list was open hands over to the one after it. A
    // process that ended meanwhile is still there.
    bool there(_Item item) => item.tab != null
        ? _terminals.tabs.any((t) => t.n == item.tab!.n)
        : widget.processes?.list.any((p) => 'p${p.id}' == item.id) ?? false;
    for (final item in [
      ...items.skip(at),
      ...items.take(at).toList().reversed,
    ]) {
      if (there(item)) return item.pick();
    }
  }

  /// Splits the terminal on show; one folded away opens first.
  void _split({required bool sideBySide}) {
    final current = _terminals.current;
    // A plain shell has no view under its session's name, so is not split.
    final view = current == null ? null : _views[current.session]?.currentState;
    if (view == null || !view.canSplit) return;
    _unfold();
    unawaited(view.split(sideBySide: sideBySide));
  }

  /// The kinds that have something, the terminals always.
  Widget _kinds(List<AgentProcess> rows, {required bool narrow}) {
    final kinds = [
      _Kind.terminal,
      if (rows.isNotEmpty) _Kind.processes,
      if (widget.schedules != null) _Kind.schedules,
    ];
    return TuiScrollStrip(
      shown: ValueKey('terminal-kind-${_kind.name}'),
      child: TuiPanelTabs(
        size: TuiButtonSize.small,
        compact: true,
        // Room for the picked one's name beside them.
        iconsOnly: narrow,
        keys: [for (final k in kinds) ValueKey('terminal-kind-${k.name}')],
        tabs: [
          for (final k in kinds)
            switch (k) {
              _Kind.terminal => (
                label: 'Terminal',
                icon: Icons.terminal,
                count: 0,
                counted: 'open',
              ),
              _Kind.processes => (
                label: 'Processes',
                icon: Icons.bolt,
                count: rows.where((p) => p.running).length,
                counted: 'running',
              ),
              _Kind.schedules => (
                label: 'Schedules',
                icon: Icons.schedule,
                count: 0,
                counted: 'scheduled',
              ),
            },
        ],
        index: kinds.indexOf(_kind),
        onChanged: (i) => _pickKind(kinds[i]),
      ),
    );
  }

  /// The picked one's name, which in a narrow dock opens the list.
  Widget _name(_Item item, List<_Item> items, bool narrow) {
    if (narrow) {
      return _withMenu(
        item.tab,
        Builder(
          builder: (anchor) => TuiButton(
            key: const ValueKey('terminal-picker'),
            label: item.name,
            variant: TuiButtonVariant.ghost,
            size: TuiButtonSize.small,
            compact: true,
            oneLine: true,
            leading: const Icon(Icons.unfold_more, size: 14),
            logName: 'Agent terminal list',
            onPressed: () => unawaited(_list(anchor, items)),
          ),
        ),
      );
    }
    // The tooltip outside the menu, so that a long press is the menu's.
    return TuiTooltip(
      message: item.name,
      child: _withMenu(
        item.tab,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: TuiText(
            item.name,
            key: const ValueKey('terminal-name'),
            size: 12,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }

  Widget _action(
    String key,
    IconData icon,
    String tooltip,
    VoidCallback? onPressed, {
    double iconSize = 16,
  }) => TuiIconButton(
    key: ValueKey(key),
    icon: '',
    data: icon,
    tooltip: tooltip,
    size: 30,
    iconSize: iconSize,
    onPressed: onPressed,
  );

  Widget _addButton(BuildContext context) => Builder(
    builder: (anchor) => _action(
      'terminal-add',
      Icons.add,
      'New terminal',
      !widget.windows
          ? _add
          : () async {
              final shell = await showTuiMenu<String>(
                context,
                anchor: anchor,
                entries: const [
                  TuiMenuItem(
                    value: 'powershell',
                    label: 'New PowerShell terminal',
                  ),
                  TuiMenuItem(value: 'gitbash', label: 'New Git Bash terminal'),
                ],
              );
              if (shell != null && mounted) await _add(shell);
            },
    ),
  );

  /// What has no button of its own on the picked terminal: its name, and in a
  /// narrow dock the two splits.
  Widget _more(TerminalTab tab, {required bool splits}) => Builder(
    builder: (anchor) =>
        _action('terminal-more', Icons.more_horiz, 'More', () async {
          final picked = await showTuiMenu<String>(
            context,
            anchor: anchor,
            entries: [
              const TuiMenuItem(value: 'rename', label: 'Rename…'),
              if (_opensAsTab(tab))
                const TuiMenuItem(value: 'tab', label: 'Open as tab'),
              if (splits) ...const [
                TuiMenuItem(value: 'right', label: 'Split side by side'),
                TuiMenuItem(value: 'down', label: 'Split one above the other'),
              ],
            ],
          );
          if (!mounted) return;
          switch (picked) {
            case 'rename':
              await _rename(tab);
            case 'tab':
              await _asTab(tab);
            case 'right':
              _split(sideBySide: true);
            case 'down':
              _split(sideBySide: false);
          }
        }),
  );

  Widget _header(
    TermulPalette p,
    AgentTerminalSize size,
    bool folded, {
    required AgentProcess? process,
    required List<AgentProcess> rows,
    required List<_Item> items,
    required _Item? named,
    required bool narrow,
  }) {
    final tab = _kind == _Kind.terminal ? _terminals.current : null;
    final splits = tab != null && !widget.windows && tab.shell.isEmpty;
    return Container(
      height: 32,
      color: p.sidebar,
      child: Row(
        children: [
          TuiTooltip(
            message: folded
                ? 'Show the terminal ($_jKey)'
                : 'Hide the terminal ($_jKey)',
            child: InkWell(
              key: const ValueKey('terminal-fold'),
              onTap: _toggleFold,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Center(child: TuiText(folded ? '▸' : '▾', size: 12)),
              ),
            ),
          ),
          // All the room between the fold and the buttons, so that they stay
          // at the right end. The kinds take what they need of it first.
          Expanded(
            child: LayoutBuilder(
              builder: (context, middle) => Row(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      // In a narrow dock the name keeps some room.
                      maxWidth: math.max(
                        0,
                        middle.maxWidth - (narrow ? 72 : _blank),
                      ),
                    ),
                    child: _kinds(rows, narrow: narrow),
                  ),
                  Expanded(
                    child: _headerRest(
                      process,
                      narrow: narrow,
                      name: named == null ? null : _name(named, items, narrow),
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Only the Terminal tab has something to add to.
          if (_kind == _Kind.terminal) _addButton(context),
          if (splits && !narrow) ...[
            _action(
              'terminal-split-right',
              Icons.vertical_split_outlined,
              'Split the terminal side by side',
              () => _split(sideBySide: true),
            ),
            _action(
              'terminal-split-down',
              Icons.horizontal_split_outlined,
              'Split the terminal one above the other',
              () => _split(sideBySide: false),
            ),
          ],
          if (tab != null)
            _action(
              'terminal-close',
              Icons.close,
              'Close terminal',
              () => _closeShown(tab),
            ),
          // Only the one that can act is there, and each has a place of its
          // own: a process that ends under a click on Stop is not dismissed by
          // it.
          if (process != null) ...[
            SizedBox(
              width: 30,
              child: process.running
                  ? null
                  : _action(
                      'process-close',
                      Icons.close,
                      'Close this process',
                      () => _dismiss(process),
                    ),
            ),
            SizedBox(
              width: 30,
              child: !process.running
                  ? null
                  : _action(
                      'process-stop',
                      Icons.stop,
                      process.stopping ? 'Stopping…' : 'Stop process',
                      process.stopping
                          ? null
                          : () => widget.processes!.onStop(process),
                    ),
            ),
          ],
          if (tab != null) _more(tab, splits: splits && narrow),
          _action(
            'terminal-maximize',
            size == AgentTerminalSize.maximized
                ? Icons.close_fullscreen
                : Icons.open_in_full,
            size == AgentTerminalSize.maximized
                ? 'Restore the terminal ($_jKey with Shift)'
                : 'Maximize the terminal ($_jKey with Shift)',
            () => agentLayout.setTerminal(
              size == AgentTerminalSize.maximized
                  ? AgentTerminalSize.normal
                  : AgentTerminalSize.maximized,
            ),
            iconSize: 15,
          ),
        ],
      ),
    );
  }

  /// What the empty part never goes below, so there is always some to tap.
  static const double _blank = 32;

  /// The bar's empty part, which folds and opens it as a title bar does, with
  /// what is said over its right end.
  Widget _headerRest(
    AgentProcess? process, {
    required bool narrow,
    required Widget? name,
  }) => LayoutBuilder(
    builder: (context, box) => Stack(
      children: [
        Positioned.fill(
          child: InkWell(
            key: const ValueKey('terminal-header-blank'),
            onTap: _toggleFold,
          ),
        ),
        Padding(
          // Clear of the buttons after it.
          padding: EdgeInsets.only(left: narrow ? 0 : _blank, right: 8),
          child: Align(
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (process != null && !narrow)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: ProcessOutcome(process),
                    ),
                  ),
                if ((widget.windows ||
                        _terminals.current?.shell.isNotEmpty == true) &&
                    _kind == _Kind.terminal)
                  Flexible(
                    child: ConstrainedBox(
                      key: const ValueKey('terminal-ends-note'),
                      constraints: const BoxConstraints(maxWidth: 200),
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
                  ),
                // The one that gives way: the folder is cut short first.
                if (_kind == _Kind.terminal &&
                    !narrow &&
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
                if (name != null)
                  if (narrow)
                    Flexible(child: name)
                  else
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: math.max(0, box.maxWidth - _blank) / 2,
                      ),
                      child: name,
                    ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

/// `running · 41s`, counting while it runs.
