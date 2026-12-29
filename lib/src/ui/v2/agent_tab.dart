/// The right panel's Agent tab (#1094): the sub-agents of the agent on screen
/// and the files its conversation changed. The agent views read them already;
/// this only draws what they hold.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_background.dart' show SubAgentState;
import '../../agent/agent_files.dart';
import '../../agent/agent_git.dart';
import '../../agent/agent_working.dart';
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
    required this.changed,
    required this.root,
    this.gitFiles = const [],
    required this.onOpenSub,
    required this.onStop,
    required this.onDiff,
    required this.onFull,
    this.onOpenInGit,
  });

  final List<PanelSubAgent> subAgents;
  final List<ChangedFile> changed;

  /// The project's folder, which git names [gitFiles] under.
  final String root;
  final List<GitFile> gitFiles;

  final void Function(PanelSubAgent sub) onOpenSub;
  final void Function(PanelSubAgent sub) onStop;

  /// The agent's own edits to a changed file, as a diff.
  final void Function(ChangedFile file) onDiff;
  final void Function(ChangedFile file) onFull;

  /// Git mode on the file, as git names it; null where there is no sidebar.
  final void Function(String file)? onOpenInGit;
}

/// An agent view, as the Agent tab reads it.
abstract interface class AgentPaneSource {
  /// Told when what [agentPane] gives may have changed.
  Listenable get paneChanges;

  /// Null for an agent this view does not know.
  AgentPane? agentPane(String workspaceId, String tabId);
}

/// The agent views of one window, a host each.
class AgentPanes extends ChangeNotifier {
  final _sources = <String, AgentPaneSource>{};

  /// The sections folded shut, kept while the window is.
  final shut = <String>{};

  /// Opens the right panel on the Agent tab.
  VoidCallback? onShow;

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

  void show() => onShow?.call();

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

/// Sub-agents over Changed files, each folding.
class AgentTabBody extends StatefulWidget {
  const AgentTabBody({
    super.key,
    required this.pane,
    required this.shut,
    this.touch = false,
  });

  final AgentPane pane;
  final Set<String> shut;

  /// Rows for a finger, their stop button always in sight.
  final bool touch;

  @override
  State<AgentTabBody> createState() => _AgentTabBodyState();
}

class _AgentTabBodyState extends State<AgentTabBody> {
  TermulPalette get _p => TermulThemeData.of(context).palette;

  @override
  Widget build(BuildContext context) {
    final pane = widget.pane;
    return ListView(
      key: const ValueKey('agent-tab'),
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      children: [
        ..._section(
          'Sub-agents',
          pane.subAgents.length,
          'No sub-agents yet',
          () => [for (final sub in pane.subAgents) _sub(sub)],
        ),
        ..._section(
          'Changed files',
          pane.changed.length,
          'No files changed yet',
          () => [for (final file in pane.changed) _file(file)],
        ),
      ],
    );
  }

  List<Widget> _section(
    String name,
    int count,
    String empty,
    List<Widget> Function() rows,
  ) {
    final open = !widget.shut.contains(name);
    return [
      SidebarRow(
        label: '$name ($count)',
        chevron: open ? SidebarChevron.open : SidebarChevron.closed,
        bold: true,
        tone: _p.muted,
        logName: 'Agent tab section',
        touch: widget.touch,
        onTap: () => setState(() {
          if (!widget.shut.remove(name)) widget.shut.add(name);
        }),
      ),
      if (open && count == 0)
        Padding(
          padding: const EdgeInsets.all(8),
          child: TuiText(empty, size: 12, tone: TuiTextTone.muted),
        ),
      if (open) ...rows(),
      const SizedBox(height: 8),
    ];
  }

  Widget _sub(PanelSubAgent sub) {
    final running = sub.state == SubAgentState.running;
    final stop = running && sub.taskId != null && !sub.stopping
        ? SidebarAction(
            key: ValueKey('sub-stop-${sub.id}'),
            icon: Icons.stop_rounded,
            tooltip: 'Stop ${sub.name}',
            logName: 'Agent stop sub-agent',
            touch: widget.touch,
            onPressed: () => widget.pane.onStop(sub),
          )
        : null;
    return SidebarRow(
      key: ValueKey('sub-${sub.id}'),
      label: sub.name,
      icon: Icons.auto_awesome,
      bold: true,
      detail: sub.stopping && running ? 'stopping…' : sub.state.name,
      detailDot: switch (sub.state) {
        SubAgentState.running => _p.green,
        SubAgentState.failed => _p.red,
        SubAgentState.done || SubAgentState.stopped => _p.dim,
      },
      subtitle: sub.line.isEmpty
          ? null
          : TuiText(
              sub.line,
              size: 11,
              tone: TuiTextTone.muted,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      // A finger has no pointer to bring the button out.
      trailing: widget.touch ? stop : null,
      hoverActions: widget.touch ? null : stop,
      logName: 'Agent sub-agent',
      touch: widget.touch,
      onTap: () => widget.pane.onOpenSub(sub),
    );
  }

  Widget _file(ChangedFile file) {
    final root = widget.pane.root.endsWith('/')
        ? widget.pane.root
        : '${widget.pane.root}/';
    final path = file.path.startsWith(root)
        ? file.path.substring(root.length)
        : file.path;
    // As git names it, or the new folder it sits in.
    final git = widget.pane.gitFiles
        .where((f) => f.isDir ? path.startsWith(f.path) : f.path == path)
        .firstOrNull;
    final said = git == null
        ? SidebarGit.modified
        : git.untracked
        ? SidebarGit.added
        : switch (git.mark) {
            'A' => SidebarGit.added,
            'D' => SidebarGit.deleted,
            'R' => SidebarGit.renamed,
            'C' => SidebarGit.copied,
            '!' => SidebarGit.conflicted,
            _ => SidebarGit.modified,
          };
    final cut = path.lastIndexOf('/');
    void menu(Offset at) => unawaited(
      showModeActions(context, at, [
        TuiMenuItem(
          value: () => widget.pane.onFull(file),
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
