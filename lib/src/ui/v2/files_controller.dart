import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../agent/workspace.dart';
import '../../files/file_browser.dart';
import '../../files/project_search.dart';
import '../../files/transfers.dart';
import '../../telemetry/app_log.dart';

/// The host a [FilesModeController] reads, as the shell hands it over.
class FilesHost {
  const FilesHost({
    required this.name,
    required this.browser,
    required this.run,
    required this.isConnected,
    required this.reconnect,
  });

  /// The host's name, for what is said about it.
  final String name;

  /// The browser for the connection as it is now; a reconnect makes a new
  /// one. It stays the caller's to close.
  final FileBrowser Function() browser;

  /// A command on the host beside the shell, `CommandCapable.run`. Null on a
  /// host with no `sh`, such as Windows, where Files is not offered yet.
  final Stream<String> Function(String command)? run;

  final bool Function() isConnected;

  /// Connects again; completes once it has, or has given up.
  final Future<void> Function() reconnect;
}

/// What the box above the tree asks: names of files, or what is in them.
enum FilesSearchMode { name, content }

/// Why something could not be read: the card's title and what it says.
typedef FilesFailure = ({String title, String detail});

/// One line of the tree. Null [entry] is a line saying something about the
/// folder above: that it is empty, holds only dotfiles while they are hidden,
/// or could not be read.
typedef FilesRow = ({
  RemoteEntry? entry,
  int depth,
  bool unreadable,
  bool hidden,
});

/// What is being named in the tree.
enum FilesEditKind { newFile, newFolder, rename }

/// The name field in the tree: a new file or folder in [folder], or [entry]'s
/// new name.
class FilesEdit {
  FilesEdit(this.kind, this.folder, {this.entry, this.project = ''})
    : text = TextEditingController(text: entry?.name) {
    // Typing replaces the name and keeps what says which kind of file it is.
    final name = text.text;
    final dot = name.lastIndexOf('.');
    text.selection = TextSelection(
      baseOffset: 0,
      extentOffset: dot > 0 ? dot : name.length,
    );
  }

  final FilesEditKind kind;
  final String folder;
  final RemoteEntry? entry;

  /// The project whose row asked, by id.
  final String project;
  final TextEditingController text;

  /// Why the name was not taken, under the field.
  String? error;
  var saving = false;
}

/// An upload or download the tree shows a row for.
class FilesJob {
  FilesJob({
    required this.upload,
    required this.anchor,
    required this.name,
    this.zip,
    this.localPath,
    this.replace = false,
    this.project,
  });

  final bool upload;

  /// The folder an upload goes into; what a download brings down.
  final String anchor;
  final String name;

  /// For a folder's download: as an archive, or as its tree. Null for a file.
  final bool? zip;

  /// An upload's file on this device, and whether it may replace one.
  final String? localPath;
  final bool replace;

  /// The project of the row it was asked from; null for the selected one.
  final String? project;

  Transfer? transfer;

  /// Set once it has failed: what the row says, and offers Retry under.
  String? failure;

  /// Cancel was asked for, from the Transfers tab or the row.
  var cancelAsked = false;

  /// The row's ✕ was tapped: the row is gone whatever the transfer does.
  var dismissed = false;
}

/// A project's matching lines: those listed, and how many there were.
typedef FilesGroup = ({AgentProject project, List<SearchHit> hits, int total});

/// Everything the sidebar's Files mode knows about one workspace: its tree,
/// one root for each project, the name filter and the content search. It
/// outlives the view, so switching the sidebar's mode loses nothing.
class FilesModeController extends ChangeNotifier {
  FilesModeController({
    required this.host,
    required this._projects,
    required this._projectId,
    required this.workspaceName,
    this.defaultProjectId,
    this.loose = false,
    this.whole = true,
  });

  /// No workspace: the one project is the folder the tree hangs from, and
  /// the tree follows a terminal, see [follow].
  final bool loose;

  final FilesHost host;

  /// As the workspace is called now.
  String workspaceName;

  List<AgentProject> _projects;
  String _projectId;

  /// The project the header's menu calls the default one.
  String? defaultProjectId;

  /// The sidebar is on All projects: every root shows and is searched, else
  /// the selected project's alone.
  bool whole;

  List<AgentProject> get projects => _projects;

  /// The projects whose roots show.
  List<AgentProject> get shown => whole ? _projects : [?project];
  String get projectId => _projectId;

  /// The selected project: its root is open, and the header and the toolbar
  /// act on it.
  AgentProject? get project {
    for (final p in _projects) {
      if (p.id == _projectId) return p;
    }
    return _projects.firstOrNull;
  }

  static const debounce = Duration(milliseconds: 250);

  /// How many projects are searched at once: each takes a channel, and a
  /// server allows about ten.
  static const parallel = 4;

  final nameText = TextEditingController();
  final contentText = TextEditingController();

  /// The tree is folded under the workspace's name. Nothing else changes: what
  /// is open, picked, scrolled to and on its way stays as it is.
  bool get treeShut => _treeShut;
  var _treeShut = false;

