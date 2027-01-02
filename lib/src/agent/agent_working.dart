/// What an agent is working with, as its lists say it: the files it
/// read or edited, the sub-agents it started and the sessions it talks with.
library;

import '../chat/claude_chat.dart';
import 'agent_background.dart';
import 'agent_chat.dart';
import 'agent_files.dart';
import 'agent_peers.dart';

/// A file the agent read or edited in the conversation this device holds.
class SessionFile {
  const SessionFile({required this.path, required this.edited});
  final String path;

  /// Written or edited, rather than only read.
  final bool edited;

  String get name => path.split('/').last;
}

/// The files of the calls in [entries] that came back without an error, the
/// one touched last first. A file both read and edited counts as edited.
List<SessionFile> sessionFiles(List<ChatEntry> entries, {String root = '/'}) {
  final edited = {for (final c in changedFiles(entries, root: root)) c.path};
  final seen = <String>{};
  final out = <SessionFile>[];
  for (final e in entries.reversed) {
    if (e is! ChatToolRun || !e.done || e.failed) continue;
    final raw = switch (e.name) {
      'Read' || 'Write' || 'Edit' || 'MultiEdit' => e.input['file_path'],
      'NotebookRead' || 'NotebookEdit' => e.input['notebook_path'],
      _ => null,
    };
    if (raw is! String || raw.isEmpty) continue;
    final path = resolveAgentPath(raw, root);
    if (seen.add(path)) {
      out.add(SessionFile(path: path, edited: edited.contains(path)));
    }
  }
  return out;
}

/// The type of a sub-agent, as `Explore`.
String subAgentType(SubAgentRun? run, BackgroundTask? task) {
  if (run != null) return run.type;
  final type = task?.subagentType;
  return type != null && type.isNotEmpty ? type : 'agent';
}

