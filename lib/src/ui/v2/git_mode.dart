import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../files/file_browser.dart' show RemotePath;
import '../../files/home_walk.dart' show skippedNote;
import '../../git/git_diff.dart';
import '../../git/git_repo.dart';
import '../../telemetry/tap_log.dart';
import '../right_click.dart';
import '../termul/components.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../toast.dart';
import 'git_controller.dart';
import 'home_mode.dart' show forFinger, showModeActions;
import 'menu_sheet.dart';
import 'sidebar_row.dart';

export 'git_controller.dart';

/// One project of the workspace, as Git mode lists it.
typedef GitProject = ({
  GitModeController controller,

  /// The project's name; null to be named for the repository, or else the
  /// folder, as a followed terminal's Git is.
  String? title,

  /// The project the sidebar is on, whose section starts open.
  bool picked,

  /// Takes a terminal to the repository's folder; null leaves the button out.
  void Function(String folder)? onOpenTerminal,
});

/// What Git mode remembers of its list while the window is.
class GitViewState extends ChangeNotifier {
  /// Where the list was scrolled to.
  double scroll = 0;

  /// The sections folded or unfolded by hand.
  final _open = <Object, bool>{};

  /// Order in which repositories were picked in Wren (higher = more recent).
  final Map<String, int> recentUsed = {};
  int _useTick = 0;

  bool? isOpen(Object section) => _open[section];

  void setOpen(Object section, bool open) {
    _open[section] = open;
    notifyListeners();
  }

  /// Marks [root] (and its [mainRoot], if a worktree) as recently used.
  void recordUsed(String root, {String? mainRoot}) {
    final tick = ++_useTick;
    recentUsed[root] = tick;
    if (mainRoot != null) recentUsed[mainRoot] = tick;
  }
}

/// Builds the repository menu entries: one row per main repository with its
/// worktrees folded under `"Worktrees (N)"`, closed at first except for the
/// current repository (and automatically open while searching).
///
/// Main repositories are ordered: current first, then recently used in Wren,
/// then alphabetical by name. Within a repo's worktrees: worktrees with
/// changes or with an active agent of this workspace first, then alphabetical.
@visibleForTesting
List<TuiPickerEntry<String>> buildRepoPickerEntries({
  required List<GitRepo> repos,
  required GitRepo? current,
  String currentBranch = '',
  Map<String, int> recentUsed = const {},
  Set<String> dirtyRoots = const {},
  Set<String> agentRoots = const {},
  Set<String> editedFiles = const {},
}) {
  final currentRoot = current?.root;
  final currentMainRoot = current?.mainRoot ?? currentRoot;

  final byRoot = <String, GitRepo>{for (final r in repos) r.root: r};
  final mains = <GitRepo>[];
  final worktreesByMain = <String, List<GitRepo>>{};

  for (final repo in repos) {
    final main = repo.mainRoot;
    if (main == null || !byRoot.containsKey(main)) {
      mains.add(repo);
    } else {
      (worktreesByMain[main] ??= []).add(repo);
    }
  }

  bool isWorktreeHot(GitRepo wt) {
    if (dirtyRoots.contains(wt.root)) return true;
    final prefix = wt.root.endsWith('/') ? wt.root : '${wt.root}/';
    for (final path in agentRoots) {
      if (path == wt.root || path.startsWith(prefix)) return true;
    }
    for (final file in editedFiles) {
      if (file == wt.root || file.startsWith(prefix)) return true;
    }
    return false;
  }

  int usedRank(GitRepo main) {
    var best = recentUsed[main.root] ?? 0;
    for (final wt in worktreesByMain[main.root] ?? const <GitRepo>[]) {
      final rank = recentUsed[wt.root] ?? 0;
      if (rank > best) best = rank;
    }
    return best;
  }

  int byName(GitRepo a, GitRepo b) {
    final cmp = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return cmp != 0 ? cmp : a.root.compareTo(b.root);
  }

  mains.sort((a, b) {
    final aCur = a.root == currentMainRoot;
    final bCur = b.root == currentMainRoot;
    if (aCur != bCur) return aCur ? -1 : 1;
    final aUsed = usedRank(a);
    final bUsed = usedRank(b);
    if (aUsed != bUsed) return bUsed.compareTo(aUsed);
    return byName(a, b);
  });

  String? branchOf(GitRepo repo) =>
      repo.root == currentRoot && currentBranch.isNotEmpty
      ? currentBranch
      : repo.worktreeBranch;

  return [
    const TuiPickerHeader<String>('Repositories'),
    for (final main in mains)
      () {
        final wts = List<GitRepo>.of(worktreesByMain[main.root] ?? const []);
        wts.sort((a, b) {
          final aHot = isWorktreeHot(a);
          final bHot = isWorktreeHot(b);
          if (aHot != bHot) return aHot ? -1 : 1;
          return byName(a, b);
        });
        final mainBranch = branchOf(main);
        return TuiPickerItem<String>(
          value: main.root,
          label: main.name,
          detail: mainBranch,
          searchText: main.root,
          checked: main.root == currentRoot,
          subGroup: wts.isEmpty
              ? null
              : TuiPickerFold<String>(
                  id: 'wt:${main.root}',
                  label: 'Worktrees (${wts.length})',
                  initialOpen: main.root == currentMainRoot,
                  openOnSearch: true,
                  indent: 1,
                  children: [
                    for (final wt in wts)
                      TuiPickerItem<String>(
                        value: wt.root,
                        label: wt.name,
                        detail: branchOf(wt),
                        searchText: wt.root,
                        checked: wt.root == currentRoot,
                        indent: 1,
                      ),
                  ],
                ),
        );
      }(),
  ];
}

/// Maximum number of non-current recent local branches shown under
/// `Current & Recent`.
const _recentBranchLimit = 5;

