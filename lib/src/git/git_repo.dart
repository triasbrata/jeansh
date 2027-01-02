import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../files/file_browser.dart' show formatBytes, pictureByteLimit;
import '../files/home_walk.dart';
import '../telemetry/app_log.dart';

/// Runs a command wherever the session runs — over SSH for a saved host, in a
/// process beside the app for a local shell — and hands back its output a line
/// at a time, as `CommandCapable.run` does.
typedef GitRunner = Stream<String> Function(String command);

/// git as Wren runs it for itself, on any host (#1178). The host's own config
/// is not touched, and what the user types is not either.
///
/// `core.fsmonitor` is off, so that reading a working tree never starts a
/// `git fsmonitor--daemon`: that daemon outlives its caller and stays in the
/// app's coalition on a Mac, which keeps a closed Wren in the Dock.
///
/// And git takes no lock it may skip, so a status in the background neither
/// holds `index.lock` while someone commits nor rewrites the index without the
/// user's fsmonitor data. This is what `--no-optional-locks` sets, said as a
/// variable so that a host's git older than 2.15 ignores it instead of failing.
const ownGit = 'GIT_OPTIONAL_LOCKS=0 git -c core.fsmonitor=false';

/// What [ownGit] is told before a `diff`, which rewrites the index after
/// reading the working tree whatever [ownGit] says about locks. A file only
/// touched still shows no lines. Not on every command: a hook that a commit or
/// a switch runs would inherit it.
const ownDiff = '-c diff.autoRefreshIndex=false';

/// What git said when it would not do what was asked. Carries git's own words
/// rather than a message of ours: "nothing to commit, working tree clean" and
/// "Your branch is behind" are what the user needs to read.
class GitException implements Exception {
  const GitException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// How a file stands in a repository, as git's short status writes it: one
/// letter for the index and one for the working tree.
enum GitChange {
  added('A', 'Added'),
  modified('M', 'Modified'),
  deleted('D', 'Deleted'),
  renamed('R', 'Renamed'),
  copied('C', 'Copied'),
  untracked('?', 'Untracked'),
  conflicted('U', 'Conflicted');

  const GitChange(this.code, this.label);

  final String code;
  final String label;

  static GitChange? of(String code) {
    for (final change in values) {
      if (change.code == code) return change;
    }
    return null;
  }
}

/// One path git has something to say about, and what it says about the index
/// and the working tree separately — the same file can be both staged and
/// changed again since, which is why these are two fields and not one.
typedef GitStatusEntry = ({
  String path,
  GitChange? staged,
  GitChange? worktree,
});

/// Lines added and removed in one file; null for a binary one.
typedef GitCounts = ({int? added, int? removed});

/// Where the branch checked out stands against the remote: [upstream] when it
/// tracks a branch there, else [publishTo] names the remote a first push goes
/// to (null with no remote, or no branch checked out).
typedef GitSync = ({bool upstream, String? publishTo, int ahead, int behind});

/// A push the remote refused because it has commits this checkout has not.
class GitPushRejected extends GitException {
  const GitPushRejected()
    : super('Push rejected: the remote has new commits. Pull first.');
}

/// A pull that stopped on [files] conflicting, left for the user to settle.
class GitConflicts extends GitException {
  GitConflicts(this.files)
    : super(
        'Pull stopped: conflicts in $files ${files == 1 ? 'file' : 'files'}',
      );

  final int files;
}

/// What an untracked folder holds: the [files] a discard deletes, and the
/// repositories of their own inside it, which it keeps.
typedef GitFolder = ({int files, int repos});

/// What discarding an untracked folder would do now. [files] are deleted and
/// the repositories in [kept] are not. [bare] and [broken] look like
/// repositories, but git does not take them for one and they are deleted too.
/// [sum] is all of it in brief, to hold the folder to.
typedef GitClean = ({
  int files,
  List<String> kept,
  List<String> bare,
  List<String> broken,
  String sum,
});

/// One commit, as the History tab lists it.
typedef GitCommitEntry = ({
  String sha,
  String subject,
  String author,
  String when,
});

/// A branch History can show: [ref] is what goes to git, [name] what the
/// user reads, [current] marks the one checked out, [committedAt] is its last
/// commit's Unix time (seconds), and [upstream] is the full remote ref a local
/// branch tracks, if any.
typedef GitBranch = ({
  String ref,
  String name,
  bool current,
  int? committedAt,
  String? upstream,
});

/// A git repository reached through a session's shell.
///
/// Every command is `git -C <root>`, so nothing depends on where the shell
/// happens to be standing, and a command run here never changes that.
class GitRepo {
  const GitRepo({
    required this.root,
    required this.run,
    this.mainRoot,
    this.worktreeBranch,
  });

  /// The repository's top level, absolute on the host.
  final String root;

  /// How a command reaches the host this repository is on.
  final GitRunner run;

  /// The repository's main checkout, when this is one of its linked
  /// worktrees; null for a repository's own.
  final String? mainRoot;

  /// The branch checked out here (or short sha when detached), as last seen by
  /// `git worktree list --porcelain`; null when not known yet.
  final String? worktreeBranch;

  /// The last path segment, which is what the picker shows.
  String get name {
    final trimmed = root.endsWith('/')
        ? root.substring(0, root.length - 1)
        : root;
    final cut = trimmed.lastIndexOf('/');
    return cut == -1 ? trimmed : trimmed.substring(cut + 1);
  }

  /// Runs one git command and returns everything it wrote, stdout and stderr
  /// together, with a non-zero exit turned into a [GitException].
  ///
  /// The exit status comes back as a line of its own after the output, because
  /// `run` carries only what the command wrote — there is no status in the
  /// stream itself. `--no-pager` because a host whose git is configured to
  /// page would otherwise sit waiting for a terminal that is not there.
  ///
  /// Where a condition of [refuse] holds, looked at in the same command, git
  /// is not run and what stands beside it is what is said.
  ///
  /// The status line starts with a newline of its own: output that does not
  /// end in one — `git log --pretty=format:`, which separates entries rather
  /// than ending them — would otherwise have the marker glued to its last
  /// line, where it is never found, and every history with a commit in it
  /// read as a failure. The blank line this leaves after output that does
  /// end in a newline goes with the trimRight below.
  Future<String> _git(
    List<String> arguments, {
    bool remote = false,
    Duration? idle,
    List<(String, String)> refuse = const [],
    String? into,
    String env = '',
  }) {
    final git =
        '${remote ? _remoteEnv : env}$ownGit '
        '${arguments.contains('diff') ? '$ownDiff ' : ''}'
        '--no-pager -C ${_quote(root)} '
        '${arguments.map(_quote).join(' ')} '
        '${into == null ? '2>&1' : '2>/dev/null | $into'}';
    return _said(
      refuse.isEmpty
          ? git
          : '${[for (final (holds, why) in refuse) 'if $holds; then echo ${_quote(why)}; false; '].join('el')}else $git; fi',
      idle: idle,
    );
  }