/// A sub-agent's name on screen: what it was asked to do, else its type.
String subAgentName(SubAgentRun? run, BackgroundTask? task) {
  final asked = (run?.description ?? task?.name ?? '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return asked.isEmpty ? subAgentType(run, task) : asked;
}

/// One running sub-agent of the conversation, as a row.
class PanelSubAgent {
  const PanelSubAgent({
    required this.id,
    required this.name,
    required this.line,
    this.type,
    this.taskId,
    this.foreground = false,
    this.stopping = false,
  });

  /// What stops it, once Claude has reported its task.
  final String? taskId;

  /// The agent's turn waits for it, rather than it working in the background.
  final bool foreground;

  /// A stop was asked for and Claude has not yet said it ended.
  final bool stopping;

  bool get canStop => taskId != null && !stopping;

  /// The Agent call that started it, else its task's id.
  final String id;

  /// What it was asked to do, else its type.
  final String name;

  /// Its type, where [name] is not that already.
  final String? type;

  /// What it does now.
  final String line;
}

String _lastLine(String text) {
  for (final line in text.split('\n').reversed) {
    if (line.trim().isNotEmpty) return BackgroundTask.text(line, 200);
  }
  return '';
}

/// A tool call of a sub-agent's in plain words, without the tool's name; null
/// for a tool of Claude's own that says nothing of the work.
String? _step(String tool, Map<String, dynamic> input) {
  String? text(String key) {
    final value = input[key];
    if (value is! String) return null;
    final clean = BackgroundTask.text(
      value.replaceAll(RegExp(r'\s+'), ' '),
      200,
    );
    return clean.isEmpty ? null : clean;
  }

  String? file(String key) => text(key)?.split(RegExp(r'[/\\]')).last;
  String say(String verb, String? what) => what == null ? verb : '$verb $what';
  return switch (tool) {
    'Read' => say('Reading', file('file_path')),
    'NotebookRead' => say('Reading', file('notebook_path')),
    'Write' => say('Writing', file('file_path')),
    'Edit' || 'MultiEdit' => say('Editing', file('file_path')),
    'NotebookEdit' => say('Editing', file('notebook_path')),
    'Bash' => text('description') ?? say('Running', text('command')),
    'Grep' || 'Glob' => say('Searching for', text('pattern')),
    'WebFetch' => say('Fetching', text('url')),
    'WebSearch' => say('Searching the web for', text('query')),
    'Agent' || 'Task' => say('Starting', text('description')),
    'invoke_subagent' => say(
      'Starting',
      text('Role') ?? text('description') ?? text('TypeName'),
    ),
    'define_subagent' => say('Defining sub-agent', text('Name')),
    'manage_subagents' => say('Managing sub-agents', text('Action')),
    'run_workflow' => say('Running workflow', text('Description')),
    'Skill' => say('Using the skill', text('skill')),
    'SendMessage' || 'send_message' => 'Sending a message',
    'TodoWrite' || 'TaskCreate' || 'TaskUpdate' => 'Updating its task list',
    _ when tool.startsWith('mcp__') => 'Using ${tool.split('__')[1]}',
    _ => null,
  };
}

/// What it does now: its latest words or step, else Claude's line of its
/// progress. Never the name of a tool.
String _lineOf(SubAgentRun? run, BackgroundTask? task, String name) {
  for (final e in (run?.entries ?? const <ChatEntry>[]).reversed) {
    if (e is ChatSaid && !e.mine) return _lastLine(e.text);
    if (e is ChatToolRun) {
      if (_step(e.name, e.input) case final step?) return step;
    }
  }
  final now = _lastLine(task?.description ?? '');
  final tool = task?.lastTool;
  // Claude words its progress with the tool's name where it has no better.
  final named =
      tool != null && _step(tool, const {}) == null && now.contains(tool);
  return named || now == name ? '' : now;
}

PanelSubAgent _panelSub(String id, SubAgentRun? run, BackgroundTask? task) {
  final name = subAgentName(run, task);
  final type = subAgentType(run, task);
  return PanelSubAgent(
    id: id,
    name: name,
    type: type == name ? null : type,
    line: _lineOf(run, task, name),
    taskId: task?.taskId,
    foreground: task?.foreground ?? false,
    stopping: task?.stopping ?? false,
  );
}

/// The conversation's own sub-agents that run, the latest started first. One
/// that ends leaves the list and one started again comes back; its row in the
/// conversation opens it either way. Nested ones are inside their parent's own
/// conversation.
List<PanelSubAgent> panelSubAgents(AgentChat chat) {
  final runs = chat.subAgentsOf(null);
  final covered = {for (final r in runs) r.toolUseId};
  return [
    for (final r in runs)
      if (r.state == SubAgentState.running) _panelSub(r.toolUseId, r, r.task),
    // One the log no longer holds the call of: only its task says it is there.
    for (final t in chat.backgroundTasks)
      if (t.isSubAgent &&
          t.running &&
          !t.ownedBySubagent &&
          !covered.contains(t.toolUseId) &&
          chat.subAgentRun(t.toolUseId ?? '')?.parentToolUseId == null)
        _panelSub(t.toolUseId ?? t.taskId, null, t),
  ].reversed.toList();
}

/// Where an agent of this host is.
typedef AgentRef = ({String ws, String tab});

/// A session the agent talks with, and the sidebar's agent it is, if it is one.
class PanelPeer {
  const PanelPeer({
    required this.peer,
    this.agent,
    this.status = '',
    this.needsYou = false,
    this.outside = false,
  });

  final AgentPeer peer;

  /// Known not to be one of the sidebar's: no agent has its name. Where two
  /// share it, [agent] is null and this false.
  final bool outside;

  /// Null for a session the sidebar does not list.
  final AgentRef? agent;
  final String status;
  final bool needsYou;
}

/// The sidebar's agent [peer] is: the one the host says, else the only one of
/// that name among [agents]. Never [own].
AgentRef? agentOfPeer(
  AgentPeer peer,
  List<({AgentRef ref, String name})> agents, {
  required AgentRef own,
}) {
  for (final a in agents) {
    if (a.ref.ws == peer.ws && a.ref.tab == peer.tab && a.ref != own) {
      return a.ref;
    }
  }
  final named = agentsNamed(peer.name, agents, own: own);
  return named.length == 1 ? named.single : null;
}

/// The agents of [agents] called [name], without [own]. With several, which
/// one a session of that name is, if any, is not known.
List<AgentRef> agentsNamed(
  String name,
  List<({AgentRef ref, String name})> agents, {
  required AgentRef own,
}) {
  final lower = name.toLowerCase();
  return [
    for (final a in agents)
      if (a.ref != own && a.name.toLowerCase() == lower) a.ref,
  ];
}
