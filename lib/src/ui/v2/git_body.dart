import 'dart:async';

import 'package:flutter/material.dart';

import '../../git/git_diff.dart';
import '../../git/git_repo.dart';
import '../../models/host_profile.dart';
import '../../session/session_manager.dart';
import 'followed_shell.dart';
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

/// The sidebar's Git mode on the host, workspace and project Home picks: the
/// header, then [GitMode] with a controller for each project, kept while the
/// window is.
class GitModeBody extends SidebarModeBody {
  GitModeBody({
    required this.store,
    required this.sessions,
    required this.noHosts,
    required this.onAddHost,
    required this.onOpenDiff,
    this.onOpenTerminal,
    this.panel,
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

  /// The tab the button opened for each project, keyed as [_controllers]: the
  /// only one it types into again.
  final Map<String, int> _terminals = {};

  /// By `host/workspace/project path`.
  final Map<String, GitModeController> _controllers = {};

  /// The hosts this mode has shown. One whose connection is down when it is
  /// first shown is connected by the mode; a connection that failed or
  /// dropped later is Retry's, not asked again at every build.
  final Set<String> _shown = {};

  /// Connects [host] the first time the mode shows it, as a terminal's Git
  /// button does: after the frame, a connection tells its listeners. True
  /// while that is to come or under way and nothing of the host is known
  /// yet, so the mode says it is connecting and not that there is no
  /// workspace.
  bool _connecting(BuildContext context, HostProfile? host) {
    if (host == null) return false;
    final first = _shown.add(host.id);
    if (store.connected || !store.connectsUnasked) return false;
    if (first) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) unawaited(store.ensureConnected(context));
      });
      return !store.known;
    }
    return store.connecting && !store.known;
  }

  GitModeController _controller(HostProfile host, String key, String path) =>
      _controllers.putIfAbsent(
        key,
        () => GitModeController(run: _run(host.id), folder: path),
      );

  static String _key(HostProfile host, String workspace, String path) =>
      '${host.id}/$workspace/$path';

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
    final repo = git.repo;
    final entry = git.status.where((e) => e.path == file).firstOrNull;
    if (repo == null || entry == null) return;
    onOpenDiff(
      host,
      git.fileDiff(repo, entry.path, staged: entry.worktree == null),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, sessions]),
    builder: (context, _) {
      final host = noHosts() ? null : store.host;
      final workspace = store.workspace;
      final project = store.project;
      final touch = ShellScope.phone(context);
      final waiting = _connecting(context, host);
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
            Expanded(
              child: _mode(
                context,
                host,
                _key(host, workspace.id, project.path),
                name: project.name,
                path: project.path,
              ),
            ),
          ],
        ],
      );
    },
  );

  Widget _mode(
    BuildContext context,
    HostProfile host,
    String key, {
    required String name,
    required String path,
  }) {
    final controller = _controller(host, key, path);
    return GitMode(
      key: ObjectKey(controller),
      controller: controller,
      title: name,
      hostName: host.displayName,
      connected: store.connected,
      connecting: store.connecting,
      phone: ShellScope.phone(context),
      onRetry: () async {
        if (context.mounted) await store.ensureConnected(context);
      },
      onOpenDiff: (diff) => onOpenDiff(host, diff),
      onPanel: ShellScope.phone(context) ? panel?.call() : null,
      onOpenTerminal: _terminal(host, key),
      activeKey: _shownDiff(host),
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
        _controllers[key] = GitModeController(
          run: _runShell(host),
          folder: folder,
        );
      },
      builder: (context, reread) => GitMode(
        key: ObjectKey(_controllers[key]),
        controller: _controllers[key]!,
        title: null,
        hostName: host.displayName,
        // A shell that drops is no longer followed.
        connected: true,
        phone: ShellScope.phone(context),
        canInit: false,
        onRetry: () async {},
        onRefresh: reread,
        onOpenDiff: (diff) => onOpenDiff(host, diff),
        onOpenTerminal: _terminal(host, key),
        activeKey: _shownDiff(host),
        onPanel: ShellScope.phone(context) ? panel?.call() : null,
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
  }
}
