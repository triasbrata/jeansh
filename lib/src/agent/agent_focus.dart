/// What the sidebar asks an Agent mode window to show. Each request is its
/// own object, so asking for the same agent again shows it again.
class AgentFocus {
  AgentFocus({
    required this.workspace,
    required this.project,
    this.tab,
    this.terminal,
    this.newAgent = false,
  });

  final String workspace;
  final String project;

  /// The agent's tab to show, and start as a tap on it does.
  final String? tab;

  /// The number of the project's terminal to show.
  final int? terminal;

  /// The launcher for a new agent, on this project.
  final bool newAgent;
}
