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