  void toggleTree() {
    _treeShut = !_treeShut;
    _changed();
  }

  /// Opens the tree again, for something that is to be seen in it.
  void openTree() {
    if (_treeShut) toggleTree();
  }

  /// The sections shut under the tree, kept apart for each workspace.
  final shutBelow = <String>{};

  /// The box's focus, which [searchContent] takes.
  final focus = FocusNode();

  var _mode = FilesSearchMode.name;
  FilesSearchMode get mode => _mode;

  /// Set once a read or a search fails because the connection went, and
  /// cleared by the next that succeeds: the shell's red dot.
  final hostDropped = ValueNotifier(false);

  var _disposed = false;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// A read may end after the controller has gone.
  void _drop(bool dropped) {
    if (!_disposed) hostDropped.value = dropped;
  }

  // --- the tree -------------------------------------------------------

  String? _home;

  /// A Windows host answers SFTP with `/C:/…`, and has no `sh`.
  bool get supported =>
      host.run != null && !RegExp(r'^/[A-Za-z]:').hasMatch(_home ?? '');

  /// The projects whose root is open: only these are listed and asked git. The
  /// selected one, and those opened by hand since it was picked.
  late final Set<String> _open = {?project?.id};
  bool isOpen(String id) => _open.contains(id);

  /// Opens a project's root, or shuts it.
  Future<void> toggleProject(String id) async {
    if (!_open.remove(id)) _open.add(id);
    _changed();
    await open();
  }

  /// The folder [id]'s root row stands for, asked of the host where the
  /// project has not been read. Null when the host does not answer.
  Future<String?> folderOf(String id) async {
    final project = _projects.where((p) => p.id == id).firstOrNull;
    if (project == null) return null;
    try {
      final home = _home ??= await host.browser().resolveHome();
      _roots[id] ??= RemotePath.resolve(project.path, home);
    } on Object {
      return null;
    }
    return rootOf(id);
  }

  /// Listings by folder, kept across projects, so a project opened again is
  /// on show at once.
  final Map<String, List<RemoteEntry>> _listings = {};
  final Set<String> _expanded = {};
  final Set<String> _loading = {};
  final Set<String> _unreadable = {};

  /// Each project's folder as an absolute path, once read.
  final Map<String, String> _roots = {};
  final Map<String, Map<String, String>> _marks = {};

  /// Where a project's tree hangs while it is not the project's folder, and
  /// the folders it hung from before. Kept, as is how far down the tree is
  /// scrolled, while the window lives, as the v1 drawer kept them for its
  /// terminal.
  final Map<String, String> _moved = {};
  final Map<String, List<String>> _history = {};
  double scroll = 0;

  /// File names by the folder they were read under, for the filter and the
  /// palette, read the first time they are asked for.
  final Map<String, List<String>> _files = {};
  final Set<String> _reading = {};

  /// Projects a Refresh asked for while they were being read.
  final Set<String> _again = {};
  final Set<String> _readingFiles = {};
  final Map<String, FilesFailure> _failures = {};

  /// The file last tapped.
  String? selected;

  /// The row last tapped, a folder's too: what Type path types.
  String? focused;

  /// The folder the selected project's tree hangs from, and any project's.
  String? get root => rootOf(_projectId);
  String? rootOf(String id) => _moved[id] ?? _roots[id];

  /// Whether the selected project's tree hangs from a folder other than its
  /// own.
  bool get moved {
    final at = _moved[_projectId];
    return at != null && at != _roots[_projectId];
  }

  /// Whether the tree was moved and can go back.
  bool get canGoBack => _history[_projectId]?.isNotEmpty ?? false;

  bool get reading => _reading.isNotEmpty;
  bool get readingFiles => _readingFiles.isNotEmpty;
  FilesFailure? get failure => _failures[_projectId];
  FilesFailure? failureOf(String id) => _failures[id];
  bool get hasTree => isListed(_projectId);
  bool isListed(String id) => _listings.containsKey(rootOf(id));

  /// Whether [id]'s first listing is on its way.
  bool isReading(String id) =>
      _reading.contains(id) && !_listings.containsKey(rootOf(id));

  bool isExpanded(String folder) => _expanded.contains(folder);
  bool isLoading(String folder) =>
      _loading.contains(folder) && !_listings.containsKey(folder);

  /// Git's letter for [path] in the tree of project [id].
  String? markOf(String id, String path) {
    final root = rootOf(id);
    if (root == null || !RemotePath.isWithin(path, root)) return null;
    return _marks[id]?[path.substring(root == '/' ? 1 : root.length + 1)];
  }

  /// The folder [project]'s tree hangs from, as it is said.
  String shownPath(AgentProject project) =>
      said(rootOf(project.id) ?? project.path);

  /// [path] from home where it lies under it.
  String said(String path) {
    final home = _home;
    if (home == null || home == '/' || !RemotePath.isWithin(path, home)) {
      return path;
    }
    return '~${path.substring(home.length)}';
  }

  /// The terminal's folder, as last asked for and as last opened.
  String? _asked;
  String? followed;

