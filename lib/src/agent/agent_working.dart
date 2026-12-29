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

/// One sub-agent of the conversation, as a row.
class PanelSubAgent {
  const PanelSubAgent({
    required this.id,
    required this.name,
    required this.state,
    required this.line,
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

  /// The Agent call that started it, else its task's id.
  final String id;

  /// Its type, as `Explore`.
  final String name;
  final SubAgentState state;

  /// The last thing it said or did.
  final String line;
}

String _lastLine(String text) {
  for (final line in text.split('\n').reversed) {
    if (line.trim().isNotEmpty) return BackgroundTask.text(line, 200);
  }
  return '';
}

String _lineOf(SubAgentRun? run, BackgroundTask? task) {
  for (final e in (run?.entries ?? const <ChatEntry>[]).reversed) {
    if (e is ChatSaid && !e.mine) return _lastLine(e.text);
    if (e is ChatToolRun) return '${e.title} ${e.summary}'.trim();
  }
  return task?.description ?? run?.description ?? '';
}

/// The conversation's own sub-agents, running ones first and then the latest
/// started. Nested ones are inside their parent's own conversation.
List<PanelSubAgent> panelSubAgents(AgentChat chat) {
  final runs = chat.subAgentsOf(null);
  final covered = {for (final r in runs) r.toolUseId};
  final all = [
    for (final r in runs)
      PanelSubAgent(
        id: r.toolUseId,
        name: r.type,
        state: r.state,
        line: _lineOf(r, r.task),
        taskId: r.task?.taskId,
        foreground: r.task?.foreground ?? false,
        stopping: r.task?.stopping ?? false,
      ),
    // One the log no longer holds the call of: only its task says it is there.
    for (final t in chat.backgroundTasks)
      if (t.isSubAgent &&
          !t.ownedBySubagent &&
          !covered.contains(t.toolUseId) &&
          chat.subAgentRun(t.toolUseId ?? '')?.parentToolUseId == null)
        PanelSubAgent(
          id: t.toolUseId ?? t.taskId,
          name: t.subagentType?.isNotEmpty == true ? t.subagentType! : 'agent',
          state: subAgentState(t, null),
          line: _lineOf(null, t),
          taskId: t.taskId,
          foreground: t.foreground,
          stopping: t.stopping,
        ),
  ].reversed.toList();
  return [
    ...all.where((a) => a.state == SubAgentState.running),
    ...all.where((a) => a.state != SubAgentState.running),
  ];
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
  });

  final AgentPeer peer;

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
  final name = peer.name.toLowerCase();
  final named = [
    for (final a in agents)
      if (a.ref != own && a.name.toLowerCase() == name) a.ref,
  ];
  return named.length == 1 ? named.single : null;
}