  /// Runs [script] on the host and reads it as [_git] does.
  Future<String> _said(String script, {Duration? idle}) async {
    final command = '$script; printf "\\n$_status%s\\n" "\$?"';
    var said = run(command);
    if (idle != null) said = said.timeout(idle);
    final List<String> lines;
    try {
      lines = await said.toList();
    } on TimeoutException {
      throw const GitException('The remote did not answer in time.');
    }
    var status = -1;
    final output = <String>[];
    for (final line in lines) {
      if (line.startsWith(_status)) {
        status = int.tryParse(line.substring(_status.length).trim()) ?? -1;
        continue;
      }
      output.add(line);
    }
    final text = output.join('\n').trimRight();
    if (status != 0) {
      throw GitException(
        text.trim().isEmpty ? 'git exited with status $status.' : text.trim(),
      );
    }
    return text;
  }

  /// What git is told for a command that reaches a remote: never stop to ask
  /// for a name or a password, there being no terminal to ask on, and answer
  /// in English, since the answer is read.
  static const _remoteEnv = 'GIT_TERMINAL_PROMPT=0 LC_ALL=C ';

  /// ponytail: a push or pull silent this long is taken for stuck. git says
  /// nothing without a terminal until it is done, so this is generous.
  static const _remoteIdle = Duration(minutes: 5);
  static const _fetchIdle = Duration(seconds: 30);

  /// Marks the exit status line. Long and unlikely enough that a file's own
  /// contents cannot be mistaken for it.
  static const _status = '__jeansh_git_status:';

  /// The branch checked out, or the short sha when the head is detached.
  Future<String> branch() async {
    final String name;
    try {
      name = await _git(['rev-parse', '--abbrev-ref', 'HEAD']);
    } on GitException {
      // A repository with no commit yet has a branch all the same.
      return (await _git(['symbolic-ref', '--short', 'HEAD'])).trim();
    }
    if (name.trim() != 'HEAD') return name.trim();
    return (await _git(['rev-parse', '--short', 'HEAD'])).trim();
  }

  /// Every path git has something to say about, staged and unstaged alike.
  ///
  /// `--porcelain=v1` rather than the human format: it is promised not to
  /// change between git versions, and it says the index and the working tree
  /// in two columns, which is what the two lists on the page are.
  ///
  /// `-z`, because without it git writes a name with a space or a byte
  /// outside ASCII in quotes and escapes, which is not the file's name and
  /// which no other command takes back.
  ///
  /// With [folders], a folder with nothing tracked in it is one entry, its
  /// path ending in a slash, and its files are not sent: [folderCounts] says
  /// how many there are and [folderFiles] which.
  Future<List<GitStatusEntry>> status({bool folders = false}) async {
    final text = await _git([
      'status',
      '--porcelain=v1',
      '-z',
      '--untracked-files=${folders ? 'normal' : 'all'}',
    ]);
    final entries = <GitStatusEntry>[];
    final records = text.split('\u0000');
    for (var i = 0; i < records.length; i++) {
      var record = records[i];
      // What git says on stderr comes in the same stream, on lines of its
      // own ahead of the record it landed beside.
      while (!_record.hasMatch(record) && record.contains('\n')) {
        record = record.substring(record.indexOf('\n') + 1);
      }
      if (!_record.hasMatch(record)) continue;
      final index = record.substring(0, 1);
      final worktree = record.substring(1, 2);
      // Both sides of a merge touched it: one thing to settle, in the
      // working tree, and nothing that is ready to commit.
      final conflicted = _unmerged.contains('$index$worktree');
      entries.add((
        path: record.substring(3),
        staged: conflicted ? null : GitChange.of(index),
        worktree: conflicted ? GitChange.conflicted : GitChange.of(worktree),
      ));
      // A rename or a copy is followed by the name it came from, which
      // nothing here shows or takes.
      if ('RC'.contains(index) || 'RC'.contains(worktree)) i++;
    }
    entries.sort((a, b) => a.path.compareTo(b.path));
    return entries;
  }

  /// What each untracked folder of the repository holds, by its path as
  /// [status] gives it, in one round trip and without the names of its files.
  /// Null for one that is a repository of its own, which git does not look
  /// into. A newline in a path comes back as `_`.
  Future<Map<String, GitFolder?>> folderCounts() async {
    final result = <String, GitFolder?>{};
    for (final line in await _script(_counted, const [])) {
      final match = _holds.firstMatch(line);
      if (match == null) continue;
      final files = match.group(1);
      result[match.group(3)!] = files == null
          ? null
          : (files: int.parse(files), repos: int.parse(match.group(2)!));
    }
    return result;
  }

  /// Deletes the untracked files of [folder] if it holds what [told] said,
  /// looked at again in the same command; otherwise nothing is deleted, and
  /// what it holds now is the answer. Without [told] it only looks, with a
  /// script that cannot delete. Null once deleted.
  Future<GitClean?> cleanFolder(String folder, {GitClean? told}) async {
    final said = <String>[];
    final kept = <String>[];
    final bare = <String>[];
    final broken = <String>[];
    int? files;
    String? sum;
    var failed = false;
    final List<String> lines;
    try {
      lines = await _script(told == null ? _look : _delete, [
        folder,
        ?told?.sum,
      ]);
    } on Object {
      if (told == null) rethrow;
      throw const GitException(_unknown);
    }
    for (final line in lines) {
      final at = line.indexOf(' ');
      final value = line.substring(at + 1);
      switch (at < 0 ? line : line.substring(0, at)) {
        case 'files':
          files = int.tryParse(value);
        case 'keep':
          kept.add(value);
        case 'bare':
          bare.add(value);
        case 'broken':
          broken.add(value);
        case 'sum':
          sum = value;
        case 'said':
          said.add(value);
        case 'failed':
          failed = true;
        case 'done':
          if (value == '0') return null;
          final words = said.join('\n').trim();
          throw GitException(
            words.isNotEmpty
                ? words
                : 'git clean failed with status $value: some files may be left.',
          );
      }
    }
    if (failed) {
      throw GitException(
        [
          'Nothing was discarded: the folder could not be looked at.',
          ...said,
        ].join('\n'),
      );
    }
    if (files == null || sum == null) {
      // Told to delete and not heard from: it may have.
      throw GitException(
        told == null ? 'git could not list the folder.' : _unknown,
      );
    }
    return (files: files, kept: kept, bare: bare, broken: broken, sum: sum);
  }

