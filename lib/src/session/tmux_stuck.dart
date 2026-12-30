/// A tmux server that is ending and cannot, because control clients the app
/// left behind are still connected: every new client is turned away with
/// `server exited unexpectedly` (#1085).
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../telemetry/app_log.dart';
import '../ui/right_click.dart' show JeanshBinding;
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
/// touched: the default socket's server refuses new clients and has no pane;
/// the client is connected to that very server, is this user's, has process 1
/// for a parent (the app that started it is gone), and its command is one of
/// the app's own. The server is left to end by itself.
///
/// A child of the server is a pane, or a job, only while the server holds a
/// pty: one that is ending has closed them all, and what still runs under it,
/// an agent's relay that ignores the hang-up, keeps nothing and is never
/// signalled (#1156).
///
/// Which client is connected to which server is read from `lsof` on a Mac and
/// `ss` on Linux, and the server's ptys from `lsof` and `/proc`. Without the
/// tool, or on another system, nothing is ended.
final clearStuckTmuxCommand =
    'sh -c ${TmuxSession.quoteArgument('unset TMUX; ${TmuxSession.findTmux}$_look')}';

/// What this machine runs as the app starts, to end the control clients an
/// earlier run left behind before they can hold a server that is ending
/// (#1156). A client is ended only where all of what [clearStuckTmuxCommand]
/// asks of one holds. The server, its sessions and what runs in them stay.
///
/// A left client can be all that keeps a session: with `destroy-unattached` or
/// `exit-unattached` set, its going ends the session and the work in it. So the
/// server is asked first, and nothing is ended where either is not `off`, for
/// the server or for any session, or cannot be read.
///
/// A server that is ending has no session left to lose, and answers nothing:
/// [clearStuckTmuxCommand] does not ask.
final endLeftoverTmuxClientsCommand =
    'sh -c ${TmuxSession.quoteArgument('unset TMUX; $_leftovers')}';

const _look =
    r'''
PATH=$PATH:/usr/sbin:/sbin:/usr/bin:/bin
refused() {
  case $("$t" list-sessions 2>&1) in *"server exited unexpectedly"*) return 0;; esac
  return 1
}
stop() { echo stuck; exit 0; }
refused || { echo retry; exit 0; }
''' +
    _clients +
    r'''
# No child at all, or a server holding no pty, so that no child is a pane.
idle() {
  ps -A -o ppid= | awk -v p="$server" '$1 == p { n = 1 } END { exit n }'
}
# What is listed must hold what every server has, so that a list that could
# not be read is not taken for one with no pty.
noPty() {
  case $(uname) in
  Darwin) f=$(lsof -nP -a -p "$server" -F n 2>/dev/null); seen=/dev/;;
  Linux) f=$(ls -l "/proc/$server/fd" 2>/dev/null); seen=socket:;;
  *) return 1;;
  esac
  case $f in *ptmx*) return 1;; *"$seen"*) return 0;; esac
  return 1
}
idle || noPty || stop
ended=
for c in $clients; do
  left "$c" && kill "$c" 2>/dev/null && ended="$ended $c"
done
[ -n "$ended" ] || stop
gone() {
  i=0
  while [ $i -lt 20 ]; do refused || return 0; sleep 0.1; i=$((i + 1)); done
  return 1
}
gone || for c in $ended; do left "$c" && kill -9 "$c" 2>/dev/null; done
gone || stop
echo retry
''';

/// Each client it ends is printed, a pid a line.
const _leftovers =
    r'''
PATH=$PATH:/usr/sbin:/sbin:/usr/bin:/bin
stop() { exit 0; }
''' +
    _clients +
    r'''
ends=
for c in $clients; do
  left "$c" && ends="$ends $c"
done
[ -n "$ends" ] || exit 0
''' +
    // What it says where no tmux is found is not a client's pid.
    '{ ${TmuxSession.findTmux}} >/dev/null\n' +
    r'''
[ "$("$t" show-options -gv destroy-unattached 2>/dev/null)" = off ] || stop
[ "$("$t" show-options -sv exit-unattached 2>/dev/null)" = off ] || stop
sessions=$("$t" list-sessions -F "#{session_id}" 2>/dev/null) || stop
for id in $sessions; do
  v=$("$t" show-options -v -t "$id" destroy-unattached 2>/dev/null) || stop
  case $v in ""|off) ;; *) stop;; esac
done
for c in $ends; do
  left "$c" && kill "$c" 2>/dev/null && echo "$c"
done
exit 0
''';