  /// [followed] until the tree has scrolled to it.
  String? unseen;

  /// Opens the tree down to the terminal's [folder] and draws it selected.
  /// Only when the folder is another one than before, so a tree since moved or
  /// shut stays as it was left. A folder outside the tree takes the tree
  /// there, ‹ going back.
  Future<void> follow(String folder) {
    _asked = folder;
    return _reveal();
  }

  Future<void> _reveal() async {
    final home = _home;
    final asked = _asked;
    if (home == null || asked == null || !hasTree) return;
    final path = RemotePath.resolve(asked, home);
    if (path == followed) return;
    followed = unseen = path;
    if (!RemotePath.isWithin(path, root!)) {
      final own = _roots[_projectId]!;
      await setRoot(RemotePath.isWithin(path, own) ? own : path);
    }
    final top = root!;
    final down = [
      for (var at = path; at != top && at != '/'; at = RemotePath.parent(at))
        at,
    ];
    _expanded.addAll(down);
    _changed();
    await Future.wait([
      for (final at in down)
        if (!_listings.containsKey(at)) _list(at, project),
    ]);
  }

  /// Opens the folders down to [path], a search result in the project [id],
  /// so the tree has it on show once the search is left, as v1's drawer did.
  Future<void> reveal(String path, String id) async {
    openTree();
    final top = await folderOf(id);
    if (top == null || !RemotePath.isWithin(path, top)) return;
    _open.add(id);
    unawaited(open());
    final down = [
      for (
        var at = RemotePath.parent(path);
        at != top && at != '/';
        at = RemotePath.parent(at)
      )
        at,
    ];
    _expanded.addAll(down);
    _changed();
    final of = _projects.where((p) => p.id == id).firstOrNull;
    await Future.wait([
      for (final at in down)
        if (!_listings.containsKey(at)) _list(at, of),
    ]);
  }

  /// Hangs the tree from [folder], remembering where it hung.
  Future<void> setRoot(String folder) async {
    final from = root;
    if (from == null || folder == from) return;
    (_history[_projectId] ??= []).add(from);
    await _hang(folder);
  }

  /// Hangs the tree of project [id], which holds [folder], from it: read or
  /// not yet.
  Future<void> hangAt(String id, String folder) {
    openTree();
    // Not selectProject: it reads the project's own root, which a read of
    // [folder] would then wait behind.
    final switched = id != _projectId;
    if (switched) {
      _pick(id);
    } else {
      _open.add(id);
    }
    if (root != null) return folder == root ? open() : setRoot(folder);
    _moved[id] = folder;
    _changed();
    return open();
  }

  /// [id] is the selected project now: its root open, the others shut.
  void _pick(String id) {
    _projectId = id;
    _open
      ..clear()
      ..add(id);
    nameText.clear();
    selected = focused = null;
    editing = null;
    _changed();
  }

  /// Goes back to the folder the tree hung from before.
  Future<void> back() async {
    if (!canGoBack) return;
    await _hang(_history[_projectId]!.removeLast());
  }

  Future<void> _hang(String folder) async {
    final id = _projectId;
    if (folder == _roots[id]) {
      _moved.remove(id);
    } else {
      _moved[id] = folder;
    }
    // A name filter and the results of a search belong to the tree they were
    // made against.
    scroll = 0;
    nameText.clear();
    editing = null;
    _stop();
    searched = '';
    _results.clear();
    searchFailure = null;
    _failures.remove(id);
    _open.add(id);
    _changed();
    if (project case final project?) await _read(project);
  }

  /// Shuts every folder, and every project but the selected one.
  void collapseAll() {
    _expanded.clear();
    _open.removeWhere((id) => id != project?.id);
    _changed();
  }

  /// The listed entry at [path], if its folder has been read.
  RemoteEntry? entryAt(String path) => _listings[RemotePath.parent(path)]
      ?.where((entry) => entry.path == path)
      .firstOrNull;

  /// Reads the open projects that have not been yet.
  Future<void> open() => _readAll([
    for (final p in _projects)
      if (isOpen(p.id) &&
          !_listings.containsKey(rootOf(p.id)) &&
          !_failures.containsKey(p.id))
        p,
  ]);

  /// Reads the open projects again, the tree staying on show meanwhile. A shut
  /// one is read when it is next opened. One being read already is read once
  /// more when that ends, as what it has listed may be old.
  Future<void> refresh() async {
    _files.clear();
    for (final p in _projects) {
      if (isOpen(p.id)) continue;
      _listings.remove(rootOf(p.id));
      _failures.remove(p.id);
    }
    _again.addAll(_reading);
    await _readAll([
      for (final p in _projects)
        if (isOpen(p.id)) p,
    ]);
    await _readFilterNames();
  }

  /// A few at a time, as a search: a project's error stays its own.
  Future<void> _readAll(List<AgentProject> projects) async {
    for (var i = 0; i < projects.length; i += parallel) {
      await Future.wait(projects.skip(i).take(parallel).map(_read));
    }
  }

