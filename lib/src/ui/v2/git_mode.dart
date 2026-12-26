import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../files/file_browser.dart' show RemotePath;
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

/// The sidebar's Git mode, the one place to commit: the branch, what is ahead
/// and behind, what is staged and changed, a box to commit from, and the
/// history. A change or a commit tapped opens its diff in a tab.
class GitMode extends StatefulWidget {
  const GitMode({
    super.key,
    required this.controller,
    required this.title,
    required this.hostName,
    required this.connected,
    this.connecting = false,
    required this.onRetry,
    required this.onOpenDiff,
    this.onOpenTerminal,
    this.onRefresh,
    this.activeKey,
    this.phone = false,
    this.onPanel,
    this.canInit = true,
  });

  final GitModeController controller;

  /// The project's name; null to be named for the repository, or else the
  /// folder, as a followed terminal's Git is.
  final String? title;
  final String hostName;
  final bool connected;

  /// A connection is being made: the header above says so.
  final bool connecting;

  /// Connects the host again.
  final Future<void> Function() onRetry;
  final void Function(GitDiff diff) onOpenDiff;

  /// Takes a terminal to the repository's folder; null leaves the button out.
  final void Function(String folder)? onOpenTerminal;

  /// Refresh was asked for, ahead of the read it starts.
  final VoidCallback? onRefresh;

  /// Whether a folder under no repository is offered one.
  final bool canInit;

  /// The key of the diff tab showing, whose row is marked.
  final String? activeKey;

  /// The phone's layout: the body of a whole screen, rows and buttons sized
  /// for a finger, and a sheet from the bottom for each menu and question.
  final bool phone;

  /// Opens the terminal's own Git panel; null leaves the button out.
  final VoidCallback? onPanel;

  @override
  State<GitMode> createState() => _GitModeState();
}

class _GitModeState extends State<GitMode> {
  GitModeController get _git => widget.controller;

  // Not PageStorage: the message box inside the list would share its slot.
  late final ScrollController _scroll = ScrollController(
    initialScrollOffset: _git.scroll,
    keepScrollOffset: false,
  )..addListener(() => _git.scroll = _scroll.offset);

  @override
  void dispose() {
    _scroll.dispose();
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
    _read();
  }

  @override
  void didUpdateWidget(GitMode old) {
    super.didUpdateWidget(old);
    if (widget.connected && !old.connected) _read();
  }

