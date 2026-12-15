import 'dart:convert';

/// How jeansh-agent is named in every command the app builds: the POSIX
/// spelling, which a Unix host expands itself. On Windows the one place a
/// command is opened ([LiveSession.openChannel]) swaps it for the real
/// `%LOCALAPPDATA%\jeansh\jeansh-agent.exe`, so no command string is built
/// twice.
const agentProgramToken = r'"$HOME/.local/share/jeansh/jeansh-agent"';

/// [command] with the agent's program at [exe] (forward slashes, which
/// Git's sh takes), or [command] itself when [exe] is null.
String withAgentProgram(String command, String? exe) => exe == null
    ? command
    : command.replaceAll(agentProgramToken, '"${exe.replaceAll(r'\', '/')}"');

/// Where jeansh-agent is, relative to the folder a Windows OpenSSH login
/// starts in (the profile): no quoting and no `%VAR%` for cmd and PowerShell
/// to read differently, and a spelling both run.
const windowsSshAgentCommand =
    r'.\AppData\Local\jeansh\jeansh-agent.exe -argv-stdin';

/// An agent command as arguments and, for `ws put`, the body it reads.
class WindowsAgentCall {
  const WindowsAgentCall(this.args, this.stdin);
  final List<String> args;

  /// What the command reads to its end, or null for one that reads no more
  /// than it is given live (attach).
  final String? stdin;

  /// The first line of the exec channel's stdin for `-argv-stdin`.
  String get firstLine => stdin == null
      ? '${jsonEncode(args)}\n'
      : '${jsonEncode({'argv': args, 'stdin': stdin})}\n';
}

/// [command], one of the strings `AgentCommands` builds, as a
/// [WindowsAgentCall]; null for anything else, which is left as it is.
WindowsAgentCall? windowsAgentCall(String command) {
  var rest = command;
  String? body;
  final put = RegExp(r"^printf %s '((?:[^']|'\\'')*)' \| ").firstMatch(rest);
  if (put != null) {
    body = put.group(1)!.replaceAll(r"'\''", "'");
    rest = rest.substring(put.end);
  }
  if (!rest.startsWith('$agentProgramToken ')) return null;
  final args = _shellWords(rest.substring(agentProgramToken.length + 1));
  return args == null ? null : WindowsAgentCall(args, body);
}

/// Words of a line AgentCommands built: bare words and single-quoted strings
/// (with `'\''` for a quote), nothing else. Null when it is anything else.
List<String>? _shellWords(String line) {
  final words = <String>[];
  final cur = StringBuffer();
  var inWord = false;
  var i = 0;
  while (i < line.length) {
    final c = line[i];
    if (c == "'") {
      final end = line.indexOf("'", i + 1);
      if (end < 0) return null;
      cur.write(line.substring(i + 1, end));
      inWord = true;
      i = end + 1;
    } else if (c == r'\' && line.startsWith(r"\'", i)) {
      cur.write("'");
      inWord = true;
      i += 2;
    } else if (c == ' ') {
      if (inWord) words.add(cur.toString());
      cur.clear();
      inWord = false;
      i++;
    } else if ('|&;<>()\$`"\n'.contains(c)) {
      return null;
    } else {
      cur.write(c);
      inWord = true;
      i++;
    }
  }
  if (inWord) words.add(cur.toString());
  return words;
}

/// A terminal tab on a Windows machine, which has no tmux: a plain pty shell
/// of its own, kept for as long as the window is. The dock asks for it by this
/// line, `jeansh-shell <powershell|gitbash> <folder>`, which `openPty` turns
/// into the right program: PowerShell or Git's bash on this machine, and
/// PowerShell over a Windows OpenSSH login.
const jeanshShellPrefix = 'jeansh-shell ';

String windowsShellCommand(String kind, String folder) =>
    '$jeanshShellPrefix$kind $folder';

/// The kind and folder of a [windowsShellCommand], or null for any other.
({String kind, String folder})? parseWindowsShell(String command) {
  if (!command.startsWith(jeanshShellPrefix)) return null;
  final rest = command.substring(jeanshShellPrefix.length);
  final space = rest.indexOf(' ');
  if (space < 0) return null;
  final kind = rest.substring(0, space);
  if (kind != 'powershell' && kind != 'gitbash') return null;
  return (kind: kind, folder: rest.substring(space + 1));
}

/// What a PowerShell reads first to be in [folder]: single quotes doubled,
/// nothing else is special inside them.
String powershellCd(String folder) =>
    "Set-Location -LiteralPath '${folder.replaceAll("'", "''")}'; Clear-Host\r";
