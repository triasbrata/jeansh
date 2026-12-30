/// What every walk the app starts by itself stays out of when it reaches the
/// home folder (#1206), and how such a walk is ended. `agent/homewalk.go`
/// says the same for jeansh-agent's own walk.
///
/// A Mac asks the person before a program first looks into Documents, Music
/// and the like, and the look waits for the answer, so a walk of the home can
/// stand still for as long as nobody sees the question. A folder the person
/// opened themselves is walked whole, also one of these.
library;

/// Caches and package stores, at any depth below the home.
const _caches = ['.cache', 'node_modules', '.cargo', '.pub-cache'];

/// What macOS guards, and where cloud drives are mounted, in the home itself.
const _guarded = [
  'Library',
  'Music',
  'Pictures',
  'Movies',
  'Desktop',
  'Documents',
  'Downloads',
  'Public',
  '.Trash',
  'Dropbox*',
  'Google Drive*',
  'OneDrive*',
  'Box',
  'Box Sync',
  'iCloud Drive*',
  'Creative Cloud Files*',
];

/// `sh` for before a `find` that starts at [root], a sh word such as `.` or
/// `"$1"`: it sets `"$@"` to the tests that find prunes,
/// `\( "$@" \) -prune -o …`, and `away` where [root] is the home or above it.
/// `mac` is set where the guarded folders are among them. `b` is [root]
/// written as a `-path` pattern.
///
/// With [rg], `"$@"` is the `-g '!…'` globs that keep ripgrep, run in [root],
/// out of the same folders, and empty elsewhere.
///
/// The caller's own arguments are gone after it.
String homePrune(String root, {bool rg = false}) {
  // What a pattern would read as more than itself. The backslash is made by
  // printf: fish, as a host's login shell, reads two of them as one even in
  // single quotes.
  const literal = r'sed "s/[][*?{}$B$B]/$B$B&/g"';
  String skip(String name) => rg ? "-g '!$name'" : '-o -name $name';
  String at(String path) => rg ? '-g "!\$p$path"' : '-o -path "\$p$path"';
  final caches = [for (final name in _caches) skip(name)].join(' ');
  final guarded = [for (final name in _guarded) "'$name'"].join(' ');
  return
  // For find, a test that matches no file, so that "$@" is never empty.
  '${rg ? 'set --' : 'set -- -path /dev/null/x'}; away=; mac=; '
      r'B=$(printf "\134"); '
      'b=$root; b=\${b%/}; b=\$(printf %s "\$b" | $literal); '
      // The names the disk has, whatever letter case or link [root] and
      // HOME are written with: the shell's own pwd keeps what was typed.
      r'h=$(CDPATH= cd -- "$HOME" 2>/dev/null && env pwd -P); '
      's=\$(CDPATH= cd -- $root 2>/dev/null && env pwd -P); '
      r'if [ -n "$h" ] && [ -n "$s" ]; then case "$h/" in "${s%/}/"*) away=1; '
      r'r=${h#"${s%/}"}; '
      'p=${rg ? '' : r'$b'}\$(printf %s "\$r" | $literal); '
      'set -- "\$@" $caches ${at('/go/pkg')}; '
      r'if [ "$(uname -s)" = Darwin ]; then mac=1; '
      'for n in $guarded; do set -- "\$@" ${at(r'/$n')}; done; '
      // Network and cloud volumes, reached only from the very top.
      '[ "\$s" != / ] || set -- "\$@" '
      '${rg ? "-g '!/Volumes' -g '!/System/Volumes'" : r'-o -path "$b/Volumes" -o -path "$b/System/Volumes"'}; '
      'fi ;; esac; fi; ';
}

/// The line a walk ended by [endWith] sends.
const walkCut = 'JCUT';

/// The line of a walk that stayed out of the guarded folders.
const walkSkipped = 'JSKIP';

/// What is said of such a walk that found nothing.
const skippedNote = 'Documents, Desktop and similar folders were not searched.';

/// `sh` for after a walk started with `&`: it waits for it, and ends it once
/// the script's stdin ends, which is what a closed channel, a dropped
/// connection and a quit app give it. With [seconds] it also ends it then,
/// which [walkCut] says. `$e` is the walk's status. The script must have kept
/// its stdin as fd 3, `exec 3<&0`. Nothing is left running.
///
/// No `timeout`, which macOS has none of.
String endWith({int? seconds}) {
  // Ended itself, a watcher ends what it waits on.
  const own = r'''c=; trap '[ -z "$c" ] || kill $c 2>/dev/null; exit' TERM; ''';
  final limit = seconds != null;
  return 'f=\$!; '
      '${limit ? '( $own sleep $seconds & c=\$!; wait \$c && kill -9 \$f ) >/dev/null 2>&1 & t=\$!; ' : ''}'
      '( $own cat <&3 & c=\$!; wait \$c; kill -9 \$f${limit ? '; kill \$t' : ''} ) '
      '>/dev/null 2>&1 & k=\$!; '
      'wait \$f 2>/dev/null; e=\$?; kill ${limit ? r'$t ' : ''}\$k 2>/dev/null; '
      // Above 128 is a signal: the walk did not come to its own end.
      '${limit ? '[ \$e -le 128 ] || echo $walkCut; ' : ''}';
}