  Future<void> _read(AgentProject project) async {
    if (host.run == null) return;
    final id = project.id;
    if (!_reading.add(id)) return;
    _files.remove(rootOf(id));
    _files.remove(_roots[id]);
    _failures.remove(id);
    _changed();
    String? read;
    try {
      final browser = host.browser();
      final home = _home ??= await browser.resolveHome();
      if (!supported) return;
      _roots[id] = RemotePath.resolve(project.path, home);
      final root = read = rootOf(id)!;
      _listings[root] = await browser.list(root);
      _drop(false);
      _changed();
      unawaited(_reveal());
      await Future.wait([
        _readMarks(id, root),
        for (final folder in _expanded.toList())
          if (folder != root && RemotePath.isWithin(folder, root))
            _list(folder, project),
      ]);
    } on Object catch (error) {
      // Not of a folder the tree has since left.
      if (read == null || read == rootOf(id)) _fail(id, project, error);
    } finally {
      _reading.remove(id);
      _changed();
      // Asked for again, or moved, while this was reading: still to be read.
      final again = _again.remove(id);
      final moved = read != null && read != rootOf(id);
      if (!_disposed && (again || moved) && isOpen(id)) {
        unawaited(_read(project));
      }
    }
  }

  /// The connection the tree was read over has dropped: the tree says so, and
  /// so does a search under way.
  void dropped() {
    final project = this.project;
    if (_disposed || project == null) return;
    if (searching || searchFailure != null) _searchStopped(dropped: true);
    _fail(project.id, project, null);
    _changed();
  }

  /// Without an [error], the connection is known to have gone.
  void _fail(String id, AgentProject project, Object? error) {
    final gone = error == null || !host.isConnected();
    if (gone) _drop(true);
    _listings.remove(rootOf(id));
    _failures[id] = (
      title: 'Could not read ${shownPath(project)}',
      detail: gone
          ? '${host.name} is not connected. Retry reconnects, then reads the '
                'folder again.'
          : '$error',
    );
  }

  /// Connects again where the connection went, then reads what is open.
  Future<void> retry() async {
    if (!host.isConnected()) await host.reconnect();
    await refresh();
  }

  Future<void> _readMarks(String id, String root) async {
    try {
      final lines = await host.run!(projectStatusCommand(root)).toList();
      _marks[id] = parseProjectStatus(lines);
    } on Object {
      // No marks is all this costs; the listing says if the host is gone.
    }
    _changed();
  }

  Future<void> _list(String folder, AgentProject? project) async {
    _loading.add(folder);
    _unreadable.remove(folder);
    _changed();
    try {
      _listings[folder] = await host.browser().list(folder);
    } on Object catch (error) {
      if (!host.isConnected() && project != null) {
        _fail(project.id, project, error);
      } else {
        _listings.remove(folder);
        _unreadable.add(folder);
      }
    } finally {
      _loading.remove(folder);
      _changed();
    }
  }

  /// Opens a folder, or shuts it.
  Future<void> toggle(String folder, [String? id]) async {
    if (_expanded.remove(folder)) {
      _changed();
      return;
    }
    _expanded.add(folder);
    await _list(
      folder,
      _projects.where((p) => p.id == (id ?? _projectId)).firstOrNull,
    );
  }

  /// Whether all that [folder] holds is hidden by the dotfiles toggle.
  bool onlyDotfiles(String folder) =>
      (_listings[folder]?.isNotEmpty ?? false) &&
      _listings[folder]!.every((entry) => entry.isHidden);

  /// [folder]'s listing with the files git says were deleted from it put back
  /// by name, so that they can be seen.
  List<RemoteEntry> _withDeleted(String id, String folder) {
    final listed = _listings[folder] ?? const <RemoteEntry>[];
    final root = rootOf(id);
    final names = {for (final entry in listed) entry.name};
    final gone = [
      for (final MapEntry(key: path, value: mark)
          in (_marks[id] ?? const <String, String>{}).entries)
        if (mark == 'D' &&
            root != null &&
            RemotePath.parent(RemotePath.join(root, path)) == folder &&
            !names.contains(RemotePath.basename(path)))
          RemoteEntry(
            name: RemotePath.basename(path),
            path: RemotePath.join(root, path),
            kind: RemoteEntryKind.file,
          ),
    ];
    if (gone.isEmpty || !_listings.containsKey(folder)) return listed;
    final files = [...listed.where((e) => !e.isTraversable), ...gone]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return [...listed.where((e) => e.isTraversable), ...files];
  }

  /// The tree of project [id] as its lines, dotfiles only where [dotfiles]
  /// says.
  List<FilesRow> rows({required bool dotfiles, String? id}) {
    final project = id ?? _projectId;
    final rows = <FilesRow>[];
    void walk(String folder, int depth) {
      for (final entry in _withDeleted(project, folder)) {
        if (entry.isHidden && !dotfiles) continue;
        rows.add((
          entry: entry,
          depth: depth,
          unreadable: false,
          hidden: false,
        ));
        final path = entry.path;
        if (!entry.isTraversable || !_expanded.contains(path)) continue;
        if (_unreadable.contains(path)) {
          rows.add((
            entry: null,
            depth: depth + 1,
            unreadable: true,
            hidden: false,
          ));
          continue;
        }
        final before = rows.length;
        walk(path, depth + 1);
        if (rows.length == before && _listings.containsKey(path)) {
          rows.add((
            entry: null,
            depth: depth + 1,
            unreadable: false,
            hidden: !dotfiles && onlyDotfiles(path),
          ));
        }
      }
    }

    final root = rootOf(project);
    if (root != null) walk(root, 0);
    return rows;
  }

