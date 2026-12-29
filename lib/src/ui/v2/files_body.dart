import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/workspace.dart';
import '../../files/file_browser.dart';
import '../../models/host_profile.dart';
import '../../session/local_transport.dart' show isLocalHostId;
import '../../session/session_manager.dart';
import '../terminal_link.dart';
import 'files_mode.dart';
import 'followed_shell.dart';
import 'home_mode.dart';
import 'home_store.dart';
import 'no_workspace.dart';
import 'shell_scope.dart';
import 'sidebar_mode.dart';
import 'sidebar_row.dart';

/// Opens a file of [host] in a tab: at a line, with a word marked there, for a
/// search result.
typedef OpenSidebarFile = void Function(
  HostProfile host,
  String path, {
  int? line,
  String? highlight,
});

/// What Files mode asks of its window beyond opening a file.
typedef SidebarFileActions = ({
  /// A new terminal on the host, in the folder.
  void Function(HostProfile host, String folder) openTerminal,

  /// The path at a shell's prompt.
  void Function(HostProfile host, String path) typePath,

  /// The HTML file, rendered.
  void Function(HostProfile host, String path) openHtml,

  /// The path is gone from the host: what shows it closes.
  void Function(HostProfile host, String path) removed,

  /// The file or folder is called something else now.
  void Function(HostProfile host, String from, String to) renamed,

  /// Follow in terminal: a shell of the host's goes to the folder.
  void Function(HostProfile host, String folder) follow,

  /// The folder the saved host's file tree opens at from now on.
  Future<void> Function(HostProfile host, String root) saveRoot,
});

/// The sidebar's Files mode on the host and workspace Home picks: the header,
/// then [FilesMode] with a controller for each workspace, kept while the
/// window is.
class FilesModeBody extends SidebarModeBody {
  FilesModeBody({
    required this.store,
    required this.sessions,
    required this.noHosts,
    required this.onAddHost,
    required this.onOpenFile,
    this.actions,
    this.panel,
    this.above,
  });

  static const bodyKey = ValueKey('files-body');

  /// The most room [above] takes from the tree.
  static const _aboveHeight = 200.0;

  final HomeStore store;
  final SessionManager sessions;

  /// Whether the profile showing has no host saved.
  final bool Function() noHosts;
  final VoidCallback onAddHost;
  final OpenSidebarFile onOpenFile;

  /// Null leaves out of the menus what only a window can do.
  final SidebarFileActions? actions;

  /// Opens the file drawer of the terminal this screen came from; null when
  /// it came from none.
  final VoidCallback? Function()? panel;

  /// What stands above the tree of [hostId], and scrolls by itself where it
  /// is long.
  final Widget? Function(String hostId)? above;

  /// By `host/workspace`, or `follow/host` with no workspace.
  final Map<String, _Files> _files = {};

  late final _shown = ShownHosts(store);

  /// Follow in terminal, by host: off until asked for, as in the v1 drawer.
  final Map<String, TerminalLink> _follows = {};

