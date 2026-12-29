// ignore_for_file: sort_child_properties_last

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/material.dart';

import '../../agent/agent_files.dart';
import '../../agent/agent_git.dart';
import '../../agent/agent_background.dart' show SubAgentState;
import '../../agent/agent_chat.dart';
import '../../agent/agent_layout.dart';
import '../../agent/agent_working.dart';
import '../../files/file_browser.dart';
import '../tui.dart';
import 'sub_agent_view.dart';

/// Asks the panel to peek at a file, from a path tapped in the conversation.
class PeekRequest {
  const PeekRequest(this.path, this.line, this.nonce);
  final String path;
  final int? line;

  /// A new request for the same file is a new nonce.
  final int nonce;
}

enum _Kind { file, diff }

enum _View { changes, full, diff }

class _Peek {
  _Peek(this.kind, this.path, {this.line, this.git, required this.view});

  final _Kind kind;
  final String path;
  int? line;
  final GitFile? git;
  _View view;

  /// A folder: listed, never read as a file. Set at once for a path known to
  /// be one, and when the host says a path is a directory.
  bool isDir = false;
  Future<GitDirListing>? listing;

  /// How many edits of the agent's the file had when it was read: more now
  /// is what the banner is for.
  int seenEdits = 0;
  Future<RemoteText>? full;
  Future<String>? diff;

  String get id => '${kind.name}:$path';
  String get name => path.split('/').last;
}

/// The right panel of an agent: File (changed by the agent, recently opened)
/// and, in a git work tree, Git (read-only status), with a peek viewer that
/// widens the panel. Minimized it is a rail of icons with badges.
class AgentRightPanel extends StatefulWidget {
  const AgentRightPanel({
    super.key,
    required this.browser,
    required this.root,
    required this.changed,
    required this.recent,
    this.files = const [],
    this.subAgents = const [],
    this.peers = const [],
    this.onOpenAgent,
    this.onClose,
    this.chat,
    this.onTapLink,
    this.onOpenSubTab,
    this.onStopSub,
    required this.onOpenFull,
    required this.onPeeked,
    this.git,
    this.onOpenInGit,
    this.request,
    this.fullPage = false,
    this.folded = false,
    this.onUnfold,
    this.room = double.infinity,
    this.details = false,
    this.onOpenDiff,
    this.onAgentTab,
  });

  final FileBrowser browser;

  /// The project's folder, which relative paths are taken from.
  final String root;
  final List<ChangedFile> changed;
  final List<String> recent;

  /// What the FILES and AGENTS sections list.
  final List<SessionFile> files;
  final List<PanelSubAgent> subAgents;
  final List<PanelPeer> peers;

  /// A tap on a session that is one of the sidebar's agents.
  final void Function(AgentRef agent)? onOpenAgent;

  /// The panel was closed with its ×.
  final VoidCallback? onClose;

  /// The agent's conversation, which a sub-agent's peek reads.
  final AgentChat? chat;

  /// A link in a sub-agent's conversation.
  final void Function(String text, String? href, String title)? onTapLink;

  /// "Open" on a sub-agent's peek: the sub-agents down to it, for a tab.
  final void Function(List<String> chain)? onOpenSubTab;

  /// "Stop" on a running sub-agent.
  final void Function(PanelSubAgent sub)? onStopSub;
  final AgentGit? git;

  /// "Open in Git": Git mode on this project, with [file] (as git names it) if
  /// one is given. Null where there is no sidebar to show it in.
  final void Function(String? file)? onOpenInGit;
  final PeekRequest? request;

  /// Opens the file in the editor, as a tab or a page.
  final void Function(String path, int? line) onOpenFull;

  /// A file was peeked: for the recently opened list.
  final void Function(String path) onPeeked;

  /// Fills a page of its own, as on a phone: no rail, no resizing.
  final bool fullPage;

  /// The window has no room for the panel beside the conversation: it is its
  /// rail whatever the saved state, which stays as it was, and a press on it
  /// goes to [onUnfold] to show the panel some other way.
  final bool folded;
  final VoidCallback? onUnfold;

  /// What the window can spare a peek that widens the panel.
  final double room;

  /// A phone's Details: the sections one under another for the sheet to
  /// scroll, and no peek. A file goes to [onOpenFull], a change to
  /// [onOpenDiff] and a sub-agent to [onOpenSubTab].
  final bool details;
  final void Function(GitFile file)? onOpenDiff;

  /// Where set, the sub-agents and the changed files are listed by the right
  /// panel's Agent tab, which this opens, and not here.
  final VoidCallback? onAgentTab;

  @override
  State<AgentRightPanel> createState() => _AgentRightPanelState();
}

class _AgentRightPanelState extends State<AgentRightPanel> {
  final List<_Peek> _peeks = [];
  String? _current;

  /// The sub-agent peeked at, under the ones it was reached through.
  final List<String> _subs = [];
  int _handled = 0;

  /// The file row last clicked, until a second click can no longer follow: a
  /// double-click opens the file as a tab. Watched here rather than by the row,
  /// which the first click replaces with the peek.
  ({String path, Offset at})? _clicked;
  Timer? _clickTimer;
  Offset _pressed = Offset.zero;