  static const _unknown =
      'The connection was lost: it is not known whether the files were '
      'deleted.';

  /// Runs [script] in `sh` at the root and hands back the lines it marked, so
  /// that nothing else the host's shell prints is taken for one of them.
  Future<List<String>> _script(String script, List<String> arguments) async => [
    for (final line in await run(
      'sh -c ${_quote(script)} sh ${[root, ...arguments].map(_quote).join(' ')}',
    ).toList())
      if (line.indexOf(_mark) case final at when at >= 0)
        line.substring(at + _mark.length),
  ];

  static const _mark = '__jeansh_git:';

  static final _holds = RegExp(r'^(?:- -|(\d+) (\d+)) (.*)$');

  static String _marked(String script) =>
      script.replaceAll('@git', ownGit).replaceAll('@@', _mark);

  /// One listing for the whole repository, counted by folder on the host.
  static final _counted = _marked(r'''
cd "$1" || exit
{
  @git ls-files -z --others --exclude-standard --directory --no-empty-directory 2>/dev/null | LC_ALL=C tr '\n\0' '_\n' | sed 's/^/D /'
  @git ls-files -z --others --exclude-standard 2>/dev/null | LC_ALL=C tr '\n\0' '_\n' | sed 's/^/F /'
} | LC_ALL=C awk '
/^D .*\/$/ { d[substr($0, 3)] = 1 }
/^F / {
  p = substr($0, 3); n = split(p, part, "/"); at = ""
  for (i = 1; i <= n; i++) {
    at = at part[i] (i < n ? "/" : "")
    if (at in d) {
      if (p !~ /\/$/) files[at]++
      else if (at == p) own[at] = 1
      else repos[at]++
      break
    }
  }
}
END { for (at in d) print "@@" (at in own ? "- -" : (files[at] + 0) " " (repos[at] + 0)) " " at }'
''');

  /// `look` lists what `git clean` would delete in the folder $1: what is
  /// listed, but for what ends in a slash, which it keeps. It also takes a
  /// bare repository and a `.git` that git cannot read, which are looked for
  /// by their raw names. `$sum` is of every listed name and of the report,
  /// and empty with a non-zero status when any tool failed.
  static const _looking = r'''
cd "$1" || exit
failed() {
  printf '@@failed\n'
  while IFS= read -r line; do printf '@@said %s\n' "$line"; done
}
t=$(mktemp -d) || { echo 'mktemp failed' | failed; exit; }
trap 'rm -rf "$t"' EXIT
look() {
  sum=
  @git --literal-pathspecs ls-files -z --others --exclude-standard -- "$1" >"$t/z" || return 1
  LC_ALL=C tr '\n\0' '_\n' <"$t/z" >"$t/names" || return 1
  LC_ALL=C awk '
    /\/$/ { print "keep " $0; next }
    { files++ }
    END { print "files " files + 0 }' <"$t/names" >"$t/list" || return 1
  sed -n 's/^keep //p' <"$t/list" >"$t/kept" || return 1
  sed 's/^/@@/' <"$t/list" >"$t/said" || return 1
  find "./${1%/}" \( -name .git -prune -o -name HEAD -type f \) -print >"$t/any" || return 1
  if [ -s "$t/any" ]; then
  KEPT="$t/kept" find "./${1%/}" \( -name .git -prune -o -name HEAD -type f \) -exec sh -c '
    echo in
    for g do
      p=${g#./}
      case $p in
        */HEAD) p=${p%HEAD}; kind=bare; [ -d "${p}objects" ] && [ -d "${p}refs" ] || continue ;;
        *) p=${p%.git}; kind=broken ;;
      esac
      m=$(printf %s "$p" | LC_ALL=C tr "\n" _) || exit 1
      inside=
      while IFS= read -r k; do
        if [ -n "$k" ]; then case $m in "$k"*) inside=1 ;; esac; fi
      done <"$KEPT"
      [ -n "$inside" ] && continue
      @git check-ignore -q -- "$p"
      case $? in
        0) ;;
        1) printf "@@%s %s\n" "$kind" "$m" ;;
        *) exit 1 ;;
      esac
    done
    echo ok' sh {} + >"$t/found" || return 1
  # Some finds exit 0 whatever the command did, so each run of it says both.
  LC_ALL=C awk '
    $0 == "in" { begun++; next }
    $0 == "ok" { done++; next }
    { print }
    END { exit !(begun && begun == done) }' <"$t/found" >>"$t/said" || return 1
  fi
  { cat "$t/z" && cat "$t/said"; } >"$t/all" || return 1
  sum=$(@git hash-object --stdin <"$t/all") && [ -n "$sum" ]
}
report() {
  cat "$t/said" && printf '@@sum %s\n' "$sum"
}
''';

  /// What only looks: nothing in it deletes.
  static final _look = _marked(
    '$_looking'
    r'''
if look "$2" 2>"$t/err"; then report; else failed <"$t/err"; fi
''',
  );

  /// Deletes if $3, the sum told, is what the folder gives now.
  static final _delete = _marked(
    '$_looking'
    r'''
if ! look "$2" 2>"$t/err"; then
  failed <"$t/err"
elif [ -n "$3" ] && [ -n "$sum" ] && [ "$sum" = "$3" ]; then
  said=$(@git --literal-pathspecs clean --force --quiet -- "$2" 2>&1); status=$?
  printf '%s\n' "$said" | while IFS= read -r line; do printf '@@said %s\n' "$line"; done
  printf '@@done %s\n' "$status"
else
  report
fi
''',
  );