/// Sets `server`, the default socket's, and `clients`, those connected to it;
/// `left` says whether one is the app's own and left behind. Calls `stop`
/// where that cannot be said.
const _clients = r'''
u=$(id -u)
d=${TMUX_TMPDIR:-/tmp}; [ -d "$d" ] || d=/tmp
s=$(cd -- "$d/tmux-$u" 2>/dev/null && pwd -P) || stop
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
    # Every pair, not only those at the path: the client that started the
    # server is joined to it by a pair of sockets with no name.
    ss -xapn 2>/dev/null | awk -v s="$s" '
      $1 == "u_str" && match($0, /pid=[0-9]+/) {
        p = substr($0, RSTART + 4, RLENGTH - 4)
        owner[$6] = p
        peer[$6] = $8
        if ($5 == s && $2 == "LISTEN") print "S", p
      }
      END { for (i in peer) if (peer[i] in owner) print "C", owner[peer[i]], owner[i] }';;
  esac
}
l=$(links)
server=$(printf "%s\n" "$l" | awk '$1 == "S" { print $2 }' | sort -u)
case $server in ""|*[!0-9]*) stop;; esac
clients=$(printf "%s\n" "$l" | awk -v p="$server" '$1 == "C" && $2 == p && $3 != p { print $3 }' | sort -u)
# A tab or an agent's terminal, made by name, or one the Attach picker joined,
# whatever its session is called.
made="new-session -A -s (sshbox-[0-9a-z]+|ade_[0-9A-Za-z-]+_[0-9A-Za-z-]*_[0-9]+)( -c .*)?( ; set-option window-size latest)?"
# The one that listens for program names (`terminalWatchCommand`).
an="=ade_[0-9A-Za-z-]+_[0-9A-Za-z-]*_[0-9]+"
hear="if-shell -F -t $an: [^ ]+ attach-session -E -f ignore-size,no-output -t $an display-message -p jeansh-names-busy"
own="^([^ ]*/)?tmux -u -C ((set -ga update-environment [ A-Z0-9_]*; )?($made|attach-session -t =.+)|$hear)$"
left() {
  set -- "$1" $(ps -o uid= -o ppid= -p "$1" 2>/dev/null)
  [ "$2" = "$u" ] && [ "$3" = 1 ] &&
    ps -ww -o args= -p "$1" 2>/dev/null | grep -qE "$own"
}
''';

/// Where a test's look goes: a test looks at no tmux server but one it names,
/// here or to [endLeftoverTmuxClients] (#1156).
@visibleForTesting
Map<String, String>? testTmuxEnvironment;

/// Whether this is the app itself. A test's binding is its own, whichever of
/// Flutter's it is, and `flutter test` says so in the environment too. A
/// release build records no binding's type.
bool get _theApp {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return false;
  var app = true;
  assert(() {
    app = BindingBase.debugBindingType() == JeanshBinding;
    return true;
  }());
  return app;
}

/// Ends this machine's leftover control clients, as the app starts. A Mac or
/// Linux only. [tmux] is the binary Settings gives the Local shell, if any.
///
/// [environment] stands in for this process's own, for tests: a test that
/// names none here or in [testTmuxEnvironment] gets nothing run, and false.
Future<bool> endLeftoverTmuxClients({
  String tmux = '',
  Map<String, String>? environment,
  @visibleForTesting
  Future<ProcessResult> Function(String command)? run,
}) async {
  final named = environment ?? testTmuxEnvironment;
  if (named == null && !_theApp) return false;
  try {
    final result = await (run != null
            ? run(endLeftoverTmuxClientsCommand)
            : Process.run(
                '/bin/sh',
                ['-c', endLeftoverTmuxClientsCommand],
                environment: {
                  ...?named,
                  if (tmux.isNotEmpty) 'SSHBOX_TMUX': tmux,
                },
                includeParentEnvironment: named == null,
              ))
        .timeout(const Duration(seconds: 20));
    final ended = '${result.stdout}'.trim();
    if (ended.isNotEmpty) {
      appLog.add(
        'tmux: ended ${ended.split('\n').length} clients an earlier run left',
      );
    }
  } catch (_) {
    // What cannot be looked at is left as it is.
  }
  return true;
}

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
