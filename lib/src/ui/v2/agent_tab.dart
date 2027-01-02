/// What the right panel says of the agent on screen: the Agent tab's
/// sub-agents, sessions and changed files (#1094, #1102), and the Files tab's
/// files it used. A phone has the same, on the panel's page over its agent
/// screen (#1284). The agent views read them already; this only draws what they
/// hold.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_files.dart';
import '../../agent/agent_git.dart';
import '../../agent/agent_peers.dart';
import '../../agent/agent_working.dart';
import '../../agent/message_time.dart';
import '../../git/git_diff.dart';
import '../../session/session_manager.dart' show LiveSession;
import '../right_click.dart';
import '../termul/components.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import 'home_mode.dart' show showModeActions;
import 'sidebar_row.dart';

/// One agent's two lists, and what a row of them does.
class AgentPane {
  const AgentPane({
    required this.subAgents,
    this.peers = const [],
    required this.changed,
    this.read = const [],
    this.recent = const [],
    required this.root,
    this.gitFiles = const [],
    required this.onOpenSub,
    required this.onStop,
    required this.onOpenAgent,
    required this.onOpenPeer,
    this.onBringPeer,
    required this.onDiff,
    required this.onOpen,
    this.onOpenInGit,
    this.needsYou = false,
    this.busControls,
    this.tail,
  });

  /// The agent waits for an answer.
  final bool needsYou;

  /// Optional Worker Bus Pause/Resume and Stop All Workers kill-switch card.
  final Widget? busControls;

  /// Under Changed files: on a phone, what runs in the background and what is
  /// scheduled, which a window has in its dock.
  final Widget? tail;

  final List<PanelSubAgent> subAgents;

  /// The sessions the agent talks with, newest first.
  final List<PanelPeer> peers;
  final List<ChangedFile> changed;

  /// The files it read and left as they were, and those opened from it lately.
  final List<String> read;
  final List<String> recent;

  /// The project's folder, which git names [gitFiles] under.
  final String root;
  final List<GitFile> gitFiles;

  final void Function(PanelSubAgent sub) onOpenSub;
  final void Function(PanelSubAgent sub) onStop;

  /// Goes to a session that is one of the sidebar's agents.
  final void Function(AgentRef agent) onOpenAgent;

  /// Shows the messages with a session that is not one of them.
  final void Function(AgentPeer peer) onOpenPeer;

  /// Brings such a session into Wren (#1147), from its row's menu.
  final void Function(AgentPeer peer)? onBringPeer;

  /// The agent's own edits to a changed file, as a diff.
  final void Function(ChangedFile file) onDiff;

  /// A file in a tab.
  final void Function(String path) onOpen;

  /// Git mode on the file, as git names it; null where there is no sidebar.
  final void Function(String file)? onOpenInGit;

  /// Whether there is anything for [AgentUsedSection] to list.
  bool get used => read.isNotEmpty || recent.isNotEmpty;

  /// [path] as it reads from the project's folder.
  String under(String path) {
    final from = root.endsWith('/') ? root : '$root/';
    return path.startsWith(from) ? path.substring(from.length) : path;
  }
}

/// What git says of an agent's changed file, as a row's letter.
SidebarGit sidebarGitOf(GitFile file) => file.untracked
    ? SidebarGit.added
    : switch (file.mark) {
        'A' => SidebarGit.added,
        'D' => SidebarGit.deleted,
        'R' => SidebarGit.renamed,
        'C' => SidebarGit.copied,
        '!' => SidebarGit.conflicted,
        _ => SidebarGit.modified,
      };

/// An agent view, as the Agent tab reads it.
abstract interface class AgentPaneSource {
  /// Told when what [agentPane] gives may have changed.
  Listenable get paneChanges;

  /// Whether the agent is still one of the host's.
  bool hasAgent(String wsId, String tabId);

  /// Null for an agent this view does not know.
  AgentPane? agentPane(String workspaceId, String tabId);
}