  /// The untracked files under [folder], as [status] would list them one by
  /// one.
  Future<List<String>> folderFiles(String folder) async {
    final text = await _git([
      '--literal-pathspecs',
      'ls-files',
      '-z',
      '--others',
      '--exclude-standard',
      '--',
      folder,
    ]);
    final files = <String>[];
    for (var record in text.split('\u0000')) {
      // What git says on stderr lands ahead of a name, on lines of its own.
      while (!record.startsWith(folder) && record.contains('\n')) {
        record = record.substring(record.indexOf('\n') + 1);
      }
      if (record.startsWith(folder)) files.add(record);
    }
    return files..sort();
  }

  /// The two status letters and the space a record of [status] starts with.
  static final _record = RegExp(r'^[ MTADRCU?!]{2} .');

  /// The status pairs git writes for a path it could not merge.
  static const _unmerged = {'DD', 'AU', 'UD', 'UA', 'DU', 'AA', 'UU'};

  /// Lines added and removed by path: of what is staged, or of what is not. An
  /// untracked file has no count.
  Future<Map<String, GitCounts>> counts({required bool staged}) async =>
      _numstat(
        await _git([
          'diff',
          '--numstat',
          '-z',
          '--no-ext-diff',
          '--no-textconv',
          if (staged) '--staged',
        ]),
      );

  /// What one commit added and removed, file by file.
  Future<Map<String, GitCounts>> commitCounts(String sha) async => _numstat(
    await _git([
      'show',
      '--numstat',
      '-z',
      '--no-ext-diff',
      '--no-textconv',
      '--format=',
      sha,
      '--',
    ]),
  );

  static Map<String, GitCounts> _numstat(String text) {
    final result = <String, GitCounts>{};
    final records = text.split('\u0000');
    for (var i = 0; i < records.length; i++) {
      // Lines ahead of a record are warnings, or the blank one `show` writes.
      final match = _count.firstMatch(records[i]);
      if (match == null) continue;
      var path = match.group(3)!;
      // A rename leaves the path out here and names both after, old then new.
      if (path.isEmpty) {
        if (i + 2 >= records.length) break;
        path = records[i + 2];
        i += 2;
      }
      result[path] = (
        added: int.tryParse(match.group(1)!),
        removed: int.tryParse(match.group(2)!),
      );
    }
    return result;
  }

  static final _count = RegExp(r'^(\d+|-)\t(\d+|-)\t(.*)$', multiLine: true);

  /// Where the branch checked out stands against what was last fetched.
  Future<GitSync> sync() async {
    try {
      final counts = (await _git([
        'rev-list',
        '--left-right',
        '--count',
        '@{upstream}...HEAD',
      ])).trim().split('\n').last.split(RegExp(r'\s+'));
      return (
        upstream: true,
        publishTo: null,
        ahead: int.tryParse(counts.last) ?? 0,
        behind: int.tryParse(counts.first) ?? 0,
      );
    } on GitException {
      String? remote;
      try {
        await _git(['symbolic-ref', '--quiet', 'HEAD']);
        final remotes = (await _git(['remote']))
            .split('\n')
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .toList();
        remote = remotes.contains('origin') ? 'origin' : remotes.firstOrNull;
      } on GitException {
        // No branch checked out: nothing to push.
      }
      return (upstream: false, publishTo: remote, ahead: 0, behind: 0);
    }
  }

  /// Asks the remote what it has, changing nothing in the checkout.
  Future<void> fetch() =>
      _git(['fetch', '--quiet'], remote: true, idle: _fetchIdle);

  /// Pushes the branch checked out, publishing it first where it tracks
  /// nothing. Never forced: a remote with newer commits is a
  /// [GitPushRejected].
  Future<void> push() async {
    appLog.add('action git push');
    final state = await sync();
    if (!state.upstream && state.publishTo == null) {
      throw const GitException('There is no remote to push this branch to.');
    }
    try {
      await _git(
        [
          'push',
          if (!state.upstream) ...[
            '--set-upstream',
            '--',
            state.publishTo!,
            'HEAD',
          ],
        ],
        remote: true,
        idle: _remoteIdle,
      );
    } on GitException catch (error) {
      final said = error.message;
      if (said.contains('[rejected]') &&
          (said.contains('non-fast-forward') || said.contains('fetch first'))) {
        throw const GitPushRejected();
      }
      rethrow;
    }
  }

  /// Pulls, by the host's own `pull.rebase` or `pull.ff` where one is set and
  /// by merging where neither is, so that two sides having moved is not left
  /// as git's question about which. Conflicts are a [GitConflicts], left as
  /// git left them.
  Future<void> pull() async {
    appLog.add('action git pull');
    final chosen =
        await _config('pull.rebase') != null ||
        await _config('pull.ff') != null;
    try {
      await _git(
        ['pull', '--no-edit', if (!chosen) '--no-rebase'],
        remote: true,
        idle: _remoteIdle,
      );
    } on GitException {
      final conflicts = (await status())
          .where((entry) => entry.worktree == GitChange.conflicted)
          .length;
      if (conflicts > 0) throw GitConflicts(conflicts);
      rethrow;
    }
  }

  Future<String?> _config(String name) async {
    try {
      final value = (await _git(['config', '--get', name])).trim();
      return value.isEmpty ? null : value;
    } on GitException {
      return null;
    }
  }

  /// The name the host's commits are made under, if one is set.
  Future<String?> userName() => _config('user.name');

  /// The short sha of the commit checked out.
  Future<String> head() async =>
      (await _git(['rev-parse', '--short', 'HEAD'])).trim();

  /// Makes a branch from what is checked out and moves to it, uncommitted
  /// changes coming along. `--create=` so a name is never read as an option.
  Future<void> createBranch(String name) async {
    appLog.add('action git branch create');
    if (name.trim().isEmpty) {
      throw const GitException('A branch needs a name.');
    }
    await _git(['switch', '--quiet', '--create=${name.trim()}']);
  }

  /// Puts [root], a folder under no version control, under it.
  Future<void> init() {
    appLog.add('action git init');
    return _git(['init', '--quiet']);
  }

