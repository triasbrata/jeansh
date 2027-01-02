import 'dart:async';

import 'package:flutter/material.dart';
import 'package:xterm2/xterm.dart';

import '../../screen_poll.dart';
import '../../session/session_manager.dart';
import '../settings_page.dart' show terminalFonts;
import '../termul/termul_theme.dart';
import '../termul/tui_progress.dart';
import '../termul/tui_terminal_chrome.dart';
import 'followed_shell.dart';
import 'sidebar_row.dart';

/// What the shell runs and where, as far as the host can say.
typedef ShellNowRead = ({String? program, String? folder});

/// Builds on [session]'s program and folder, for the terminal tab's header
/// and status bar. Nothing tells of a `cd`, so they are read when this is
/// first shown, when the connection comes back and, where the read is free,
/// every [ShellFolder.every], rarely while its tab is not on screen (see
/// [ScreenPoll.rarely]). Reads nothing while not [active].
class ShellNow extends StatefulWidget {
  const ShellNow({
    super.key,
    required this.session,
    required this.active,
    required this.builder,
  });

  final LiveSession session;
  final bool active;
  final Widget Function(BuildContext context, ShellNowRead now) builder;

  @override
  State<ShellNow> createState() => _ShellNowState();
}

class _ShellNowState extends State<ShellNow> {
  ShellNowRead _now = (program: null, folder: null);
  bool _connected = false;

  /// tmux's focused pane at the last read: another one, or the first once
  /// the layout is known, is read at once.
  int? _pane;

  /// The last read asked for: an earlier one answering late is dropped.
  int _asked = 0;
  ScreenPoll? _poll;

  /// Whether this tab is the one on screen, or a pane of it.
  bool _seen = true;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_changed);
    _start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final seen = Visibility.of(context);
    // Asked rarely while it was not: read at once on showing.
    if (seen && !_seen && widget.active && _connected) {
      unawaited(_read());
      if (widget.session.canPing) unawaited(widget.session.measureLatency());
    }
    _seen = seen;
  }

  @override
  void didUpdateWidget(ShellNow old) {
    super.didUpdateWidget(old);
    if (!identical(old.session, widget.session)) {
      old.session.removeListener(_changed);
      widget.session.addListener(_changed);
    } else if (old.active == widget.active) {
      return;
    }
    _start();
  }

  @override
  void dispose() {
    widget.session.removeListener(_changed);
    _poll?.cancel();
    super.dispose();
  }

  void _changed() {
    if (widget.session.isConnected != _connected ||
        widget.session.tmux?.focused?.id != _pane) {
      _start();
    }
    setState(() {});
  }

  void _start() {
    _connected = widget.session.isConnected;
    _pane = widget.session.tmux?.focused?.id;
    _poll?.cancel();
    _poll = null;
    _asked++;
    _now = (program: null, folder: null);
    if (!widget.active || !_connected) return;
    unawaited(_read());
    if (widget.session.canPing) unawaited(widget.session.measureLatency());
    _poll = ScreenPoll(ShellFolder.every, () {
      if (widget.session.folderReadsFree) unawaited(_read());
      if (widget.session.canPing) unawaited(widget.session.measureLatency());
    }, onScreen: () => _seen);
  }

  Future<void> _read() async {
    final asked = ++_asked;
    final shell = widget.session;
    String? program;
    String? cwd;
    try {
      const patience = Duration(seconds: 3);
      if (shell.tmux != null) {
        final now = await shell.foreground().timeout(patience);
        (program, cwd) = (now?.program, now?.cwd);
      } else {
        final now = await shell.foregroundCommand().timeout(patience);
        (program, cwd) = (now?.program, now?.cwd);
      }
    } catch (_) {
      // A host that cannot say: the bars leave the two out.
    }
    if (!mounted || asked != _asked) return;
    // A login shell's name starts with a dash.
    final name = program?.split('/').last.replaceFirst(RegExp('^-'), '');
    final ShellNowRead next = (
      program: name == null || name.isEmpty ? null : name,
      folder: cwd == null || cwd.isEmpty
          ? null
          : folderFromHome(cwd, shell.host),
    );
    // The same answer again draws nothing.
    if (next != _now) setState(() => _now = next);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _now);
}

/// S17's header over a terminal tab beside the sidebar: the shell's name,
/// its folder and tmux session, the splits, and the rest under ⋮.
class TerminalHeader extends StatelessWidget {
  const TerminalHeader({
    super.key,
    required this.session,
    required this.now,
    required this.onSplit,
    required this.onMenu,
    this.onFind,
    this.findOpen = false,
  });

  final LiveSession session;
  final ShellNowRead now;

  /// Splits the focused pane, side by side or stacked; null where it cannot.
  final void Function(bool stacked)? onSplit;

  /// Toggles the find bar in the terminal (S17); null hides the button.
  final VoidCallback? onFind;

  /// Whether the find bar is currently open.
  final bool findOpen;

