import 'dart:async';

import 'package:flutter/material.dart';

import '../../files/file_browser.dart';
import '../../git/git_diff.dart';
import '../../git/git_repo.dart';
import '../../models/host_profile.dart';
import '../../session/session_manager.dart';
import '../chat_page.dart' show FolderPicker;
import 'followed_shell.dart';
import 'files_controller.dart';
import 'git_mode.dart';
import 'home_mode.dart';
import 'home_store.dart';
import 'no_workspace.dart';
import 'shell_scope.dart';
import 'sidebar_mode.dart';
import 'sidebar_row.dart';

/// Opens a diff of [host]'s repository in a tab.
typedef OpenSidebarDiff = void Function(HostProfile host, GitDiff diff);

/// Shows a terminal of [host] in [folder]: the tab [tab], where it is still
/// up, else a new one. Answers with the tab's id.
typedef OpenGitTerminal = Future<int?> Function(
  HostProfile host,
  String folder,
  int? tab,
);

/// Asks for a folder of the host and has [git] look from it.
Future<void> pickGitFolder(
  BuildContext context,
  GitModeController git,
  FileBrowser? browser,
) async {
  String? home;
  try {
    home = await browser?.resolveHome();
  } on Object {
    // The picker asks for it itself.
  }
  if (!context.mounted) return;
  final picked = await showDialog<String>(
    context: context,
    builder: (_) => FolderPicker(
      title: 'Look for repositories in',
      start: git.folder,
      browser: browser,
      recent: const [],
      home: home,
    ),
  );
  if (picked != null) git.lookIn(picked);
}

/// The sidebar's Git mode on the host and workspace Home picks: the header,
/// then [GitMode] on the workspace's projects, with a controller for each, kept
/// while the window is.
class GitModeBody extends SidebarModeBody {
  GitModeBody({
    required this.store,
    required this.sessions,
    required this.noHosts,
    required this.onAddHost,
    required this.onOpenDiff,
    this.onOpenTerminal,
    this.panel,
    this.editedByAgent,
  });

  static const bodyKey = ValueKey('git-body');

  final HomeStore store;
  final SessionManager sessions;

  /// Whether the profile showing has no host saved.
  final bool Function() noHosts;
  final VoidCallback onAddHost;
  final OpenSidebarDiff onOpenDiff;

  /// Null leaves the header's terminal button out.
  final OpenGitTerminal? onOpenTerminal;

  /// Opens the Git panel of the terminal this screen came from; null when it
  /// came from none.
  final VoidCallback? Function()? panel;

  /// The files of [hostId] the agent on screen changed, marked in the list.
  final Set<String> Function(String hostId)? editedByAgent;

  /// The tab the button opened for each project, keyed as [_controllers]: the
  /// only one it types into again.
  final Map<String, int> _terminals = {};

  /// By `host/workspace/project path`.
  final Map<String, GitModeController> _controllers = {};

  GitModeController _make(GitRunner run, String folder, String host) =>
      GitModeController(run: run, folder: folder, gate: _gate(host));

  /// By host: its projects are read over one connection, which Files shares.
  final Map<String, GitReadGate> _gates = {};

  GitReadGate _gate(String host) =>
      _gates.putIfAbsent(host, () => GitReadGate(FilesModeController.parallel));

  /// The folds and the scroll of each list, by `host/workspace`.
  final Map<String, GitViewState> _views = {};

  GitViewState _view(String key) => _views.putIfAbsent(key, GitViewState.new);

  late final _shown = ShownHosts(store);

  GitModeController _controller(HostProfile host, String key, String path) =>
      _controllers.putIfAbsent(key, () => _make(_run(host.id), path, host.id));

  static String _key(HostProfile host, String workspace, String path) =>
      '${host.id}/$workspace/$path';

  /// Reads again what is shown of [workspace] on [host].
  void reread(String host, String workspace) {
    for (final MapEntry(:key, :value) in _controllers.entries) {
      if (key.startsWith('$host/$workspace/')) unawaited(value.refresh());
    }
  }

