import 'agent_cli.dart' show agentQuote;

/// Whether what is typed in the launcher starts with a command on the host, so
/// that it can be run in a new terminal. The host is asked about the first word
/// alone, which reaches its shells as data (an argument, then a variable) and
/// is never run.
class CommandCheck {
  static const _yes = 'jeansh-command:yes';
  static const _done = 'jeansh-command:done';

  /// The first word of [line] as a shell would cut it; '' where there is none.
  static String firstWord(String line) =>
      line.trimLeft().split(RegExp(r'[\s;|&<>()]')).first;

  // `$1` the word, `$2` the folder the terminal would open in. A path is one
  // that can be run from there; a name is looked up by the user's own shell,
  // interactive and login, so that aliases, functions and the PATH of its rc
  // files count. Not on Windows, whose terminals are not these shells.
  static const _script = r'''
case $(uname -s 2>/dev/null) in MINGW*|MSYS*|CYGWIN*) exit;; esac
w=$1; d=$2
case $d in "~") d=$HOME;; "~/"*) d=$HOME/${d#??};; esac
cd -- "$d" >/dev/null 2>&1 || cd
case $w in
*/*)
  case $w in "~/"*) w=$HOME/${w#??};; esac
  [ -f "$w" ] && [ -x "$w" ] && echo jeansh-command:yes
  ;;
*)
  JEANSH_WORD=$w; export JEANSH_WORD
  look='command -v -- "$JEANSH_WORD" >/dev/null 2>&1 && echo jeansh-command:yes'
  s=${SHELL:-/bin/sh}
  case $s in
  */fish) "$s" -ic 'type -q -- "$JEANSH_WORD"; and echo jeansh-command:yes' ;;
  */bash|*/zsh|*/sh|*/dash|*/ksh|*/ash) "$s" -ilc "$look" ;;
  *) sh -lc "$look" ;;
  esac </dev/null 2>/dev/null
  ;;
esac
echo jeansh-command:done
''';

  /// What the host runs to say whether [word] is a command in [folder].
  static String command(String word, String folder) =>
      'sh -c ${agentQuote(_script)} sh ${agentQuote(word)} '
      '${agentQuote(folder)}';

  /// The answer in [out]; null where the host gave none.
  static bool? parse(String out) {
    final lines = [for (final l in out.split('\n')) l.trim()];
    if (!lines.contains(_done)) return null;
    // A shell's start files may have printed, without a newline too.
    return lines.any((l) => l.endsWith(_yes));
  }
}
