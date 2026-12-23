import 'dart:async';
import 'dart:convert';

import '../session/terminal_session.dart' show CommandChannel;
import 'agent_background.dart' show BackgroundTask, stripControls;

/// An agent's scheduled jobs (CronCreate, /loop, ScheduleWakeup) as the relay
/// reports them in its `schedules` event and banner, and over the host's
/// `schedules` command: each job with its pattern, prompt, next run and the
/// runs it made. Claude lists no jobs to anyone outside, so this is the
/// relay's reading of the tool calls (see agent/README.md). Host data: drawn,
/// never run, and kept short.

final _idRe = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// One fire of a job. [seq] is the relay log's sequence number of the event
/// that began its turn, which is where a conversation jumps to
/// ([AgentChat.turnOfSeq]); [uuid] names its prompt's line in the
/// transcript.
class ScheduleRun {
  const ScheduleRun({
    required this.at,
    required this.seq,
    this.uuid,
    this.result = '',
    this.failed = false,
  });

  final DateTime at;
  final int seq;
  final String? uuid;

  /// How its turn ended, one line, and whether it failed; '' from a helper
  /// that does not say.
  final String result;
  final bool failed;

  static ScheduleRun? parse(Object? v) {
    if (v is! Map) return null;
    final at = v['at'], seq = v['seq'];
    if (at is! num || seq is! num) return null;
    final uuid = BackgroundTask.text(v['uuid'], 100);
    return ScheduleRun(
      at: DateTime.fromMillisecondsSinceEpoch(at.toInt()),
      seq: seq.toInt(),
      uuid: uuid.isEmpty ? null : uuid,
      result: BackgroundTask.text(v['result'], 200).replaceAll('\n', ' '),
      failed: v['failed'] == true,
    );
  }
}

enum ScheduleState {
  /// Counted: it will run again, or once.
  active,

  /// A one-shot job that ran.
  fired,

  /// Cancelled with CronDelete.
  cancelled,

  /// Its time passed with no run seen.
  expired,

  /// Went with the claude process, or was not in claude's list.
  ended;

  static ScheduleState read(Object? v) => switch (v) {
    'fired' => fired,
    'cancelled' => cancelled,
    'expired' => expired,
    'ended' => ended,
    _ => active,
  };
}

class ScheduleJob {
  const ScheduleJob({
    required this.id,
    required this.isWakeup,
    required this.recurring,
    required this.pattern,
    required this.human,
    required this.prompt,
    required this.created,
    required this.next,
    required this.state,
    required this.reason,
    required this.runs,
  });

  final String id;

  /// ScheduleWakeup (a /loop pacing itself) rather than CronCreate.
  final bool isWakeup;
  final bool recurring;

  /// The cron expression as the call gave it; empty for a wake-up.
  final String pattern;

  /// Claude's words for it, "Every minute"; may be empty.
  final String human;
  final String prompt;
  final DateTime? created;

  /// The next run: to the second for a recurring job, to the minute for a
  /// one-shot; null when not known.
  final DateTime? next;
  final ScheduleState state;
  final String reason;
  final List<ScheduleRun> runs;

  bool get active => state == ScheduleState.active;

  /// Time left to the next run, never negative; null when not known or the
  /// job is over. A job whose time has passed is about to run.
  Duration? untilNext(DateTime now) {
    final n = next;
    if (n == null || !active) return null;
    return n.isBefore(now) ? Duration.zero : n.difference(now);
  }

  ScheduleRun? get lastRun => runs.isEmpty ? null : runs.last;

  static ScheduleJob? parse(Object? v) {
    if (v is! Map) return null;
    final id = v['id'];
    if (id is! String || !_idRe.hasMatch(id)) return null;
    DateTime? ms(Object? n) => n is num && n > 0
        ? DateTime.fromMillisecondsSinceEpoch(n.toInt())
        : null;
    return ScheduleJob(
      id: id,
      isWakeup: v['kind'] == 'wakeup',
      recurring: v['recurring'] == true,
      pattern: BackgroundTask.text(v['pattern'], 100),
      human: BackgroundTask.text(v['human'], 200),
      prompt: BackgroundTask.text(v['prompt'], 2000),
      created: ms(v['created']),
      next: ms(v['next']),
      state: ScheduleState.read(v['state']),
      reason: BackgroundTask.text(v['reason'], 200),
      runs: [
        if (v['runs'] is List)
          for (final r in (v['runs'] as List).take(100)) ?ScheduleRun.parse(r),
      ],
    );
  }
}

/// The whole picture, replaced each time the relay sends one.
class AgentSchedules {
  const AgentSchedules({
    this.jobs = const [],
    this.past = const [],
    this.unmatched = const [],
  });

  static const empty = AgentSchedules();

  /// Live jobs, soonest first as the relay sorts them.
  final List<ScheduleJob> jobs;

  /// Jobs that are over, oldest first.
  final List<ScheduleJob> past;

  /// Runs no job could be matched to.
  final List<ScheduleRun> unmatched;

  bool get isEmpty => jobs.isEmpty && past.isEmpty && unmatched.isEmpty;

  ScheduleJob? byId(String id) {
    for (final j in [...jobs, ...past]) {
      if (j.id == id) return j;
    }
    return null;
  }

  /// Parses the `schedules` event (or the host command's answer).
  static AgentSchedules parse(Map<String, dynamic> ev) {
    List<ScheduleJob> jobs(Object? l) => [
      if (l is List)
        for (final j in l.take(200)) ?ScheduleJob.parse(j),
    ];
    return AgentSchedules(
      jobs: jobs(ev['jobs']),
      past: jobs(ev['past']),
      unmatched: [
        if (ev['unmatched_runs'] is List)
          for (final r in (ev['unmatched_runs'] as List).take(100))
            ?ScheduleRun.parse(r),
      ],
    );
  }
}

/// The message that asks an agent to cancel job [id]: claude lets nobody else
/// (no control request does it), so it is a user message, which wakes a
/// sleeping agent and costs one turn.
String cancelScheduleMessage(String id) =>
    'Delete the schedule $id with CronDelete, and say nothing else.';

/// Plain text of a task output line from the host: no control characters,
/// at most 2000 long.
String followLine(String line) {
  final clean = stripControls(line);
  return clean.length > 2000 ? clean.substring(0, 2000) : clean;
}

/// Runs [command] and streams its output lines, each made plain text. The
/// command's channel is closed when the stream is cancelled, and the stream
/// ends when the command does. An error opening it ends the stream with it.
Stream<String> followCommand(
  Future<CommandChannel> Function(String command) open,
  String command,
) {
  CommandChannel? channel;
  StreamSubscription<String>? sub;
  late final StreamController<String> out;
  var closed = false;
  Future<void> stop() async {
    closed = true;
    channel?.close();
    await sub?.cancel();
  }

  out = StreamController<String>(
    onListen: () async {
      try {
        final c = await open(command);
        if (closed) {
          c.close();
          return;
        }
        channel = c;
        sub = utf8.decoder
            .bind(c.output)
            .transform(const LineSplitter())
            .listen(
              (l) => out.add(followLine(l)),
              onError: (_) => out.close(),
              onDone: out.close,
            );
      } catch (e, st) {
        out.addError(e, st);
        await out.close();
      }
    },
    onCancel: stop,
  );
  return out.stream;
}