  void _press(PointerDownEvent e) {
    _pressed = e.position;
    final c = _clicked;
    if (c == null || (e.position - c.at).distance > kDoubleTapSlop) return;
    _clickTimer?.cancel();
    _clicked = null;
    widget.onOpenFull(c.path, null);
  }

  void _clickFile(String path) {
    if (widget.details) return widget.onOpenFull(path, null);
    _clickTimer?.cancel();
    _clicked = (path: path, at: _pressed);
    _clickTimer = Timer(kDoubleTapTimeout, () => _clicked = null);
    _openFile(path);
  }

  /// FILES lists what was read, what was changed being the Agent tab's.
  List<SessionFile> get _files => widget.onAgentTab == null
      ? widget.files
      : [
          for (final f in widget.files)
            if (!f.edited) f,
        ];

  /// A section with nothing left in it goes, heading and count.
  bool get _showsFiles =>
      widget.onAgentTab == null ||
      _files.isNotEmpty ||
      widget.recent.isNotEmpty;

  bool get _showsAgents => widget.onAgentTab == null || widget.peers.isNotEmpty;

  _Peek? get _peek {
    for (final p in _peeks) {
      if (p.id == _current) return p;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    agentLayout.addListener(_changed);
    widget.git?.addListener(_changed);
    _take(widget.request);
  }

  @override
  void didUpdateWidget(AgentRightPanel old) {
    super.didUpdateWidget(old);
    if (old.git != widget.git) {
      old.git?.removeListener(_changed);
      widget.git?.addListener(_changed);
    }
    _take(widget.request);
  }

  @override
  void dispose() {
    _clickTimer?.cancel();
    agentLayout.removeListener(_changed);
    widget.git?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    // A refresh reads the folders again when they are opened.
    if (widget.git?.loading ?? false) _open.clear();
    setState(() {});
  }

  void _take(PeekRequest? r) {
    if (r == null || r.nonce == _handled) return;
    _handled = r.nonce;
    final path = resolveAgentPath(r.path, widget.root);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openFile(path, line: r.line);
    });
  }

  ChangedFile? _changedFor(String path) {
    for (final c in widget.changed) {
      if (c.path == path) return c;
    }
    return null;
  }

  /// The path as git status names it: under the project's folder.
  String _relative(String path) {
    final root = widget.root.endsWith('/') ? widget.root : '${widget.root}/';
    return path.startsWith(root) ? path.substring(root.length) : path;
  }

  bool _knownDir(String path) {
    if (path.endsWith('/')) return true;
    final s = widget.git?.status;
    if (s == null) return false;
    final rel = _relative(path);
    return s.files.any((f) => f.isDir && f.path == rel);
  }

  void _openFile(String path, {int? line}) {
    if (widget.details) return widget.onOpenFull(path, line);
    final change = _changedFor(path);
    final dir = _knownDir(path);
    if (dir && path.endsWith('/')) path = path.substring(0, path.length - 1);
    final existing = _peeks.where((p) => p.id == 'file:$path').firstOrNull;
    final peek =
        existing ??
        (_Peek(
          _Kind.file,
          path,
          line: line,
          view: change != null && line == null ? _View.changes : _View.full,
        )..seenEdits = change?.edits.length ?? 0);
    if (existing == null) {
      _peeks.add(peek);
    } else if (line != null) {
      peek
        ..line = line
        ..view = _View.full;
    }
    if (dir) peek.isDir = true;
    _show(peek);
    // Only a file that was read is a recent one: never a folder.
    if (!peek.isDir && peek.view != _View.full) {
      widget.onPeeked(path);
    } else if (!peek.isDir) {
      final read = peek.full ??= widget.browser.readText(path);
      unawaited(
        read.then(
          (_) {
            if (mounted && !peek.isDir) widget.onPeeked(path);
          },
          onError: (Object e) {
            if (mounted && _isDirError(e)) setState(() => peek.isDir = true);
          },
        ),
      );
    }
  }

  static bool _isDirError(Object e) =>
      e is FileBrowserException && e.message.startsWith('That is a directory');

  void _openDiff(GitFile file) {
    final path = resolveAgentPath(file.path, widget.root);
    if (file.untracked) return _openFile(path);
    if (widget.details) return widget.onOpenDiff?.call(file);
    final id = 'diff:$path';
    final peek =
        _peeks.where((p) => p.id == id).firstOrNull ??
        (_Peek(_Kind.diff, path, git: file, view: _View.diff)
          ..diff = widget.git?.diff(file.path));
    if (!_peeks.contains(peek)) _peeks.add(peek);
    _show(peek);
  }

  void _show(_Peek peek) {
    setState(() {
      _subs.clear();
      _current = peek.id;
    });
    _bringBack();
  }

  void _openSub(String id) {
    if (widget.details) return widget.onOpenSubTab?.call([id]);
    setState(() => _subs.add(id));
    _bringBack();
  }

  void _bringBack() {
    // From the rail the panel comes back at its normal width.
    if (agentLayout.panel == AgentPanelState.minimized && !widget.fullPage) {
      unawaited(agentLayout.setPanel(AgentPanelState.normal));
    }
  }

  void _close(_Peek peek) {
    setState(() {
      final i = _peeks.indexOf(peek);
      _peeks.remove(peek);
      if (_current == peek.id) {
        _current = _peeks.isEmpty
            ? null
            : _peeks[(i - 1).clamp(0, _peeks.length - 1)].id;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    if (widget.details) return _details(p);
    final state = agentLayout.panel;
    if (!widget.fullPage &&
        (widget.folded || state == AgentPanelState.minimized)) {
      return _rail(p);
    }
    final chat = widget.chat;
    final subbed = _subs.isNotEmpty && chat != null;
    final peeking = subbed || _peek != null;
    final screen = MediaQuery.sizeOf(context).width;
    final width = widget.fullPage
        ? null
        : state == AgentPanelState.expanded
        ? screen * 0.5
        : peeking
        ? math.max(
            agentLayout.panelWidth,
            math.min(520.0, math.min(screen * 0.5, widget.room)),
          )
        : agentLayout.panelWidth;
    final body = Container(
      decoration: BoxDecoration(
        color: p.sidebar,
        border: widget.fullPage
            ? null
            : Border(left: BorderSide(color: p.border)),
      ),
      child: Column(
        children: [
          _header(p, peeking && !subbed, subbed ? chat : null),
          Expanded(
            child: subbed
                ? SubAgentView(
                    key: ValueKey('sub-peek-${_subs.last}'),
                    chat: chat,
                    id: _subs.last,
                    footer: true,
                    onTapLink: widget.onTapLink ?? (_, _, _) {},
                    onOpenSub: _openSub,
                  )
                : peeking
                ? _peekBody(p)
                : _sections(p),
          ),
        ],
      ),
    );
    final pressed = Listener(onPointerDown: _press, child: body);
    if (widget.fullPage) return pressed;
    return SizedBox(
      key: const ValueKey('agent-panel'),
      width: width,
      child: Stack(
        children: [
          Positioned.fill(child: pressed),
          if (state == AgentPanelState.normal)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 6,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: GestureDetector(
                  key: const ValueKey('agent-panel-resize'),
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (d) => agentLayout.dragPanelWidth(
                    agentLayout.panelWidth - d.delta.dx,
                  ),
                  onHorizontalDragEnd: (_) => agentLayout.savePanelWidth(),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _details(TermulPalette p) {
    final git = widget.git;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('FILES'),
        ..._fileRows(p),
        _title('AGENTS'),
        ..._agentRows(p),
        if (git != null && git.isRepo) ...[
          _gitHead(git),
          if (git.status!.files.isEmpty)
            _empty('Working tree clean.')
          else
            ..._gitRows(p, git),
        ],
      ],
    );
  }

  Widget _title(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 14, 12, 6),
    child: TuiText(text, size: 11, tone: TuiTextTone.muted),
  );

  // ---- rail -----------------------------------------------------------------

  void _unfold() {
    if (widget.folded) return widget.onUnfold?.call();
    unawaited(agentLayout.setPanel(AgentPanelState.normal));
  }

  Widget _rail(TermulPalette p) {
    final git = widget.git;
    Widget icon(
      String key,
      IconData icon,
      String tip,
      int count,
      VoidCallback onTap,
    ) => Tooltip(
      message: tip,
      child: InkWell(
        key: ValueKey(key),
        onTap: onTap,
        child: SizedBox(
          width: 36,
          height: 44,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(icon, size: 18, color: p.muted),
              if (count > 0)
                Positioned(
                  right: 2,
                  top: 4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: p.accent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$count',
                      style: TextStyle(
                        fontSize: 9,
                        color: p.bg,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return Container(
      key: const ValueKey('agent-panel-rail'),
      width: 36,
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border(left: BorderSide(color: p.border)),
      ),
      child: Column(
        children: [
          if (_showsFiles)
            icon(
              'rail-file',
              Icons.description_outlined,
              'Files',
              _files.length,
              () {
                unawaited(agentLayout.setFileCollapsed(false));
                _unfold();
              },
            ),
          icon(
            'rail-agents',
            Icons.smart_toy_outlined,
            widget.onAgentTab == null ? 'Agents' : 'Sub-agents and changes',
            widget.subAgents
                .where((a) => a.state == SubAgentState.running)
                .length,
            widget.onAgentTab ??
                () {
                  unawaited(agentLayout.setAgentsCollapsed(false));
                  _unfold();
                },
          ),
          if (widget.onAgentTab != null && _showsAgents)
            icon('rail-sessions', Icons.forum_outlined, 'Sessions', 0, () {
              unawaited(agentLayout.setAgentsCollapsed(false));
              _unfold();
            }),
          if (git?.isRepo == true)
            icon(
              'rail-git',
              Icons.commit,
              'Git',
              git!.status!.files.length,
              () {
                unawaited(agentLayout.setGitCollapsed(false));
                _unfold();
              },
            ),
        ],
      ),
    );
  }

  // ---- header ---------------------------------------------------------------

  Widget _header(TermulPalette p, bool peeking, AgentChat? sub) {
    final expanded = agentLayout.panel == AgentPanelState.expanded;
    return Container(
      height: 36,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          if (sub != null)
            IconButton(
              key: const ValueKey('sub-back'),
              tooltip: 'Back',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.arrow_back, size: 16),
              onPressed: () => setState(_subs.removeLast),
            ),
          Expanded(
            child: sub != null
                ? TuiText(
                    subNameOf(sub, _subs.last),
                    size: 12,
                    bold: true,
                    overflow: TextOverflow.ellipsis,
                  )
                : peeking
                ? ListView(
                    scrollDirection: Axis.horizontal,
                    children: [for (final peek in _peeks) _peekTab(p, peek)],
                  )
                : const Padding(
                    padding: EdgeInsets.only(left: 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TuiText(
                        'Working with',
                        size: 12,
                        bold: true,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
          ),
          if (sub != null && widget.onOpenSubTab != null)
            TuiButton(
              key: const ValueKey('sub-open'),
              label: 'Open',
              variant: TuiButtonVariant.secondary,
              logName: 'Agent open sub-agent tab',
              onPressed: () => widget.onOpenSubTab!(List.of(_subs)),
            ),
          if (peeking)
            IconButton(
              tooltip: 'Back to the list',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.list, size: 16),
              onPressed: () => setState(() => _current = null),
            ),
          if (!widget.fullPage) ...[
            IconButton(
              key: const ValueKey('panel-expand'),
              tooltip: expanded ? 'Restore the panel' : 'Expand the panel',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                expanded ? Icons.close_fullscreen : Icons.open_in_full,
                size: 15,
              ),
              onPressed: () => agentLayout.setPanel(
                expanded ? AgentPanelState.normal : AgentPanelState.expanded,
              ),
            ),
            IconButton(
              key: const ValueKey('panel-minimize'),
              tooltip: 'Minimize the panel',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.chevron_right, size: 18),
              onPressed: () => agentLayout.setPanel(AgentPanelState.minimized),
            ),
            IconButton(
              key: const ValueKey('panel-close'),
              tooltip: 'Close the panel',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 16),
              onPressed: () {
                unawaited(agentLayout.setPanel(AgentPanelState.closed));
                widget.onClose?.call();
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _peekTab(TermulPalette p, _Peek peek) {
    final selected = peek.id == _current;
    return InkWell(
      key: ValueKey('peek-tab-${peek.id}'),
      onTap: () => setState(() => _current = peek.id),
      child: Container(
        padding: const EdgeInsets.only(left: 10, right: 2),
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
          children: [
            TuiText(
              peek.kind == _Kind.diff ? '${peek.name} · diff' : peek.name,
              size: 12,
            ),
            IconButton(
              tooltip: 'Close ${peek.name}',
              visualDensity: VisualDensity.compact,
              iconSize: 13,
              icon: const Icon(Icons.close),
              onPressed: () => _close(peek),
            ),
          ],
        ),
      ),
    );
  }

  // ---- the sections ---------------------------------------------------------

  /// FILES and AGENTS over GIT CHANGES, with a divider between that drags.
  Widget _sections(TermulPalette p) {
    final git = widget.git;
    if (git?.isRepo != true) return _working(p);
    final folded = [
      if (_showsFiles) agentLayout.fileCollapsed,
      if (_showsAgents) agentLayout.agentsCollapsed,
    ];
    if (folded.isEmpty) return _gitSection(p, git!);
    return LayoutBuilder(
      builder: (context, box) {
        const head = 32.0;
        const handle = 9.0;
        final h = box.maxHeight;
        final closed = folded.every((c) => c);
        final gc = agentLayout.gitCollapsed;
        final double topH;
        if (closed) {
          topH = head * folded.length;
        } else if (gc) {
          topH = h - head - handle;
        } else {
          topH = (h * agentLayout.panelSplit).clamp(
            math.min(head * 3, h - head * 2 - handle),
            h - head * 2 - handle,
          );
        }
        return Column(
          children: [
            SizedBox(height: topH, child: _working(p)),
            if (!closed && !gc)
              MouseRegion(
                cursor: SystemMouseCursors.resizeRow,
                child: GestureDetector(
                  key: const ValueKey('agent-panel-split'),
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragUpdate: (d) =>
                      agentLayout.dragPanelSplit((topH + d.delta.dy) / h),
                  onVerticalDragEnd: (_) => agentLayout.savePanelSplit(),
                  child: SizedBox(
                    height: handle,
                    child: Center(child: Container(height: 1, color: p.border)),
                  ),
                ),
              )
            else
              Divider(height: 1, color: p.border),
            Expanded(child: _gitSection(p, git!)),
          ],
        );
      },
    );
  }

  /// FILES, then AGENTS. Each scrolls by itself, so a long list of files never
  /// pushes the agents out of sight: they take what they need up to half.
  Widget _working(TermulPalette p) => LayoutBuilder(
    builder: (context, box) {
      final files = !_showsFiles || agentLayout.fileCollapsed;
      final agents = agentLayout.agentsCollapsed;
      const head = 32.0;
      final room = math.max(0.0, box.maxHeight - head * 2);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_showsFiles)
            _sectionHead(
              p,
              'FILES',
              files,
              (v) => agentLayout.setFileCollapsed(v),
              key: const ValueKey('section-file'),
            ),
          if (!files)
            Flexible(
              child: ListView(
                key: const ValueKey('panel-files'),
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 8),
                children: _fileRows(p),
              ),
            ),
          if (_showsAgents)
            _sectionHead(
              p,
              'AGENTS',
              agents,
              (v) => agentLayout.setAgentsCollapsed(v),
              key: const ValueKey('section-agents'),
            ),
          if (_showsAgents && !agents)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: files ? room : room / 2),
              child: ListView(
                key: const ValueKey('panel-agents'),
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 8),
                children: _agentRows(p),
              ),
            ),
        ],
      );
    },
  );

  List<Widget> _fileRows(TermulPalette p) => [
    if (widget.onAgentTab == null && widget.files.isEmpty)
      _empty('Nothing yet.'),
    for (final f in _files)
      _row(
        key: ValueKey('file-row-${f.path}'),
        name: f.name,
        dir: _dir(f.path),
        onTap: () => _clickFile(f.path),
        // What the agent changed shows its lines added and removed, from the
        // same tool calls as v1.
        trailing: switch (_changedFor(f.path)) {
          final c? => _counts(c.added, c.removed),
          null => TuiText(
            f.edited ? 'edited' : 'read',
            size: 10,
            tone: f.edited ? TuiTextTone.green : TuiTextTone.muted,
          ),
        },
      ),
    if (widget.recent.isNotEmpty) _label('Recently opened'),
    for (final r in widget.recent)
      _row(
        key: ValueKey('recent-$r'),
        name: r.split('/').last,
        dir: _dir(r),
        onTap: () => _clickFile(r),
      ),
  ];

  List<Widget> _agentRows(TermulPalette p) => [
    if (widget.onAgentTab == null &&
        widget.subAgents.isEmpty &&
        widget.peers.isEmpty)
      _empty('Nothing yet.'),
    for (final a
        in widget.onAgentTab == null
            ? widget.subAgents
            : const <PanelSubAgent>[])
      _agentRow(
        key: ValueKey('sub-${a.id}'),
        name: a.name,
        kind: 'sub-agent',
        status: a.stopping && a.state == SubAgentState.running
            ? 'stopping…'
            : a.state.name,
        tone: switch (a.state) {
          SubAgentState.running => TuiTextTone.green,
          SubAgentState.failed => TuiTextTone.red,
          SubAgentState.done || SubAgentState.stopped => TuiTextTone.muted,
        },
        line: a.line,
        onTap: widget.chat == null ? null : () => _openSub(a.id),
        action:
            a.state == SubAgentState.running &&
                a.taskId != null &&
                !a.stopping &&
                widget.onStopSub != null
            ? TuiButton(
                key: ValueKey('sub-stop-${a.id}'),
                label: 'Stop',
                variant: TuiButtonVariant.secondary,
                logName: 'Agent stop sub-agent',
                onPressed: () => widget.onStopSub!(a),
              )
            : null,
      ),
    for (final s in widget.peers)
      _agentRow(
        key: ValueKey('peer-${s.peer.name}'),
        name: s.peer.name,
        kind: widget.details && s.agent != null ? '· session ›' : 'session',
        status: s.status,
        tone: s.needsYou ? TuiTextTone.yellow : TuiTextTone.muted,
        line: s.peer.lastPreview,
        link: !widget.details && s.agent != null,
        onTap: s.agent == null || widget.onOpenAgent == null
            ? null
            : () => widget.onOpenAgent!(s.agent!),
      ),
  ];

  Widget _agentRow({
    required Key key,
    required String name,
    required String kind,
    required String status,
    required TuiTextTone tone,
    required String line,
    bool link = false,
    VoidCallback? onTap,
    Widget? action,
  }) => InkWell(
    key: key,
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Flexible(
                child: TuiText(name, size: 12, overflow: TextOverflow.ellipsis),
              ),
              if (link)
                const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: TuiText('↗', size: 11, tone: TuiTextTone.muted),
                ),
              const SizedBox(width: 8),
              TuiText(kind, size: 10, tone: TuiTextTone.dim),
              const Spacer(),
              TuiText(status, size: 10, tone: tone),
            ],
          ),
          if (line.isNotEmpty)
            TuiText(
              line,
              size: 10,
              tone: TuiTextTone.muted,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          if (action != null)
            Align(alignment: Alignment.centerLeft, child: action),
        ],
      ),
    ),
  );

  Widget _sectionHead(
    TermulPalette p,
    String title,
    bool collapsed,
    ValueChanged<bool> onCollapse, {
    String? detail,
    List<Widget> actions = const [],
    Key? key,
  }) => InkWell(
    key: key,
    onTap: () => onCollapse(!collapsed),
    child: Container(
      height: 32,
      padding: const EdgeInsets.only(left: 10, right: 2),
      child: Row(
        children: [
          TuiText(collapsed ? '▸' : '▾', size: 12, tone: TuiTextTone.muted),
          const SizedBox(width: 8),
          TuiText(title, size: 11, tone: TuiTextTone.muted),
          if (detail != null) ...[
            const SizedBox(width: 8),
            Expanded(
              child: TuiText(detail, size: 11, overflow: TextOverflow.ellipsis),
            ),
          ] else
            const Spacer(),
          ...actions,
        ],
      ),
    ),
  );

  Widget _gitSection(TermulPalette p, AgentGit git) {
    final collapsed = agentLayout.gitCollapsed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _gitHead(git),
        if (!collapsed)
          Expanded(
            child: git.status!.files.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(12),
                    child: _empty('Working tree clean.'),
                  )
                : ListView(children: _gitRows(p, git)),
          ),
      ],
    );
  }

  Widget _gitHead(AgentGit git) {
    final p = TermulThemeData.of(context).palette;
    final collapsed = !widget.details && agentLayout.gitCollapsed;
    final s = git.status!;
    final sync = [
      if (s.ahead > 0) '↑${s.ahead}',
      if (s.behind > 0) '↓${s.behind}',
    ].join(' ');
    return _sectionHead(
      p,
      'GIT CHANGES',
      collapsed,
      (v) => agentLayout.setGitCollapsed(v),
      key: const ValueKey('section-git'),
      detail: '${s.branch}${sync.isEmpty ? '' : '  $sync'}',
      actions: [
        if (widget.onOpenInGit case final open?)
          IconButton(
            key: const ValueKey('git-open'),
            tooltip: 'Open in Git',
            visualDensity: VisualDensity.compact,
            iconSize: 15,
            icon: const Icon(Icons.open_in_new),
            onPressed: () => open(null),
          ),
        IconButton(
          key: const ValueKey('git-refresh'),
          tooltip: 'Refresh',
          visualDensity: VisualDensity.compact,
          iconSize: 15,
          icon: git.loading
              ? const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                )
              : const Icon(Icons.refresh),
          onPressed: git.refresh,
        ),
      ],
    );
  }

  List<Widget> _gitRows(TermulPalette p, AgentGit git) {
    final edited = {for (final c in widget.changed) c.path};
    bool mine(String path) =>
        edited.contains(resolveAgentPath(path, widget.root));
    return [
      for (final f in git.status!.files) ...[
        if (f.isDir)
          ..._folderRows(p, git, f)
        else if (f.isSubmodule)
          _row(
            key: ValueKey('git-${f.path}'),
            name: f.name,
            dir: _dir(f.path),
            lead: f.mark,
            onTap: null,
            trailing: const TuiText(
              'submodule',
              size: 10,
              tone: TuiTextTone.muted,
            ),
          )
        else
          _row(
            key: ValueKey('git-${f.path}'),
            name: f.name,
            dir: _dir(f.path),
            lead: f.mark,
            mine: mine(f.path),
            onTap: () => _openDiff(f),
            trailing: f.untracked
                ? const TuiText('new', size: 10, tone: TuiTextTone.cyan)
                : _counts(f.added, f.removed),
          ),
      ],
    ];
  }

  /// The folders of the Git list that are open: their files are read on the
  /// first tap and again after a Refresh.
  final _open = <String, Future<GitDirListing>>{};

  /// An untracked folder as a folder, `name/`, that opens inline on a tap to
  /// the files under it, and a file there peeks.
  List<Widget> _folderRows(TermulPalette p, AgentGit git, GitFile f) {
    final listing = _open[f.path];
    return [
      _row(
        key: ValueKey('git-${f.path}'),
        name: '${f.name}/',
        dir: _dir(f.path),
        icon: Icon(
          listing == null ? Icons.folder_outlined : Icons.folder_open_outlined,
          size: 14,
          color: p.muted,
        ),
        onTap: () => setState(() {
          if (listing == null) {
            _open[f.path] = git.list(f.path);
          } else {
            _open.remove(f.path);
          }
        }),
        trailing: const TuiText('new', size: 10, tone: TuiTextTone.cyan),
      ),
      if (listing != null)
        FutureBuilder<GitDirListing>(
          future: listing,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(34, 2, 12, 6),
                child: const TuiText(
                  'Reading the folder…',
                  size: 11,
                  tone: TuiTextTone.muted,
                ),
              );
            }
            if (snap.hasError) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(34, 2, 12, 6),
                child: TuiText(
                  '${snap.error}',
                  size: 11,
                  tone: TuiTextTone.red,
                ),
              );
            }
            return _folderFiles(snap.data!);
          },
        ),
    ];
  }

  Widget _folderFiles(GitDirListing l) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final path in l.files)
        _row(
          key: ValueKey('git-file-$path'),
          name: path.split('/').last,
          dir: '',
          indent: 22,
          onTap: () => _openFile(resolveAgentPath(path, widget.root)),
        ),
      if (l.more > 0)
        Padding(
          key: const ValueKey('git-more'),
          padding: const EdgeInsets.fromLTRB(34, 2, 12, 6),
          child: TuiText('+${l.more} more', size: 11, tone: TuiTextTone.muted),
        ),
    ],
  );

  String _dir(String path) {
    final i = path.lastIndexOf('/');
    return i <= 0 ? '' : path.substring(0, i);
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
    child: TuiText(text, size: 11, tone: TuiTextTone.muted),
  );

  Widget _empty(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
    child: TuiText(text, size: 11, tone: TuiTextTone.dim),
  );

  Widget _counts(int? a, int? r) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (a != null) TuiText('+$a', size: 11, tone: TuiTextTone.green),
      if (a != null && r != null) const SizedBox(width: 4),
      if (r != null) TuiText('−$r', size: 11, tone: TuiTextTone.red),
    ],
  );

  Widget _row({
    required Key key,
    required String name,
    required String dir,
    required VoidCallback? onTap,
    Widget? trailing,
    String? lead,
    Widget? icon,
    double indent = 0,
    bool mine = false,
  }) => InkWell(
    key: key,
    onTap: onTap,
    child: Padding(
      padding: EdgeInsets.fromLTRB(12 + indent, 6, 12, 6),
      child: Row(
        children: [
          if (icon != null) ...[
            SizedBox(width: 14, child: icon),
            const SizedBox(width: 4),
          ],
          if (lead != null) ...[
            SizedBox(
              width: 14,
              child: TuiText(lead, size: 11, tone: TuiTextTone.yellow),
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TuiText(name, size: 12, overflow: TextOverflow.ellipsis),
                if (dir.isNotEmpty)
                  TuiText(
                    dir,
                    size: 10,
                    tone: TuiTextTone.muted,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          if (mine)
            const Padding(
              padding: EdgeInsets.only(right: 6),
              child: Tooltip(
                message: 'Edited by this agent',
                child: Icon(Icons.smart_toy_outlined, size: 12),
              ),
            ),
          ?trailing,
        ],
      ),
    ),
  );

  // ---- the peek -------------------------------------------------------------

  Widget _peekBody(TermulPalette p) {
    final peek = _peek!;
    final change = peek.kind == _Kind.file ? _changedFor(peek.path) : null;
    final stale = change != null && change.edits.length > peek.seenEdits;
    // The change git lists that this peek shows.
    final changed = widget.git?.status?.files
        .where((f) => resolveAgentPath(f.path, widget.root) == peek.path)
        .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      key: ValueKey('peek-${peek.id}'),
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: p.border)),
          ),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (change != null)
                _toggle('Agent changes', peek.view == _View.changes, () {
                  setState(() => peek.view = _View.changes);
                }),
              if (peek.kind == _Kind.diff)
                _toggle('Diff', peek.view == _View.diff, () {
                  setState(() => peek.view = _View.diff);
                }),
              _toggle(
                'Full file',
                peek.view == _View.full,
                () => setState(() => peek.view = _View.full),
              ),
              TuiButton(
                label: 'Open full',
                variant: TuiButtonVariant.secondary,
                logName: 'Agent open full',
                onPressed: () => widget.onOpenFull(peek.path, peek.line),
              ),
              if (widget.onOpenInGit case final open? when changed != null)
                TuiButton(
                  label: 'Open in Git',
                  variant: TuiButtonVariant.secondary,
                  logName: 'Agent open in Git',
                  onPressed: () => open(changed.path),
                ),
            ],
          ),
        ),
        if (stale)
          Container(
            key: const ValueKey('peek-banner'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: p.selection,
            child: Row(
              children: [
                const Expanded(
                  child: TuiText(
                    'Changed by the agent · reload',
                    size: 11,
                    tone: TuiTextTone.yellow,
                  ),
                ),
                TuiButton(
                  label: 'Reload',
                  variant: TuiButtonVariant.secondary,
                  logName: 'Agent reload peek',
                  onPressed: () => setState(() {
                    peek
                      ..seenEdits = change.edits.length
                      ..full = null;
                  }),
                ),
              ],
            ),
          ),
        Expanded(child: _viewOf(p, peek, change)),
      ],
    );
  }

  Widget _toggle(String label, bool on, VoidCallback onTap) => TuiButton(
    label: label,
    variant: on ? TuiButtonVariant.primary : TuiButtonVariant.secondary,
    logName: 'Agent peek view',
    onPressed: onTap,
  );

  Widget _viewOf(TermulPalette p, _Peek peek, ChangedFile? change) {
    switch (peek.view) {
      case _View.changes:
        return _ChangesView(edits: change?.edits ?? const []);
      case _View.diff:
        return FutureBuilder<String>(
          future: peek.diff,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(
                child: TuiText('Reading the diff…', tone: TuiTextTone.muted),
              );
            }
            if (snap.hasError) {
              return Center(
                child: TuiText('${snap.error}', tone: TuiTextTone.red),
              );
            }
            final text = snap.data ?? '';
            return text.trim().isEmpty
                ? const Center(
                    child: TuiText(
                      'No changes against HEAD.',
                      tone: TuiTextTone.muted,
                    ),
                  )
                : _DiffText(text: text);
          },
        );
      case _View.full:
        if (peek.isDir) return _dirView(p, peek);
        peek.full ??= widget.browser.readText(peek.path);
        return FutureBuilder<RemoteText>(
          key: ValueKey('${peek.id}-${identityHashCode(peek.full)}'),
          future: peek.full,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(
                child: TuiText('Reading the file…', tone: TuiTextTone.muted),
              );
            }
            if (snap.hasError) {
              if (_isDirError(snap.error!)) return _dirView(p, peek);
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: TuiText('${snap.error}', tone: TuiTextTone.red),
                ),
              );
            }
            return _FileText(text: snap.data!.text, line: peek.line);
          },
        );
    }
  }
}

