/// Background jobs: the commands jeansh-agent runs under a supervisor on the
/// host, which live on while claude sleeps or starts again. To claude a job
/// is one of its background tasks, under the same id.
library;

import 'agent_background.dart';

enum AgentJobState {
  running,
  finished,

  /// Ended by a stop.
  stopped,

  /// Gone with no result: the host restarted, or its supervisor was killed.
  lost,
}

/// One job, as `jobs list` and the relay's `jobs` event describe it.
class AgentJob {
  const AgentJob({
    required this.id,
    required this.state,
    this.command = '',
    this.log = '',
    this.started,
    this.exit,
    this.stoppedBy = '',
  });

  final String id;
  final AgentJobState state;
  final String command;

  /// Where its output is on the host.
  final String log;
  final DateTime? started;

  /// Its exit code, once it has one.
  final int? exit;

  /// Who stopped it (`user`), '' when nobody did.
  final String stoppedBy;

  bool get running => state == AgentJobState.running;

  static final idShape = RegExp(r'^[0-9A-Za-z_-]{1,64}$');

  /// The jobs among [rows]. A row with a state that is not a job's (the
  /// relay's `unwrapped`, a task claude runs itself) is left out, and so is
  /// anything malformed.
  static List<AgentJob> parse(Object? rows) {
    if (rows is! List) return const [];
    final jobs = <AgentJob>[];
    for (final row in rows) {
      if (row is! Map) continue;
      final id = row['id'];
      final state = AgentJobState.values.asNameMap()[row['state']];
      if (id is! String || !idShape.hasMatch(id) || state == null) continue;
      final started = row['started'];
      jobs.add(
        AgentJob(
          id: id,
          state: state,
          command: BackgroundTask.text(row['command'], 4000),
          log: BackgroundTask.text(row['log'], 500),
          started: started is String ? DateTime.tryParse(started) : null,
          exit: row['exit'] is int ? row['exit'] as int : null,
          stoppedBy: BackgroundTask.text(row['by'], 40),
        ),
      );
    }
    return jobs;
  }
}

/// One thing in the background: claude's task, the host's job, or both.
class BackgroundItem {
  const BackgroundItem({this.task, this.job})
    : assert(task != null || job != null);

  final BackgroundTask? task;
  final AgentJob? job;

  String get id => job?.id ?? task!.taskId;

  /// The job's state wins over the task's: after a resume claude calls a task
  /// stopped whose command still runs on the host.
  BgStatus get status => switch (job?.state) {
    null => task!.status,
    AgentJobState.running => BgStatus.running,
    AgentJobState.finished =>
      job!.exit == 0 ? BgStatus.completed : BgStatus.failed,
    AgentJobState.stopped => BgStatus.stopped,
    AgentJobState.lost => BgStatus.ended,
  };

  bool get running => status == BgStatus.running;

  /// claude's words for it, else the command.
  String get title {
    final said = task?.description ?? '';
    return said.isNotEmpty ? said : job?.command ?? '';
  }

  /// A running job is stopped and read through the host (`jobs stop`,
  /// `jobs tail`), which works while claude sleeps; anything else through
  /// claude's task.
  bool get throughHost => job?.running ?? false;
}

/// claude's [tasks] and the host's [jobs] as one list: the tasks in their
/// order, each with its job when it has one, then the jobs claude has no
/// task for (a device that came late, a command adopted after claude went).
List<BackgroundItem> mergeBackground(
  Iterable<BackgroundTask> tasks,
  Iterable<AgentJob> jobs,
) {
  final byId = {for (final j in jobs) j.id: j};
  return [
    for (final t in tasks) BackgroundItem(task: t, job: byId.remove(t.taskId)),
    for (final j in byId.values) BackgroundItem(job: j),
  ];
}