  /// Throws away what is not staged for one path: the file goes back to what
  /// is staged or committed, and an untracked one is deleted. The path is
  /// taken literally, so a name such as `[id].tsx` is that file alone.
  Future<void> discard(String path, {required bool untracked}) {
    appLog.add('action git discard');
    // What is at the path may have changed since it was listed, and git would
    // take whatever stands there.
    final refuse = <(String, String)>[];
    if (!path.endsWith('/')) {
      // A file that is a folder by now would take all that is in it. A
      // submodule is a folder all along.
      final there = _quote('$root/$path');
      refuse.add((
        '[ -d $there ] && [ ! -L $there ]'
            '${untracked ? '' : ' && ! $ownGit --literal-pathspecs -C ${_quote(root)} '
                      "ls-files -s -- ${_quote(path)} | grep -q '^160000 '"}',
        '$path is a folder now: nothing was discarded.',
      ));
    }
    if (!untracked) {
      // Putting a file back puts its folders back, over whatever has taken
      // the place of one: a file, or a link.
      final names = path.split('/');
      for (var i = 1; i < names.length; i++) {
        final parent = _quote('$root/${names.take(i).join('/')}');
        refuse.add((
          '[ -L $parent ] || { [ -e $parent ] && [ ! -d $parent ]; }',
          'A folder on the way to $path is a file or a link now: nothing was '
              'discarded.',
        ));
      }
    }
    return _git(refuse: refuse, [
      '--literal-pathspecs',
      if (untracked) ...[
        'clean',
        '--force',
        '--quiet',
      ] else ...[
        'restore',
        '--worktree',
      ],
      '--',
      path,
    ]);
  }

  /// The diff of one path: what is staged for it, or what is not.
  ///
  /// An untracked file has nothing to diff against, so it is shown as an
  /// addition of the whole file, which is what committing it would record.
  Future<String> diff(String path, {required bool staged}) async {
    if (!staged) {
      final tracked = await _tracked(path);
      if (!tracked) {
        return _git([
          'diff',
          ..._patch,
          '--no-index',
          '--',
          '/dev/null',
          path,
        ]).catchError(
          // `--no-index` exits 1 whenever the two differ, which is always here.
          (Object error) => error is GitException ? error.message : '',
        );
      }
    }
    return _git([
      '--literal-pathspecs',
      'diff',
      ..._patch,
      if (staged) '--staged',
      '--',
      path,
    ]);
  }

  /// What every diff is asked for with, whatever the host's own config says,
  /// because the tab reads it line by line rather than showing it as text:
  /// no colour codes, no external diff tool and no textconv in place of
  /// git's own format, and `a/` and `b/` before the names even where
  /// `diff.noprefix` or `diff.mnemonicPrefix` would say otherwise. Full blob
  /// ids, so [blob] can be handed one straight from the `index` line.
  static const _patch = [
    '--no-color',
    '--no-ext-diff',
    '--no-textconv',
    '--full-index',
    '--src-prefix=a/',
    '--dst-prefix=b/',
  ];

  /// ponytail: 1 MiB, what the file tab reads at most. A diff shows the lines
  /// around a hunk from this; past it, only what git printed.
  static const blobLimit = 1024 * 1024;

  /// The text of one blob, by the id a diff's `index` line gives it: the old
  /// side of a diff, which the tab shows the lines around a hunk from.
  ///
  /// The id comes off the host, so it is held to what an id looks like before
  /// it goes anywhere near a command line, and its size is asked first so a
  /// tap never pulls a database dump over SSH.
  Future<String> blob(String id) async {
    if (!RegExp(r'^[0-9a-f]{4,64}$').hasMatch(id)) {
      throw GitException('Not a git object id: $id');
    }
    final size = int.tryParse((await _git(['cat-file', '-s', id])).trim());
    if (size == null || size > blobLimit) {
      throw const GitException(
        'This file is too large to show more of it here.',
      );
    }
    return _git(['cat-file', 'blob', id]);
  }

  /// What git is told when a version is read: never to fetch what a partial
  /// clone has not got, nor to ask for a password on the way.
  static const _noFetch =
      'GIT_TERMINAL_PROMPT=0 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none ';

  /// One version of a picture a diff names, as bytes: the file at [path]
  /// while it hashes to [id], the id from the diff's `index` line, else that
  /// blob from the repository. The new side of an unstaged or untracked change
  /// is in the checkout alone, and a file is taken only while it is the
  /// version the diff speaks of. Past [pictureByteLimit] nothing is sent. It
  /// comes as base64, git's output being read line by line.
  Future<Uint8List> version(String id, String path) async {
    if (!RegExp(r'^[0-9a-f]{4,64}$').hasMatch(id)) {
      throw GitException('Not a git object id: $id');
    }
    int held(String said) {
      final size = int.tryParse(said.trim());
      if (size == null || size > pictureByteLimit) {
        throw GitException(
          size == null
              ? 'Could not read this version.'
              : '${formatBytes(size)} is too large to show here.',
        );
      }
      return size;
    }

    final file = _quote('$root/$path');
    // A link is not followed: it could lead anywhere on the host.
    final plain = '[ -f $file ] && [ ! -L $file ]';
    final here = await _said(
      'if $plain && [ "\$($ownGit -C ${_quote(root)} hash-object -- '
      '${_quote(path)} 2>/dev/null)" = $id ]; then wc -c < $file; fi',
    );
    final int size;
    final String encoded;
    if (here.trim().isNotEmpty) {
      size = held(here);
      // No more than was measured, however the file has grown since.
      encoded = await _said('head -c ${size + 1} < $file | base64');
    } else {
      final String stored;
      try {
        stored = await _git(['cat-file', '-s', id], env: _noFetch);
      } on GitException {
        final why = await _said(
          'if $plain; then echo '
          "'The file has changed since this diff. Reload to see it.'; "
          "else echo 'Not a file that can be shown here.'; fi",
        );
        throw GitException(why);
      }
      size = held(stored);
      encoded = await _git(
        ['cat-file', 'blob', id],
        into: 'base64',
        env: _noFetch,
      );
    }
    final bytes = base64.decode(encoded.replaceAll(RegExp(r'\s'), ''));
    if (bytes.length != size) {
      throw const GitException(
        'The picture did not arrive whole. Reload to try again.',
      );
    }
    return bytes;
  }

