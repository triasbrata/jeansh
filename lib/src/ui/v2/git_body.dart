import 'dart:async';

import 'package:flutter/material.dart';

import '../../git/git_diff.dart';
import '../../git/git_repo.dart';
import '../../models/host_profile.dart';
import '../../session/session_manager.dart';
import 'git_mode.dart';
import 'home_mode.dart';
import 'home_store.dart';
import 'shell_scope.dart';
import 'sidebar_mode.dart';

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

  /// The tab the button opened for each project, keyed as [_controllers]: the
  /// only one it types into again.
  final Map<String, int> _terminals = {};

  /// By `host/workspace/project path`.
  final Map<String, GitModeController> _controllers = {};

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, sessions]),
    builder: (context, _) {
      final host = noHosts() ? null : store.host;
      final workspace = store.workspace;
      final project = store.project;
      final touch = ShellScope.phone(context);
      return Column(
        key: bodyKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          if (noHosts())
            SidebarEmpty(
              touch: touch,
              title: 'No workspace yet',
              detail: 'Add a host, then create a workspace on it.',
              action: 'Add host',
              onPressed: onAddHost,
            ),
          if (host != null) HostHeader(store: store, quiet: true, touch: touch),
          if (host != null && workspace == null)
            SidebarEmpty(
              touch: touch,
              detail: 'A workspace holds projects, agents and terminals.',
              action: 'Create a workspace',
              onPressed: () =>
                  unawaited(store.newWorkspace(context, onlyIfNone: true)),
            ),
          if (host != null && workspace != null && project == null)
            SidebarEmpty(
              touch: touch,
              detail: 'Git shows the repository of a project.',
              action: 'New project',
              onPressed: () => unawaited(store.addProject(context)),
            ),
          if (host != null && workspace != null && project != null) ...[
            const SizedBox(height: 4),
            Expanded(
              child: _mode(
                context,
                host,
                '${host.id}/${workspace.id}/${project.path}',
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
    final controller = _controllers.putIfAbsent(
      key,
      () => GitModeController(run: _run(host.id), folder: path),
    );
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
      onOpenTerminal: onOpenTerminal == null
          ? null
          : (folder) => unawaited(() async {
              final tab = await onOpenTerminal!(host, folder, _terminals[key]);
              if (tab != null) _terminals[key] = tab;
            }()),
      activeKey: _shownDiff(host),
    );
  }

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
