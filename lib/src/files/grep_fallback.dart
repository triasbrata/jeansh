/// `sh` for a content search on a host whose `grep` may be neither GNU's nor
/// BSD's: BusyBox's takes no `--exclude-dir`.
///
/// Every way of searching is tried on /dev/null first. What a search says on
/// stderr is thrown away, so one that cannot run would otherwise read as
/// "nothing found".
library;

import 'sftp_file_browser.dart' show SftpFileBrowser;

/// Defines `can`: whether a search command runs here. 1 is "no match".
const grepProbe = r'can() { "$@" /dev/null >/dev/null 2>&1; [ $? -le 1 ]; }; ';

/// Whether `find` can hand grep the files.
const findProbe = 'find /dev/null -prune -exec true {} + >/dev/null 2>&1';

/// `grep` with [flags] for `"$2"` in every file under [root], a sh word,
/// where `find` keeps out of the [skip] names.
///
/// The word reaches grep in the environment: `find` reads a `{}` anywhere in
/// its own arguments, and `interface{}` is a thing people search for.
String findGrep(String root, String flags, List<String> skip) {
  final names = skip.map((name) => "-name '$name'").join(' -o ');
  return 'find -H $root -mindepth 1 \\( $names \\) -prune -o -type f '
      "-exec sh -c 'exec grep $flags -H -e \"\$Q\" -- \"\$@\"' sh {} +";
}

/// What the files drawer's content search runs: [query], as written, in the
/// files under [root], `.git` left out. Its status is 2 or more when it could
/// not run, 127 where there is no grep.
String treeSearchCommand(String root, String query) {
  const grep = 'grep -rnIF --exclude-dir=.git -e "\$2"';
  final script =
      '$grepProbe'
      'if can $grep; then exec $grep -- "\$1" 2>/dev/null; fi; '
      'grep -nIF -e "\$2" /dev/null >/dev/null 2>&1; s=\$?; '
      '[ \$s -le 1 ] || exit \$s; '
      '$findProbe || exit 2; '
      'Q=\$2; export Q; '
      'exec ${findGrep('"\$1"', '-nIF', const ['.git'])} 2>/dev/null';
  // exec, so that killing what was started reaches the searcher itself.
  return 'exec sh -c ${SftpFileBrowser.shellQuote(script)} sh '
      '${SftpFileBrowser.shellQuote(root)} '
      '${SftpFileBrowser.shellQuote(query)}';
}