/// What a phone's agent screen asks its shell for: the panel as a page over
/// [context], for the agent [tabId] of [workspaceId] on [hostId] (#1284).
typedef AgentPanelAsk = ({
  BuildContext context,
  String hostId,
  String workspaceId,
  String tabId,
  String Function() title,
  AgentPaneSource source,

  /// The agent's own connection, and what says one of its turns ended.
  LiveSession session,
  Listenable turns,

  /// A file of that host and a diff, as screens over the page.
  void Function(String path, {int? line, String? highlight}) openFile,
  void Function(GitDiff diff) openDiff,

  /// Leaves the page and the agent screen, for what opens in a tab.
  VoidCallback leave,
});

/// The agent views of one window, a host each.
class AgentPanes extends ChangeNotifier {
  final _sources = <String, AgentPaneSource>{};

  /// The sections folded shut, kept while the window is.
  final shut = <String>{};

  /// Shows or shuts the right panel, for the agent view's shortcut.
  VoidCallback? onToggle;

  /// Whether the panel is a page over the views, as in a narrow window.
  bool Function()? isPage;

  bool _telling = false;
  bool _disposed = false;

  void add(String hostId, AgentPaneSource source) {
    if (identical(_sources[hostId], source)) return;
    _sources[hostId]?.paneChanges.removeListener(_changed);
    _sources[hostId] = source;
    source.paneChanges.addListener(_changed);
    _changed();
  }

  void remove(AgentPaneSource source) {
    _sources.removeWhere((_, s) => identical(s, source));
    source.paneChanges.removeListener(_changed);
    _changed();
  }

  AgentPane? pane(String hostId, String workspaceId, String tabId) =>
      _sources[hostId]?.agentPane(workspaceId, tabId);

  void toggle() => onToggle?.call();

  bool get paged => isPage?.call() ?? false;

  /// After what is going on: a view comes and goes while the tree is built.
  void _changed() {
    if (_telling || _disposed) return;
    _telling = true;
    scheduleMicrotask(() {
      _telling = false;
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Gives the sections under it their own set of the ones folded shut, where a
/// place keeps its folds apart, as Files does for each workspace.
class SectionFolds extends InheritedWidget {
  const SectionFolds({super.key, required this.shut, required super.child});

  final Set<String> shut;

  @override
  bool updateShouldNotify(SectionFolds old) => !identical(old.shut, shut);
}

/// One folding list of the agent's, its count in its heading. Where its height
/// is bounded, the heading stays and the rows scroll under it.
class _Section extends StatefulWidget {
  const _Section({
    required this.name,
    required this.count,
    required this.shut,
    this.empty,
    required this.rows,
    required this.touch,
  });

  final String name;
  final int count;
  final Set<String> shut;

  /// What it says with nothing in it.
  final String? empty;
  final List<Widget> rows;
  final bool touch;

  @override
  State<_Section> createState() => _SectionState();
}

class _SectionState extends State<_Section> {
  @override
  Widget build(BuildContext context) {
    final name = widget.name;
    final shut =
        context.dependOnInheritedWidgetOfExactType<SectionFolds>()?.shut ??
        widget.shut;
    final open = !shut.contains(name);
    final rows = [
      if (widget.count == 0 && widget.empty != null)
        Padding(
          padding: const EdgeInsets.all(8),
          child: TuiText(widget.empty!, size: 12, tone: TuiTextTone.muted),
        ),
      ...widget.rows,
    ];
    Widget column(bool bounded) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SidebarRow(
          label: '$name (${widget.count})',
          chevron: open ? SidebarChevron.open : SidebarChevron.closed,
          bold: true,
          tone: TermulThemeData.of(context).palette.muted,
          logName: 'Agent tab section',
          touch: widget.touch,
          onTap: () => setState(() {
            if (!shut.remove(name)) shut.add(name);
          }),
        ),
        if (open && bounded)
          Flexible(
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows,
              ),
            ),
          )
        else if (open)
          ...rows,
        const SizedBox(height: 8),
      ],
    );
    return LayoutBuilder(
      builder: (context, room) => column(room.hasBoundedHeight),
    );
  }
}

/// The files the agent read and those opened from it lately, under the Files
/// tab's tree.
class AgentUsedSection extends StatelessWidget {
  const AgentUsedSection({
    super.key,
    required this.pane,
    required this.shut,
    this.touch = false,
  });

  static const name = 'Used by this agent';

  final AgentPane pane;
  final Set<String> shut;
  final bool touch;