  /// After the frame: a read tells its listeners at once, which a build
  /// cannot take.
  void _read() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && widget.connected) unawaited(_git.refresh());
  });

  Future<void> _say(Future<String?> change) async {
    final why = await change;
    if (why != null && mounted) {
      showToast(context, why, type: TuiToastType.error);
    }
  }

  TermulPalette get _p => TermulThemeData.of(context).palette;
  TextStyle get _small => Theme.of(context).textTheme.bodySmall!;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _git,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.connected || !widget.connecting) _header(),
        Expanded(
          child: ListView(
            controller: _scroll,
            padding: const EdgeInsets.only(bottom: 8),
            children: _body(),
          ),
        ),
      ],
    ),
  );

  String get _name => widget.title ?? RemotePath.basename(_git.folder);

  Widget _header() {
    final several = _git.repos.length > 1;
    final ofRepo = several || widget.title == null;
    final label = Text(
      'Git · ${ofRepo ? _git.repo?.name ?? _name : _name}',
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
                      label: 'Repository',
                      child: InkWell(
                        onTap: () => unawaited(_pickRepo(anchor)),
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
          if ((widget.onOpenTerminal, _git.repo) case (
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
          if (_git.reading)
            SizedBox.square(
              dimension: widget.phone ? SidebarRow.touchHeight : 24,
              child: const Center(child: SidebarSpinner(size: 14)),
            )
          else
            SidebarAction(
              icon: Icons.refresh,
              tooltip: 'Refresh',
              logName: 'Refresh git',
              touch: widget.phone,
              onPressed: widget.connected && !_git.acting
                  ? () {
                      widget.onRefresh?.call();
                      unawaited(_git.refresh(fetch: true));
                    }
                  : null,
            ),
        ],
      ),
    );
  }

  Future<void> _pickRepo(BuildContext anchor) async {
    final picked = await _choose<String>(anchor, [
      const TuiMenuHeader('Repositories'),
      for (final repo in _git.repos)
        TuiMenuItem(
          value: repo.root,
          // A worktree's folder name rarely says whose it is.
          label: switch (repo.mainRoot) {
            final main? =>
              '${repo.name} (worktree of ${RemotePath.basename(main)})',
            null => repo.name,
          },
          checked: repo.root == _git.repo?.root,
        ),
    ]);
    if (picked != null) _git.pick(picked);
  }

  List<Widget> _body() {
    if (!widget.connected && widget.connecting) {
      return [GitHostCard.connecting(hostName: widget.hostName)];
    }
    if (!widget.connected || _git.readError != null) {
      return [
        _Card(
          phone: widget.phone,
          icon: Icons.warning_amber_rounded,
          title: 'Could not read Git status',
          detail: widget.connected
              ? _git.readError!
              : '${widget.hostName} is not connected. Retry reconnects, then '
                    'reads the status again.',
          action: 'Retry',
          alarm: true,
          onPressed: () => unawaited(
            widget.connected ? _git.refresh(fetch: true) : widget.onRetry(),
          ),
        ),
      ];
    }
    if (_git.notRepository) {
      return [
        _Card(
          phone: widget.phone,
          icon: Icons.account_tree_outlined,
          title: 'Not a Git repository',
          detail: '$_name is not under version control.',
          action: widget.canInit ? 'Initialize' : null,
          onPressed: _git.acting ? null : () => unawaited(_git.init()),
        ),
      ];
    }
    final repo = _git.repo;
    if (repo == null || !_git.loaded) return const [];
    final staged = _git.staged;
    final unstaged = _git.unstaged;
    return [
      _git.naming ? _newBranch() : _branchRow(),
      if (_git.branchError case final why?) _error(why),
      if (_git.sync case final sync?) _syncRow(sync),
      if (_git.progress case final progress?) _progress(progress),
      if (_git.rejected)
        _Card(
          phone: widget.phone,
          icon: Icons.warning_amber_rounded,
          title: const GitPushRejected().message,
          action: 'Pull',
          alarm: true,
          onPressed: _git.acting ? null : () => unawaited(_git.pull()),
        ),
      if (_git.syncError case final why?) _error(why),
      if (staged.isNotEmpty) ..._section('Staged', staged, repo, staged: true),
      if (unstaged.isNotEmpty)
        ..._section('Changes', unstaged, repo, staged: false),
      if (_git.status.isEmpty) _note('No changes'),
      _commitBox(staged.length),
      if (_git.commitError case final why?) _error(why),
      ..._history(repo),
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

  /// A box naming a branch, which opens [pick]'s menu under it.
  Widget _picker({
    required String text,
    required String label,
    required Future<void> Function(BuildContext anchor) pick,
    bool bordered = false,
  }) => Builder(
    builder: (anchor) {
      final open = _git.acting ? null : () => unawaited(pick(anchor));
      final radius = BorderRadius.circular(8);
      return Semantics(
        container: true,
        button: true,
        label: label,
        excludeSemantics: true,
        onTap: open,
        child: Material(
          color: bordered
              ? Colors.transparent
              : _p.surface.withValues(alpha: 0.7),
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: bordered ? BorderSide(color: _p.border) : BorderSide.none,
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: open,
            child: Container(
              constraints: BoxConstraints(
                minHeight: widget.phone ? SidebarRow.touchHeight : 0,
              ),
              padding: EdgeInsets.symmetric(
                horizontal: 10,
                vertical: bordered ? 6 : 9,
              ),
              child: Row(
                children: [
                  Icon(Icons.account_tree_outlined, size: 15, color: _p.dim),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                        fontSize: bordered ? 12 : 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Icon(Icons.keyboard_arrow_down, size: 14, color: _p.dim),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _branchRow() => _picker(
    text: _git.branch,
    label: 'Branch ${_git.branch}',
    pick: _pickBranch,
  );

  /// The branches, local then remote, [chosen]'s marked.
  List<TuiMenuEntry<VoidCallback>> _branchEntries(
    void Function(GitBranch branch) pick, {
    required bool Function(GitBranch branch) chosen,
    required String logName,
  }) {
    final icon = Icon(Icons.account_tree_outlined, size: 14, color: _p.dim);
    final remote = [
      for (final branch in _git.branches)
        if (branch.ref.startsWith('refs/remotes/')) branch,
    ];
    final local = [
      for (final branch in _git.branches)
        if (!branch.ref.startsWith('refs/remotes/')) branch,
    ];
    TuiMenuItem<VoidCallback> item(GitBranch branch) => TuiMenuItem(
      value: () => pick(branch),
      label: branch.name,
      leading: icon,
      shortcut: chosen(branch) ? '✓' : null,
      checked: chosen(branch),
      logName: logName,
    );
    return [
      const TuiMenuHeader('Branches'),
      ...local.map(item),
      if (remote.isNotEmpty) const TuiMenuHeader('Remote'),
      ...remote.map(item),
    ];
  }

  Future<void> _pickBranch(BuildContext anchor) async {
    logTap(context, 'Branch', 'row');
    final picked = await _choose<VoidCallback>(anchor, [
      ..._branchEntries(
        (branch) => unawaited(_confirmSwitch(branch)),
        chosen: (branch) => branch.current,
        logName: 'Switch branch',
      ),
      const TuiMenuDivider(),
      TuiMenuItem(
        value: _git.startBranch,
        label: 'New branch…',
        leading: Icon(Icons.add, size: 14, color: _p.dim),
        logName: 'New branch',
      ),
    ]);
    picked?.call();
  }

  /// Whose history is listed: any branch, without switching to it.
  Future<void> _pickHistory(BuildContext anchor) async {
    logTap(context, 'History branch', 'row');
    final viewed = _git.viewed;
    final picked = await _choose<VoidCallback>(anchor, [
      // A detached head has no branch to stand for it, so it gets an entry
      // of its own, as in v1, to come back to.
      if (_git.detached) ...[
        TuiMenuItem(
          value: () => unawaited(_git.view(null)),
          label: '${_git.branch} (checked out)',
          leading: Icon(Icons.commit, size: 14, color: _p.dim),
          shortcut: viewed == null ? '✓' : null,
          checked: viewed == null,
          logName: 'View branch',
        ),
        const TuiMenuDivider(),
      ],
      ..._branchEntries(
        (branch) => unawaited(_git.view(branch)),
        chosen: (branch) =>
            viewed == null ? branch.current : branch.ref == viewed.ref,
        logName: 'View branch',
      ),
    ]);
    picked?.call();
  }

  /// Checks [target] out once the user has said so: the files change under
  /// whatever runs over them. A refusal (a merge half done, changes not
  /// committed) comes after, in the row below the branch, as in v1's toast.
  Future<void> _confirmSwitch(GitBranch target) async {
    final confirmed = await showTuiConfirmDialog(
      context,
      title: 'Switch branch',
      message: 'Switch from ${_git.branch} to ${target.name}?',
      detail:
          'The files in ${_git.repo?.name ?? widget.title} change to that '
          'branch\'s, under anything running over them.',
      confirmLabel: 'Switch',
      cancelLabel: 'Cancel',
      confirmVariant: TuiButtonVariant.primary,
    );
    if (!confirmed || !mounted) return;
    if (await _git.switchTo(target) && mounted) {
      showToast(
        context,
        'Switched to ${_git.branch}',
        type: TuiToastType.success,
      );
    }
  }

  /// The branch row turned into a field, for a branch made from HEAD.
  Widget _newBranch() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): _git.cancelBranch,
        },
        child: TuiInput(
          controller: _git.branchName,
          hint: 'Branch name',
          autofocus: true,
          textInputAction: TextInputAction.done,
          leading: Icon(
            Icons.account_tree_outlined,
            size: 15,
            color: _p.accent,
          ),
          onSubmitted: (_) => unawaited(_git.createBranch()),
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
              onPressed: _git.cancelBranch,
            ),
          ),
          forFinger(
            touch: widget.phone,
            TuiButton(
              label: 'Create',
              logName: 'Create branch',
              onPressed: _git.acting
                  ? null
                  : () => unawaited(_git.createBranch()),
            ),
          ),
        ],
      ),
      if (_git.nameError case final why?) _error(why),
      const SizedBox(height: 4),
    ],
  );

  Widget _syncRow(GitSync sync) {
    final counts = sync.upstream
        ? '↑${sync.ahead} ↓${sync.behind}'
        : sync.publishTo == null
        ? 'No remote'
        : 'Not published';
    final push = sync.upstream ? sync.ahead > 0 : sync.publishTo != null;
    final pull = sync.upstream && sync.behind > 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 0, 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              counts,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: TermulFonts.mono,
                fontSize: 12,
                color: _p.dim,
              ),
            ),
          ),
          forFinger(
            touch: widget.phone,
            TuiButton(
              label: 'Push',
              logName: 'Push',
              variant: TuiButtonVariant.secondary,
              onPressed: push && !_git.acting
                  ? () => unawaited(_git.push())
                  : null,
            ),
          ),
          const SizedBox(width: 6),
          forFinger(
            touch: widget.phone,
            TuiButton(
              label: 'Pull',
              logName: 'Pull',
              variant: TuiButtonVariant.secondary,
              onPressed: pull && !_git.acting
                  ? () => unawaited(_git.pull())
                  : null,
            ),
          ),
        ],
      ),
    );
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

  List<Widget> _section(
    String title,
    List<GitStatusEntry> entries,
    GitRepo repo, {
    required bool staged,
  }) {
    final open = !_git.shut.contains(title);
    // Two files of one name are told apart by their folders.
    final names = <String, int>{};
    for (final entry in entries) {
      final name = RemotePath.basename(entry.path);
      names[name] = (names[name] ?? 0) + 1;
    }
    return [
      SidebarRow(
        label: '$title (${entries.length})',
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
        logName: '$title section',
        touch: widget.phone,
        onTap: () => setState(() {
          if (!_git.shut.remove(title)) _git.shut.add(title);
        }),
        trailing: staged
            ? null
            : SidebarAction(
                icon: Icons.add,
                words: true,
                tooltip: 'Stage All',
                logName: 'Stage All',
                touch: widget.phone,
                onPressed: _git.acting
                    ? null
                    : () => unawaited(_say(_git.stageAll())),
              ),
      ),
      if (open)
        for (final entry in entries)
          _file(
            entry,
            repo,
            staged: staged,
            folder: names[RemotePath.basename(entry.path)]! > 1,
          ),
    ];
  }

  Widget _file(
    GitStatusEntry entry,
    GitRepo repo, {
    required bool staged,
    required bool folder,
  }) {
    final change = staged ? entry.staged! : entry.worktree!;
    final key = GitModeController.fileKey(repo, entry.path, staged: staged);
    final counts = (staged
        ? _git.stagedCounts
        : _git.unstagedCounts)[entry.path];
    final cut = entry.path.lastIndexOf('/');
    void open() =>
        widget.onOpenDiff(_git.fileDiff(repo, entry.path, staged: staged));
    void move() => unawaited(
      _say(staged ? _git.unstage(entry.path) : _git.stage(entry.path)),
    );
    final menu = staged
        ? null
        : (Offset at) =>
              unawaited(_fileMenu(at, entry, open: open, stage: move));
    final action = SidebarAction(
      icon: staged ? Icons.remove : Icons.add,
      tooltip: staged ? 'Unstage ${entry.path}' : 'Stage ${entry.path}',
      logName: staged ? 'Unstage' : 'Stage',
      touch: widget.phone,
      onPressed: _git.acting ? null : move,
    );
    final row = SidebarRow(
      key: ValueKey(key),
      label: RemotePath.basename(entry.path),
      // On a phone the letter is past the button and a file's icon leads;
      // the lines gained and lost are the diff's own title to say.
      icon: widget.phone ? Icons.description_outlined : null,
      leading: widget.phone ? null : _Letter(change),
      after: widget.phone ? null : _Lines(counts),
      detail: folder && cut > 0 ? entry.path.substring(0, cut) : null,
      selected: widget.activeKey == key,
      logName: 'Git change',
      onTap: open,
      trailing: !widget.phone
          ? action
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [action, const SizedBox(width: 4), _Letter(change)],
            ),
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
    GitStatusEntry entry, {
    required VoidCallback open,
    required VoidCallback stage,
  }) async {
    final entries = <TuiMenuEntry<VoidCallback>>[
      TuiMenuItem(
        value: open,
        label: 'Open diff',
        leading: Icon(Icons.description_outlined, size: 14, color: _p.dim),
        logName: 'Open diff',
      ),
      TuiMenuItem(
        value: stage,
        label: 'Stage',
        leading: Icon(Icons.add, size: 14, color: _p.dim),
        logName: 'Stage',
      ),
      const TuiMenuDivider(),
      TuiMenuItem(
        value: () => unawaited(_discard(entry)),
        label: 'Discard changes…',
        leading: Icon(Icons.delete_outline, size: 14, color: _p.dim),
        // A conflict is settled by hand: there is no one version to go back to.
        enabled: entry.worktree != GitChange.conflicted,
        logName: 'Discard',
      ),
    ];
    await showModeActions(context, at, entries, sheet: widget.phone);
  }

  Future<void> _discard(GitStatusEntry entry) async {
    final title = 'Discard changes to ${RemotePath.basename(entry.path)}?';
    final message = entry.worktree == GitChange.untracked
        ? 'The file is deleted. This cannot be undone.'
        : 'This cannot be undone.';
    final sure = widget.phone
        ? await showTuiConfirmSheet(
            Navigator.of(context, rootNavigator: true).context,
            title: title,
            message: message,
            confirmLabel: 'Discard',
            cancelLabel: 'Cancel',
            confirmVariant: TuiButtonVariant.danger,
          )
        : await showTuiConfirmDialog(
            context,
            title: title,
            message: message,
            confirmLabel: 'Discard',
            cancelLabel: 'Cancel',
          );
    if (sure == true && mounted) await _say(_git.discard(entry));
  }

  Widget _commitBox(int staged) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: _p.surface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TuiInput(
            controller: _git.message,
            prompt: '',
            hint: 'Message',
            minLines: 2,
            maxLines: 5,
            textInputAction: TextInputAction.newline,
          ),
          const SizedBox(height: 8),
          ValueListenableBuilder(
            valueListenable: _git.message,
            builder: (context, message, _) => forFinger(
              touch: widget.phone,
              TuiButton(
                label: staged == 0
                    ? 'Commit'
                    : 'Commit $staged ${staged == 1 ? 'file' : 'files'}',
                logName: 'Commit',
                centered: true,
                onPressed:
                    staged == 0 || message.text.trim().isEmpty || _git.acting
                    ? null
                    : () => unawaited(_commit()),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Future<void> _commit() async {
    final sha = await _git.commit();
    if (sha != null && mounted) {
      showToast(context, 'Committed $sha', type: TuiToastType.success);
    }
  }

  List<Widget> _history(GitRepo repo) => [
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
    if (_git.branches.isNotEmpty)
      _picker(
        text: 'History of ${_git.viewed?.name ?? _git.branch}',
        label: 'History of ${_git.viewed?.name ?? _git.branch}',
        pick: _pickHistory,
        bordered: true,
      ),
    if (_git.viewed case final other?) ...[
      SidebarRow(
        label: 'Changes on ${other.name}',
        icon: Icons.difference_outlined,
        iconColor: _p.accent,
        selected:
            widget.activeKey == GitModeController.compareKey(repo, other.ref),
        logName: 'Branch changes',
        touch: widget.phone,
        subtitle: Text(
          'since it parted from ${_git.branch}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _small.copyWith(fontSize: 11, color: _p.dim),
        ),
        onTap: () => widget.onOpenDiff(_git.compareDiff(repo, other)),
      ),
      SidebarRow(
        label: 'Switch to ${other.name}',
        icon: Icons.account_tree_outlined,
        logName: 'Switch branch',
        touch: widget.phone,
        onTap: _git.acting ? null : () => unawaited(_confirmSwitch(other)),
      ),
    ],
    // Empty only until its read is back, when a branch was just picked.
    if (_git.log.isEmpty && !_git.reading) _note('No commits yet'),
    for (final commit in _git.log) _commitRow(repo, commit),
  ];

  Widget _commitRow(GitRepo repo, GitCommitEntry commit) {
    final key = GitModeController.commitKey(repo, commit.sha);
    final who = commit.author == _git.userName ? 'you' : commit.author;
    return SidebarRow(
      key: ValueKey(key),
      label: commit.subject,
      selected: widget.activeKey == key || _git.committed == commit.sha,
      logName: 'Git commit',
      touch: widget.phone,
      subtitle: Text(
        '${commit.sha} · $who · ${commit.when}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _small.copyWith(fontSize: 11, color: _p.dim),
      ),
      onTap: () => unawaited(() async {
        final diff = await _git.commitDiff(repo, commit);
        if (mounted) widget.onOpenDiff(diff);
      }()),
    );
  }
}

/// Git's letter for a change, in a box of its colour.
class _Letter extends StatelessWidget {
  const _Letter(this.change);

  final GitChange change;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final colour = switch (change) {
      GitChange.added || GitChange.untracked => p.green,
      GitChange.deleted || GitChange.conflicted => p.red,
      GitChange.modified => p.yellow,
      GitChange.renamed || GitChange.copied => p.accent,
    };
    return Semantics(
      label: change.label,
      excludeSemantics: true,
      child: Container(
        constraints: const BoxConstraints(minWidth: 16),
        padding: const EdgeInsets.symmetric(vertical: 1),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colour.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          change.code,
          style: TextStyle(
            fontFamily: TermulFonts.mono,
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: colour,
          ),
        ),
      ),
    );
  }
}

/// `+12 -3`: the lines a file gained and lost.
class _Lines extends StatelessWidget {
  const _Lines(this.counts);

  final GitCounts? counts;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final added = counts?.added ?? 0;
    final removed = counts?.removed ?? 0;
    return Text.rich(
      TextSpan(
        children: [
          if (added > 0)
            TextSpan(
              text: '+$added',
              style: TextStyle(color: p.green),
            ),
          if (added > 0 && removed > 0) const TextSpan(text: ' '),
          if (removed > 0)
            TextSpan(
              text: '-$removed',
              style: TextStyle(color: p.red),
            ),
        ],
      ),
      style: TextStyle(fontFamily: TermulFonts.mono, fontSize: 11),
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
    this.alarm = false,
    this.phone = false,
  });

  /// Null for the spinner of a card that is waiting.
  final IconData? icon;
  final String title;
  final String? detail;

  /// Null for a card with no button.
  final String? action;
  final VoidCallback? onPressed;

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
          if (action case final action?) ...[
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: phone ? SidebarRow.touchHeight : 0,
              ),
              child: TuiButton(
                label: action,
                logName: action,
                variant: TuiButtonVariant.secondary,
                onPressed: onPressed,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