  /// The last one built in, to connect from.
  BuildContext? _context;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, sessions]),
    builder: (context, _) {
      _context = context;
      final host = noHosts() ? null : store.host;
      final workspace = store.workspace;
      final waiting = _shown.connecting(context, host);
      // With no project, and so with no workspace either, Files is on the
      // open terminal's folder.
      final shell = waiting ? null : _shellFor(host);
      // A terminal that dropped leaves its tree, to say so.
      final down = shell == null && workspace == null && _isDown(host);
      final files = host == null
          ? null
          : shell != null
          ? _loose(host, shell: shell)
          : workspace != null
          ? _of(host, workspace)
          : down
          ? _loose(host)
          : null;
      if (host != null && shell == null && !down) {
        _files['follow/${host.id}']?.connected = false;
      }
      final touch = ShellScope.phone(context);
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
          if (host != null)
            HostHeader(
              store: store,
              dropped: files?.controller.hostDropped,
              touch: touch,
            ),
          if (host != null && files == null && !waiting)
            touch
                ? Expanded(child: NoWorkspace(store: store))
                : NoWorkspace(store: store),
          // Over a terminal's files it is a row, as over its Git.
          if (shell != null && workspace != null)
            SidebarRow(
              label: 'New project',
              icon: Icons.add,
              touch: touch,
              logName: 'New project',
              onTap: () => unawaited(store.addProject(context)),
            ),
          if (files != null) ...[
            const SizedBox(height: 8),
            if (above?.call(host!.id) case final over?)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: _aboveHeight),
                child: SingleChildScrollView(primary: false, child: over),
              ),
            Expanded(
              child: shell == null
                  ? _mode(host!, files, touch)
                  : ShellFolder(
                      key: ValueKey('follow/${host!.id}'),
                      shell: shell,
                      tab: sessions.activeId,
                      onFolder: (folder) =>
                          unawaited(files.controller.follow(folder)),
                      builder: (context, reread) =>
                          _mode(host, files, touch, onRefresh: reread),
                    ),
            ),
          ],
        ],
      );
    },
  );

  Widget _mode(
    HostProfile host,
    _Files files,
    bool touch, {
    VoidCallback? onRefresh,
  }) => FilesMode(
    key: ObjectKey(files.controller),
    controller: files.controller,
    colourOf: (id) => switch (store.workspace) {
      null => null,
      final ws => store.projectColourOf(host.id, ws, id)?.picked,
    },
    phone: touch,
    onPanel: touch ? panel?.call() : null,
    activePath: _shownPath(host),
    onRefresh: onRefresh,
    onOpenFile: (path, {line, highlight}) =>
        onOpenFile(host, path, line: line, highlight: highlight),
    onOpenTerminal: actions == null
        ? null
        : (folder) => actions!.openTerminal(host, folder),
    onTypePath: actions == null
        ? null
        : (path) => actions!.typePath(host, path),
    onOpenHtml: actions == null
        ? null
        : (path) => actions!.openHtml(host, path),
    onRemoved: actions == null ? null : (path) => actions!.removed(host, path),
    onRenamed: actions == null
        ? null
        : (from, to) => actions!.renamed(host, from, to),
    follow: actions == null ? null : _followOf(host),
    // This machine's own shells are saved nowhere.
    onSaveRoot: actions == null || isLocalHostId(host.id)
        ? null
        : (root) => actions!.saveRoot(host, root),
    onSelectProject: (id) {
      files.controller.selectProject(id);
      store.openProject(id);
    },
    onSelectAll: store.offersAll ? store.pickAllProjects : null,
  );

  /// The terminal Files follows: only with no project, and not while the
  /// host's workspaces are still being read for the first time.
  LiveSession? _shellFor(HostProfile? host) =>
      host == null ||
          store.project != null ||
          (!store.known && store.connecting)
      ? null
      : followedShell(sessions, host);

  TerminalLink _followOf(HostProfile host) => _follows.putIfAbsent(
    host.id,
    () => TerminalLink(
      typePath: (path) => actions!.typePath(host, path),
      changeDirectory: (folder) => actions!.follow(host, folder),
      missing: () => followedShell(sessions, host) == null
          ? 'No terminal is open on ${host.displayName}. Open one to have it '
                'follow.'
          : null,
    ),
  );

  /// The file the tab showing holds, where it is one of [host]'s.
  String? _shownPath(HostProfile host) {
    final id = sessions.activeId;
    if (id == null || sessions.activeKind != TabKind.file) return null;
    return sessions.sessions.any((s) => s.id == id && s.host.id == host.id)
        ? sessions.activePath
        : null;
  }

  /// The controller of [workspace] on [host], brought up to what the store
  /// now says of its projects and of the connection.
  _Files _of(HostProfile host, Workspace workspace) {
    final projects = store.projects;
    final projectId = store.project?.id ?? '';
    final defaultId = store.defaultProject;
    final whole = store.allProjects;
    final said = [
      for (final p in projects) '${p.id} ${p.name} ${p.path}',
      projectId,
      defaultId,
      whole,
    ].join('\n');
    final files = _files.putIfAbsent(
      '${host.id}/${workspace.id}',
      () => _Files(
        FilesModeController(
          host: _hostOf(host),
          projects: projects,
          projectId: projectId,
          workspaceName: workspace.name,
          defaultProjectId: defaultId,
          whole: whole,
        ),
        said,
      ),
    );
    files.controller.workspaceName = workspace.name;
    return _bring(
      files,
      projects,
      projectId,
      said,
      connected: store.connected,
      defaultProjectId: defaultId,
      whole: whole,
    );
  }

  /// Whether the terminal whose folder Files read is down, its tab still
  /// there: the connection dropped. A tab closed leaves nothing to say it
  /// over, and this computer has no connection to drop.
  bool _isDown(HostProfile? host) {
    if (host == null || isLocalHostId(host.id)) return false;
    final shell = _files['follow/${host.id}']?.shell;
    return shell != null &&
        !shell.isConnected &&
        sessions.sessions.contains(shell);
  }

  /// The controller for [host] with no workspace: one tree, from the host's
  /// root or home, read over the shell it follows. With no [shell], that one
  /// is down: the tree says so, and Retry reads over the sidebar's own
  /// connection.
  _Files _loose(HostProfile host, {LiveSession? shell}) {
    final set = host.fileRoot.trim();
    final root = set.isEmpty ? '~' : set;
    final projects = [AgentProject(id: '', name: root, path: root)];
    final files = _files.putIfAbsent(
      'follow/${host.id}',
      () => _Files(
        FilesModeController(
          host: _shellHost(host),
          projects: projects,
          projectId: '',
          workspaceName: host.displayName,
          loose: true,
        ),
        root,
      ),
    );
    final connected = shell != null || store.connected;
    if (shell != null) {
      // Back from being down: what could not be read is read again.
      if (files.down) files.connected = false;
      files
        ..shell = shell
        ..down = false;
    } else if (!files.down) {
      files
        ..down = true
        ..connected = connected;
      // It tells its listeners at once, which a build cannot take.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!files.gone) files.controller.dropped();
      });
    }
    return _bring(files, projects, '', root, connected: connected);
  }

  /// [files] told of new projects, and read again where it is back.
  _Files _bring(
    _Files files,
    List<AgentProject> projects,
    String projectId,
    String said, {
    required bool connected,
    String? defaultProjectId,
    bool whole = true,
  }) {
    final back = connected && !files.connected;
    final changed = files.said != said;
    files
      ..connected = connected
      ..said = said;
    if (changed || back) {
      // It tells its listeners at once, which a build cannot take.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (files.gone) return;
        if (changed) {
          files.controller.update(
            projects,
            projectId,
            defaultProjectId: defaultProjectId,
            whole: whole,
          );
        }
        // What could not be read while away is read now.
        if (back &&
            (files.controller.failure != null ||
                files.controller.hostDropped.value)) {
          unawaited(files.controller.refresh());
        }
      });
    }
    return files;
  }

  /// The host as the followed shell's connection reads it, whichever shell
  /// that is when asked; with none up, as the sidebar's own does.
  FilesHost _shellHost(HostProfile host) {
    HomeLink? link() => store.isLive(host.id) ? store.linkTo(host.id) : null;
    return FilesHost(
      name: host.displayName,
      browser: () =>
          followedShell(sessions, host)?.fileBrowser ??
          link()?.browser ??
          (throw const FileBrowserException('Not connected.')),
      run: (command) {
        final run = followedShell(sessions, host)?.commands ?? link()?.commands;
        if (run == null) throw const FileBrowserException('Not connected.');
        return run(command);
      },
      isConnected: () =>
          followedShell(sessions, host) != null || store.isLive(host.id),
      reconnect: _reconnect,
    );
  }

  /// Only the host showing has a controller on screen to ask.
  Future<void> _reconnect() async {
    final context = _context;
    if (context != null && context.mounted) {
      await store.ensureConnected(context);
    }
  }

  FilesHost _hostOf(HostProfile host) => FilesHost(
    name: host.displayName,
    browser: () =>
        store.linkTo(host.id)?.browser ??
        (throw const FileBrowserException('Not connected.')),
    run: (command) {
      final run = store.linkTo(host.id)?.commands;
      if (run == null) throw const FileBrowserException('Not connected.');
      return run(command);
    },
    isConnected: () => store.linkTo(host.id)?.isConnected() ?? false,
    reconnect: _reconnect,
  );

  /// The controller of what is showing, where there is one.
  FilesModeController? get current {
    final host = noHosts() ? null : store.host;
    if (host == null) return null;
    final shell = _shellFor(host);
    if (shell != null) return _loose(host, shell: shell).controller;
    final workspace = store.workspace;
    if (workspace != null) return _of(host, workspace).controller;
    return _isDown(host) ? _loose(host).controller : null;
  }

  /// Hangs the tree of [project], which holds [folder], from it.
  void show(String project, String folder) =>
      unawaited(current?.hangAt(project, folder));

  @override
  bool search() {
    final files = current;
    files?.searchContent();
    return files != null;
  }

  @override
  void dispose() {
    for (final follow in _follows.values) {
      follow.dispose();
    }
    for (final files in _files.values) {
      files.gone = true;
      files.controller.dispose();
    }
    _files.clear();
  }
}

/// A controller, and what it was last told.
class _Files {
  _Files(this.controller, this.said);

  final FilesModeController controller;
  String said;
  bool connected = false;

  /// The terminal last followed, and whether it has since dropped.
  LiveSession? shell;
  bool down = false;
  bool gone = false;
}
