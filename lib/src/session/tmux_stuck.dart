/// A tmux server that is ending and cannot, because control clients the app
/// left behind are still connected: every new client is turned away with
/// `server exited unexpectedly` (#1085).
library;

import '../telemetry/app_log.dart';
import 'tmux.dart' show TmuxSession;

/// Whether [said], what tmux printed, is that refusal.
bool tmuxServerEnding(String? said) =>
    said?.contains('server exited unexpectedly') ?? false;

/// What is said where the server could not be cleared.
const tmuxStuck =
    'tmux on this host is stuck. An old tmux server will not close and takes '
    'no new terminal.';

/// What the host runs to look at such a server once. It prints `retry` as its
/// last line where the server no longer turns clients away, else `stuck`.
///
/// A client is ended only where all of this holds, and nothing else is ever
/// touched: the default socket's server refuses new clients and has no child
/// process, so no pane; the client is connected to that very server, is this
/// user's, has process 1 for a parent (the app that started it is gone), and
/// its command is one of the app's own. The server is left to end by itself.
///
/// Which client is connected to which server is read from `lsof` on a Mac and
/// `ss` on Linux. Without the tool, or on another system, nothing is ended.
final clearStuckTmuxCommand =
    'sh -c ${TmuxSession.quoteArgument('unset TMUX; ${TmuxSession.findTmux}$_look')}';

const _look = r'''
PATH=$PATH:/usr/sbin:/sbin:/usr/bin:/bin
refused() {
  case $("$t" list-sessions 2>&1) in *"server exited unexpectedly"*) return 0;; esac
  return 1
}
stuck() { echo stuck; exit 0; }
refused || { echo retry; exit 0; }
u=$(id -u)
d=${TMUX_TMPDIR:-/tmp}; [ -d "$d" ] || d=/tmp
s=$(cd -- "$d/tmux-$u" 2>/dev/null && pwd -P) || stuck
s=$s/default
# "S pid": holds the socket. "C pid peer": peer is connected to pid.
links() {
  case $(uname) in
  Darwin)
    # An accepted socket is named by the path or by its peer, so the server's
    # end is found by its address, whichever it is named by.
    lsof -nP -a -u "$u" -U -F pdn 2>/dev/null | awk -v s="$s" '
      /^p/ { p = substr($0, 2) }
      /^d/ { d = substr($0, 2); owner[d] = p }
      /^n/ {
        n = substr($0, 2)
        if (n == s) print "S", p
        else if (substr(n, 1, 2) == "->") peer[d] = substr(n, 3)
      }
      END { for (d in peer) if (peer[d] in owner) print "C", owner[peer[d]], owner[d] }';;
  Linux)
    ss -xapn 2>/dev/null | awk -v s="$s" '
      $1 == "u_str" && match($0, /pid=[0-9]+/) {
        p = substr($0, RSTART + 4, RLENGTH - 4)
        owner[$6] = p
        if ($5 == s) { if ($2 == "LISTEN") print "S", p; else server[$8] = p }
      }
      END { for (i in server) if (i in owner) print "C", server[i], owner[i] }';;
  esac
}
l=$(links)
server=$(printf "%s\n" "$l" | awk '$1 == "S" { print $2 }' | sort -u)
case $server in ""|*[!0-9]*) stuck;; esac
# A child is a pane, or a job: never a server that has one.
ps -A -o ppid= | awk -v p="$server" '$1 == p { n = 1 } END { exit n }' || stuck
own="^([^ ]*/)?tmux -u -C (set -ga update-environment [ A-Z0-9_]*; )?new-session -A -s (sshbox-[0-9a-z]+|ade_[0-9A-Za-z-]+_[0-9A-Za-z-]*_[0-9]+)( -c .*)?( ; set-option window-size latest)?$"
left() {
  set -- "$1" $(ps -o uid= -o ppid= -p "$1" 2>/dev/null)
  [ "$2" = "$u" ] && [ "$3" = 1 ] &&
    ps -ww -o args= -p "$1" 2>/dev/null | grep -qE "$own"
}
ended=
for c in $(printf "%s\n" "$l" | awk -v p="$server" '$1 == "C" && $2 == p { print $3 }' | sort -u); do
  [ "$c" != "$server" ] && left "$c" && kill "$c" 2>/dev/null && ended="$ended $c"
done
[ -n "$ended" ] || stuck
gone() {
  i=0
  while [ $i -lt 20 ]; do refused || return 0; sleep 0.1; i=$((i + 1)); done
  return 1
}
gone || for c in $ended; do left "$c" && kill -9 "$c" 2>/dev/null; done
gone || stuck
echo retry
''';

/// Looks at the host once, through [run], which runs a command there and gives
/// what it printed. True where one more try is worth it.
Future<bool> clearStuckTmux(Future<String> Function(String command) run) async {
  var retry = false;
  try {
    final said = await run(clearStuckTmuxCommand)
        .timeout(const Duration(seconds: 20));
    retry = said.trim().split('\n').last.trim() == 'retry';
  } catch (_) {
    // A host that cannot be asked is left as it is.
  }
  appLog.add('tmux: server ending, ${retry ? 'cleared' : 'left as it is'}');
  return retry;
}