extension on _AgentRightPanelState {
  /// A folder's listing in the peek: what git sees under it.
  Widget _dirView(TermulPalette p, _Peek peek) {
    final git = widget.git;
    if (git == null || !git.isRepo) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: TuiText('${peek.name}/ is a folder.', tone: TuiTextTone.muted),
        ),
      );
    }
    peek.listing ??= git.list(_relative(peek.path));
    return FutureBuilder<GitDirListing>(
      key: ValueKey('${peek.id}-dir'),
      future: peek.listing,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Center(
            child: TuiText('Reading the folder…', tone: TuiTextTone.muted),
          );
        }
        if (snap.hasError) {
          return Center(child: TuiText('${snap.error}', tone: TuiTextTone.red));
        }
        final l = snap.data!;
        if (l.files.isEmpty) {
          return Center(
            child: TuiText(
              '${peek.name}/ has no changed files.',
              tone: TuiTextTone.muted,
            ),
          );
        }
        return ListView(
          key: const ValueKey('peek-folder'),
          children: [_folderFiles(l)],
        );
      },
    );
  }
}

const _lineHeight = 18.0;

TextStyle _mono(BuildContext context, {Color? color}) => TextStyle(
  fontFamily: TermulFonts.mono,
  fontSize: 12,
  height: _lineHeight / 12,
  color: color ?? TermulThemeData.of(context).palette.text,
);

