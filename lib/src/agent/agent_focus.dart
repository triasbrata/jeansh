import '../ui/agent/agent_launcher.dart' show LauncherChoice;

/// What the sidebar's menus ask an Agent mode window to do: the actions of the
/// window's own rail and header, run by it so their dialogs, and what they
/// know of each agent, are the window's.
enum AgentMenuAction {
  renameWorkspace,
  databaseAccess,
  deleteWorkspace,
  importSessions,
  wakeHooks,
  changeFolder,
  removeProject,
  renameAgent,
  resetAgentName,
  forkAgent,
  sleepWhenIdle,
  restartAgent,
  reloadAgent,
}

/// What the sidebar asks an Agent mode window to show. Each request is its
/// own object, so asking for the same agent again shows it again.
class AgentFocus {
  AgentFocus({
    required this.workspace,
    this.project,
    this.tab,
    this.terminal,
    this.newAgent = false,
    this.wake = true,
    this.launch,
    this.action,
    this.done,
    this.imported,
  });

  final String workspace;

  /// The project to show; null for an [action] on the workspace itself.
  final String? project;

  /// The agent's tab to show, and start as a tap on it does. With an [action]
  /// on an agent, the agent it is for, which is neither shown nor started.
  final String? tab;

  /// The number of the project's terminal to show.
  final int? terminal;

  /// The launcher for a new agent, on this project.
  final bool newAgent;

  /// False shows [tab] as it is: an agent that is not running is not started,
  /// as when its tab only moved here from another window.
  final bool wake;

  /// What the launcher over the main window was answered with, for the view
  /// to carry out.
  final LauncherChoice? launch;

  /// What to do there rather than to show it.
  final AgentMenuAction? action;

  /// Called once an [action] or a [launch] is over, so what the asker lists
  /// can be read again.
  final void Function()? done;

  /// Called where an [action] brought an agent in, an import, with the one the
  /// view now shows.
  final void Function(String workspaceId, String tabId)? imported;
}