  /// Opens the diff of [file], as git names it, in the project's repository,
  /// once that has been read. A file with nothing left to show opens none.
  Future<void> reveal(
    HostProfile host,
    String workspace,
    String path,
    String file,
  ) async {
    final git = _controller(host, _key(host, workspace, path), path);
    await git.refresh();
    // A read the mode started since replaces this one: wait for that.
    while (git.reading) {
      final next = Completer<void>();
      git.addListener(next.complete);
      await next.future;
      git.removeListener(next.complete);
    }
    // Asked for by name, so its section is not left folded.
    _view('${host.id}/$workspace').setOpen(git.checkout ?? git, true);
    final repo = git.repo;
    // A new folder is one row: the folder named, or a file in it, opens it.
    final folder = git.folders.keys
        .where((f) => f == '$file/' || file.startsWith(f))
        .firstOrNull;
    if (folder != null && !git.openFolders.contains(folder)) {
      await git.toggleFolder(folder);
    }
    final inside = git.folderFiles[folder]?.contains(file) ?? false;
    final entry = git.status.where((e) => e.path == file).firstOrNull;
    if (repo == null || (entry == null && !inside)) return;
    onOpenDiff(
      host,
      git.fileDiff(repo, file, staged: entry != null && entry.worktree == null),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, sessions]),
    builder: (context, _) {
      final host = noHosts() ? null : store.host;
      final workspace = store.workspace;
      final project = store.panelProject;
      final touch = ShellScope.phone(context);
      final waiting = _shown.connecting(context, host);
      // Stopped for a password nobody was asked for, with no terminal up to
      // read through: said, with the button that asks.
      final needs = store.needsSecret;
      if (host != null &&
          needs != null &&
          !waiting &&
          followedShell(sessions, host) == null) {
        return Column(
          key: bodyKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 8),
            HostHeader(store: store, quiet: true, touch: touch),
            NeedsSecretNote(store: store, needs: needs, touch: touch),
          ],
        );
      }
      // With no project, and so with no workspace either, the open terminal's
      // folder is what Git looks at.
      final shell = host == null || project != null || waiting
          ? null
          : followedShell(sessions, host);
      return Column(
        key: bodyKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          if (noHosts())
            touch
                ? Expanded(
                    child: NoWorkspace(store: store, onAddHost: onAddHost),
                  )
                : NoWorkspace(store: store, onAddHost: onAddHost),
          if (host != null) HostHeader(store: store, quiet: true, touch: touch),
          if (host != null && waiting)
            GitHostCard.connecting(hostName: host.displayName),
          // Never read, and not reachable: what a project's own Git says.
          if (host != null &&
              workspace == null &&
              shell == null &&
              !waiting &&
              !store.known &&
              !store.connected)
            GitHostCard.failed(
              hostName: host.displayName,
              phone: touch,
              onRetry: () => unawaited(store.ensureConnected(context)),
            ),
          if (host != null &&
              workspace == null &&
              shell == null &&
              !waiting &&
              (store.known || store.connected))
            touch
                ? Expanded(child: NoWorkspace(store: store))
                : NoWorkspace(store: store),
          if (host != null && workspace != null && project == null)
            // Over a terminal's Git it is a row, not the screen.
            shell == null
                ? SidebarEmpty(
                    touch: touch,
                    detail: 'Git shows the repository of a project.',
                    action: 'New project',
                    onPressed: () => unawaited(store.addProject(context)),
                  )
                : SidebarRow(
                    label: 'New project',
                    icon: Icons.add,
                    touch: touch,
                    logName: 'New project',
                    onTap: () => unawaited(store.addProject(context)),
                  ),
          if (shell != null) ...[
            const SizedBox(height: 4),
            Expanded(child: _followed(context, host!, shell)),
          ],
          if (host != null && workspace != null && project != null) ...[
            const SizedBox(height: 4),
            Expanded(child: _mode(context, host, workspace.id, project.id)),
          ],
        ],
      );
    },
  );

  /// [GitMode] on every project of [workspace], [picked] the one the sidebar
  /// is on.
  Widget _mode(
    BuildContext context,
    HostProfile host,
    String workspace,
    String picked,
  ) {
    final list = '${host.id}/$workspace';
    final shown = store.panelProjects;
    final agentRoots = <String>{};
    for (final project in store.workspace?.projects ?? const []) {
      final hasActive = project.tabs.any((tab) {
        final status = store.statusOf(tab);
        if (status == HomeAgentStatus.working ||
            status == HomeAgentStatus.needsYou ||
            status == HomeAgentStatus.running) {
          return true;
        }
        return sessions.agentTabs.any(
          (t) =>
              t.hostId == host.id &&
              t.workspaceId == workspace &&
              t.agentTabId == tab.id,
        );
      });
      if (hasActive) {
        agentRoots.add(project.path);
        final checkout =
            _controllers[_key(host, workspace, project.path)]?.checkout;
        if (checkout != null) agentRoots.add(checkout);
      }
    }
    return GitMode(
      key: ValueKey(list),
      projects: [
        for (final project in shown)
          (
            controller: _controller(
              host,
              _key(host, workspace, project.path),
              project.path,
            ),
            title: project.name,
            picked: project.id == picked,
            onOpenTerminal: _terminal(
              host,
              _key(host, workspace, project.path),
            ),
          ),
      ],
      view: _view(list),
      hostName: host.displayName,
      connected: store.connected,
      connecting: store.connecting,
      phone: ShellScope.phone(context),
      onRetry: () async {
        if (context.mounted) await store.ensureConnected(context);
      },
      onOpenDiff: (diff) => onOpenDiff(host, diff),
      onPanel: ShellScope.phone(context) ? panel?.call() : null,
      activeKey: _shownDiff(host),
      edited: editedByAgent?.call(host.id) ?? const {},
      agentRoots: agentRoots,
      onPickFolder: (git) => unawaited(
        pickGitFolder(context, git, store.linkTo(host.id)?.browser),
      ),
    );
  }

  /// [GitMode] on the folder [shell] is in, one controller a host.
  Widget _followed(BuildContext context, HostProfile host, LiveSession shell) {
    final key = 'follow/${host.id}';
    return ShellFolder(
      key: ValueKey(key),
      shell: shell,
      onFolder: (folder) {
        final controller = _controllers[key];
        if (controller != null) return controller.moveTo(folder);
        _controllers[key] = _make(_runShell(host), folder, host.id);
      },
      builder: (context, reread) => GitMode(
        key: ObjectKey(_controllers[key]),
        projects: [
          (
            controller: _controllers[key]!,
            title: null,
            picked: true,
            onOpenTerminal: _terminal(host, key),
          ),
        ],
        view: _view(key),
        hostName: host.displayName,
        // A shell that drops is no longer followed.
        connected: true,
        phone: ShellScope.phone(context),
        canInit: false,
        onRetry: () async {},
        onRefresh: reread,
        onOpenDiff: (diff) => onOpenDiff(host, diff),
        activeKey: _shownDiff(host),
        onPanel: ShellScope.phone(context) ? panel?.call() : null,
        edited: editedByAgent?.call(host.id) ?? const {},
        onPickFolder: (git) => unawaited(
          pickGitFolder(
            context,
            git,
            shell.canBrowseFiles ? shell.fileBrowser : null,
          ),
        ),
      ),
    );
  }

  void Function(String folder)? _terminal(HostProfile host, String key) =>
      onOpenTerminal == null
      ? null
      : (folder) => unawaited(() async {
          final tab = await onOpenTerminal!(host, folder, _terminals[key]);
          if (tab != null) _terminals[key] = tab;
        }());

  /// Over the followed shell's own connection, whichever shell that is when
  /// the command runs.
  GitRunner _runShell(HostProfile host) => (command) {
    final run = followedShell(sessions, host)?.commands;
    if (run == null) throw const GitException('Not connected.');
    return run(command);
  };

  /// Over whatever connection the sidebar has to [hostId] when the command
  /// runs, so a diff tab goes on working after a reconnect.
  GitRunner _run(String hostId) => (command) {
    final link = store.linkTo(hostId);
    final run = link?.commands;
    if (run == null || !link!.isConnected()) {
      throw const GitException('Not connected.');
    }
    return run(command);
  };

  /// The diff the tab showing holds, where it is one of [host]'s.
  String? _shownDiff(HostProfile host) {
    final id = sessions.activeId;
    if (id == null || sessions.activeKind != TabKind.diff) return null;
    return sessions.sessions.any((s) => s.id == id && s.host.id == host.id)
        ? sessions.activePath
        : null;
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    _controllers.clear();
    for (final view in _views.values) {
      view.dispose();
    }
    _views.clear();
  }
}