  Future<bool> _tracked(String path) async {
    try {
      await _git([
        '--literal-pathspecs',
        'ls-files',
        '--error-unmatch',
        '--',
        path,
      ]);
      return true;
    } on GitException {
      return false;
    }
  }

  /// Every local branch and every remote one, for History to show the
  /// commits of without checking any of them out.
  ///
  /// The full ref is what goes back to git, never the short name: it starts
  /// `refs/`, so no branch is read as an option however it is named — git
  /// refuses `-x` as a branch name, but not as a ref — and it is never taken
  /// for a tag or a file that happens to share the name.
  Future<List<GitBranch>> branches() async {
    final text = await _git([
      'for-each-ref',
      // Tabs, which no ref name can hold. A remote's HEAD is only a pointer
      // to one of its branches, listed already under its own name, and the
      // third field is how it is told apart. Committer time and upstream ride
      // in the same call so Recent ordering and remote deduping cost nothing
      // extra.
      '--format=%(HEAD)%09%(refname)%09%(symref)%09%(committerdate:unix)%09%(upstream)',
      'refs/heads',
      'refs/remotes',
    ]);
    final branches = <GitBranch>[];
    for (final line in text.split('\n')) {
      final parts = line.split('\t');
      if (parts.length < 2 || (parts.length > 2 && parts[2].isNotEmpty)) {
        continue;
      }
      final ref = parts[1];
      final committedAt = parts.length > 3 ? int.tryParse(parts[3]) : null;
      final upstream = parts.length > 4 && parts[4].isNotEmpty
          ? parts[4]
          : null;
      branches.add((
        ref: ref,
        name: ref.replaceFirst(RegExp('^refs/(heads|remotes)/'), ''),
        current: parts[0] == '*',
        committedAt: committedAt,
        upstream: upstream,
      ));
    }
    return branches;
  }

  /// The newest commits first, as the History tab lists them: the checkout's
  /// own, or those of [ref], a full ref from [branches].
  Future<List<GitCommitEntry>> log({int limit = 50, String? ref}) async {
    final String text;
    try {
      text = await _git([
        'log',
        '--max-count=$limit',
        // Tabs, because a subject can hold anything else.
        '--pretty=format:%h\t%an\t%ar\t%s',
        ?ref,
        // What comes before is a revision and never a path.
        '--',
      ]);
    } on GitException catch (error) {
      // A repository just made has no history, which is not a failure.
      if (error.message.contains('does not have any commits')) return const [];
      rethrow;
    }
    final commits = <GitCommitEntry>[];
    for (final line in text.split('\n')) {
      final parts = line.split('\t');
      if (parts.length < 4) continue;
      commits.add((
        sha: parts[0],
        author: parts[1],
        when: parts[2],
        subject: parts.sublist(3).join('\t'),
      ));
    }
    return commits;
  }

  /// What one commit changed, as its own diff.
  Future<String> show(String sha) => _git([
    'show',
    ..._patch,
    '--stat',
    '--patch',
    '--format=%s%n%n%an, %ar%n',
    sha,
  ]);

  /// What [ref] has that the checkout does not: everything it changed since
  /// the two parted, which is what a branch is looked at to find out. Three
  /// dots, so what the checkout did since is left out of it.
  Future<String> compare(String ref) =>
      _git(['diff', ..._patch, '--stat', '--patch', 'HEAD...$ref', '--']);

  Future<void> stage(String path) {
    appLog.add('action git stage');
    return _git(['--literal-pathspecs', 'add', '--', path]);
  }

  /// Takes a path back out of the index, leaving the working tree alone.
  Future<void> unstage(String path) async {
    appLog.add('action git unstage');
    try {
      await _git(['--literal-pathspecs', 'restore', '--staged', '--', path]);
    } on GitException catch (error) {
      // With no commit yet there is no HEAD to restore the index from.
      if (!error.message.contains('HEAD')) rethrow;
      await _git([
        '--literal-pathspecs',
        'rm',
        '--cached',
        '--quiet',
        '--',
        path,
      ]);
    }
  }

  Future<void> stageAll() {
    appLog.add('action git stage all');
    return _git(['add', '--all']);
  }

  /// Commits what is staged. Nothing staged is git's own error, and it says
  /// so in words worth showing.
  Future<String> commit(String message) async {
    appLog.add('action git commit');
    if (message.trim().isEmpty) {
      throw const GitException('A commit needs a message.');
    }
    return _git(['commit', '--message', message]);
  }

  /// Checks out [target], a branch from [branches] — the one way the panel
  /// changes the files on the host, so every guard is here.
  ///
  /// Refused while anything is uncommitted, untracked files included, rather
  /// than carried across or stashed: a switch changes the files under
  /// whatever runs on the host, and git would quietly carry an edit along to
  /// the other branch, where it is easy to commit by mistake. Refused too in
  /// the middle of a merge, rebase, cherry-pick or revert, which a switch
  /// would leave half done on the wrong branch.
  ///
  /// A remote branch gets a local one of the same name tracking it, or the
  /// local one already there. The name goes after `--`, or in `--create=`,
  /// so even `--output=x`, which `update-ref` lets a branch be called, is
  /// never read as an option.
  Future<void> switchTo(GitBranch target) async {
    appLog.add('action git switch');
    if (target.current) return;
    final busy = await _inProgress();
    if (busy != null) {
      throw GitException(
        'A $busy is in progress — finish or abort it before switching '
        'branches.',
      );
    }
    final changes = (await status()).length;
    if (changes > 0) {
      throw GitException(
        '$changes uncommitted ${changes == 1 ? 'change' : 'changes'} — '
        'commit or discard ${changes == 1 ? 'it' : 'them'} before switching '
        'branches.',
      );
    }
    if (target.ref.startsWith('refs/heads/')) {
      await _git(['switch', '--quiet', '--', target.name]);
      return;
    }
    // refs/remotes/<remote>/<name>, and the remote's own name has no slash
    // in any repository worth guessing about.
    final local = target.name.substring(target.name.indexOf('/') + 1);
    final exists = (await branches()).any(
      (branch) => branch.ref == 'refs/heads/$local',
    );
    await _git(
      exists
          ? ['switch', '--quiet', '--', local]
          : ['switch', '--quiet', '--create=$local', '--track', target.ref],
    );
  }

