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
/// `b` is [root] written as a `-path` pattern.
///
/// The caller's own arguments are gone after it.
String homePrune(String root) {
  // What a -path pattern would read as more than itself.
  const literal = r"sed 's/[][*?\\]/\\&/g'";
  final caches = [for (final name in _caches) '-o -name $name'].join(' ');
  final guarded = [for (final name in _guarded) "'$name'"].join(' ');
  // Matches no file, so that "$@" is never empty.
  return 'set -- -path /dev/null/x; away=; '
      'b=$root; b=\${b%/}; b=\$(printf %s "\$b" | $literal); '
      r'h=$(CDPATH= cd -- "$HOME" 2>/dev/null && pwd -P); '
      's=\$(CDPATH= cd -- $root 2>/dev/null && pwd -P); '
      r'if [ -n "$h" ] && [ -n "$s" ]; then case "$h/" in "${s%/}/"*) away=1; '
      r'r=${h#"${s%/}"}; '
      'p=\$b\$(printf %s "\$r" | $literal); '
      'set -- "\$@" $caches -o -path "\$p/go/pkg"; '
      r'if [ "$(uname -s)" = Darwin ]; then '
      'for n in $guarded; do set -- "\$@" -o -path "\$p/\$n"; done; '
      // Network and cloud volumes, reached only from the very top.
      r'[ "$s" != / ] || set -- "$@" -o -path "$b/Volumes" '
      r'-o -path "$b/System/Volumes"; '
      'fi ;; esac; fi; ';
}

/// The line a walk ended by [endWith] sends.
const walkCut = 'JCUT';

/// `sh` for after a `find … &`: it waits for it, and ends it after [seconds],
/// which [walkCut] then says, or once the script's stdin ends, which is what a
/// closed channel, a dropped connection and a quit app give it. The script
/// must have kept its stdin as fd 3, `exec 3<&0`. Nothing is left running.
///
/// No `timeout`, which macOS has none of.
String endWith(int seconds) {
  // Ended itself, a watcher ends what it waits on.
  const own = r'''c=; trap '[ -z "$c" ] || kill $c 2>/dev/null; exit' TERM; ''';
  return 'f=\$!; '
      '( $own sleep $seconds & c=\$!; wait \$c && kill -9 \$f ) '
      '>/dev/null 2>&1 & t=\$!; '
      '( $own cat <&3 & c=\$!; wait \$c; kill -9 \$f; kill \$t ) '
      '>/dev/null 2>&1 & k=\$!; '
      r'wait $f 2>/dev/null; e=$?; kill $t $k 2>/dev/null; '
      // Above 128 is a signal: the walk did not come to its own end.
      '[ \$e -le 128 ] || echo $walkCut; ';
}