/// A file read-only with line numbers, scrolled to [line] and marking it.
class _FileText extends StatefulWidget {
  const _FileText({required this.text, this.line});
  final String text;
  final int? line;

  @override
  State<_FileText> createState() => _FileTextState();
}

class _FileTextState extends State<_FileText> {
  late final List<String> _lines = widget.text.split('\n');
  late final ScrollController _scroll = ScrollController(
    initialScrollOffset: widget.line == null
        ? 0
        : ((widget.line! - 6).clamp(0, _lines.length) * _lineHeight),
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final width = '${_lines.length}'.length;
    return Scrollbar(
      controller: _scroll,
      child: ListView.builder(
        key: const ValueKey('peek-file'),
        controller: _scroll,
        itemExtent: _lineHeight,
        itemCount: _lines.length,
        itemBuilder: (context, i) {
          final at = widget.line == i + 1;
          return Container(
            color: at ? p.selection : null,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                SizedBox(
                  width: width * 8.0 + 10,
                  child: Text(
                    '${i + 1}',
                    textAlign: TextAlign.right,
                    style: _mono(context, color: p.dim),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _lines[i],
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.clip,
                    style: _mono(context),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// What the agent changed in a file, edit by edit: what was there in red, what
/// is there now in green.
class _ChangesView extends StatelessWidget {
  const _ChangesView({required this.edits});
  final List<FileEdit> edits;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    if (edits.isEmpty) {
      return const Center(
        child: TuiText('No changes.', tone: TuiTextTone.muted),
      );
    }
    return ListView(
      key: const ValueKey('peek-changes'),
      padding: const EdgeInsets.all(8),
      children: [
        for (final (i, e) in edits.indexed) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 4),
            child: TuiText(
              edits.length == 1
                  ? 'Change'
                  : 'Change ${i + 1} of ${edits.length}',
              size: 11,
              tone: TuiTextTone.muted,
            ),
          ),
          for (final l
              in e.before.isEmpty ? const <String>[] : e.before.split('\n'))
            _line('-', l, p.red, context),
          for (final l
              in e.after.isEmpty ? const <String>[] : e.after.split('\n'))
            _line('+', l, p.green, context),
        ],
      ],
    );
  }

  Widget _line(String mark, String text, Color color, BuildContext context) =>
      Container(
        color: color.withValues(alpha: 0.12),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 14,
              child: Text(mark, style: _mono(context, color: color)),
            ),
            Expanded(child: Text(text, style: _mono(context))),
          ],
        ),
      );
}

/// A unified diff as git printed it, its lines coloured.
class _DiffText extends StatelessWidget {
  const _DiffText({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final lines = text.split('\n');
    return ListView.builder(
      key: const ValueKey('peek-diff'),
      padding: const EdgeInsets.all(8),
      itemCount: lines.length,
      itemBuilder: (context, i) {
        final l = lines[i];
        // The design's peek: a changed line whole in its colour on its wash,
        // a hunk's header quiet with none.
        final (ink, wash) = l.startsWith('+') && !l.startsWith('+++')
            ? (p.green, TermulDiff.added(p))
            : l.startsWith('-') && !l.startsWith('---')
            ? (p.red, TermulDiff.removed(p))
            : l.startsWith('@@')
            ? (TermulDiff.hunk(p), null)
            : (p.muted, null);
        return Container(
          color: wash,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text(l.isEmpty ? ' ' : l, style: _mono(context, color: ink)),
        );
      },
    );
  }
}
