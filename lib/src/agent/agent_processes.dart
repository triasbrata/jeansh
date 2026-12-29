/// What an agent runs in the background on the host, one process each: its
/// background shells and Monitors (claude's tasks) and its jeansh jobs.
library;

import 'agent_background.dart';
import 'agent_chat.dart';
import 'agent_jobs.dart';

class AgentProcess {
  const AgentProcess({
    required this.id,
    required this.command,
    this.said = '',
    required this.status,
    this.startedAt,
    this.span,
    this.exit,
    this.byUser = false,
    this.tail = const [],
    this.job = false,
    this.stopping = false,
    this.toolUseId,
  });

  /// Claude's task id, which a jeansh job shares.
  final String id;
  final String command;

  /// What the agent said it is for; empty where that is not known.
  final String said;

  /// What it is called: what it is for, else the command itself.
  String get title => said.isEmpty ? command : said;

  final BgStatus status;
  final DateTime? startedAt;

  /// How long it ran, once it ended and that is known.
  final Duration? span;

  /// Its exit code, where something that knows it said it.
  final int? exit;

  /// Stopped by the user: said only when it is certain.
  final bool byUser;
  final List<String> tail;

  /// A jeansh job still running: stopped and read through the host, which
  /// works while claude sleeps.
  final bool job;
  final bool stopping;

  /// The call that started it, whose row says how it ended.
  final String? toolUseId;

  bool get running => status == BgStatus.running;

  /// Nothing more to look at: it ended well, or nobody knows how it ended.
  bool get over => status == BgStatus.completed || status == BgStatus.ended;

  /// `running · 41s`, `stopped by you · 3m02s`, `exited 0 · 2m14s`, `exit 1`.
  String outcome(DateTime now, String Function(Duration) span) {
    final word = switch (status) {
      BgStatus.running => stopping ? 'stopping…' : 'running',
      BgStatus.completed => exit == null ? 'finished' : 'exited $exit',
      BgStatus.failed => exit == null ? 'failed' : 'exit $exit',
      BgStatus.stopped => byUser ? 'stopped by you' : 'stopped',
      BgStatus.ended => 'ended',
    };
    final ran = running
        ? (startedAt == null ? null : now.difference(startedAt!))
        : this.span;
    return ran == null || ran.isNegative ? word : '$word · ${span(ran)}';
  }
}

final _exitCode = RegExp(r'exit code (\d{1,3})\b');

/// The processes of [chat]'s agent.
List<AgentProcess> processesOf(AgentChat chat) => agentProcesses(
  chat.backgroundTasks,
  chat.jobs,
  commandOf: (id) {
    final command = chat.toolRun(id)?.input['command'];
    return command is String ? command : null;
  },
);

/// The processes of [tasks] and [jobs], oldest first. A command that runs as
/// part of the turn is not one, nor is what a sub-agent runs. [commandOf] is
/// the command of the call that started a task.
List<AgentProcess> agentProcesses(
  Iterable<BackgroundTask> tasks,
  Iterable<AgentJob> jobs, {
  String? Function(String toolUseId)? commandOf,
}) {
  final shells = [
    for (final t in tasks)
      if (!t.isSubAgent && !t.foreground && !t.ownedBySubagent) t,
  ];
  // A job whose task is left out above is left out with it.
  final left = {
    for (final t in tasks)
      if (t.isSubAgent || t.foreground || t.ownedBySubagent) t.taskId,
  };
  return [
    for (final item in mergeBackground(
      shells,
      jobs.where((j) => !left.contains(j.id)),
    ))
      _process(item, commandOf),
  ];
}

AgentProcess _process(
  BackgroundItem item,
  String? Function(String toolUseId)? commandOf,
) {
  final task = item.task;
  final job = item.job;
  final called = task?.toolUseId == null
      ? null
      : commandOf?.call(task!.toolUseId!);
  final command = [
    called,
    job?.command,
    task?.description,
  ].whereType<String>().where((s) => s.trim().isNotEmpty).firstOrNull;
  final said = task?.summary == null
      ? null
      : _exitCode.firstMatch(task!.summary!)?.group(1);
  return AgentProcess(
    id: item.id,
    command: BackgroundTask.text(command ?? item.id, 4000),
    said: task?.description.trim() ?? '',
    status: item.status,
    startedAt: job?.started ?? task?.startedAt,
    span: task?.duration,
    exit: job?.exit ?? (said == null ? null : int.parse(said)),
    byUser:
        item.status == BgStatus.stopped &&
        (job?.stoppedBy == 'user' || task?.stopping == true),
    tail: task?.tail ?? const [],
    job: item.throughHost,
    stopping: task?.stopping == true && item.running,
    toolUseId: task?.toolUseId,
  );
}