  Widget _file(String key, String path) {
    final under = pane.under(path);
    final cut = under.lastIndexOf('/');
    return SidebarRow(
      key: ValueKey(key),
      label: under.substring(cut + 1),
      icon: Icons.insert_drive_file_outlined,
      detail: cut > 0 ? under.substring(0, cut) : null,
      detailYields: true,
      logName: 'Agent used file',
      touch: touch,
      onTap: () => pane.onOpen(path),
    );
  }

  @override
  Widget build(BuildContext context) => _Section(
    name: name,
    count: pane.read.length + pane.recent.length,
    shut: shut,
    touch: touch,
    rows: [
      for (final path in pane.read) _file('used-$path', path),
      if (pane.recent.isNotEmpty)
        const Padding(
          padding: EdgeInsets.fromLTRB(8, 6, 8, 2),
          child: TuiText('Recently opened', size: 11, tone: TuiTextTone.muted),
        ),
      for (final path in pane.recent) _file('recent-$path', path),
    ],
  );
}

/// Sub-agents, Working with and Changed files, each folding.
class AgentTabBody extends StatefulWidget {
  const AgentTabBody({
    super.key,
    required this.pane,
    required this.shut,
    this.touch = false,
  });

  final AgentPane pane;
  final Set<String> shut;

  /// Rows and buttons sized for a finger.
  final bool touch;

  @override
  State<AgentTabBody> createState() => _AgentTabBodyState();
}

class _AgentTabBodyState extends State<AgentTabBody> {
  TermulPalette get _p => TermulThemeData.of(context).palette;

  @override
  Widget build(BuildContext context) {
    final pane = widget.pane;
    final names = <String>{};
    final sections = [
      _Section(
        name: 'Sub-agents',
        count: pane.subAgents.length,
        shut: widget.shut,
        empty: 'No sub-agents running',
        rows: [for (final sub in pane.subAgents) _sub(sub)],
        touch: widget.touch,
      ),
      if (pane.peers.isNotEmpty)
        _Section(
          name: 'Working with',
          count: pane.peers.length,
          shut: widget.shut,
          rows: [
            ?pane.busControls,
            for (final peer in pane.peers)
              // Two sessions nobody named read the same.
              _peer(peer, keyed: names.add(peer.peer.name)),
          ],
          touch: widget.touch,
        ),
      _Section(
        name: 'Changed files',
        count: pane.changed.length,
        shut: widget.shut,
        empty: 'No files changed yet',
        rows: [for (final file in pane.changed) _file(file)],
        touch: widget.touch,
      ),
      ?pane.tail,
    ];
    return ListView(
      key: const ValueKey('agent-tab'),
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      children: sections,
    );
  }

