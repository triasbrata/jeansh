/// What the v2 sidebar's Files mode asks a Mac or Linux host: `sh` lines to
/// run beside the shell, and what their output says.
///
/// Pure strings both ways, so a test runs exactly what would be sent. Every
/// folder and every searched word goes in as a quoted argument of the script,
/// never into its text.
library;

import '../agent/agent_git.dart';
import '../git/git_repo.dart' show ownGit;
import 'file_browser.dart';
import 'grep_fallback.dart';
import 'home_walk.dart';
import 'sftp_file_browser.dart' show SftpFileBrowser;

/// The most search results listed at once, across every project.
const searchCap = 200;

/// The most file names read for the name filter.
const fileListCap = 50000;

/// The last line of an answer: without it the connection went first.
const _end = 'JEND';

const _noFolder = 'JNODIR';

/// Said by a searcher that was killed or would not start: no end follows.
const _failed = 'JFAIL';

/// Folders never searched or listed: git's own, and the packages a project
/// only copies in, which would fill every result list.
/// What the content search and the walk for names stay out of.
const projectSkip = ['.git', 'node_modules'];

String _sh(String script, List<String> arguments) => [
  'sh -c ${SftpFileBrowser.shellQuote(script)} sh',
  ...arguments.map(SftpFileBrowser.shellQuote),
].join(' ');

/// An exec channel's shell is not a login shell, so where people install
/// tools is added to what it looks in.
const _path =
    r'PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.cargo/bin:'
    r'$HOME/.local/bin"; ';

const _cd =
    r'cd -- "$1" 2>/dev/null || { echo '
    '$_noFolder; exit 0; }; ';

/// Lines under [folder] holding [query], as written and whatever its case:
/// ripgrep where the host has it, grep otherwise, and grep fed by `find` where
/// it takes no `--exclude-dir`, all over the same files, sorted the same way.
/// At most [limit] lines are sent, then how many there were. A search that
/// cannot run sends no end, so it reads as unfinished and never as no match.
///
/// The end of its stdin ends the search: closing a channel with no pty hangs
/// up nothing, and `sort` writes nothing until the walk is over, so a search
/// stopped or left would otherwise run to its end on the host. Whoever runs
/// this keeps stdin open for as long as the answer is wanted.
String projectSearchCommand(
  String folder,
  String query, {
  int limit = searchCap,
}) {
  final globs = projectSkip.map((name) => "-g '!$name'").join(' ');
  final excludes = [
    for (final name in projectSkip) '--exclude-dir=$name',
    '--exclude=.git',
  ].join(' ');
  final rg =
      'rg --no-config -F -i -n -H --no-heading --color never --hidden '
      '--no-ignore --no-messages $globs -e "\$Q"';
  final grep = 'grep -rniIF $excludes -e "\$Q"';
  return _sh(
    '$_path$_cd$grepProbe'
    'Q=\$2; export Q; '
    'if command -v rg >/dev/null 2>&1 && can $rg; then by=rg; '
    'elif can $grep; then by=grep; '
    'elif can grep -niIF -e "\$Q" && $findProbe; then by=find; '
    'else exit 2; fi; '
    // Out of what a walk from the home may not enter: ripgrep by globs,
    // and otherwise `find`, which grep's own walk cannot.
    'if [ \$by = rg ]; then ${homePrune('.', rg: true)}'
    // Globs rg would not take are not "nothing matches".
    '[ -z "\$away" ] || can $rg "\$@" || exit 2; '
    'else ${homePrune('.')}'
    'if [ -n "\$away" ]; then '
    'can grep -niIF -e "\$Q" && $findProbe || exit 2; by=find; fi; fi; '
    // fd 3 is that stdin: a background job's own fd 0 is /dev/null.
    'exec 3<&0; { case \$by in '
    'rg) $rg "\$@" . 2>/dev/null & ;; '
    'grep) $grep . 2>/dev/null & ;; '
    '*) ${findGrep('.', '-niIF', projectSkip, prune: true)} 2>/dev/null & ;; '
    'esac; '
    '${endWith()}'
    // 126 and up: not runnable, not found or killed. 2 is also one file
    // nobody may read, so it is no sign of a failed search.
    '[ \$e -lt 126 ] || echo $_failed; } '
    '| LC_ALL=C sort -t: -k1,1 -k2,2n '
    // The word goes to awk in the environment: -v would read its backslashes.
    '| LC_ALL=C awk -v max=$limit \''
    'BEGIN { q = tolower(ENVIRON["Q"]) } '
    '\$0 == "$_failed" { lost = 1 } '
    'match(\$0, /:[0-9]+:/) { '
    'n++; if (n > max) next; '
    'head = substr(\$0, 1, RSTART + RLENGTH - 1); '
    'body = substr(\$0, RSTART + RLENGTH); sub(/^[ \\t]+/, "", body); '
    // A minified line is cut around its match before it crosses the network.
    'if (length(body) > 240) { i = index(tolower(body), q); '
    'if (i > 40) body = "…" substr(body, i - 30, 240); '
    'else body = substr(body, 1, 240) } '
    'print head body } '
    'END { if (!lost) print "$_end " n+0 }\'',
    [folder, query],
  );
}