  /// What is half done in the repository, as a word for a message, or null.
  /// Asked of the host's own files: git leaves one of these behind for each,
  /// and `--git-path` says where, a worktree having its own.
  Future<String?> _inProgress() async {
    const marks = {
      'MERGE_HEAD': 'merge',
      'rebase-merge': 'rebase',
      'rebase-apply': 'rebase',
      'CHERRY_PICK_HEAD': 'cherry-pick',
      'REVERT_HEAD': 'revert',
    };
    final command =
        'cd ${_quote(root)} && for f in ${marks.keys.join(' ')}; do '
        'test -e "\$($ownGit rev-parse --git-path "\$f")" '
        r'&& printf "%s\n" "$f"; '
        'done; true';
    final found = await run(command).toList();
    for (final line in found) {
      final what = marks[line.trim()];
      if (what != null) return what;
    }
    return null;
  }

  /// Single quotes suspend every expansion the shell does; the dance in the
  /// middle is how a single quote itself gets through.
  static String _quote(String value) => "'${value.replaceAll("'", r"'\''")}'";
}

/// The repositories a session can see, and which one the page is looking at.
///
/// Discovery is deliberately shallow: the repository the session's own folder
/// is in, and the ones checked out inside it — a monorepo's packages, or a
/// folder of projects, the way Zed lists them. Anything deeper is a find that
/// walks a whole home directory over SSH, which is not worth the wait.
class GitRepos extends ChangeNotifier {
  GitRepos({
    required this.run,
    required this.start,
    this.seconds = searchSeconds,
  });

  /// The most the search below [start] takes: see [cut].
  static const searchSeconds = 5;
  final int seconds;

  /// How long past [seconds] the app waits for a host that says nothing
  /// more: a `find` stuck in the disk or the network cannot be killed, and
  /// its script does not end.
  static const _grace = 5;

  /// What is said of a search that [seconds] ended.
  static const cutShort = 'The search for repositories was cut short.';

  /// How a command reaches the host these repositories are on.
  final GitRunner run;

  /// The folder the search begins in.
  final String start;

  /// What the search says of a [start] it cannot enter.
  static const _goneMark = 'JGONE';

  List<GitRepo> _repos = const [];
  List<GitRepo> get repos => _repos;

  GitRepo? _selected;
  GitRepo? get selected => _selected;

  /// The top of the checkout [start] is in, as git writes it, so that two
  /// folders of one checkout are told apart from two checkouts however their
  /// paths are spelled. Null where [start] is in none.
  String? _checkout;
  String? get checkout => _checkout;

  /// Null until the first [discover], then git's reason when there is none to
  /// show: no git on the host, or nothing checked out under [start].
  String? _problem;
  String? get problem => _problem;

  bool _loading = false;
  bool get loading => _loading;

  /// The last [discover] could not ask the host, as against finding nothing.
  bool _failed = false;
  bool get failed => _failed;

  /// The last search ran out of [seconds]: there may be repositories it did
  /// not reach.
  bool _cut = false;
  bool get cut => _cut;

  /// The last search stayed out of the folders macOS guards.
  bool _skipped = false;
  bool get skipped => _skipped;

  /// [start] was not there to the last search, or may not be entered.
  bool _gone = false;
  bool get gone => _gone;

  /// The search under way, what its waiter waits on, and what ends the wait
  /// for a host gone silent.
  (StreamSubscription<String>, Completer<void>, Timer)? _search;

  /// Counts the searches, so that one stopped says nothing.
  int _generation = 0;

  /// Every way in checks this: a [ChangeNotifier] used after disposal
  /// throws, and a search asked for late must not.
  bool _disposed = false;

  @override
  void dispose() {
    stop();
    _disposed = true;
    super.dispose();
  }

  /// Ends the search under way: its command is hung up, and what is listed
  /// stays.
  void stop() {
    final search = _search;
    if (search == null) return;
    _search = null;
    _generation++;
    _loading = false;
    search.$3.cancel();
    unawaited(search.$1.cancel());
    // Done already, where the answer is in and not yet listed.
    if (!search.$2.isCompleted) search.$2.complete();
  }

  void select(GitRepo repo) {
    if (_disposed) return;
    if (_selected?.root == repo.root) return;
    _selected = repo;
    notifyListeners();
  }

  /// Finds the repositories and keeps the one already picked if it is still
  /// among them — a rediscovery after a commit must not throw the user back
  /// to the first repo in the list.
  Future<void> discover() async {
    if (_disposed || _loading) return;
    final generation = ++_generation;
    _loading = true;
    _failed = false;
    _problem = null;
    notifyListeners();
    try {
      final found = await _find();
      if (generation != _generation) return;
      _repos = found;
      final kept = _selected;
      _selected =
          _repos.where((repo) => repo.root == kept?.root).firstOrNull ??
          _enclosing() ??
          _repos.firstOrNull;
      if (_repos.isEmpty) {
        final said = _cut
            ? 'The search under $start was cut short before it found a '
                  'repository.'
            : 'No git repository under $start.';
        _problem = _skipped ? '$said $skippedNote' : said;
      }
    } on GitException catch (error) {
      if (generation != _generation) return;
      _failed = true;
      _problem = error.message;
      _repos = const [];
      _selected = null;
    } catch (error) {
      if (generation != _generation) return;
      _failed = true;
      _problem = '$error';
      _repos = const [];
      _selected = null;
    } finally {
      if (generation == _generation) {
        _search = null;
        _loading = false;
        notifyListeners();
      }
    }
  }

