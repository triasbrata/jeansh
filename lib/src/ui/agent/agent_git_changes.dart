/// The project's git changes, on a phone's Details and on the Files page. In a
/// window with the right panel its Git tab lists them.
library;

import 'package:flutter/material.dart';

import '../../agent/agent_files.dart';
import '../../agent/agent_git.dart';
import '../termul/components.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../v2/agent_tab.dart' show sidebarGitOf;
import '../v2/sidebar_row.dart';

class AgentGitChanges extends StatefulWidget {
  const AgentGitChanges({
    super.key,
    required this.git,
    required this.root,
    required this.changed,
    required this.shut,
    required this.onDiff,
    required this.onOpen,
    this.onOpenInGit,
    this.touch = false,
  });

  /// A work tree already read.
  final AgentGit git;

  /// The project's folder, which [git] names its files under.
  final String root;

  /// What the agent changed, marked on its row.
  final List<ChangedFile> changed;
  final Set<String> shut;

  /// A change's diff against HEAD.
  final void Function(GitFile file) onDiff;

  /// A file that has no diff yet.
  final void Function(String path) onOpen;

  /// Git mode on this project; null where there is no sidebar to show it in.
  final VoidCallback? onOpenInGit;
  final bool touch;

  @override
  State<AgentGitChanges> createState() => _AgentGitChangesState();
}

class _AgentGitChangesState extends State<AgentGitChanges> {
  static const _name = 'Git changes';

  /// The untracked folders that are open: their files are read on the first
  /// tap and again after a Refresh.
  final _open = <String, Future<GitDirListing>>{};

  TermulPalette get _p => TermulThemeData.of(context).palette;

  @override
  void initState() {
    super.initState();
    widget.git.addListener(_reading);
  }

  @override
  void didUpdateWidget(AgentGitChanges old) {
    super.didUpdateWidget(old);
    if (old.git == widget.git) return;
    old.git.removeListener(_reading);
    widget.git.addListener(_reading);
    _open.clear();
  }

  @override
  void dispose() {
    widget.git.removeListener(_reading);
    super.dispose();
  }

  void _reading() {
    if (widget.git.loading && mounted) setState(_open.clear);
  }

  @override
  Widget build(BuildContext context) {
    final git = widget.git;
    final s = git.status!;
    final open = !widget.shut.contains(_name);
    final sync = [
      if (s.ahead > 0) '↑${s.ahead}',
      if (s.behind > 0) '↓${s.behind}',
    ].join(' ');
    final edited = {for (final c in widget.changed) c.path};
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SidebarRow(
          key: const ValueKey('section-git'),
          label: '$_name (${s.files.length})',
          chevron: open ? SidebarChevron.open : SidebarChevron.closed,
          bold: true,
          tone: _p.muted,
          detail: '${s.branch}${sync.isEmpty ? '' : '  $sync'}',
          detailYields: true,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.onOpenInGit case final openInGit?)
                SidebarAction(
                  key: const ValueKey('git-open'),
                  icon: Icons.open_in_new,
                  tooltip: 'Open in Git',
                  logName: 'Agent open in Git',
                  touch: widget.touch,
                  onPressed: openInGit,
                ),
              if (git.loading)
                const SidebarSpinner()
              else
                SidebarAction(
                  key: const ValueKey('git-refresh'),
                  icon: Icons.refresh,
                  tooltip: 'Refresh',
                  logName: 'Agent git refresh',
                  touch: widget.touch,
                  onPressed: git.refresh,
                ),
            ],
          ),
          logName: 'Agent tab section',
          touch: widget.touch,
          onTap: () => setState(() {
            if (!widget.shut.remove(_name)) widget.shut.add(_name);
          }),
        ),
        if (open && s.files.isEmpty)
          const Padding(
            padding: EdgeInsets.all(8),
            child: TuiText(
              'Working tree clean.',
              size: 12,
              tone: TuiTextTone.muted,
            ),
          ),
        if (open)
          for (final file in s.files)
            if (file.isDir)
              ..._folder(file)
            else
              _file(
                file,
                mine: edited.contains(resolveAgentPath(file.path, widget.root)),
              ),
        const SizedBox(height: 8),
      ],
    );
  }

  String? _dir(String path) {
    final cut = path.lastIndexOf('/');
    return cut > 0 ? path.substring(0, cut) : null;
  }

  Widget _file(GitFile file, {required bool mine}) => SidebarRow(
    key: ValueKey('git-${file.path}'),
    label: file.name,
    icon: Icons.insert_drive_file_outlined,
    detail: _dir(file.path),
    detailYields: true,
    beforeMark: file.isSubmodule
        ? const TuiText('submodule', size: 11, tone: TuiTextTone.muted)
        : file.untracked
        ? null
        : SidebarLines(file.added, file.removed, zeros: true),
    git: sidebarGitOf(file),
    byAgent: mine,
    logName: 'Agent git file',
    touch: widget.touch,
    onTap: file.isSubmodule
        ? null
        : file.untracked
        ? () => widget.onOpen(resolveAgentPath(file.path, widget.root))
        : () => widget.onDiff(file),
  );

  /// An untracked folder as a folder, `name/`, that opens in place to the
  /// files under it.
  List<Widget> _folder(GitFile file) {
    final path = file.path;
    final listing = _open[file.path];
    return [
      SidebarRow(
        key: ValueKey('git-${file.path}'),
        label: '${file.name}/',
        chevron: listing == null ? SidebarChevron.closed : SidebarChevron.open,
        icon: Icons.folder_outlined,
        detail: _dir(path),
        detailYields: true,
        git: SidebarGit.added,
        logName: 'Agent git folder',
        touch: widget.touch,
        onTap: () => setState(() {
          if (listing == null) {
            _open[file.path] = widget.git.list(file.path);
          } else {
            _open.remove(file.path);
          }
        }),
      ),
      if (listing != null)
        FutureBuilder<GitDirListing>(
          future: listing,
          builder: (context, snap) {
            Widget note(String text, {TuiTextTone tone = TuiTextTone.muted}) =>
                Padding(
                  padding: const EdgeInsets.fromLTRB(30, 2, 8, 6),
                  child: TuiText(text, size: 11, tone: tone),
                );
            if (snap.connectionState != ConnectionState.done) {
              return note('Reading the folder…');
            }
            if (snap.hasError) {
              return note('${snap.error}', tone: TuiTextTone.red);
            }
            final found = snap.data!;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final name in found.files)
                  SidebarRow(
                    key: ValueKey('git-file-$name'),
                    label: name.split('/').last,
                    depth: 1,
                    icon: Icons.insert_drive_file_outlined,
                    logName: 'Agent git file',
                    touch: widget.touch,
                    onTap: () =>
                        widget.onOpen(resolveAgentPath(name, widget.root)),
                  ),
                if (found.more > 0) note('+${found.more} more'),
              ],
            );
          },
        ),
    ];
  }
}