/// Builds the branch menu entries grouped into **Current & Recent** (by last
/// commit), **Local**, and **Remote** (closed at first, opens automatically
/// while searching), with tracked remote branches deduped.
@visibleForTesting
List<TuiPickerEntry<VoidCallback>> buildBranchPickerEntries({
  required List<GitBranch> branches,
  required void Function(GitBranch branch) pick,
  required bool Function(GitBranch branch) chosen,
  required String logName,
  List<TuiPickerEntry<VoidCallback>> leading = const [],
}) {
  final local = <GitBranch>[];
  final remote = <GitBranch>[];
  final trackedRemotes = <String>{};

  for (final branch in branches) {
    if (branch.ref.startsWith('refs/remotes/')) {
      remote.add(branch);
    } else {
      local.add(branch);
      if (branch.upstream case final up?) trackedRemotes.add(up);
    }
  }

  // Dedupe remote branches already tracked by a local branch.
  final untrackedRemote = [
    for (final branch in remote)
      if (!trackedRemotes.contains(branch.ref)) branch,
  ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  final current = local.where((b) => b.current).toList();
  final otherLocal = local.where((b) => !b.current).toList();

  // Recent non-current local branches by last commit timestamp descending.
  final withDates =
      [
        for (final b in otherLocal)
          if (b.committedAt != null) b,
      ]..sort((a, b) {
        final cmp = b.committedAt!.compareTo(a.committedAt!);
        return cmp != 0
            ? cmp
            : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
  final recent = withDates.take(_recentBranchLimit).toList();
  final recentRefs = {
    for (final b in current) b.ref,
    for (final b in recent) b.ref,
  };

  final restLocal = [
    for (final b in otherLocal)
      if (!recentRefs.contains(b.ref)) b,
  ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  final currentAndRecent = [...current, ...recent];

  TuiPickerItem<VoidCallback> item(GitBranch branch) => TuiPickerItem(
    value: () => pick(branch),
    label: branch.name,
    leading: const Icon(Icons.account_tree_outlined),
    checked: chosen(branch),
    middleEllipsis: true,
    tooltip: branch.name,
    logName: logName,
  );

  return [
    ...leading,
    if (currentAndRecent.isNotEmpty) ...[
      const TuiPickerHeader<VoidCallback>('Current & Recent'),
      for (final branch in currentAndRecent) item(branch),
    ],
    if (restLocal.isNotEmpty) ...[
      const TuiPickerHeader<VoidCallback>('Local'),
      for (final branch in restLocal) item(branch),
    ],
    if (untrackedRemote.isNotEmpty)
      TuiPickerFold<VoidCallback>(
        id: 'remote',
        label: 'Remote (${untrackedRemote.length})',
        initialOpen: false,
        openOnSearch: true,
        children: [for (final branch in untrackedRemote) item(branch)],
      ),
  ];
}

/// The projects of one checkout: one section.
class _Section {
  _Section(this.projects);

  final List<GitProject> projects;

  GitProject get first => projects.first;
  GitModeController get git => first.controller;

  /// What its fold is remembered by.
  Object get key => git.checkout ?? git;

  bool get picked => projects.any((p) => p.picked);

  String get name => first.title ?? RemotePath.basename(git.folder);

  /// What the header calls what is looked at: a folder picked is not the
  /// project, whose name would be wrong over it.
  String header({required bool ofRepo}) => ofRepo || git.picked
      ? git.repo?.name ?? (git.picked ? RemotePath.basename(git.folder) : name)
      : name;

  /// The projects looking in a folder the person picked, one a controller:
  /// that folder may be in another project's checkout, and they then share
  /// this section.
  Iterable<GitProject> get away => {
    for (final p in projects)
      if (p.controller.picked) p.controller: p,
  }.values;
}

/// The sidebar's Git mode, the one place to commit: for each repository of
/// [projects], the branch, what is ahead and behind, a box to commit from, what
/// is staged and changed, and the history. A change or a commit tapped opens its
/// diff in a tab. It says nothing of where it stands, the sidebar or elsewhere.
class GitMode extends StatefulWidget {
  const GitMode({
    super.key,
    required this.projects,
    required this.view,
    required this.hostName,
    required this.connected,
    this.connecting = false,
    this.keepsList = false,
    required this.onRetry,
    required this.onOpenDiff,
    this.onRefresh,
    this.activeKey,
    this.phone = false,
    this.onPanel,
    this.canInit = true,
    this.edited = const {},
    this.agentRoots = const {},
    this.onPickFolder,
    this.onClose,
  });

  /// One or more. With one there is nothing to fold.
  final List<GitProject> projects;
  final GitViewState view;
  final String hostName;
  final bool connected;

  /// What was last read stays on screen while not [connected], its actions
  /// off, under a line that says so.
  final bool keepsList;

  /// A connection is being made: the header above says so.
  final bool connecting;

  /// Connects the host again.
  final Future<void> Function() onRetry;
  final void Function(GitDiff diff) onOpenDiff;

  /// Refresh was asked for, ahead of the read it starts.
  final VoidCallback? onRefresh;

  /// Whether a folder under no repository is offered one.
  final bool canInit;

  /// Asks for another folder to look from, where the search was cut short;
  /// null leaves the button out.
  final void Function(GitModeController git)? onPickFolder;

  /// The files the agent on screen changed, their rows marked.
  final Set<String> edited;

  /// Folders with an active agent of this workspace, prioritized in worktree
  /// ordering.
  final Set<String> agentRoots;

  /// The key of the diff tab showing, whose row is marked.
  final String? activeKey;

  /// The phone's layout: the body of a whole screen, rows and buttons sized
  /// for a finger, and a sheet from the bottom for each menu and question.
  final bool phone;

  /// Opens the terminal's own Git panel; null leaves the button out.
  final VoidCallback? onPanel;

  /// Shuts the drawer the list is in; null leaves the button out. With one
  /// project only, whose header it is in.
  final VoidCallback? onClose;

  @override
  State<GitMode> createState() => _GitModeState();
}

class _GitModeState extends State<GitMode> {
  late final ScrollController _scroll = ScrollController(
    initialScrollOffset: widget.view.scroll,
    keepScrollOffset: false,
  )..addListener(() => widget.view.scroll = _scroll.offset);

  @override
  void dispose() {
    _scroll.dispose();
    // Its listener is gone by now, with the widgets under this one.
    for (final project in widget.projects) {
      project.controller.release();
    }
    super.dispose();
  }

  /// A menu under [anchor], or on a phone a sheet.
  Future<T?> _choose<T>(BuildContext anchor, List<TuiMenuEntry<T>> entries) =>
      widget.phone
      ? showMenuSheet<T>(context, entries)
      : showTuiMenu<T>(context, anchor: anchor, entries: entries);

  @override
  void initState() {
    super.initState();
    _read(widget.projects);
  }

  @override
  void didUpdateWidget(GitMode old) {
    super.didUpdateWidget(old);
    final back = widget.connected && !old.connected;
    // All of them on a reconnect, else what is new here or newly picked.
    _read([
      for (final project in widget.projects)
        if (back ||
            !old.projects.any(
              (was) =>
                  was.controller == project.controller &&
                  (was.picked || !project.picked),
            ))
          project,
    ]);
  }

  /// After the frame: a read tells its listeners at once, which a build
  /// cannot take. Each is on its own, so that a repository slow to answer or
  /// failing holds up no other.
  void _read(List<GitProject> projects) {
    if (projects.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.connected) return;
      // The one on show first: the others may have to wait behind it.
      for (final git in {
        for (final p in projects.where((p) => p.picked)) p.controller,
        for (final p in projects) p.controller,
      }) {
        unawaited(git.refresh());
      }
    });
  }

  Future<void> _say(Future<String?> change) async {
    final why = await change;
    if (why != null && mounted) {
      showToast(context, why, type: TuiToastType.error);
    }
  }

  /// Nothing can be changed now.
  bool _busy(GitModeController git) => git.acting || !widget.connected;

  TermulPalette get _p => TermulThemeData.of(context).palette;
  TextStyle get _small => Theme.of(context).textTheme.bodySmall!;

  /// One section a checkout, in the order of the projects.
  List<_Section> _sections() {
    final found = <Object, _Section>{};
    for (final project in widget.projects) {
      final key = project.controller.checkout ?? project.controller;
      (found[key] ??= _Section([])).projects.add(project);
    }
    return [...found.values];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.view,
      for (final project in widget.projects) project.controller,
    ]),
    builder: (context, _) {
      final several = widget.projects.length > 1;
      final sections = _sections();
      final kept =
          widget.keepsList &&
          !widget.connected &&
          sections.any((s) => s.git.loaded && s.git.repo != null);
      final offline = kept ? null : _offline();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!several && (kept || widget.connected || !widget.connecting))
            _header(sections.first),
          if (kept)
            SidebarRow(
              label: widget.connecting
                  ? 'Reconnecting to ${widget.hostName}…'
                  : 'Not connected. Reconnect',
              icon: Icons.warning_amber_rounded,
              touch: widget.phone,
              logName: 'Retry',
              onTap: widget.connecting
                  ? null
                  : () => unawaited(widget.onRetry()),
            ),
          Expanded(
            child: CustomScrollView(
              controller: _scroll,
              slivers: [
                if (offline != null)
                  SliverList.list(children: [offline])
                else
                  // A sliver each, so that rows arriving in one leave another's
                  // message box as it was.
                  for (final section in sections)
                    SliverList.list(
                      key: ObjectKey(section.git),
                      children: several
                          ? _folding(section)
                          : _body(section, indented: false),
                    ),
                const SliverToBoxAdapter(child: SizedBox(height: 8)),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget? _offline() {
    if (widget.connected) return null;
    if (widget.connecting) {
      return GitHostCard.connecting(hostName: widget.hostName);
    }
    return _Card(
      phone: widget.phone,
      icon: Icons.warning_amber_rounded,
      title: 'Could not read Git status',
      detail:
          '${widget.hostName} is not connected. Retry reconnects, then reads '
          'the status again.',
      action: 'Retry',
      alarm: true,
      onPressed: () => unawaited(widget.onRetry()),
    );
  }

  /// A section of several: its header, then what is under it when open.
  List<Widget> _folding(_Section section) {
    final git = section.git;
    // One just sent to another folder is open, whatever its checkout is now.
    final open =
        widget.view.isOpen(section.key) ??
        (section.picked || section.away.isNotEmpty);
    // Named for its repository where one stands for several projects, or a
    // folder holds several.
    final ofRepo = section.projects.length > 1 || git.repos.length > 1;
    final wrong = git.readError != null
        ? 'Could not read'
        : git.notRepository
        ? (git.gone
              ? 'Folder not found'
              : git.cut
              ? 'Search cut short'
              : 'Not a repository')
        : null;
    return [
      TuiRepoHeader(
        name: section.header(ofRepo: ofRepo),
        open: open,
        touch: widget.phone,
        onToggle: () => widget.view.setOpen(section.key, !open),
        onPickName: open && git.repos.length > 1 && widget.connected
            ? (anchor) => unawaited(_pickRepo(anchor, git))
            : null,
        chip: open
            ? null
            : wrong != null
            ? Text(
                wrong,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _small.copyWith(
                  color: git.readError != null ? _p.red : _p.dim,
                ),
              )
            : git.loaded && git.repo != null
            ? _branchChip(section, TuiBranchChipStyle.compact)
            : null,
        trailing: [if (open) ..._actions(section) else ..._folded(section)],
      ),
      if (open) ...[
        if (git.loaded && git.repo != null && !git.naming && wrong == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(_indent, 2, 4, 2),
            child: Row(
              children: [
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 170),
                    child: _branchChip(section, TuiBranchChipStyle.compact),
                  ),
                ),
                const SizedBox(width: 6),
                ?_syncButton(section),
              ],
            ),
          ),
        ..._body(section, indented: true),
        const SizedBox(height: 8),
      ],
    ];
  }

  static const double _indent = SidebarRow.indent;

  /// What a folded section says at its right end: what there is to sync, and
  /// how many files have changed. Each has its own room, so that they line up.
  List<Widget> _folded(_Section section) {
    final git = section.git;
    return [
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48),
        child: Align(
          alignment: Alignment.centerLeft,
          widthFactor: 1,
          child: git.loaded ? _syncButton(section) : null,
        ),
      ),
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 22),
        child: Center(
          widthFactor: 1,
          child: git.reading && !git.loaded
              ? const SidebarSpinner(size: 14)
              : TuiCountBadge(count: git.filesIn(git.status), pill: true),
        ),
      ),
    ];
  }

  /// The one repository's header: whose Git this is, and what to do with it.
  Widget _header(_Section section) {
    final git = section.git;
    final several = git.repos.length > 1;
    final ofRepo = several || section.first.title == null;
    final label = Text(
      'Git · ${section.header(ofRepo: ofRepo)}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: _small.copyWith(color: _p.muted, fontWeight: FontWeight.w700),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
      child: Row(
        children: [
          Expanded(
            child: !several
                ? label
                : Builder(
                    builder: (anchor) => Semantics(
                      container: true,
                      button: true,
                      enabled: widget.connected,
                      label: 'Repository',
                      child: InkWell(
                        onTap: widget.connected
                            ? () => unawaited(_pickRepo(anchor, git))
                            : null,
                        child: forFinger(
                          touch: widget.phone,
                          Row(
                            children: [
                              Flexible(child: label),
                              Icon(
                                Icons.keyboard_arrow_down,
                                size: 14,
                                color: _p.dim,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
          ..._actions(section),
          if (widget.onClose case final close?)
            SidebarAction(
              icon: Icons.close,
              tooltip: 'Close',
              logName: 'Close',
              touch: widget.phone,
              onPressed: close,
            ),
        ],
      ),
    );
  }

  /// The buttons of a section's header: the terminal, the panel, and the menu.
  List<Widget> _actions(_Section section) {
    final git = section.git;
    return [
      if ((section.first.onOpenTerminal, git.repo) case (
        final open?,
        final repo?,
      ))
        SidebarAction(
          icon: Icons.terminal,
          tooltip: 'Open in terminal',
          logName: 'Git open in terminal',
          touch: widget.phone,
          onPressed: widget.connected ? () => open(repo.root) : null,
        ),
      if (widget.onPanel case final panel?)
        SidebarAction(
          icon: Icons.view_sidebar_outlined,
          tooltip: 'Open Git panel',
          logName: 'Git panel',
          touch: widget.phone,
          onPressed: panel,
        ),
      if (git.reading)
        SizedBox.square(
          dimension: widget.phone ? SidebarRow.touchHeight : 24,
          child: const Center(child: SidebarSpinner(size: 14)),
        ),
      Builder(
        builder: (anchor) => SidebarAction(
          icon: Icons.more_vert,
          tooltip: 'Git actions',
          logName: 'Git actions',
          touch: widget.phone,
          onPressed: () => unawaited(_menu(anchor, section)),
        ),
      ),
    ];
  }

  Future<void> _menu(BuildContext anchor, _Section section) async {
    final git = section.git;
    final idle = !_busy(git);
    final ready = idle && git.loaded && git.repo != null;
    final picked = await _choose<VoidCallback>(anchor, [
      TuiMenuItem(
        value: () => _refresh(section),
        label: 'Refresh',
        enabled: idle,
        logName: 'Refresh git',
      ),
      TuiMenuItem(
        value: () {
          if (anchor.mounted) {
            unawaited(_pickBranch(anchor, section, create: false));
          }
        },
        label: 'Switch branch…',
        enabled: ready,
        logName: 'Branch',
      ),
      TuiMenuItem(
        value: git.startBranch,
        label: 'New branch…',
        enabled: ready,
        logName: 'New branch',
      ),
      const TuiMenuDivider(),
      TuiMenuItem(
        value: () => git.showHistory(!git.history),
        label: 'History',
        shortcut: git.history ? '✓' : null,
        checked: git.history,
        enabled: git.loaded && git.repo != null,
        logName: 'History',
      ),
    ]);
    picked?.call();
  }

  void _refresh(_Section section) {
    widget.onRefresh?.call();
    for (final git in {for (final p in section.projects) p.controller}) {
      unawaited(git.refresh(fetch: true));
    }
  }

  Future<void> _pickRepo(BuildContext anchor, GitModeController git) async {
    final recentUsed = <String, int>{
      ...widget.view.recentUsed,
      ...git.recentUsed,
    };
    final dirtyRoots = <String>{
      ...git.dirtyRoots,
      for (final project in widget.projects) ...[
        ...project.controller.dirtyRoots,
        if (project.controller.repo case final repo?
            when project.controller.status.isNotEmpty)
          repo.root,
      ],
    };
    final entries = buildRepoPickerEntries(
      repos: git.repos,
      current: git.repo,
      currentBranch: git.branch,
      recentUsed: recentUsed,
      dirtyRoots: dirtyRoots,
      agentRoots: widget.agentRoots,
      editedFiles: widget.edited,
    );
    final picked = await showTuiPickerMenu<String>(
      context,
      anchor: anchor,
      phone: widget.phone,
      searchHint: 'Search repositories and worktrees',
      entries: entries,
    );
    if (picked != null) {
      final repo = git.repos.where((r) => r.root == picked).firstOrNull;
      widget.view.recordUsed(picked, mainRoot: repo?.mainRoot);
      git.pick(picked);
    }
  }

  /// What stands under a section's header.
  List<Widget> _body(_Section section, {required bool indented}) {
    final git = section.git;
    // The project's name is in the label, and is not for the log.
    final back = [
      for (final project in section.away)
        (
          label: 'Back to ${project.title ?? 'the terminal\'s folder'}',
          logName: 'Git back to own folder',
          onPressed: widget.connected ? project.controller.lookBack : null,
        ),
    ];
    final pick = [
      if (widget.onPickFolder case final onPickFolder?)
        (
          label: 'Pick a folder',
          logName: 'Pick a folder',
          onPressed: widget.connected ? () => onPickFolder(git) : null,
        ),
    ];
    // Above what was found in a folder picked: which, and the way back.
    final from = [
      for (final (i, project) in section.away.indexed) ...[
        _note('Looking in ${project.controller.folder}'),
        SidebarRow(
          label: back[i].label,
          icon: Icons.arrow_back,
          touch: widget.phone,
          logName: back[i].logName,
          onTap: back[i].onPressed,
        ),
      ],
    ];
    // A list kept while not connected is not put away for a read that failed.
    if (git.readError != null &&
        (widget.connected || !git.loaded || git.repo == null)) {
      return [
        _Card(
          phone: widget.phone,
          icon: Icons.warning_amber_rounded,
          title: 'Could not read Git status',
          detail: git.readError!,
          action: 'Retry',
          alarm: true,
          onPressed: () => unawaited(git.refresh(fetch: true)),
          // With no repository to show, another folder is a way out too.
          more: [if (git.repo == null) ...pick, ...back],
        ),
      ];
    }
    final skipped = git.skipped && git.notRepository ? ' $skippedNote' : '';
    final cut = git.cut
        ? _Card(
            phone: widget.phone,
            icon: Icons.warning_amber_rounded,
            title: GitRepos.cutShort,
            detail: git.notRepository
                ? 'No repository was found in the time it had.$skipped'
                : 'Repositories further down may be missing.',
            // With repositories found, the way back is above already.
            more: [...pick, if (git.notRepository) ...back],
          )
        : null;
    if (git.notRepository) {
      // The folder looked from, which is the one Initialize acts on.
      final looked = git.picked ? git.folder : section.name;
      if (git.gone) {
        return [
          _Card(
            phone: widget.phone,
            icon: Icons.folder_off_outlined,
            title: 'Folder not found',
            detail: '$looked is gone, or cannot be opened.',
            more: [...pick, ...back],
          ),
        ];
      }
      if (cut != null) return [cut];
      return [
        _Card(
          phone: widget.phone,
          icon: Icons.account_tree_outlined,
          title: 'Not a Git repository',
          detail: '$looked is not under version control.$skipped',
          action: widget.canInit ? 'Initialize' : null,
          onPressed: _busy(git) ? null : () => unawaited(git.init()),
          more: [...pick, ...back],
        ),
      ];
    }
    final repo = git.repo;
    if (repo == null || !git.loaded) return from;
    final staged = git.staged;
    final unstaged = git.unstaged;
    return [
      ...from,
      ?cut,
      if (git.naming)
        _newBranch(git, repo.root)
      else if (!indented)
        Row(
          children: [
            Expanded(child: _branchChip(section, TuiBranchChipStyle.full)),
            const SizedBox(width: 6),
            ?_syncButton(section),
          ],
        ),
      if (git.branchError case final why?) _error(why),
      if (git.progress case final progress?) _progress(progress),
      if (git.rejected)
        _Card(
          phone: widget.phone,
          icon: Icons.warning_amber_rounded,
          title: const GitPushRejected().message,
          action: 'Sync',
          alarm: true,
          onPressed: _busy(git)
              ? null
              : () => unawaited(_sync(section, root: repo.root)),
        ),
      if (git.syncError case final why?) _error(why),
      _commitBox(git, repo.root, staged.length, indented: indented),
      if (git.commitError case final why?) _error(why),
      if (staged.isNotEmpty)
        ..._changes(
          section,
          'Staged',
          staged,
          staged: true,
          indented: indented,
        ),
      if (unstaged.isNotEmpty)
        ..._changes(
          section,
          'Changes',
          unstaged,
          staged: false,
          indented: indented,
        ),
      if (git.status.isEmpty) _note('No changes'),
      if (git.history) ..._history(section),
    ];
  }

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
    child: Text(text, style: _small.copyWith(color: _p.dim)),
  );

  Widget _error(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
    child: Text(text, style: _small.copyWith(color: _p.red)),
  );

  /// The branch checked out, marked `*` for changes and `+` for what is
  /// staged where there is no list under it to say so.
  Widget _branchChip(_Section section, TuiBranchChipStyle style) {
    final git = section.git;
    final marks = style == TuiBranchChipStyle.compact
        ? '${git.unstaged.isEmpty ? '' : '*'}${git.staged.isEmpty ? '' : '+'}'
        : '';
    return TuiBranchChip(
      name: git.branch,
      marks: marks,
      label: 'Branch ${git.branch}',
      style: style,
      touch: widget.phone,
      onPressed: _busy(git)
          ? null
          : (anchor) => unawaited(_pickBranch(anchor, section)),
    );
  }

  /// The menu to switch from, with New branch… at its foot unless [create] is
  /// false, where the menu it came from has its own.
  Future<void> _pickBranch(
    BuildContext anchor,
    _Section section, {
    bool create = true,
  }) async {
    final git = section.git;
    logTap(context, 'Branch', 'row');
    final entries = buildBranchPickerEntries(
      branches: git.branches,
      pick: (branch) => unawaited(_confirmSwitch(section, branch)),
      chosen: (branch) => branch.current,
      logName: 'Switch branch',
    );
    final picked = await showTuiPickerMenu<VoidCallback>(
      context,
      anchor: anchor,
      phone: widget.phone,
      searchHint: 'Search branches',
      entries: entries,
      footer: [
        if (create)
          TuiPickerItem(
            // The field is under the header, so a folded section opens.
            value: () {
              widget.view.setOpen(section.key, true);
              git.startBranch();
            },
            label: 'New branch…',
            leading: const Icon(Icons.add),
            logName: 'New branch',
          ),
      ],
    );
    picked?.call();
  }

  /// Whose history is listed: any branch, without switching to it.
  Future<void> _pickHistory(BuildContext anchor, GitModeController git) async {
    logTap(context, 'History branch', 'row');
    final viewed = git.viewed;
    final entries = buildBranchPickerEntries(
      branches: git.branches,
      pick: (branch) => unawaited(git.view(branch)),
      chosen: (branch) =>
          viewed == null ? branch.current : branch.ref == viewed.ref,
      logName: 'View branch',
      leading: [
        // A detached head has no branch to stand for it, so it gets an entry
        // of its own, as in v1, to come back to.
        if (git.detached) ...[
          TuiPickerItem(
            value: () => unawaited(git.view(null)),
            label: '${git.branch} (checked out)',
            leading: const Icon(Icons.commit),
            checked: viewed == null,
            logName: 'View branch',
          ),
          const TuiPickerDivider(),
        ],
      ],
    );
    final picked = await showTuiPickerMenu<VoidCallback>(
      context,
      anchor: anchor,
      phone: widget.phone,
      searchHint: 'Search branches',
      entries: entries,
    );
    picked?.call();
  }

  /// Checks [target] out once the user has said so: the files change under
  /// whatever runs over them. A refusal (a merge half done, changes not
  /// committed) comes after, in the row below the branch, as in v1's toast.
  Future<void> _confirmSwitch(_Section section, GitBranch target) async {
    final git = section.git;
    final root = git.repo?.root;
    if (root == null) return;
    final confirmed = await showTuiConfirmDialog(
      context,
      title: 'Switch branch',
      message: 'Switch from ${git.branch} to ${target.name}?',
      detail:
          'The files in ${git.repo?.name ?? section.name} change to that '
          'branch\'s, under anything running over them.',
      confirmLabel: 'Switch',
      cancelLabel: 'Cancel',
      confirmVariant: TuiButtonVariant.primary,
    );
    if (!confirmed || !mounted) return;
    final switched = await git.switchTo(target, root: root);
    if (!mounted) return;
    if (switched) {
      showToast(
        context,
        'Switched to ${git.branch}',
        type: TuiToastType.success,
      );
    } else if (git.branchError != null) {
      widget.view.setOpen(section.key, true);
    }
  }

  /// The branch row turned into a field, for a branch made from HEAD.
  Widget _newBranch(GitModeController git, String root) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): git.cancelBranch,
        },
        child: TuiInput(
          controller: git.branchName,
          hint: 'Branch name',
          autofocus: true,
          textInputAction: TextInputAction.done,
          leading: Icon(
            Icons.account_tree_outlined,
            size: 15,
            color: _p.accent,
          ),
          onSubmitted: (_) => unawaited(_say(git.createBranch(root: root))),
        ),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        children: [
          forFinger(
            touch: widget.phone,
            TuiButton(
              label: 'Cancel',
              logName: 'Cancel',
              variant: TuiButtonVariant.secondary,
              onPressed: git.cancelBranch,
            ),
          ),
          forFinger(
            touch: widget.phone,
            TuiButton(
              label: 'Create',
              logName: 'Create branch',
              onPressed: _busy(git)
                  ? null
                  : () => unawaited(_say(git.createBranch(root: root))),
            ),
          ),
        ],
      ),
      if (git.nameError case final why?) _error(why),
      const SizedBox(height: 4),
    ],
  );

  /// Pull then push, in one; a branch that tracks nothing is published. Null
  /// until the remote has been read.
  Widget? _syncButton(_Section section) {
    final git = section.git;
    final sync = git.sync;
    final root = git.repo?.root;
    if (sync == null || root == null) return null;
    final can = sync.upstream || sync.publishTo != null;
    return TuiSyncButton(
      label: sync.upstream
          ? 'Sync'
          : can
          ? 'Publish branch'
          : 'No remote',
      logName: 'Sync',
      ahead: sync.ahead,
      behind: sync.behind,
      busy: git.progress == null ? null : const SidebarSpinner(size: 14),
      touch: widget.phone,
      onPressed: can && !_busy(git)
          ? () => unawaited(_sync(section, root: root))
          : null,
    );
  }

  Future<void> _sync(_Section section, {required String root}) async {
    final git = section.git;
    final why = await git.pullThenPush(root: root);
    if (!mounted) return;
    if (why != null) {
      showToast(context, why, type: TuiToastType.error);
    } else if (git.repo?.root == root &&
        (git.syncError != null || git.rejected)) {
      // Why it stopped is said under the header.
      widget.view.setOpen(section.key, true);
    }
  }

  Widget _progress(String words) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
    child: Row(
      children: [
        const SidebarSpinner(size: 14),
        const SizedBox(width: 8),
        Expanded(child: Text(words, style: _small)),
      ],
    ),
  );

  List<Widget> _changes(
    _Section section,
    String kind,
    List<GitStatusEntry> entries, {
    required bool staged,
    required bool indented,
  }) {
    final git = section.git;
    // What Stage All is drawn over.
    final root = git.repo!.root;
    final open = !git.shut.contains(kind);
    final depth = indented ? 1 : 0;
    return [
      SidebarRow(
        label:
            '${staged ? 'Staged Changes' : 'Changes'} '
            '(${git.filesIn(entries)})',
        depth: depth,
        // A phone's heading is small capitals, a chevron only where it is
        // shut and there is something to say so.
        caps: widget.phone,
        chevron: !open
            ? SidebarChevron.closed
            : widget.phone
            ? null
            : SidebarChevron.open,
        bold: true,
        tone: _p.muted,
        logName: '$kind section',
        touch: widget.phone,
        onTap: () => setState(() {
          if (!git.shut.remove(kind)) git.shut.add(kind);
        }),
        trailing: staged
            ? null
            : SidebarAction(
                icon: Icons.add,
                tooltip: 'Stage All',
                logName: 'Stage All',
                touch: widget.phone,
                onPressed: _busy(git)
                    ? null
                    : () => unawaited(_say(git.stageAll(root: root))),
              ),
      ),
      if (open)
        for (final entry in entries)
          if (git.folders[entry.path] case final holds?)
            ..._folder(section, entry, holds, depth: depth)
          else
            _file(section, entry, staged: staged, depth: depth),
    ];
  }

  static String _many(int count, String one, [String? more]) =>
      count == 1 ? '1 $one' : '$count ${more ?? '${one}s'}';

  /// An untracked folder: one row that says how many files it holds, and
  /// under it, once opened, the files.
  List<Widget> _folder(
    _Section section,
    GitStatusEntry entry,
    GitFolder holds, {
    required int depth,
  }) {
    final git = section.git;
    final repo = git.repo!;
    final path = entry.path;
    final open = git.openFolders.contains(path);
    final files = git.folderFiles[path];
    final name = '${RemotePath.basename(path)}/';
    final cut = path.lastIndexOf('/', path.length - 2);
    final many = holds.files == 0 && holds.repos > 0
        ? _many(holds.repos, 'repository', 'repositories')
        : _many(holds.files, 'file');
    final key = GitModeController.fileKey(repo, path, staged: false);
    void toggle() => unawaited(_say(git.toggleFolder(path)));
    void stage() => unawaited(_say(git.stage(path, root: repo.root)));
    void menu(Offset at) => unawaited(
      showModeActions(context, at, [
        TuiMenuItem(
          value: toggle,
          label: open ? 'Close folder' : 'Open folder',
          leading: Icon(Icons.folder_outlined, color: _p.dim),
          logName: 'Git folder',
        ),
        TuiMenuItem(
          value: stage,
          label: 'Stage $name ($many)',
          enabled: widget.connected,
          leading: Icon(Icons.add, color: _p.dim),
          logName: 'Stage',
        ),
        const TuiMenuDivider(),
        TuiMenuItem(
          value: () => unawaited(_discardFolder(git, repo.root, path)),
          label: 'Discard $name ($many)…',
          enabled: widget.connected,
          leading: Icon(Icons.delete_outline, color: _p.dim),
          logName: 'Discard',
        ),
      ], sheet: widget.phone),
    );
    final action = SidebarAction(
      icon: Icons.add,
      tooltip: 'Stage $path ($many)',
      logName: 'Stage',
      touch: widget.phone,
      onPressed: _busy(git) ? null : stage,
    );
    return [
      GestureDetector(
        onSecondaryTapUp: rightClick(menu),
        onLongPressStart: (details) => menu(details.globalPosition),
        child: SidebarRow(
          key: ValueKey(key),
          label: name,
          depth: depth,
          chevron: open ? SidebarChevron.open : SidebarChevron.closed,
          icon: Icons.folder_outlined,
          detail: cut > 0 ? path.substring(0, cut) : null,
          detailYields: true,
          beforeMark: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TuiCountBadge(count: holds.files, max: 999999, pill: true),
              if (widget.phone) action,
            ],
          ),
          hoverActions: widget.phone
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SidebarAction(
                      icon: Icons.delete_outline,
                      tooltip: 'Discard $path ($many)',
                      logName: 'Discard',
                      onPressed: _busy(git)
                          ? null
                          : () =>
                                unawaited(_discardFolder(git, repo.root, path)),
                    ),
                    action,
                  ],
                ),
          git: SidebarGit.added,
          markLabel: GitChange.untracked.label,
          byAgent: git.holdsOneOf(path, widget.edited),
          logName: 'Git folder',
          touch: widget.phone,
          onTap: toggle,
        ),
      ),
      if (open && files == null)
        _progress('Listing $name…')
      else if (open)
        for (final file in files!)
          _file(
            section,
            (
              path: file,
              staged: GitChange.untracked,
              worktree: GitChange.untracked,
            ),
            staged: false,
            depth: depth + 1,
            under: path,
          ),
    ];
  }

  Widget _file(
    _Section section,
    GitStatusEntry entry, {
    required bool staged,
    required int depth,
    String under = '',
  }) {
    final git = section.git;
    final repo = git.repo!;
    // A repository inside this one, which git does not delete.
    final nested = entry.path.endsWith('/');
    final change = staged ? entry.staged! : entry.worktree!;
    final conflicted = change == GitChange.conflicted;
    // As the file tree says it: a new file is an A, tracked or not.
    final said = switch (change) {
      GitChange.added || GitChange.untracked => SidebarGit.added,
      GitChange.modified => SidebarGit.modified,
      GitChange.deleted => SidebarGit.deleted,
      GitChange.renamed => SidebarGit.renamed,
      GitChange.copied => SidebarGit.copied,
      GitChange.conflicted => SidebarGit.conflicted,
    };
    final key = GitModeController.fileKey(repo, entry.path, staged: staged);
    // A phone's row has no room for them: they are the diff's own title's.
    final counts = widget.phone
        ? null
        : (staged ? git.stagedCounts : git.unstagedCounts)[entry.path];
    // Where it is, past the folder it is listed under.
    final below = entry.path.substring(under.length);
    // Not the slash a repository's path ends in.
    final cut = (nested ? below.substring(0, below.length - 1) : below)
        .lastIndexOf('/');
    void open() =>
        widget.onOpenDiff(git.fileDiff(repo, entry.path, staged: staged));
    void move() => unawaited(
      _say(
        staged
            ? git.unstage(entry.path, root: repo.root)
            : git.stage(entry.path, root: repo.root),
      ),
    );
    final menu = staged
        ? null
        : (Offset at) => unawaited(
            _fileMenu(at, git, repo.root, entry, open: open, stage: move),
          );
    final action = SidebarAction(
      icon: staged ? Icons.remove : Icons.add,
      tooltip: staged ? 'Unstage ${entry.path}' : 'Stage ${entry.path}',
      logName: staged ? 'Unstage' : 'Stage',
      touch: widget.phone,
      onPressed: _busy(git) ? null : move,
    );
    // What a staged row and a phone's show all the time, the rest under the
    // pointer.
    final always = staged || widget.phone;
    final row = SidebarRow(
      key: ValueKey(key),
      label: RemotePath.basename(entry.path),
      depth: depth,
      icon: conflicted
          ? Icons.warning_amber_rounded
          : Icons.insert_drive_file_outlined,
      detail: cut > 0 ? below.substring(0, cut) : null,
      detailYields: true,
      beforeMark: counts == null && !always
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (counts != null) SidebarLines(counts.added, counts.removed),
                if (always) action,
              ],
            ),
      hoverActions: always
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // A conflict is settled by hand: there is nothing to go back to.
                if (!conflicted && !nested)
                  SidebarAction(
                    icon: Icons.delete_outline,
                    tooltip: 'Discard ${entry.path}',
                    logName: 'Discard',
                    onPressed: _busy(git)
                        ? null
                        : () => unawaited(_discard(git, repo.root, entry)),
                  ),
                action,
              ],
            ),
      git: said,
      markLabel: change.label,
      byAgent: git.isOneOf(entry.path, widget.edited),
      selected: widget.activeKey == key,
      logName: 'Git change',
      touch: widget.phone,
      onTap: open,
    );
    if (menu == null) return row;
    return GestureDetector(
      onSecondaryTapUp: rightClick(menu),
      onLongPressStart: (details) => menu(details.globalPosition),
      child: row,
    );
  }

  Future<void> _fileMenu(
    Offset at,
    GitModeController git,
    String root,
    GitStatusEntry entry, {
    required VoidCallback open,
    required VoidCallback stage,
  }) async {
    final entries = <TuiMenuEntry<VoidCallback>>[
      TuiMenuItem(
        value: open,
        label: 'Open diff',
        leading: Icon(Icons.description_outlined, color: _p.dim),
        logName: 'Open diff',
      ),
      TuiMenuItem(
        value: stage,
        label: 'Stage',
        leading: Icon(Icons.add, color: _p.dim),
        enabled: widget.connected,
        logName: 'Stage',
      ),
      const TuiMenuDivider(),
      TuiMenuItem(
        value: () => unawaited(_discard(git, root, entry)),
        label: 'Discard changes…',
        leading: Icon(Icons.delete_outline, color: _p.dim),
        // A conflict is settled by hand: there is no one version to go back to.
        enabled:
            widget.connected &&
            entry.worktree != GitChange.conflicted &&
            !entry.path.endsWith('/'),
        logName: 'Discard',
      ),
    ];
    await showModeActions(context, at, entries, sheet: widget.phone);
  }

  Future<bool?> _sure(String title, String message) => widget.phone
      ? showTuiConfirmSheet(
          Navigator.of(context, rootNavigator: true).context,
          title: title,
          message: message,
          confirmLabel: 'Discard',
          cancelLabel: 'Cancel',
          confirmVariant: TuiButtonVariant.danger,
        )
      : showTuiConfirmDialog(
          context,
          title: title,
          message: message,
          confirmLabel: 'Discard',
          cancelLabel: 'Cancel',
        );

  /// [root] is the repository the row was of: the question is about it, however
  /// long it waits.
  Future<void> _discard(
    GitModeController git,
    String root,
    GitStatusEntry entry,
  ) async {
    final sure = await _sure(
      'Discard changes to ${RemotePath.basename(entry.path)}?',
      entry.worktree == GitChange.untracked
          ? 'The file is deleted. This cannot be undone.'
          : 'This cannot be undone.',
    );
    if (sure == true && mounted) await _say(git.discard(entry, root: root));
  }

  /// The folder is counted as the question is asked, and again as it is
  /// answered: a different answer deletes nothing and asks again.
  Future<void> _discardFolder(
    GitModeController git,
    String root,
    String folder,
  ) async {
    final name = '${RemotePath.basename(folder)}/';
    var (told, why) = await git.lookAtFolder(root, folder);
    var again = false;
    while (told != null && mounted) {
      final more = told.kept.length - 5;
      final kept = told.kept.isEmpty
          ? ''
          : ' Kept, as repositories of their own: '
                '${told.kept.take(5).join(', ')}'
                '${more > 0 ? ' and $more more' : ''}.';
      if (told.files == 0 && told.broken.isEmpty) {
        showToast(context, 'Nothing to discard in $name.$kept');
        return;
      }
      final sure = await _sure(
        'Discard $name (${_many(told.files, 'file')})?',
        '${again ? 'The folder has changed since you were asked. ' : ''}'
            'Its untracked files are deleted. Ignored files are kept.$kept'
            '${told.bare.isEmpty ? '' : ' Deleted too, though it looks like a bare repository: ${told.bare.join(', ')}.'}'
            '${told.broken.isEmpty ? '' : ' Deleted too, a repository or worktree git cannot read: ${told.broken.join(', ')}.'}'
            ' This cannot be undone.',
      );
      if (sure != true || !mounted) return;
      (told, why) = await git.discardFolder(root, folder, told);
      again = true;
    }
    if (why != null) await _say(Future.value(why));
  }

  /// [root] is the repository the box is of: Commit commits it, or nothing.
  Widget _commitBox(
    GitModeController git,
    String root,
    int staged, {
    required bool indented,
  }) => Padding(
    padding: EdgeInsets.fromLTRB(indented ? _indent : 0, 8, 0, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TuiInput(
          // A field keeps the controller it began with.
          key: ValueKey(root),
          controller: git.draft(root),
          prompt: '',
          hint: 'Message',
          minLines: 2,
          maxLines: 5,
          textInputAction: TextInputAction.newline,
        ),
        const SizedBox(height: 8),
        ValueListenableBuilder(
          valueListenable: git.draft(root),
          builder: (context, message, _) => forFinger(
            touch: widget.phone,
            TuiButton(
              label: staged == 0
                  ? 'Commit'
                  : 'Commit $staged ${staged == 1 ? 'file' : 'files'}',
              logName: 'Commit',
              centered: true,
              onPressed:
                  staged == 0 || message.text.trim().isEmpty || _busy(git)
                  ? null
                  : () => unawaited(_commit(git, root)),
            ),
          ),
        ),
      ],
    ),
  );

  Future<void> _commit(GitModeController git, String root) async {
    final (sha, why) = await git.commit(root);
    if (!mounted) return;
    if (sha != null) {
      showToast(context, 'Committed $sha', type: TuiToastType.success);
    } else if (why != null) {
      showToast(context, why, type: TuiToastType.error);
    }
  }

  List<Widget> _history(_Section section) {
    final git = section.git;
    final repo = git.repo!;
    final whose = 'History of ${git.viewed?.name ?? git.branch}';
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
        child: Text(
          'HISTORY',
          style: _small.copyWith(
            color: _p.muted,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      if (git.branches.isNotEmpty)
        TuiBranchChip(
          name: whose,
          label: whose,
          style: TuiBranchChipStyle.outlined,
          touch: widget.phone,
          onPressed: _busy(git)
              ? null
              : (anchor) => unawaited(_pickHistory(anchor, git)),
        ),
      if (git.viewed case final other?) ...[
        SidebarRow(
          label: 'Changes on ${other.name}',
          icon: Icons.difference_outlined,
          iconColor: _p.accent,
          selected:
              widget.activeKey == GitModeController.compareKey(repo, other.ref),
          logName: 'Branch changes',
          touch: widget.phone,
          subtitle: Text(
            'since it parted from ${git.branch}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _small.copyWith(fontSize: 11, color: _p.dim),
          ),
          onTap: () => widget.onOpenDiff(git.compareDiff(repo, other)),
        ),
        SidebarRow(
          label: 'Switch to ${other.name}',
          icon: Icons.account_tree_outlined,
          logName: 'Switch branch',
          touch: widget.phone,
          onTap: _busy(git)
              ? null
              : () => unawaited(_confirmSwitch(section, other)),
        ),
      ],
      // Empty only until its read is back, when a branch was just picked.
      if (git.log.isEmpty && !git.reading) _note('No commits yet'),
      for (final commit in git.log) _commitRow(git, repo, commit),
    ];
  }

  Widget _commitRow(
    GitModeController git,
    GitRepo repo,
    GitCommitEntry commit,
  ) {
    final key = GitModeController.commitKey(repo, commit.sha);
    final who = commit.author == git.userName ? 'you' : commit.author;
    return SidebarRow(
      key: ValueKey(key),
      label: commit.subject,
      selected: widget.activeKey == key || git.committed == commit.sha,
      logName: 'Git commit',
      touch: widget.phone,
      subtitle: Text(
        '${commit.sha} · $who · ${commit.when}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _small.copyWith(fontSize: 11, color: _p.dim),
      ),
      onTap: () => unawaited(() async {
        final diff = await git.commitDiff(repo, commit);
        if (mounted) widget.onOpenDiff(diff);
      }()),
    );
  }
}

