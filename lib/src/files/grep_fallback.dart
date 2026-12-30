/// `sh` for a content search on a host whose `grep` may be neither GNU's nor
/// BSD's: BusyBox's takes no `--exclude-dir`.
///
/// Every way of searching is tried on /dev/null first. What a search says on
/// stderr is thrown away, so one that cannot run would otherwise read as
/// "nothing found".
library;

import 'home_walk.dart';
import 'sftp_file_browser.dart' show SftpFileBrowser;

/// Defines `can`: whether a search command runs here. 1 is "no match".
const grepProbe = r'can() { "$@" /dev/null >/dev/null 2>&1; [ $? -le 1 ]; }; ';

/// Whether `find` can hand grep the files.
const findProbe = 'find /dev/null -prune -exec true {} + >/dev/null 2>&1';

/// `grep` with [flags] for `"$2"` in every file under [root], a sh word,
/// where `find` keeps out of the [skip] names, and of the `"$@"` tests too
/// with [prune]: see [homePrune].
///
/// The word reaches grep in the environment: `find` reads a `{}` anywhere in
/// its own arguments, and `interface{}` is a thing people search for.
String findGrep(
  String root,
  String flags,
  List<String> skip, {
  bool prune = false,
}) {
  final names = [
    ...skip.map((name) => "-name '$name'"),
    if (prune) r'"$@"',
  ].join(' -o ');
  return 'find -H $root -mindepth 1 \\( $names \\) -prune -o -type f '
      "-exec sh -c 'exec grep $flags -H -e \"\$Q\" -- \"\$@\"' sh {} +";
}

/// What the files drawer's content search runs: [query], as written, in the
/// files under [root], `.git` left out. Its status is 2 or more when it could
/// not run, 127 where there is no grep.
String treeSearchCommand(String root, String query) {
  const grep = 'grep -rnIF --exclude-dir=.git -e "\$Q"';
  // A walk from the home is `find`'s, which can keep out of what grep's own
  // walk cannot.
  final script =
      '$grepProbe'
      'd=\$1; Q=\$2; export Q; '
      '${homePrune(r'"$d"')}'
      'if [ -z "\$away" ] && can $grep; then '
      'exec $grep -- "\$d" 2>/dev/null; fi; '
      'grep -nIF -e "\$Q" /dev/null >/dev/null 2>&1; e=\$?; '
      '[ \$e -le 1 ] || exit \$e; '
      '$findProbe || exit 2; '
      'exec ${findGrep('"\$d"', '-nIF', const ['.git'], prune: true)} '
      '2>/dev/null';
  // exec, so that killing what was started reaches the searcher itself.
  return 'exec sh -c ${SftpFileBrowser.shellQuote(script)} sh '
      '${SftpFileBrowser.shellQuote(root)} '
      '${SftpFileBrowser.shellQuote(query)}';
}