  // --- naming, deleting -----------------------------------------------

  /// The name field on show, if any.
  FilesEdit? editing;

  /// Opens the field for a new file or folder in [folder] of project [id],
  /// the selected one without it.
  Future<void> startNew(FilesEditKind kind, String folder, [String? id]) async {
    id ??= _projectId;
    // A filtered tree could leave the field, or what it makes, out of sight.
    nameText.clear();
    editing = FilesEdit(kind, folder, project: id);
    _changed();
    await _showFolder(folder, id);
  }

  /// Opens [folder] and the root of project [id] that holds it, so that what
  /// happens there is seen.
  Future<void> _showFolder(String folder, String id) async {
    if (!isOpen(id)) await toggleProject(id);
    if (folder != rootOf(id) && !_expanded.contains(folder)) {
      await toggle(folder, id);
    }
  }

  void startRename(RemoteEntry entry, [String? id]) {
    editing = FilesEdit(
      FilesEditKind.rename,
      RemotePath.parent(entry.path),
      entry: entry,
      project: id ?? _projectId,
    );
    _changed();
  }

  void cancelEdit() {
    editing = null;
    _changed();
  }

  void editTyped() {
    if (editing?.error == null) return;
    editing!.error = null;
    _changed();
  }

  /// Does what the field asks. Answers with the path made or renamed to, or
  /// null when nothing was done; a refusal stays under the field.
  Future<String?> commitEdit() async {
    final edit = editing;
    if (edit == null || edit.saving) return null;
    final name = edit.text.text;
    if (name.trim().isEmpty || name == edit.entry?.name) {
      cancelEdit();
      return null;
    }
    if (name == '.' || name == '..' || name.contains('/')) {
      edit.error = 'A name cannot be "." or ".." or hold a /';
      _changed();
      return null;
    }
    edit.saving = true;
    final target = RemotePath.join(edit.folder, name);
    try {
      final browser = host.browser();
      // Asked of the host, not the tree: SFTP writes over a file, and a
      // local rename lands on one.
      final there = (await browser.list(edit.folder))
          .where((e) => e.name == name)
          .firstOrNull;
      if (there != null) {
        final what = there.kind == RemoteEntryKind.directory
            ? 'folder'
            : 'file';
        edit.error = 'A $what named $name already exists';
        return null;
      }
      switch (edit.kind) {
        case FilesEditKind.newFile:
          appLog.add('action files new file');
          await browser.writeText(target, '');
        case FilesEditKind.newFolder:
          appLog.add('action files new folder');
          await browser.makeDirectory(target);
        case FilesEditKind.rename:
          appLog.add('action files rename');
          await browser.rename(edit.entry!.path, target);
          _moveOpen(edit.entry!.path, target);
      }
      if (editing == edit) editing = null;
      selected = focused = target;
      await reload(edit.folder, edit.project);
      return target;
    } on FileBrowserException catch (error) {
      edit.error = error.message;
      return null;
    } finally {
      edit.saving = false;
      _changed();
    }
  }

  /// Keeps the folders open under [from] open under its new name.
  void _moveOpen(String from, String to) {
    for (final folder in _expanded.toList()) {
      if (!RemotePath.isWithin(folder, from)) continue;
      _expanded.remove(folder);
      final moved = '$to${folder.substring(from.length)}';
      _expanded.add(moved);
      final listing = _listings.remove(folder);
      if (listing == null) continue;
      _listings[moved] = [
        for (final entry in listing)
          RemoteEntry(
            name: entry.name,
            path: RemotePath.join(moved, entry.name),
            kind: entry.kind,
            size: entry.size,
            modified: entry.modified,
            targetIsDirectory: entry.targetIsDirectory,
          ),
      ];
    }
  }

  /// Removes [entry] from the host, a folder with everything in it. Answers
  /// with why not, or null once it is gone.
  Future<String?> delete(RemoteEntry entry, [String? id]) async {
    appLog.add('action files delete');
    try {
      await host.browser().delete(
        entry.path,
        recursive: entry.kind == RemoteEntryKind.directory,
      );
    } on FileBrowserException catch (error) {
      return error.message;
    }
    _expanded.removeWhere((f) => RemotePath.isWithin(f, entry.path));
    _listings.removeWhere((f, _) => RemotePath.isWithin(f, entry.path));
    if (selected case final at? when RemotePath.isWithin(at, entry.path)) {
      selected = null;
    }
    if (focused case final at? when RemotePath.isWithin(at, entry.path)) {
      focused = null;
    }
    await reload(RemotePath.parent(entry.path), id);
    return null;
  }