/// One project's share of a search: the lines sent, and how many matched in
/// all. [missing] is a project whose folder is not there.
typedef ProjectHits = ({List<SearchHit> hits, int total, bool missing});

/// Reads [projectSearchCommand]'s answer, paths made whole under [folder].
/// Null when it stopped before its end: the search did not finish.
ProjectHits? parseProjectSearch(String folder, List<String> lines) {
  if (lines.contains(_noFolder)) {
    return (hits: const [], total: 0, missing: true);
  }
  if (lines.isEmpty || !lines.last.startsWith('$_end ')) return null;
  final total = int.tryParse(lines.last.substring(_end.length + 1));
  if (total == null) return null;
  return (
    hits: [
      for (final line in lines.take(lines.length - 1))
        if (SftpFileBrowser.parseGrepLine(line) case final hit?)
          SearchHit(
            path: RemotePath.join(folder, _relative(hit.path)),
            line: hit.line,
            preview: hit.preview,
          ),
    ],
    total: total,
    missing: false,
  );
}

String _relative(String path) =>
    path.startsWith('./') ? path.substring(2) : path;

/// Every folder, then every file, under [folder], for the name filter. A folder
/// ends in /, and one the walk stays out of is named all the same.
String projectFilesCommand(String folder) {
  final prune = projectSkip.map((name) => '-name $name').join(' -o ');
  return _sh(
    '$_cd'
    '${homePrune('.')}'
    'find . \\( $prune -o "\$@" \\) -prune -type d -print -o -type d -print '
    '2>/dev/null | sed "s,\$,/," | head -n $fileListCap; '
    'find . \\( $prune -o "\$@" \\) -prune -o \\( -type f -o -type l \\) -print '
    '2>/dev/null | head -n $fileListCap; echo $_end',
    [folder],
  );
}

/// [projectFilesCommand]'s answer as paths relative to the folder, or null
/// when it did not finish. A folder that is gone holds no files.
List<String>? parseProjectFiles(List<String> lines) {
  if (lines.contains(_noFolder)) return const [];
  if (lines.isEmpty || lines.last != _end) return null;
  return [
    for (final line in lines.take(lines.length - 1))
      // ./ is the folder itself.
      if (line != './') _relative(line),
  ];
}

/// What git status finds under [folder], paths said from it. Nothing outside
/// a work tree.
String projectStatusCommand(String folder) => _sh(
  r'cd -- "$1" 2>/dev/null || exit 0; '
  // Relative to the folder whatever the host's git config says.
  '$ownGit -c core.quotePath=false -c status.relativePaths=true status '
  r'--porcelain=v2 -uall -- . 2>/dev/null | head -n 5000',
  [folder],
);

/// The marks the tree shows, by path relative to the folder: `A` for a new
/// file, `M` for a changed one, `D` for a deleted one.
Map<String, String> parseProjectStatus(List<String> lines) => {
  for (final file in parseGitStatus(lines.join('\n')).files)
    file.path: file.staged == 'D' || file.unstaged == 'D'
        ? 'D'
        : file.untracked || file.staged == 'A'
        ? 'A'
        : 'M',
};