  Widget _peer(PanelPeer s, {required bool keyed}) {
    final agent = s.agent;
    final at = s.peer.lastAt;
    // Which way, when, and the newest message's start.
    final line = [
      switch (s.peer.direction) {
        PeerDirection.incoming => 'received',
        PeerDirection.outgoing => 'sent',
        PeerDirection.both => 'both',
      },
      if (at != null) shortWhen(at, messageNow()),
      if (s.peer.lastPreview.isNotEmpty) s.peer.lastPreview,
    ].join(' · ');
    void open() => agent == null
        ? widget.pane.onOpenPeer(s.peer)
        : widget.pane.onOpenAgent(agent);
    // One Wren does not run can be brought in, where it has a name to be
    // found by.
    final bring = s.outside && s.peer.name != peersUnnamed
        ? widget.pane.onBringPeer
        : null;
    void menu(Offset at) => unawaited(
      showModeActions(context, at, [
        TuiMenuItem(
          value: open,
          label: 'Open',
          leading: Icon(Icons.open_in_new, color: _p.dim),
          logName: 'Agent session open',
        ),
        TuiMenuItem(
          value: () => bring!(s.peer),
          label: 'Bring into Wren',
          leading: Icon(Icons.move_to_inbox_outlined, color: _p.dim),
          logName: 'Agent session bring into Wren',
        ),
      ], sheet: false),
    );
    final row = SidebarRow(
      label: s.peer.name,
      icon: Icons.forum_outlined,
      // Nothing is said where two agents share the name.
      detail: agent != null
          ? s.status
          : s.outside
          ? 'not in Wren'
          : null,
      detailDot: agent == null
          ? null
          : s.needsYou
          ? _p.yellow
          : s.status == 'working'
          ? _p.green
          : _p.dim,
      subtitle: TuiText(
        line,
        size: 11,
        tone: TuiTextTone.muted,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      // One of the sidebar's agents is gone to; another's messages are shown.
      mark: agent == null ? null : '↗',
      markLabel: agent == null ? null : 'opens the agent',
      logName: 'Agent session',
      touch: widget.touch,
      onTap: open,
    );
    return GestureDetector(
      // The outer widget, as a sub-agent's row.
      key: keyed ? ValueKey('peer-${s.peer.name}') : null,
      onSecondaryTapUp: bring == null ? null : rightClick(menu),
      onLongPressStart: bring == null
          ? null
          : (details) => menu(details.globalPosition),
      child: row,
    );
  }

  Widget _sub(PanelSubAgent sub) {
    void open() => widget.pane.onOpenSub(sub);
    void stop() => widget.pane.onStop(sub);
    void menu(Offset at) => unawaited(
      showModeActions(context, at, [
        TuiMenuItem(
          value: open,
          label: 'Open',
          leading: Icon(Icons.open_in_new, color: _p.dim),
          logName: 'Agent open sub-agent',
        ),
        if (sub.canStop)
          TuiMenuItem(
            value: stop,
            label: 'Stop sub-agent…',
            leading: Icon(Icons.close, color: _p.dim),
            logName: 'Agent stop sub-agent',
          ),
      ], sheet: false),
    );
    return GestureDetector(
      // The outer widget: a row keeps the keyboard and a held press when
      // another comes or goes.
      key: ValueKey('sub-${sub.id}'),
      onSecondaryTapUp: rightClick(menu),
      onLongPressStart: (details) => menu(details.globalPosition),
      child: SidebarRow(
        label: sub.name,
        icon: Icons.auto_awesome,
        bold: true,
        detail: sub.type,
        // The type gives way before what it was asked to do.
        detailYields: true,
        subtitle: sub.line.isEmpty
            ? null
            : TuiText(
                sub.line,
                size: 11,
                tone: TuiTextTone.muted,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
        trailing: sub.stopping
            ? const TuiText('stopping…', size: 11, tone: TuiTextTone.muted)
            : sub.canStop
            ? SidebarAction(
                key: ValueKey('sub-stop-${sub.id}'),
                icon: Icons.close,
                tooltip: 'Stop ${sub.name}',
                logName: 'Agent stop sub-agent',
                touch: widget.touch,
                onPressed: stop,
              )
            : null,
        logName: 'Agent sub-agent',
        touch: widget.touch,
        onTap: open,
      ),
    );
  }

  Widget _file(ChangedFile file) {
    final path = widget.pane.under(file.path);
    // As git names it, or the new folder it sits in.
    final git = widget.pane.gitFiles
        .where((f) => f.isDir ? path.startsWith(f.path) : f.path == path)
        .firstOrNull;
    final said = git == null ? SidebarGit.modified : sidebarGitOf(git);
    final cut = path.lastIndexOf('/');
    void menu(Offset at) => unawaited(
      showModeActions(context, at, [
        TuiMenuItem(
          value: () => widget.pane.onOpen(file.path),
          label: 'Full file',
          leading: Icon(Icons.description_outlined, color: _p.dim),
          logName: 'Agent open full',
        ),
        if (widget.pane.onOpenInGit case final open? when git != null)
          TuiMenuItem(
            value: () => open(git.path),
            label: 'Open in Git',
            leading: Icon(Icons.account_tree_outlined, color: _p.dim),
            logName: 'Agent open in Git',
          ),
      ], sheet: false),
    );
    return GestureDetector(
      onSecondaryTapUp: rightClick(menu),
      onLongPressStart: (details) => menu(details.globalPosition),
      child: SidebarRow(
        key: ValueKey('changed-${file.path}'),
        label: path.substring(cut + 1),
        icon: Icons.insert_drive_file_outlined,
        detail: cut > 0 ? path.substring(0, cut) : null,
        detailYields: true,
        beforeMark: SidebarLines(file.added, file.removed, zeros: true),
        git: said,
        markLabel: said.name,
        logName: 'Agent changed file',
        touch: widget.touch,
        onTap: () => widget.pane.onDiff(file),
      ),
    );
  }
}