  /// Reads [folder] of project [id] again after something in it changed, with
  /// the file names and git's marks.
  Future<void> reload(String folder, [String? id]) async {
    if (_disposed) return;
    id ??= _projectId;
    _files.clear();
    await _list(folder, _projects.where((p) => p.id == id).firstOrNull);
    final root = rootOf(id);
    if (root == null) return;
    await _readMarks(id, root);
    await _readFilterNames();
  }

  // --- uploads and downloads ------------------------------------------

  final List<FilesJob> jobs = [];

  /// [job]'s transfer has begun: its row shows and follows it.
  void attach(FilesJob job, Transfer transfer) {
    job.transfer = transfer;
    unawaited(transfer.cancelled.then((_) => job.cancelAsked = true));
    if (!job.dismissed && !jobs.contains(job)) jobs.add(job);
    _changed();
  }

  /// [job]'s transfer is over. Its row goes, unless it failed or was stopped
  /// from somewhere else: then it says so and offers Retry.
  void settle(FilesJob job) {
    final transfer = job.transfer;
    final state = transfer?.state;
    final stopped = state == TransferState.cancelled && job.cancelAsked;
    if (job.dismissed || !(stopped || state == TransferState.failed)) {
      // Done, or a save dialog shut without a choice.
      jobs.remove(job);
    } else {
      final what = job.upload ? 'Upload' : 'Download';
      if (!host.isConnected()) {
        _drop(true);
        job.failure = '$what failed · connection lost';
      } else {
        job.failure = stopped
            ? '$what cancelled'
            : '$what failed · ${transfer!.error}';
      }
    }
    _changed();
  }

  /// The row's ✕: stops a transfer under way, and takes the row away.
  void dismiss(FilesJob job) {
    job.dismissed = true;
    final transfer = job.transfer;
    if (transfer != null) transfers.cancel(transfer);
    jobs.remove(job);
    _changed();
  }

  /// Sends [job]'s file up, its folder opened so the row is in sight. True
  /// once it is on the host.
  Future<bool> upload(FilesJob job) async {
    // As for a new file: its row and what arrives are to be seen.
    nameText.clear();
    job
      ..failure = null
      ..cancelAsked = false;
    final folder = job.anchor;
    final id = job.project ?? _projectId;
    unawaited(_showFolder(folder, id));
    try {
      await transfers.run(
        name: job.name,
        host: host.name,
        direction: TransferDirection.upload,
        work: (transfer) {
          attach(job, transfer);
          return host.browser().upload(
            job.localPath!,
            RemotePath.join(folder, job.name),
            replace: job.replace,
            onProgress: transfer.report,
            cancel: transfer.cancelled,
          );
        },
      );
    } on Object {
      // The row and the Transfers tab say what happened.
    }
    final arrived = job.transfer?.state == TransferState.done;
    settle(job);
    if (arrived) await reload(folder, id);
    return arrived;
  }

  // --- the name filter ------------------------------------------------

  void filterNames(String text) {
    _changed();
    unawaited(_readFilterNames());
  }

  /// While a name is typed, the file names of every project's tree.
  Future<void> _readFilterNames() async {
    final projects = shown;
    for (var i = 0; i < projects.length; i += parallel) {
      if (nameText.text.isEmpty || host.run == null) return;
      await Future.wait([
        for (final p in projects.skip(i).take(parallel))
          _readNamesOf(p, moved: true),
      ]);
    }
  }

  Future<void> _readFiles(String? folder) async {
    if (folder == null ||
        _files.containsKey(folder) ||
        !_readingFiles.add(folder)) {
      return;
    }
    _changed();
    try {
      final lines = await host.run!(projectFilesCommand(folder)).toList();
      final files = parseProjectFiles(lines);
      if (files != null) _files[folder] = files;
    } on Object {
      // Typed in again, it is asked again.
      if (!host.isConnected()) _drop(true);
    } finally {
      _readingFiles.remove(folder);
      _changed();
    }
  }

  /// Reads the file names of every project not read yet, for a search by
  /// name across the workspace.
  Future<void> readNames() async {
    if (host.run == null) return;
    for (var i = 0; i < _projects.length; i += parallel) {
      await Future.wait([
        for (final p in _projects.skip(i).take(parallel)) _readNamesOf(p),
      ]);
    }
  }

  /// The names under [project]'s folder, or where its tree hangs when [moved].
  Future<void> _readNamesOf(AgentProject project, {bool moved = false}) async {
    // Not connected: there is nothing to name.
    if (await folderOf(project.id) == null) return;
    await _readFiles(moved ? rootOf(project.id) : _roots[project.id]);
  }

  /// Every file whose name is read, each with its project, its full path and
  /// the folder it lies in under the project.
  Iterable<({AgentProject project, String path, String folder})> names() sync* {
    for (final project in _projects) {
      // The palette names what is in the project's folder, wherever its tree
      // hangs.
      final root = _roots[project.id];
      for (final file in _files[root] ?? const <String>[]) {
        if (file.endsWith('/')) continue;
        final slash = file.lastIndexOf('/');
        yield (
          project: project,
          path: root == '/' ? '/$file' : '$root/$file',
          folder: slash < 0 ? '' : file.substring(0, slash),
        );
      }
    }
  }