  /// Opens the menu, its corner at the position given.
  final void Function(Offset at) onMenu;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final dim = text.bodySmall!.copyWith(color: p.dim);
    final folder = now.folder;
    final split = onSplit;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          Icon(Icons.terminal, size: 16, color: p.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    session.headingName(now.program) ?? session.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleSmall!.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (folder != null) ...[
                  const SizedBox(width: 10),
                  Flexible(
                    flex: 2,
                    child: Text(
                      folder,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: dim,
                    ),
                  ),
                ],
                if (session.tmux != null) ...[
                  const SizedBox(width: 10),
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: p.bg,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'tmux · ${session.tmuxName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: dim,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          SidebarAction(
            icon: Icons.vertical_split_outlined,
            tooltip: 'Split right',
            logName: 'Split right',
            onPressed: split == null ? null : () => split(false),
          ),
          const SizedBox(width: 12),
          SidebarAction(
            icon: Icons.horizontal_split_outlined,
            tooltip: 'Split down',
            logName: 'Split down',
            onPressed: split == null ? null : () => split(true),
          ),
          if (onFind != null) ...[
            const SizedBox(width: 12),
            SidebarAction(
              icon: Icons.search,
              tooltip: 'Find in terminal',
              logName: 'Find in terminal',
              onPressed: onFind,
            ),
          ],
          const SizedBox(width: 12),
          Builder(
            builder: (context) => SidebarAction(
              icon: Icons.more_vert,
              tooltip: 'Terminal menu',
              logName: 'Terminal menu',
              onPressed: () {
                final box = context.findRenderObject()! as RenderBox;
                onMenu(box.localToGlobal(box.size.bottomLeft(Offset.zero)));
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// How a connection reads, and its dot's colour.
(String, Color) _connection(BuildContext context, LiveSession session) {
  final p = TermulThemeData.of(context).palette;
  if (session.reconnecting) {
    final n = session.reconnectAttempt;
    return ('reconnecting ($n/${LiveSession.reconnectMaxAttempts})…', p.yellow);
  }
  if (session.isConnected) {
    final ms = session.latencyMs;
    return (ms != null ? '$ms ms' : '', p.green);
  }
  if (session.connecting) return ('connecting…', p.yellow);
  return ('offline', p.muted);
}

Widget _dot(Color colour) => Container(
  width: 7,
  height: 7,
  decoration: BoxDecoration(color: colour, shape: BoxShape.circle),
);

/// S17's status bar under a terminal tab: the host and whether it is up, the
/// tmux session, the program, and the terminal's font and size.
class TerminalStatusBar extends StatelessWidget {
  const TerminalStatusBar({
    super.key,
    required this.session,
    required this.now,
    required this.terminal,
    required this.style,
  });

  final LiveSession session;
  final ShellNowRead now;

  /// The one typed into: tmux's focused pane, or the session's own.
  final Terminal terminal;
  final TerminalStyle style;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final dim = Theme.of(context).textTheme.bodySmall!
        .copyWith(color: p.dim, fontSize: 11);
    final (state, colour) = _connection(context, session);
    final family = style.fontFamily;
    final font =
        terminalFonts.where((f) => f.family == family).firstOrNull?.label ??
        family;
    Widget part(String words, [TextStyle? as]) => Padding(
      padding: const EdgeInsets.only(left: 16),
      child: Text(words, maxLines: 1, style: as ?? dim),
    );
    final size = style.fontSize;
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          if (session.reconnecting)
            const TuiSpinner(style: TuiSpinnerStyle.ring, size: 11)
          else
            _dot(colour),
          const SizedBox(width: 8),
          // What does not fit a narrow pane is cut off from the right.
          Expanded(
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                maxWidth: double.infinity,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      state.isEmpty
                          ? session.host.displayName
                          : '${session.host.displayName} · $state',
                      maxLines: 1,
                      style: dim.copyWith(color: p.muted),
                    ),
                    if (session.tmux != null) part('tmux ${session.tmuxName}'),
                    if (now.program case final program?) part(program),
                    part('UTF-8'),
                  ],
                ),
              ),
            ),
          ),
          part('$font ${size == size.roundToDouble() ? size.round() : size}'),
          Padding(
            padding: const EdgeInsets.only(left: 16),
            child: _GridSize(terminal: terminal, style: dim),
          ),
        ],
      ),
    );
  }
}

/// [terminal]'s columns and rows. A resize tells no listener, so it is read
/// after each build and at each write: the program in it redraws for its new
/// size.
class _GridSize extends StatefulWidget {
  const _GridSize({required this.terminal, required this.style});

  final Terminal terminal;
  final TextStyle style;

  @override
  State<_GridSize> createState() => _GridSizeState();
}

class _GridSizeState extends State<_GridSize> {
  (int, int)? _size;

  @override
  void initState() {
    super.initState();
    widget.terminal.addListener(_read);
  }

  @override
  void didUpdateWidget(_GridSize old) {
    super.didUpdateWidget(old);
    if (identical(old.terminal, widget.terminal)) return;
    old.terminal.removeListener(_read);
    widget.terminal.addListener(_read);
  }

  @override
  void dispose() {
    widget.terminal.removeListener(_read);
    super.dispose();
  }

  void _read() {
    if (!mounted) return;
    final size = (widget.terminal.viewWidth, widget.terminal.viewHeight);
    if (size != _size) setState(() => _size = size);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _read());
    final (cols, rows) =
        _size ?? (widget.terminal.viewWidth, widget.terminal.viewHeight);
    return Text('$cols × $rows', maxLines: 1, style: widget.style);
  }
}

/// A phone's line over the key bar while the connection is not up (S22p).
class TerminalConnectionLine extends StatelessWidget {
  const TerminalConnectionLine({super.key, required this.session});

  final LiveSession session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      if (session.isConnected) return const SizedBox.shrink();
      final (tone, message) = session.reconnecting
          ? (
              TuiTerminalDotTone.reconnecting,
              'Reconnecting… (${session.reconnectAttempt} of '
                  '${LiveSession.reconnectMaxAttempts})',
            )
          : session.connecting
          ? (
              TuiTerminalDotTone.connecting,
              'Connecting to ${session.host.displayName}…',
            )
          : (
              TuiTerminalDotTone.offline,
              '${session.host.displayName} is disconnected',
            );
      return TuiPhoneConnectionPill(tone: tone, message: message);
    },
  );
}
