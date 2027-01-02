import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';

import '../../agent/agent_files.dart' show resolveAgentPath;
import '../../files/file_browser.dart' show RemotePath;
import '../../git/git_diff.dart';
import '../../git/git_repo.dart';

/// Lets [size] reads run at once, the rest in the order they came: each takes a
/// channel of the connection, and a server allows about ten.
class GitReadGate {
  GitReadGate(this.size);

  final int size;
  int _running = 0;
  final _waiting = Queue<Completer<void>>();

  Future<void> run(Future<void> Function() read) async {
    if (_running < size) {
      _running++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      await read();
    } finally {
      // The place goes straight to the next, if there is one.
      if (_waiting.isEmpty) {
        _running--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }
}

/// What the sidebar's Git mode knows of one project's repository, and what it
/// does to it. It outlives the mode, so a message typed and not committed is
/// still there when the mode shows again.
class GitModeController extends ChangeNotifier {
  GitModeController({required this.run, required this.folder, this.gate})
    : _followed = folder;

  /// What the reads of one connection's repositories wait their turn at.
  final GitReadGate? gate;

  Future<void> _turn(Future<void> Function() read) => gate?.run(read) ?? read();

  /// How a command reaches the project's host.
  final GitRunner run;

  /// The folder looked from: the project's, as the workspace names it, which
  /// may start with `~`, or the followed terminal's.
  String folder;

  /// The sections shut, by title. Here, so that a tab over the screen and
  /// back leaves them as they were.
  final shut = <String>{};

  /// Whether the history is listed, which the header's menu turns on.
  bool history = false;

  /// The commit message typed for each repository, by root, on this
  /// controller's machine.
  final _drafts = <String, TextEditingController>{};

  /// The message of the repository at [root]: a box shows and commits its own
  /// repository's, whatever is looked at since.
  TextEditingController draft(String root) =>
      _drafts.putIfAbsent(root, TextEditingController.new);
  final branchName = TextEditingController();

  GitRepos? _repos;

  /// The search under way: [GitRepos.discover] called again meanwhile returns
  /// at once, with nothing found yet.
  Future<void>? _finding;

  /// The folder as an absolute path, once [folder] is resolved.
  String? _start;

  List<GitRepo> get repos => _repos?.repos ?? const [];
  GitRepo? get repo => _repos?.selected;

  /// The checkout [folder] itself is in, once looked for: projects with one
  /// between them are one section. Null for a folder that is in none.
  String? get checkout => _repos?.checkout;

  /// Whether [path], as git names it, is one of [files], absolute paths.
  bool isOneOf(String path, Set<String> files) {
    final repo = this.repo;
    if (repo == null) return false;
    // Git names the root by its real path: where the project's folder is that
    // root, its own spelling of it, which an agent may use, counts too.
    return [
      repo.root,
      if (repo.root == checkout) _start,
    ].nonNulls.any((root) => files.contains(resolveAgentPath(path, root)));
  }

  /// Whether one of [files], absolute paths, is inside [folder].
  bool holdsOneOf(String folder, Set<String> files) {
    final repo = this.repo;
    if (repo == null) return false;
    return [repo.root, if (repo.root == checkout) _start].nonNulls.any((root) {
      final inside = '${resolveAgentPath(folder, root)}/'.replaceAll('//', '/');
      return files.any((file) => file.startsWith(inside));
    });
  }

  /// The repository what is below was read from.
  String? _loaded;

  /// Repository/worktree roots last seen with uncommitted changes.
  final Set<String> dirtyRoots = {};

  /// Monotonically increasing usage order for repositories picked in Wren.
  final Map<String, int> recentUsed = {};
  int _useTick = 0;

  /// Marks [root] (and its [mainRoot], if a worktree) as recently used.
  void recordUsed(String root, {String? mainRoot}) {
    final tick = ++_useTick;
    recentUsed[root] = tick;
    if (mainRoot != null) recentUsed[mainRoot] = tick;
  }

  List<GitStatusEntry> status = const [];

  /// The untracked folders that are one entry of [status], by path, and what
  /// each holds. A repository of its own is not one of them.
  Map<String, GitFolder> folders = const {};

  /// The folders opened, and the files of those the host has listed.
  final openFolders = <String>{};
  Map<String, List<String>> folderFiles = const {};

  /// How many files and repositories [entries] stand for.
  int filesIn(List<GitStatusEntry> entries) => entries.fold(0, (sum, entry) {
    final holds = folders[entry.path];
    return sum + (holds == null ? 1 : holds.files + holds.repos);
  });
  Map<String, GitCounts> stagedCounts = const {};
  Map<String, GitCounts> unstagedCounts = const {};
  String branch = '';

  /// Local and remote.
  List<GitBranch> branches = const [];

  /// The ref whose history is listed; null for the checkout's own.
  String? viewing;

  /// The other branch [viewing] names, null when it is the one checked out.
  GitBranch? get viewed => _viewed(branches);

  GitBranch? _viewed(List<GitBranch> branches) =>
      branches.where((b) => b.ref == viewing && !b.current).firstOrNull;
  GitSync? sync;
  List<GitCommitEntry> log = const [];
  String? userName;

  /// The host has answered at least once for [repo].
  bool loaded = false;

  /// The folder holds no repository, nor is in one.
  bool notRepository = false;

  /// Why the host could not be read; null when it was.
  String? readError;

  bool reading = false;

  /// Something is being changed: the buttons wait for it.
  bool acting = false;

  /// `Syncing main…`, while a sync runs on the repository on screen.
  String? get progress => _progressRoot == repo?.root ? _progress : null;
  String? _progress;
  String? _progressRoot;

  /// The last push was refused because the remote has moved.
  bool rejected = false;

  /// What stopped the last sync.
  String? syncError;
  String? branchError;
  String? commitError;

  /// A new branch's name is being typed.
  bool naming = false;
  String? nameError;

  /// The commit just made, marked in History.
  String? committed;

  List<GitStatusEntry> get staged => [
    for (final entry in status)
      if (entry.staged != null && entry.staged != GitChange.untracked) entry,
  ];

  List<GitStatusEntry> get unstaged => [
    for (final entry in status)
      if (entry.worktree != null) entry,
  ];

  bool _disposed = false;
  bool _fetched = false;
  int _generation = 0;

  @override
  void dispose() {
    _disposed = true;
    _repos?.dispose();
    for (final draft in _drafts.values) {
      draft.dispose();
    }
    branchName.dispose();
    super.dispose();
  }

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  /// The folder last followed, the project's own where none is: one picked
  /// with [lookIn] stands until the terminal moves from it.
  String _followed;

  /// Looking from a folder the person picked rather than its own.
  bool get picked => folder != _followed;

  /// Looks from [to] instead, where a followed terminal has gone. The sections
  /// shut stay, and each repository's message.
  void moveTo(String to) {
    if (to == _followed) return;
    _followed = to;
    if (to != folder) {
      // A cd asks no remote: the first read, a repository picked by hand and
      // Refresh do.
      final fetched = _fetched;
      _lookFrom(to);
      _fetched = fetched;
      return;
    }
    // The folder picked is where the terminal has come to.
    _tell();
  }

  /// Looks from [to], a folder the person picked.
  void lookIn(String to) {
    // Its own folder picked, written whole where the project has a `~`.
    if (to == folder || (!picked && to == _start)) {
      unawaited(refresh(fetch: true));
    } else {
      _lookFrom(to);
    }
  }

  /// Back to the folder this looked from before one was picked.
  void lookBack() => lookIn(_followed);

  /// The folder followed: the project's, or where the terminal last was.
  String get followed => _followed;

  /// The folder looked from is not there, or may not be entered.
  bool get gone => _repos?.gone ?? false;

  /// The search for repositories was cut short.
  bool get cut => _repos?.cut ?? false;

  /// The search stayed out of the folders macOS guards.
  bool get skipped => _repos?.skipped ?? false;

  /// Ends a search under way once nothing shows this.
  void release() {
    if (hasListeners || !(_repos?.loading ?? false)) return;
    _generation++;
    _repos!.stop();
    _finding = null;
    reading = false;
  }

  void _lookFrom(String to) {
    folder = to;
    _repos?.stop();
    // The refresh below outdates a read under way. The repositories are let
    // go, not disposed: a search under way still tells them.
    _start = null;
    _repos = null;
    _finding = null;
    _loaded = null;
    _fetched = false;
    notRepository = false;
    reading = false;
    readError = null;
    _forget();
    unawaited(refresh());
  }

  /// Reads the repository again. The remote is asked what it has the first
  /// time, and with [fetch].
  Future<void> refresh({bool fetch = false}) async {
    // Owed until done: by where this looks from by then, if it has moved.
    if (fetch) _fetched = false;
    final generation = ++_generation;
    bool outdated() => _disposed || generation != _generation;
    reading = true;
    _tell();
    try {
      await _turn(() async {
        // Outdated while it waited for its turn.
        if (outdated()) return;
        final start = _start ??= await _resolve();
        final found = _repos ??= GitRepos(run: run, start: start);
        // A repository already found is looked for again only when asked.
        if (fetch || found.selected == null) {
          await (_finding ??= found.discover().whenComplete(
            () => _finding = null,
          ));
        }
        if (outdated()) return;
        if (found.failed) throw GitException(found.problem!);
        notRepository = found.selected == null;
        await _read(generation);
      });
      if (outdated()) return;
      readError = null;
      loaded = true;
      if (repo != null && (fetch || !_fetched)) {
        // What is on the host is shown while the remote is asked, which waits
        // for a turn of its own, behind the others' first reads.
        _tell();
        await _turn(() async {
          if (outdated()) return;
          _fetched = true;
          await _fetch();
          await _readSync(generation);
        });
      }
    } catch (error) {
      if (_disposed || generation != _generation) return;
      readError = '$error';
    } finally {
      if (generation == _generation) {
        reading = false;
        _tell();
      }
    }
  }

  Future<String> _resolve() async {
    if (folder != '~' && !folder.startsWith('~/')) return folder;
    final home = await run(r'printf "%s\n" "$HOME"').first;
    return RemotePath.resolve(folder, home.trim());
  }

  Future<void> _read(int generation) async {
    final repo = this.repo;
    if (repo == null) return;
    if (repo.root != _loaded) _forget();
    final status = await repo.status(folders: true);
    final untracked = [
      for (final entry in status)
        if (entry.path.endsWith('/')) entry.path,
    ];
    final counted = untracked.isEmpty
        ? const <String, GitFolder?>{}
        : await repo.folderCounts();
    final folders = <String, GitFolder>{
      for (final folder in untracked)
        folder: ?counted[folder.replaceAll('\n', '_')],
    };
    final listed = <String, List<String>>{
      for (final folder in folders.keys)
        if (openFolders.contains(folder))
          folder: await repo.folderFiles(folder),
    };
    final stagedCounts = await repo.counts(staged: true);
    final unstagedCounts = await repo.counts(staged: false);
    final branch = await repo.branch();
    final branches = await _branches(repo);
    final sync = await repo.sync();
    final log = await repo.log(ref: _viewed(branches)?.ref);
    final userName = this.userName ?? await repo.userName();
    if (_disposed || generation != _generation) return;
    this.status = status;
    if (status.isNotEmpty) {
      dirtyRoots.add(repo.root);
    } else {
      dirtyRoots.remove(repo.root);
    }
    this.folders = folders;
    openFolders.retainAll(folders.keys);
    // One opened while this was read keeps what its own listing brought.
    folderFiles = {
      for (final folder in openFolders)
        folder: ?(listed[folder] ?? folderFiles[folder]),
    };
    this.stagedCounts = stagedCounts;
    this.unstagedCounts = unstagedCounts;
    this.branch = branch;
    this.branches = branches;
    // A branch gone, or checked out since, is no other branch to look at.
    if (_viewed(branches) == null) viewing = null;
    this.sync = sync;
    this.log = log;
    this.userName = userName;
    _loaded = repo.root;
  }

  /// Opens [folder], asking the host for its files, or shuts it. What the
  /// host said when it would not.
  Future<String?> toggleFolder(String folder) async {
    if (openFolders.remove(folder)) {
      folderFiles = {...folderFiles}..remove(folder);
      _tell();
      return null;
    }
    final repo = this.repo;
    if (repo == null) return null;
    openFolders.add(folder);
    _tell();
    try {
      var files = const <String>[];
      await _turn(() async => files = await repo.folderFiles(folder));
      if (_disposed || repo.root != this.repo?.root) return null;
      if (openFolders.contains(folder)) {
        folderFiles = {...folderFiles, folder: files};
        final repos = files.where((f) => f.endsWith('/')).length;
        _count(folder, (files: files.length - repos, repos: repos));
      }
      return null;
    } catch (error) {
      openFolders.remove(folder);
      _tell();
      return _reason('$error');
    }
  }

  /// [folder] as it was just found to be.
  void _count(String folder, GitFolder holds) {
    if (folders.containsKey(folder)) folders = {...folders, folder: holds};
    _tell();
  }

  /// What is said when a question's repository is no longer the one here.
  static const moved = 'Git is on another repository now: nothing was changed.';

  /// What discarding [folder] of the repository at [root] would do now, or why
  /// it cannot be said.
  Future<(GitClean?, String?)> lookAtFolder(String root, String folder) async {
    final repo = this.repo;
    if (repo == null || repo.root != root) return (null, moved);
    try {
      GitClean? told;
      await _turn(() async => told = await repo.cleanFolder(folder));
      if (!_disposed && this.repo?.root == root) {
        _count(folder, (files: told!.files, repos: told!.kept.length));
      }
      return (told, null);
    } catch (error) {
      return (null, _reason('$error'));
    }
  }

  Future<void> _readSync(int generation) async {
    final repo = this.repo;
    if (repo == null) return;
    final sync = await repo.sync();
    if (_disposed || generation != _generation) return;
    this.sync = sync;
  }

  /// Another repository: nothing read from the last one is its.
  void _forget() {
    status = const [];
    folders = const {};
    openFolders.clear();
    folderFiles = const {};
    log = const [];
    branch = '';
    branches = const [];
    viewing = null;
    sync = null;
    committed = null;
    userName = null;
    loaded = false;
    _clearErrors();
  }

  void _clearErrors() {
    rejected = false;
    syncError = null;
    branchError = null;
    commitError = null;
    naming = false;
    nameError = null;
  }

  static Future<List<GitBranch>> _branches(GitRepo repo) async {
    try {
      return await repo.branches();
    } on GitException {
      return const [];
    }
  }

  /// A remote out of reach leaves what was last fetched.
  Future<void> _fetch([GitRepo? target]) async {
    try {
      await (target ?? repo)?.fetch();
    } on Object {
      // Nothing to say: the counts are only as old as the last fetch.
    }
  }

  void pick(String root) {
    final found = _repos;
    final picked = repos.where((r) => r.root == root).firstOrNull;
    if (found == null || picked == null || picked.root == repo?.root) return;
    recordUsed(picked.root, mainRoot: picked.mainRoot);
    found.select(picked);
    _fetched = false;
    _forget();
    unawaited(refresh());
  }

  /// Runs one change and reads the repository again; what git said when it
  /// would not.
  Future<String?> _act(
    Future<void> Function(GitRepo repo) change, {
    String? on,
  }) async {
    final repo = this.repo;
    // Asked about one repository, and done to that one or to none.
    if (on != null && repo?.root != on) return moved;
    if (repo == null || acting) return null;
    acting = true;
    // A refused switch counted the changes this may be about to alter.
    branchError = null;
    _tell();
    String? why;
    try {
      await change(repo);
    } on GitException catch (error) {
      why = error.message;
    } catch (error) {
      why = '$error';
    }
    // Moved to another repository meanwhile: the read of that one is under
    // way, and is not to be outdated.
    if (this.repo?.root == repo.root) {
      // A refresh under way is out of date now: this read takes its place.
      final generation = ++_generation;
      try {
        await _read(generation);
        if (generation == _generation) readError = null;
      } catch (error) {
        readError = '$error';
      }
      if (generation == _generation) reading = false;
    }
    acting = false;
    _progress = null;
    _progressRoot = null;
    _tell();
    return why;
  }

  /// Whether no branch stands for what is checked out: [branch] is its sha.
  bool get detached => !branches.any((b) => b.current);

  /// Lists [branch]'s history, without switching to it; null for the
  /// checkout's own.
  Future<void> view(GitBranch? branch) async {
    viewing = branch == null || branch.current ? null : branch.ref;
    // Not the last branch's commits under this one's name.
    log = const [];
    await refresh();
  }

  void showHistory(bool shown) {
    history = shown;
    _tell();
  }

  // [root] is the repository the row or the button was drawn from: a press on
  // one that has been left since changes nothing.
  Future<String?> stageAll({required String root}) =>
      _act(on: root, (repo) => repo.stageAll());
  Future<String?> stage(String path, {required String root}) =>
      _act(on: root, (repo) => repo.stage(path));
  Future<String?> unstage(String path, {required String root}) =>
      _act(on: root, (repo) => repo.unstage(path));

  Future<String?> discard(GitStatusEntry entry, {required String root}) => _act(
    on: root,
    (repo) => repo.discard(
      entry.path,
      untracked: entry.worktree == GitChange.untracked,
    ),
  );

  /// Discards the untracked [folder], if it still holds what [told] said. What
  /// it holds now when it does not, or why it could not be done.
  Future<(GitClean?, String?)> discardFolder(
    String root,
    String folder,
    GitClean told,
  ) async {
    GitClean? now;
    final why = await _act(
      on: root,
      (repo) async => now = await repo.cleanFolder(folder, told: told),
    );
    return (now, why);
  }

  /// Commits what is staged in the repository at [root] with its message, and
  /// empties that one. The new commit's short sha; else, where [commitError]
  /// cannot say it because [root] is no longer the repository here, why.
  Future<(String?, String?)> commit(String root) async {
    String? sha;
    commitError = null;
    final why = await _act(on: root, (repo) async {
      final message = draft(root);
      final text = message.text;
      await repo.commit(text);
      if (message.text == text) message.clear();
      sha = committed = await repo.head();
    });
    if (why == null) return (sha, null);
    if (repo?.root != root) return (null, why);
    commitError = 'Commit failed: ${_reason(why)}';
    _tell();
    return (null, null);
  }

  /// Pulls, then pushes what the remote has not in the repository at [root].
  /// A pull that stops, on a conflict or because git refuses, ends it there:
  /// nothing is pushed. A branch that tracks nothing yet is published.
  Future<String?> pullThenPush({required String root}) async {
    if (repo?.root != root) return moved;
    if (acting) return null;
    rejected = false;
    syncError = null;
    _progressRoot = root;
    _progress = 'Syncing $branch…';
    String? error;
    var refused = false;
    final why = await _act(on: root, (repo) async {
      if ((await repo.sync()).upstream) {
        try {
          await repo.pull();
        } on GitConflicts catch (e) {
          error = e.message;
          return;
        } on GitException catch (e) {
          error = 'Pull failed: ${_reason(e.message)}';
          return;
        }
        // Nothing of ours to send, which a remote only read from would still
        // refuse.
        if ((await repo.sync()).ahead == 0) return;
      }
      try {
        await repo.push();
      } on GitPushRejected {
        refused = true;
        // So the count of what to pull is the remote's own.
        await _fetch(repo);
      } on GitException catch (e) {
        error = 'Push failed: ${_reason(e.message)}';
      }
    });
    if (repo?.root != root) {
      return why ?? error ?? (refused ? const GitPushRejected().message : null);
    }
    if (error != null) {
      syncError = error;
      _tell();
    } else if (refused) {
      rejected = true;
      _tell();
    }
    return null;
  }

  /// Whether [target] is now checked out.
  Future<bool> switchTo(GitBranch target, {required String root}) async {
    if (target.current || acting) return false;
    branchError = null;
    // The refusals are the repository's own, as v1 gave them: a merge or
    // rebase half done, and changes not committed, counted on the host now
    // rather than by the last read.
    final why = await _act(on: root, (repo) async {
      await repo.switchTo(target);
      // What was being looked at is now the checkout.
      viewing = null;
    });
    if (why != null) {
      branchError = 'Cannot switch: ${_reason(why)}';
    } else {
      committed = null;
      rejected = false;
      syncError = null;
    }
    _tell();
    return why == null;
  }

  void startBranch() {
    naming = true;
    nameError = null;
    branchName.clear();
    _tell();
  }

  void cancelBranch() {
    naming = false;
    nameError = null;
    _tell();
  }

  Future<String?> createBranch({required String root}) async {
    if (repo?.root != root) return moved;
    if (acting) return null;
    nameError = null;
    final why = await _act(
      on: root,
      (repo) => repo.createBranch(branchName.text),
    );
    if (repo?.root != root) return why;
    if (why == null) {
      naming = false;
    } else {
      nameError = _reason(why);
    }
    _tell();
    return null;
  }

  Future<void> init() async {
    final start = _start;
    if (start == null || acting) return;
    acting = true;
    _tell();
    try {
      await GitRepo(root: start, run: run).init();
      await refresh(fetch: true);
    } on GitException catch (error) {
      readError = error.message;
    }
    acting = false;
    _tell();
  }

  /// What a failure is, in one line, out of all git printed.
  static String _reason(String said) {
    if (said.contains('Please tell me who you are') ||
        said.contains('empty ident name')) {
      return 'user.name is not set';
    }
    final lines = [
      for (final line in said.split('\n'))
        if (line.trim().isNotEmpty && !line.startsWith('hint:')) line.trim(),
    ];
    final telling = lines.where(
      (line) => line.startsWith('fatal:') || line.startsWith('error:'),
    );
    return (telling.firstOrNull ?? lines.firstOrNull ?? said).replaceFirst(
      RegExp(r'^(fatal|error): '),
      '',
    );
  }

  /// The key a file's diff tab goes by, the panel's own, so the two share a
  /// tab.
  static String fileKey(GitRepo repo, String path, {required bool staged}) =>
      '${repo.root}:$path${staged ? ':staged' : ''}';

  static String commitKey(GitRepo repo, String sha) => '${repo.root}:$sha';

  static String compareKey(GitRepo repo, String ref) =>
      '${repo.root}:HEAD...$ref';

  /// What [other] changed since it parted from the branch checked out.
  GitDiff compareDiff(GitRepo repo, GitBranch other) => GitDiff(
    key: compareKey(repo, other.ref),
    title: '${other.name} · diff',
    subtitle: 'since it parted from $branch',
    read: () => repo.compare(other.ref),
    blob: repo.blob,
    picture: repo.version,
    folder: repo.root,
  );

  GitDiff fileDiff(GitRepo repo, String path, {required bool staged}) =>
      GitDiff(
        key: fileKey(repo, path, staged: staged),
        title:
            '${RemotePath.basename(path)} · '
            '${staged ? 'staged diff' : 'diff'}',
        subtitle: '$path · ${RemotePath.basename(repo.root)}',
        read: () => repo.diff(path, staged: staged),
        blob: repo.blob,
        picture: repo.version,
        folder: '${repo.root}/$path',
      );

  /// A commit's diff, headed by what it did: `Fix it · 2 files · +48 −3`.
  Future<GitDiff> commitDiff(GitRepo repo, GitCommitEntry commit) async {
    var size = '';
    try {
      final counts = await repo.commitCounts(commit.sha);
      var added = 0;
      var removed = 0;
      var hasLines = false;
      for (final file in counts.values) {
        if (file.added != null || file.removed != null) hasLines = true;
        added += file.added ?? 0;
        removed += file.removed ?? 0;
      }
      if (counts.isNotEmpty) {
        final files = counts.length == 1 ? 'file' : 'files';
        size = hasLines
            ? ' · ${counts.length} $files · +$added −$removed'
            : ' · ${counts.length} $files';
      }
    } on GitException {
      // The diff itself will say what is wrong.
    }
    return GitDiff(
      key: commitKey(repo, commit.sha),
      title: '${commit.sha} · diff',
      subtitle: '${commit.subject}$size',
      read: () => repo.show(commit.sha),
      blob: repo.blob,
      picture: repo.version,
      folder: repo.root,
    );
  }
}