  /// What the open folders inside .git and node_modules hold: the walk for
  /// names stays out of them, and the filter looks where the tree is open.
  Iterable<String> _openSkipped(
    String folder, [
    String relative = '',
    bool inside = false,
  ]) sync* {
    for (final entry in _listings[folder] ?? const <RemoteEntry>[]) {
      final path = relative.isEmpty ? entry.name : '$relative/${entry.name}';
      final isFolder = entry.isTraversable;
      if (inside) yield isFolder ? '$path/' : path;
      if (isFolder && isExpanded(entry.path)) {
        yield* _openSkipped(
          entry.path,
          path,
          inside || projectSkip.contains(entry.name),
        );
      }
    }
  }

  /// The tree of project [id] narrowed to the files and folders whose name
  /// holds what is typed, under the folders leading to them, and how many
  /// there are of each. Null while the names are not read.
  ({List<FilesRow> rows, int count, int folders})? filtered({
    required bool dotfiles,
    String? id,
  }) {
    final root = rootOf(id ?? _projectId);
    final files = _files[root];
    if (files == null || root == null) return null;
    final needle = nameText.text.toLowerCase();
    final matches = <({List<String> parts, bool isFolder})>[];
    for (final line in files.followedBy(_openSkipped(root))) {
      final isFolder = line.endsWith('/');
      final parts = (isFolder ? line.substring(0, line.length - 1) : line)
          .split('/');
      if (parts.last.toLowerCase().contains(needle) &&
          (dotfiles || !parts.any((part) => part.startsWith('.')))) {
        matches.add((parts: parts, isFolder: isFolder));
      }
    }
    final tree = <String, Object>{};
    for (final (:parts, :isFolder) in matches) {
      var folder = tree;
      for (final part in parts.take(parts.length - 1)) {
        folder = folder.putIfAbsent(
          part,
          () => <String, Object>{},
        ) as Map<String, Object>;
      }
      if (isFolder) {
        folder.putIfAbsent(parts.last, () => <String, Object>{});
      } else {
        folder[parts.last] = true;
      }
    }
    final rows = <FilesRow>[];
    void walk(Map<String, Object> folder, String path, int depth) {
      final names = folder.keys.toList()
        ..sort((a, b) {
          final kind = (folder[a] is Map ? 0 : 1) - (folder[b] is Map ? 0 : 1);
          return kind != 0 ? kind : a.toLowerCase().compareTo(b.toLowerCase());
        });
      for (final name in names) {
        final child = folder[name];
        final full = RemotePath.join(path, name);
        rows.add((
          entry: RemoteEntry(
            name: name,
            path: full,
            kind: child is Map
                ? RemoteEntryKind.directory
                : RemoteEntryKind.file,
          ),
          depth: depth,
          unreadable: false,
          hidden: false,
        ));
        if (child is Map<String, Object>) walk(child, full, depth + 1);
      }
    }

    walk(tree, root, 0);
    final folders = matches.where((match) => match.isFolder).length;
    return (rows: rows, count: matches.length - folders, folders: folders);
  }

  // --- content search -------------------------------------------------

  Timer? _wait;
  var _generation = 0;
  final Map<StreamSubscription<String>, Completer<List<String>?>> _running = {};
  final Map<String, ProjectHits> _results = {};
  final Set<String> _pending = {};
  final Set<String> _folded = {};

  /// The word the results are for.
  String searched = '';
  FilesFailure? searchFailure;

  bool get searching => _pending.isNotEmpty;

  var _stopped = false;

  /// The search was ended by hand: what is listed is what it had found. The
  /// next search, or the results going, clears it.
  bool get stopped => _stopped;

  /// The result last tapped.
  SearchHit? selectedHit;

  int get total => _results.values.fold(0, (sum, r) => sum + r.total);
  bool get capped => total > searchCap;

  bool isFolded(String projectId) => _folded.contains(projectId);

  void fold(String projectId) {
    if (!_folded.remove(projectId)) _folded.add(projectId);
    _changed();
  }

  /// The projects with matches, in the workspace's order. At most
  /// [searchCap] lines between them, shared so that one project's many never
  /// hide another's few.
  List<FilesGroup> get groups {
    final found = [
      for (final p in shown)
        if (_results[p.id] case final r? when r.total > 0) (project: p, r: r),
    ];
    final share = <String, int>{};
    var room = searchCap;
    var left = found.length;
    for (final f
        in found.toList()
          ..sort((a, b) => a.r.hits.length.compareTo(b.r.hits.length))) {
      final take = f.r.hits.length.clamp(0, room ~/ left);
      share[f.project.id] = take;
      room -= take;
      left--;
    }
    return [
      for (final f in found)
        (
          project: f.project,
          hits: f.r.hits.take(share[f.project.id]!).toList(),
          total: f.r.total,
        ),
    ];
  }