/// A state that stands where the lists would, and what can be done about it.
/// What Git mode says of a host that is not connected, where there is no
/// project to read yet: it is being connected, or could not be.
class GitHostCard extends StatelessWidget {
  const GitHostCard.connecting({super.key, required this.hostName})
    : onRetry = null,
      phone = false;

  const GitHostCard.failed({
    super.key,
    required this.hostName,
    required VoidCallback this.onRetry,
    this.phone = false,
  });

  final String hostName;
  final VoidCallback? onRetry;
  final bool phone;

  @override
  Widget build(BuildContext context) => onRetry == null
      ? _Card(
          title: 'Connecting to $hostName…',
          detail: 'Git status loads once the host is connected.',
        )
      : _Card(
          icon: Icons.warning_amber_rounded,
          title: 'Could not read Git status',
          detail:
              '$hostName is not connected. Retry reconnects, then reads the '
              'status again.',
          action: 'Retry',
          alarm: true,
          phone: phone,
          onPressed: onRetry,
        );
}

class _Card extends StatelessWidget {
  const _Card({
    this.icon,
    required this.title,
    this.detail,
    this.action,
    this.onPressed,
    this.more = const [],
    this.alarm = false,
    this.phone = false,
  });

  /// Null for the spinner of a card that is waiting.
  final IconData? icon;
  final String title;
  final String? detail;

  /// Null for a card with no button but [more]'s.
  final String? action;
  final VoidCallback? onPressed;

  /// Buttons after [action]'s.
  final List<({String label, String logName, VoidCallback? onPressed})> more;

  /// Something failed: its edge and icon are red.
  final bool alarm;

  /// Its button is made tall enough for a finger.
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.surface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: alarm ? p.red : p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (icon case final icon?)
                Icon(icon, size: 16, color: alarm ? p.red : p.dim)
              else
                const SizedBox.square(
                  dimension: 16,
                  child: Center(child: SidebarSpinner(size: 14)),
                ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: text.bodyMedium!.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (detail != null) ...[
            const SizedBox(height: 8),
            Text(detail!, style: text.bodySmall!.copyWith(color: p.dim)),
          ],
          if (action != null || more.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (action case final action?)
                  _button(action, action, onPressed),
                for (final other in more)
                  _button(other.label, other.logName, other.onPressed),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _button(String label, String logName, VoidCallback? onPressed) =>
      ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: phone ? SidebarRow.touchHeight : 0,
        ),
        child: TuiButton(
          label: label,
          logName: logName,
          variant: TuiButtonVariant.secondary,
          onPressed: onPressed,
        ),
      );
}