  /// The enclosing repository, every `.git` one or two folders down, and
  /// every worktree of each of them, in one round trip. `-prune` so a
  /// repository's own history is not walked, which is where the time would
  /// go.
  ///
  /// The search alone misses worktrees, not because a worktree's `.git` is a
  /// file rather than a folder — `find -name` takes either — but because of
  /// where they live: Claude Code checks them out in `.claude/worktrees/`,
  /// whose `.git` is four levels below the repository and past the search's
  /// depth, and `git worktree add ../x` puts them outside the folder being
  /// browsed altogether. So each repository found is asked for its own
  /// worktrees, which names them wherever they are.
  Future<List<GitRepo>> _find() async {
    final quoted = GitRepo._quote(start);
    // A root read back from find reaches git only as "$root", a variable
    // inside double quotes, which the shell never looks into.
    //
    // No -mindepth, which would keep find from pruning the folders at depth 1:
    // the start's own .git is left out by name. And dirname per root, not
    // -print, whose buffer would be lost with a find that is ended.
    // find does not follow a folder that is itself a link, which a home may
    // be: the search starts where the link leads, as git names what is there.
    final script =
        'exec 3<&0; w=$quoted; '
        '[ ! -L "\$w" ] || w=\$(cd "\$w" 2>/dev/null && env pwd -P); '
        '(cd "\$w") 2>/dev/null || echo $_goneMark; '
        'printf "top %s\\n" "\$(cd "\$w" 2>/dev/null && '
        '$ownGit rev-parse --show-toplevel 2>/dev/null)"; '
        '${homePrune(r'"$w"')}'
        '[ -z "\$mac" ] || echo $walkSkipped; '
        '{ cd "\$w" && $ownGit rev-parse --show-toplevel; '
        r'find "$w" -maxdepth 3 \( "$@" \) -prune -o -name .git -prune '
        r'! -path "$b/.git" -exec dirname {} \; & '
        '${endWith(seconds: seconds)}'
        '} 2>/dev/null | { '
        'set -f; nl=\$(printf "\\n_"); nl=\${nl%_}; seen="\$nl"; '
        r'while IFS= read -r root; do '
        r'[ -n "$root" ] || continue; '
        r'case "$seen" in *"$nl$root$nl"*) continue ;; esac; '
        r'seen="$seen$root$nl"; '
        r'printf "%s\n" "$root"; '
        'out=\$($ownGit -C "\$root" worktree list --porcelain </dev/null 2>/dev/null); '
        r'[ -n "$out" ] || continue; '
        r'printf "%s\n\n" "$out"; '
        r'old_ifs=$IFS; IFS="$nl"; '
        r'for line in $out; do '
        r'case "$line" in "worktree "*) '
        r'wt=${line#"worktree "}; '
        r'case "$seen" in *"$nl$wt$nl"*) ;; *) seen="$seen$wt$nl" ;; esac '
        r';; esac; '
        r'done; '
        r'IFS=$old_ifs; '
        'done; }';
    // sh's, whatever the host's login shell is.
    final command = 'sh -c ${GitRepo._quote(script)}';

    // Each root, and the main checkout it is a worktree of, if it is one.
    final roots = <String, String?>{};
    // Each root's checked-out branch (or short sha when detached), from
    // `worktree list --porcelain`.
    final branches = <String, String?>{};
    // The listing now being read: its first worktree is always the
    // repository's main checkout, and every one after it a linked one.
    String? main;
    String? worktree;
    String? head;
    String? branch;
    var detached = false;
    var usable = true;
    void end() {
      final path = worktree;
      final wtHead = head;
      final wtBranch = branch;
      final wtDetached = detached;
      worktree = null;
      head = null;
      branch = null;
      detached = false;
      if (path == null) return;
      final first = main == null;
      main ??= path;
      // A bare repository has no files to show, and a prunable worktree's
      // folder is gone: git lists both, and picking either could only fail.
      if (!usable) return;
      if (first) {
        roots.putIfAbsent(path, () => null);
      } else {
        roots[path] = main;
      }
      final resolved =
          wtBranch ??
          (wtDetached && wtHead != null
              ? wtHead.substring(0, wtHead.length < 7 ? wtHead.length : 7)
              : null);
      if (resolved != null) branches[path] = resolved;
    }

    String? checkout;
    var cut = false;
    var skipped = false;
    var gone = false;
    void read(String line) {
      if (line == _goneMark) {
        gone = true;
      } else if (line == walkCut) {
        cut = true;
      } else if (line == walkSkipped) {
        skipped = true;
      } else if (line.startsWith('top /')) {
        checkout = line.substring('top '.length);
      } else if (line.startsWith('/')) {
        end();
        main = null;
        roots.putIfAbsent(line, () => null);
      } else if (line.startsWith('worktree ')) {
        end();
        worktree = line.substring('worktree '.length);
        usable = true;
      } else if (line.startsWith('HEAD ')) {
        head = line.substring('HEAD '.length).trim();
      } else if (line.startsWith('branch ')) {
        branch = line
            .substring('branch '.length)
            .trim()
            .replaceFirst('refs/heads/', '');
      } else if (line == 'detached') {
        detached = true;
      } else if (line == 'bare' || line.startsWith('prunable')) {
        usable = false;
      } else if (line.trim().isEmpty) {
        end();
      }
    }

    // Listened to by hand, so that [stop] can hang it up.
    final done = Completer<void>();
    late final StreamSubscription<String> said;
    // Counted from the last line, so that a slow host that is still talking is
    // waited for.
    Timer deadline() => Timer(Duration(seconds: seconds + _grace), () {
      cut = true;
      unawaited(said.cancel());
      done.complete();
    });
    said = run(command).listen(
      (line) {
        if (_search case (final s, final d, final timer) when s == said) {
          timer.cancel();
          _search = (s, d, deadline());
        }
        read(line);
      },
      onError: done.completeError,
      onDone: done.complete,
      cancelOnError: true,
    );
    _search = (said, done, deadline());
    try {
      await done.future;
    } finally {
      // [stop] has ended its own, and a search after it has another.
      if (_search case (final s, _, final timer) when s == said) timer.cancel();
    }
    end();
    _checkout = checkout;
    _cut = cut;
    _skipped = skipped;
    _gone = gone;

    final sorted = roots.keys.toList()..sort();
    return [
      for (final root in sorted)
        GitRepo(
          root: root,
          run: run,
          mainRoot: roots[root],
          worktreeBranch: branches[root],
        ),
    ];
  }

  /// The repository the search started in, which is the one to look at
  /// first. Its main checkout sorts ahead of a worktree the session is
  /// standing in, so the first in the list is not always it.
  GitRepo? _enclosing() {
    GitRepo? best;
    for (final repo in _repos) {
      final inside = start == repo.root || start.startsWith('${repo.root}/');
      if (inside && repo.root.length > (best?.root.length ?? -1)) best = repo;
    }
    return best;
  }
}