  /// ⌘⇧F: shows the content search and puts the caret in its box.
  void searchContent() {
    openTree();
    if (_mode == FilesSearchMode.content) {
      _searchDropped();
    } else {
      setMode(FilesSearchMode.content);
    }
    focus.requestFocus();
  }

  void setMode(FilesSearchMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    // A name filter does not carry into the search, which has its own box.
    nameText.clear();
    _changed();
    if (mode == FilesSearchMode.content) _searchDropped();
  }

  /// Searches again for what is in the box where its results were dropped.
  void _searchDropped() {
    if (searched.isEmpty && contentText.text.trim().isNotEmpty) {
      unawaited(search());
    }
  }

  /// Searches for what is in the box once typing pauses.
  void searchTyped() {
    _wait?.cancel();
    if (contentText.text.trim().isEmpty) {
      _stop();
      searched = '';
      _results.clear();
      searchFailure = null;
    } else {
      _wait = Timer(debounce, () => unawaited(search()));
    }
    _changed();
  }

  void _stop() {
    _generation++;
    _stopped = false;
    _pending.clear();
    for (final MapEntry(key: run, value: done) in _running.entries.toList()) {
      unawaited(run.cancel());
      done.complete(null);
    }
    _running.clear();
  }

  /// Ends the search under way, on the host too, and any about to start. What
  /// was found stays listed, and the words stay in the box.
  void stopSearch() {
    final stopped = searching || _stopped;
    _wait?.cancel();
    _stop();
    _stopped = stopped;
    _changed();
  }

  /// Searches every project for what is in the box, each one's matches shown
  /// as they come.
  Future<void> search() async {
    _wait?.cancel();
    final query = contentText.text;
    if (query.trim().isEmpty || host.run == null) return;
    _stop();
    final generation = _generation;
    appLog.add('action files search');
    searched = query;
    searchFailure = null;
    selectedHit = null;
    _results.clear();
    _folded.clear();
    final queue = [...shown];
    _pending.addAll(queue.map((p) => p.id));
    _changed();

    Future<void> worker() async {
      while (queue.isNotEmpty && generation == _generation) {
        final project = queue.removeAt(0);
        try {
          final home = _home ??= await host.browser().resolveHome();
          if (generation != _generation) return;
          // A project whose tree was moved is searched from where it hangs.
          final folder =
              _moved[project.id] ?? RemotePath.resolve(project.path, home);
          final lines = await _collect(projectSearchCommand(folder, query));
          if (generation != _generation) return;
          final found = lines == null
              ? null
              : parseProjectSearch(folder, lines);
          if (found == null) return _searchStopped();
          _results[project.id] = found;
          _drop(false);
        } on Object {
          if (generation != _generation) return;
          return _searchStopped();
        }
        _pending.remove(project.id);
        _changed();
      }
    }

    await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
  }

  Future<List<String>?> _collect(String command) {
    final done = Completer<List<String>?>();
    final lines = <String>[];
    late final StreamSubscription<String> run;
    run = host.run!(command).listen(
      lines.add,
      onError: (Object error) {
        _running.remove(run);
        if (!done.isCompleted) done.completeError(error);
      },
      onDone: () {
        _running.remove(run);
        if (!done.isCompleted) done.complete(lines);
      },
      cancelOnError: true,
    );
    _running[run] = done;
    return done.future;
  }

  void _searchStopped({bool dropped = false}) {
    final gone = dropped || !host.isConnected();
    _stop();
    if (gone) _drop(true);
    searchFailure = (
      title: 'Search stopped',
      detail: gone
          ? '${host.name} dropped during the search.'
          : 'The search on ${host.name} did not finish.',
    );
    _changed();
  }

  Future<void> retrySearch() async {
    if (!host.isConnected()) await host.reconnect();
    await search();
  }

  // --- what the shell changes -----------------------------------------

  /// Selects another project, opening its root and shutting the others.
  void selectProject(String id) {
    if (id == _projectId) return;
    _pick(id);
    unawaited(open());
  }

  /// The workspace's projects as they are now.
  void update(
    List<AgentProject> projects,
    String projectId, {
    String? defaultProjectId,
    bool whole = true,
  }) {
    final narrowed = this.whole && !whole;
    this.whole = whole;
    // A project pointed at another folder hangs from it again.
    for (final old in _projects) {
      if (projects.any((p) => p.id == old.id && p.path != old.path)) {
        _roots.remove(old.id);
        _moved.remove(old.id);
        _history.remove(old.id);
        _failures.remove(old.id);
        scroll = 0;
      }
    }
    _projects = projects;
    this.defaultProjectId = defaultProjectId;
    // Alone now, its root shows open even if it was shut among the others.
    if (narrowed) _open.add(projectId);
    _changed();
    selectProject(projectId);
    unawaited(open());
  }

  @override
  void dispose() {
    _disposed = true;
    _wait?.cancel();
    _stop();
    nameText.dispose();
    contentText.dispose();
    focus.dispose();
    hostDropped.dispose();
    super.dispose();
  }
}
