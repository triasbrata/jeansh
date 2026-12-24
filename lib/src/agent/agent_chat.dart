// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:math' show Random;

import 'package:flutter/foundation.dart';

import '../chat/claude_chat.dart';
import '../telemetry/app_log.dart';
import '../session/terminal_session.dart' show CommandChannel;
import 'agent_attach.dart';
import 'agent_background.dart';
import 'agent_jobs.dart';
import 'agent_peers.dart';
import 'agent_schedules.dart';
import 'agent_cli.dart';
import 'agent_login.dart';
import 'agent_permission_rules.dart';
import 'message_time.dart';

/// Where an Agent mode tab's attach stands.
enum AgentLink {
  /// Opening the attach, or waiting to open it again.
  connecting,

  /// Replay done, events arrive as they happen.
  live,

  /// The attach ended and will be opened again from the last seq.
  reconnecting,

  /// Not coming back by itself: the agent is not running on the host, or the
  /// tab closed.
  closed,
}

typedef AgentOpen = Future<CommandChannel> Function(String command);

/// A Claude session that still runs in the background elsewhere: claude will
/// not resume it here, so the tab shows its conversation, read only, and says
/// so, until it finishes or the person chooses what to do.
class BackgroundHold {
  const BackgroundHold({
    required this.session,
    this.id = '',
    this.busy = false,
  });
  final String session;

  /// What `claude stop` takes; empty for a session in a terminal.
  final String id;
  final bool busy;
}

/// What `claude agents`' transcript holds of a session, read when the relay no
/// longer has the beginning: the lines of the file, in order.
typedef AgentHistory = Future<List<String>> Function(String sessionId);

/// A picture's bytes by the name the host keeps it under.
typedef AgentPictures = Future<Uint8List> Function(String ref);

/// The last lines of a background task's output, by session and task id.
typedef AgentTaskTail = Future<String> Function(String session, String task);

/// The lines of a session's sub-agent listing (the shape [SubAgent.allIn]
/// reads), and of one sub-agent's transcript by its file name.
typedef AgentSubAgents = Future<List<String>> Function(String session);
typedef AgentSubAgentLines = Future<List<String>> Function(
  String session,
  String file,
);

class _Grant {
  _Grant(this.scope, this.at, this.rules);

  final AllowScope scope;
  final DateTime at;
  final List<PermissionRule> rules;
}

/// One agent tab's conversation: the events `jeansh-agent attach` prints,
/// made into the same entries Chat mode draws.
///
/// THE TWO INVARIANTS: a permission card gets exactly one answer line written,
/// from here, and only while it is [PermissionState.pending]; and it stops
/// being answerable the moment the relay says `answered` for its request,
/// whichever device that was.
class AgentChat extends ChangeNotifier {
  AgentChat({
    required this.open,
    required this.ws,
    required this.tab,
    required this.device,
    this.history,
    this.prompts,
    this.pictures,
    this.taskTail,
    this.subAgents,
    this.subAgentLines,
    this.sessionId,
    this.reconnectDelay = const Duration(seconds: 2),
    this.canReconnect,
    this.hold,
    this.holdPoll = const Duration(seconds: 5),
    int lastSeq = 0,
  }) : _lastSeq = lastSeq;

  /// Set when the session runs in the background elsewhere: no attach is
  /// opened, the transcript is read, and re-read as it grows.
  final BackgroundHold? hold;
  final Duration holdPoll;
  Timer? _holdTimer;
  int _heldLines = -1;

  /// The relay said claude would not resume the session as it runs in the
  /// background elsewhere: the tab is to become a held one.
  bool get bgRefused => _bgRefused;
  bool _bgRefused = false;

  final AgentOpen open;
  final String ws;
  final String tab;

  /// This device's name, the attach's `--label`: what other devices read in
  /// "answered on …".
  final String device;
  final AgentHistory? history;

  /// What reads a picture a message was too big to carry.
  final AgentPictures? pictures;

  /// Asks the host for the prompts of the agent's earlier sessions.
  final Future<List<String>> Function(String ws, String tab)? prompts;

  /// What was typed to this agent before its current session, oldest first;
  /// empty until the host said, and for a helper that cannot.
  List<String> get pastPrompts => _pastPrompts;
  List<String> _pastPrompts = const [];

  Future<void> _loadPastPrompts() async {
    final ask = prompts;
    if (ask == null) return;
    try {
      final list = await ask(ws, tab);
      if (_disposed) return;
      _pastPrompts = list;
      notifyListeners();
    } catch (e) {
      appLog.add('agent chat $tab: no earlier prompts (${e.runtimeType})');
    }
  }

  /// The pictures fetched, at most [_pictureCacheLimit] bytes of them, the
  /// oldest dropped; those on their way; those the host does not hand out,
  /// true where the helper is too old to; and those whose read did not go
  /// through, which may yet.
  static const _pictureCacheLimit = 48 * 1024 * 1024;
  final Map<String, Uint8List> _pictureCache = {};
  final Map<String, Future<void>> _pictureFetches = {};
  final Map<String, bool> _picturesGone = {};
  final Set<String> _picturesUnread = {};

  /// What there is of the picture [ref], asking the host for it on first
  /// use: its bytes, or gone (the host does not keep it), or unread (it was
  /// not got from there), or neither while it is on the way.
  ({Uint8List? bytes, bool gone, bool tooOld, bool unread}) pictureOf(
    String ref,
  ) {
    final bytes = _pictureCache[ref];
    final tooOld = _picturesGone[ref];
    final unread = _picturesUnread.contains(ref);
    final read = pictures;
    if (bytes == null && tooOld == null && !unread && read != null) {
      _pictureFetches[ref] ??= _fetchPicture(ref, read);
    }
    return (
      bytes: bytes,
      gone: bytes == null && (tooOld != null || read == null),
      tooOld: tooOld ?? false,
      unread: bytes == null && unread,
    );
  }

  /// Asks again for one that could not be had, and waits: its bytes, else
  /// null.
  Future<Uint8List?> retryPicture(String ref) async {
    final again =
        _picturesUnread.remove(ref) | (_picturesGone.remove(ref) != null);
    pictureOf(ref);
    if (again && !_disposed) notifyListeners();
    await _pictureFetches[ref];
    return _pictureCache[ref];
  }

  Future<void> _fetchPicture(String ref, AgentPictures read) async {
    // A connection with many channels open refuses one more for a moment.
    for (var i = 0; i < 3; i++) {
      if (i > 0) await Future<void>.delayed(reconnectDelay);
      if (_disposed) break;
      try {
        final bytes = await read(ref);
        _pictureCache[ref] = bytes;
        var held = _pictureCache.values.fold(0, (n, b) => n + b.length);
        while (held > _pictureCacheLimit && _pictureCache.length > 1) {
          held -= _pictureCache.remove(_pictureCache.keys.first)!.length;
        }
        break;
      } catch (e) {
        final tooOld =
            e is AgentCliException && e.code == AgentCliException.helperTooOld;
        // Only the host's own word says it is not kept.
        if (tooOld || '$e'.contains('no longer kept')) {
          _picturesGone[ref] = tooOld;
          break;
        }
        appLog.error(
          'agent chat $tab: picture not read: ${'$e'.split('\n').first}',
        );
        if (i == 2) _picturesUnread.add(ref);
      }
    }
    _pictureFetches.remove(ref);
    if (!_disposed) notifyListeners();
  }

  /// What reads, from the host, what the event stream does not carry: a
  /// background task's last output lines, and a sub-agent's transcript after
  /// a gap in the relay's log.
  final AgentTaskTail? taskTail;
  final AgentSubAgents? subAgents;
  final AgentSubAgentLines? subAgentLines;

  /// The Claude session, for [history].
  String? sessionId;
  final Duration reconnectDelay;

  /// False while the connection itself is down, so no attach is tried.
  final bool Function()? canReconnect;

  final List<ChatEntry> _entries = [];
  List<ChatEntry> get entries => List.unmodifiable(_entries);

  // While the log replays nothing is said: a view would draw, and scroll, for
  // every line of it. [_quietFrom] is how many entries were there before.
  bool _quiet = false;
  int _quietFrom = 0;

  /// The entries a view draws: while the log replays, those there before it.
  List<ChatEntry> get drawn =>
      _quiet ? List.unmodifiable(_entries.take(_quietFrom)) : entries;

  /// The first replay is under way, with nothing to show yet.
  bool get loading => _quiet && _quietFrom == 0;

  @override
  void notifyListeners() {
    if (!_quiet) super.notifyListeners();
  }

  AgentLink _link = AgentLink.connecting;
  AgentLink get link => _link;

  /// A turn is in progress.
  bool get working => _working;
  bool _working = false;

  /// When the turn in flight began, or null between turns.
  DateTime? get turnStarted => _turnStarted;
  DateTime? _turnStarted;

  /// Tokens of the turn in flight: what was newly sent (not read back from the
  /// cache) and what was received.
  int get turnTokensIn => _turnTokens.values.fold(0, (sum, n) => sum + n.$1);
  int get turnTokensOut => _turnTokens.values.fold(0, (sum, n) => sum + n.$2);

  /// By message id: each block of a message repeats the message's usage.
  final Map<String, (int, int)> _turnTokens = {};

  /// Keeps the turn's start and tokens while one runs. An event of the replay
  /// began the turn when it was logged, not now.
  void _trackTurn(Object? stamp) {
    if (!_working) {
      _turnStarted = null;
      _turnTokens.clear();
    } else {
      _turnStarted ??= (_replaying ? parseStamp(stamp) : null) ?? messageNow();
    }
  }

  /// A Stop this device asked for, until the relay says how it went.
  String? _stopAsk;
  bool get stopping => _stopAsk != null;

  /// How many Stops the relay refused because it is from before Stop: the tab
  /// offers to reload the agent.
  int get stopUnsupported => _stopUnsupported;
  int _stopUnsupported = 0;

  /// The sub-agents working in the background, which a Stop ends with the turn
  /// (background shells, jobs, schedules and wakeups go on).
  List<BackgroundTask> get runningHelpers => [
    for (final t in _bg.running)
      if (t.isSubAgent && !t.foreground) t,
  ];

  /// Stops the turn that is running, as Esc does in Claude Code's terminal.
  /// False when there is no turn or no live attach.
  bool interrupt() {
    if (!_working) return false;
    final id = 'jeansh-$device-interrupt-${++_changeCount}';
    final sent = _write({
      'type': 'control_request',
      'request_id': id,
      'request': {'subtype': 'interrupt'},
    });
    if (!sent) return false;
    _stopAsk = id;
    notifyListeners();
    return true;
  }

  /// `sleeping` or `waking` while the relay says so, else null.
  String? get sleep => _sleep;
  String? _sleep;

  /// The relay's last words about a state of the agent, for the tab chip.
  String? error;

  int _lastSeq;
  int get lastSeq => _lastSeq;

  /// Claude says it is not signed in on the host: the tab draws a card in
  /// place of the raw line, until a restart or an answer that is not that
  /// error.
  bool get notSignedIn => _notSignedIn;
  bool _notSignedIn = false;

  /// Which claude the relay started, and its version, from the last `started`:
  /// for the agent's details and the sign-in card. Names, never values.
  String? get claudePath => _claudePath;
  String? get claudeVersion => _claudeVersion;
  String? get claudeDiag => _claudeDiag;
  String? _claudePath, _claudeVersion, _claudeDiag;

  /// Says not to start [item] again after a reload, or none of them. The
  /// first word from any device counts.
  bool cancelRestore([String? item]) =>
      _write({'type': 'jeansh_restore_cancel', 'item': ?item});

  /// Starts Claude again on the host with --resume, with the mode it had.
  bool restart() => _write({'type': 'jeansh_restart'});

  bool _disposed = false;
  CommandChannel? _channel;
  StreamSubscription<String>? _lines;
  Timer? _retry;

  final Map<String, ChatToolRun> _tools = {};

  // ---- who this agent talks with ---------------------------------------------

  List<AgentPeer> _peers = const [];

  /// The sessions that messaged this agent or that it messaged, newest first,
  /// as its relay last said them (an event, and a banner to a device that
  /// attaches late).
  List<AgentPeer> get peers => _peers;

  // ---- scheduled jobs ---------------------------------------------------------

  AgentSchedules _schedules = AgentSchedules.empty;

  /// The agent's scheduled jobs, their runs and their history, as its relay
  /// last said them (an event, and a banner to a device that attaches late).
  AgentSchedules get schedules => _schedules;

  final Set<String> _cancelling = {};

  /// Whether a cancel of job [id] was asked for and has not been seen yet.
  bool isCancelling(String id) => _cancelling.contains(id);

  /// Asks the agent to cancel a scheduled job. Only claude can (CronDelete,
  /// no control request does it), so this is a message: it wakes a sleeping
  /// agent and uses one turn. The job shows as cancelling until the relay
  /// reports it gone. False when it cannot be sent, or the job is not live.
  bool cancelSchedule(String id) {
    final j = _schedules.byId(id);
    if (j == null || !j.active || _cancelling.contains(id)) return false;
    if (!send(cancelScheduleMessage(id))) return false;
    _cancelling.add(id);
    notifyListeners();
    return true;
  }

  /// The first thing said at or after the relay event [seq]: the turn a run
  /// of a scheduled job began, which a conversation jumps to. Null when the
  /// events are not on show (older than this device has read).
  ChatEntry? turnOfSeq(int seq) {
    for (final e in _entries) {
      final id = _ids[e];
      if (id == null || !id.startsWith('s:')) continue;
      final at = int.tryParse(id.split(':')[1]);
      if (at != null && at >= seq) return e;
    }
    return null;
  }

  // ---- background work ------------------------------------------------------

  final BackgroundTasks _bg = BackgroundTasks();
  final Map<String, SubAgentRun> _subRuns = {};

  /// The task each "finished" row of the conversation stands for, and the
  /// tasks that already have one.
  final Map<ChatEntry, BackgroundTask> _noteTasks = {};
  final Set<String> _noticed = {};
  final Map<String, String> _stopAsks = {};

  /// Every background task this conversation started, oldest first: shells,
  /// monitors and sub-agents, running or ended.
  List<BackgroundTask> get backgroundTasks => _bg.all;

  /// The call [id] made, once it is in the conversation.
  ChatToolRun? toolRun(String id) => _tools[id];

  /// The host's jeansh jobs this attach has been told of, ended ones too:
  /// the relay says how each ended once, then drops it.
  List<AgentJob> get jobs => List.unmodifiable(_jobs.values);
  final Map<String, AgentJob> _jobs = {};

  void _jobsSaid(Object? rows) {
    final said = AgentJob.parse(rows);
    final named = {
      if (rows is List)
        for (final row in rows)
          if (row is Map) row['id'],
    };
    // One the host no longer names, and never said the end of, is gone.
    for (final j in _jobs.values.toList()) {
      if (j.running && !named.contains(j.id)) {
        _jobs[j.id] = AgentJob(
          id: j.id,
          state: AgentJobState.lost,
          command: j.command,
          log: j.log,
          started: j.started,
        );
      }
    }
    for (final j in said) {
      _jobs[j.id] = j;
    }
  }

  List<BackgroundTask> get runningBackground => _bg.running;

  /// How many of its own tasks run: what "Idle · N running" counts.
  int get backgroundRunning => _bg.runningCount;

  /// How many sub-agents run, however deep: the sidebar's count.
  int get subAgentsRunning => _bg.runningSubAgents;

  /// "Working", "Idle · 2 running" or "Idle": an agent whose turn is over
  /// but whose tasks go on is neither done nor stuck.
  String get activityLabel {
    final n = _bg.runningCount;
    if (_working) return n > 0 ? 'Working · $n running' : 'Working';
    return n > 0 ? 'Idle · $n running' : 'Idle';
  }

  /// The task a "finished" row of the conversation stands for.
  BackgroundTask? taskOfNote(ChatEntry entry) => _noteTasks[entry];

  /// The sub-agent started by the Agent or Task call [toolUseId], with its own
  /// conversation, or null for any other call.
  SubAgentRun? subAgentRun(String toolUseId) => _subRuns[toolUseId];

  /// The sub-agents the call [toolUseId] started, in order: the nested ones
  /// of a sub-agent. Null asks for the conversation's own.
  List<SubAgentRun> subAgentsOf(String? toolUseId) => [
    for (final r in _subRuns.values)
      if (r.parentToolUseId == toolUseId && (r.call != null || r.task != null))
        r,
  ];

  SubAgentRun _subRun(String toolUseId) => _subRuns.putIfAbsent(
    toolUseId,
    () => SubAgentRun(
      toolUseId,
      taskOf: () => _bg.byToolUse(toolUseId),
      onAgentCall: (call) => _registerCall(call, parent: toolUseId),
    ),
  );

  void _registerCall(ChatToolRun call, {String? parent}) {
    final run = _subRun(call.id)
      ..call = call
      ..parentToolUseId = parent;
    if (parent != null) {
      final up = _subRun(parent);
      if (!up.children.contains(call.id)) up.children.add(run.toolUseId);
    }
  }

  /// A background task's output as it is written: the last [lines] lines,
  /// then each new one, ending when the task does (the helper asks this
  /// agent's relay). Cancel the subscription to stop reading. Null when the
  /// session or the task id is not one the helper takes.
  Stream<String>? followTask(String taskId, {int lines = 20}) {
    final session = sessionId;
    if (session == null ||
        !RegExp(r'^[0-9A-Za-z_-]{1,64}$').hasMatch(taskId) ||
        !RegExp(r'^[0-9A-Za-z-]{8,64}$').hasMatch(session)) {
      return null;
    }
    return followCommand(
      open,
      AgentCommands.taskFollow(ws, tab, session, taskId, lines: lines),
    );
  }

  /// Reads the last lines of a task's output from the host into
  /// [BackgroundTask.tail]: for a Background panel that is open, now and then.
  /// False when it cannot be read (no helper, no session, no such task).
  Future<bool> refreshTaskOutput(String taskId) async {
    final session = sessionId;
    final read = taskTail;
    final task = _bg.byId(taskId);
    if (read == null ||
        session == null ||
        task == null ||
        !RegExp(r'^[0-9A-Za-z_-]{1,64}$').hasMatch(taskId)) {
      return false;
    }
    final String out;
    try {
      out = await read(session, taskId);
    } catch (_) {
      return false;
    }
    if (_disposed) return false;
    task.tail = [for (final l in const LineSplitter().convert(out)) _clean(l)];
    task.tailAt = DateTime.now();
    notifyListeners();
    return true;
  }

  final Set<String> _loadingSubs = {};

  /// Reads a sub-agent's own transcript from the host and makes it the run's
  /// conversation, for what the relay's log no longer holds (after a gap, or
  /// on a device that came late): the files are found by the Agent call's id,
  /// as Chat mode finds them. Never replaces more with less: what the live
  /// events already gave stays when it is the longer. True when the
  /// transcript was taken.
  Future<bool> loadSubAgentHistory(String toolUseId) async {
    final session = sessionId;
    final list = subAgents;
    final lines = subAgentLines;
    if (list == null ||
        lines == null ||
        session == null ||
        !SubAgent.shape.hasMatch(toolUseId) ||
        !_loadingSubs.add(toolUseId)) {
      return false;
    }
    try {
      final found = SubAgent.allIn((await list(session)).join('\n'))
          .where((a) => a.toolUseId == toolUseId)
          .firstOrNull;
      if (found == null) return false;
      final read = await lines(session, found.file);
      if (_disposed) return false;
      final fresh = SubAgentRun(
        toolUseId,
        onAgentCall: (call) => _registerCall(call, parent: toolUseId),
      );
      for (final line in read) {
        final t = line.trim();
        if (!t.startsWith('{')) continue;
        try {
          final v = jsonDecode(t);
          if (v is Map<String, dynamic> &&
              (v['type'] == 'user' || v['type'] == 'assistant')) {
            fresh.apply(v);
          }
        } on FormatException {
          // A piece of a line.
        }
      }
      final run = _subRun(toolUseId);
      if (fresh.entries.length < run.entries.length) return false;
      run.entries
        ..clear()
        ..addAll(fresh.entries);
      run.tools
        ..clear()
        ..addAll(fresh.tools);
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    } finally {
      _loadingSubs.remove(toolUseId);
    }
  }

  /// Stops a running background task through the control channel Claude Code
  /// answers (`stop_task`). A task that has ended, or none by that id, is
  /// left alone: false, and nothing is sent. Claude says when it is stopped
  /// (the task's `stopped` status and its notification), on every device.
  bool stopBackground(String taskId) {
    final t = _bg.byId(taskId);
    if (t == null || !t.running) return false;
    final id = 'jeansh-$device-stop-${++_changeCount}';
    _stopAsks[id] = taskId;
    final sent = _write({
      'type': 'control_request',
      'request_id': id,
      'request': {'subtype': 'stop_task', 'task_id': taskId},
    });
    if (!sent) {
      _stopAsks.remove(id);
      return false;
    }
    t.stopping = true;
    notifyListeners();
    return true;
  }

  final Map<String, ChatPermissionRequest> _permissions = {};
  final Map<String, ChatAsk> _asks = {};

  /// The database questions shown, by the log's `db-<id>`.
  final Map<String, ChatDbRequest> _dbAsks = {};
  final Map<ChatAsk, String> _askHints = {};

  static final _random = Random.secure();

  static String _newUuid() {
    final b = List.generate(16, (_) => _random.nextInt(256));
    b[6] = b[6] & 0x0f | 0x40;
    b[8] = b[8] & 0x3f | 0x80;
    final h = [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-'
        '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  /// Messages sent while a turn ran, by uuid: those that may have to wait.
  final Set<String> _midTurn = {};
  final Map<String, List<ChatEntry>> _queued = {};

  /// Messages Claude holds until it can read them: not in [entries] until it
  /// does, and then at their end, where they were taken up.
  List<ChatEntry> get queued => [for (final held in _queued.values) ...held];

  /// Claude says what became of the message [ev] names
  /// (`command_lifecycle`): `queued`, then `started`.
  void _lifecycle(Map<String, dynamic> ev) {
    final id = ev['command_uuid'];
    if (id is! String) return;
    if (ev['state'] == 'queued') {
      if (!_midTurn.contains(id)) return;
      final held = [
        for (final e in _entries)
          if (_uuids[e] == id) e,
      ];
      if (held.isEmpty) return;
      _entries.removeWhere((e) => _uuids[e] == id);
      for (final e in held) {
        if (e is ChatSaid) e.delivery = Delivery.queued;
      }
      _queued[id] = held;
    } else {
      _midTurn.remove(id);
      _release(id);
    }
  }

  void _release(String id, {String? lost}) {
    for (final e in _queued.remove(id) ?? const <ChatEntry>[]) {
      if (e is ChatSaid) {
        e.delivery = lost == null ? null : Delivery.failed;
        e.why = lost;
      }
      _entries.add(e);
    }
  }

  /// The transcript uuid of the message an entry was made from, where the
  /// event or line carried one.
  final Map<ChatEntry, String> _uuids = {};

  /// The entry made from the message [uuid], if it is on show.
  /// A name for each entry that stays the same when the conversation is read
  /// again: its transcript uuid where it has one, else the relay's sequence
  /// number of the event that made it and its place among that event's.
  final Map<ChatEntry, String> _ids = {};

  String? idOf(ChatEntry e) {
    final u = _uuids[e];
    return u != null ? 'u:$u' : _ids[e];
  }

  ChatEntry? entryOfId(String id) {
    for (final e in _entries) {
      if (idOf(e) == id) return e;
    }
    return null;
  }

  /// The transcript line [entry] came from, when it is known.
  String? uuidOf(ChatEntry entry) => _uuids[entry];

  ChatEntry? entryOfUuid(String uuid) {
    for (final e in _entries) {
      if (_uuids[e] == uuid) return e;
    }
    return null;
  }

  /// Makes the message [uuid] available to scroll to: where it is not on
  /// show (the relay's log began after it) the conversation is read again from
  /// the Claude transcript, keeping what still waits for an answer. False
  /// when no history can be read or the message is not in it.
  Future<bool> reveal(String uuid) async {
    if (entryOfUuid(uuid) != null) return true;
    final read = history;
    final sid = sessionId;
    if (read == null || sid == null) return false;
    final List<String> lines;
    try {
      lines = await read(sid);
    } catch (_) {
      return false;
    }
    if (_disposed) return false;
    final parsed = _parse(lines);
    if (!parsed.any((e) => _uuids[e] == uuid)) return false;
    final waiting = [
      for (final e in _entries)
        if ((e is ChatPermissionRequest && e.pending) ||
            (e is ChatQuestion && e.ask.open))
          e,
    ];
    _entries
      ..clear()
      ..addAll(parsed)
      ..add(ChatNotice('Earlier output is read from the Claude transcript.'))
      ..addAll(waiting);
    _tools
      ..clear()
      ..addEntries([
        for (final e in parsed.whereType<ChatToolRun>()) MapEntry(e.id, e),
      ]);
    notifyListeners();
    return true;
  }

  /// The hint for an ask this tab cannot answer any more, or null.
  String? askHint(ChatAsk ask) => _askHints[ask];

  /// The notices of exits, until a later start in the same replay.
  final Set<ChatEntry> _exits = {};

  // History after a gap: see [_onGap].
  bool _gapped = false;
  // The gap is at the start of a view that had nothing yet (a new tab, or an
  // agent just reloaded), not one in a conversation already on show.
  bool _gapAtStart = true;
  // How many entries were there when the replay ended.
  int _liveMark = 0;
  bool _replaying = true;

  /// The log's replay is over: what arrives now is as it happens.
  bool get caughtUp => !_replaying;
  bool _historyDone = true;

  /// Opens the attach, from just after the last seq seen.
  Future<void> connect() async {
    if (hold != null) {
      await _loadHeld();
      _holdTimer ??= Timer.periodic(holdPoll, (_) => unawaited(_loadHeld()));
      return;
    }
    if (_disposed || _channel != null) return;
    _retry?.cancel();
    _link = AgentLink.connecting;
    _replaying = true;
    notifyListeners();
    final generation = _generation;
    try {
      final channel = await open(
        AgentCommands.attach(
          ws,
          tab,
          from: _lastSeq == 0 ? 0 : _lastSeq + 1,
          label: device,
        ),
      );
      if (_disposed || generation != _generation) {
        channel.close();
        return;
      }
      _channel = channel;
      appLog.add(
        'agent chat $tab: attached from ${_lastSeq == 0 ? 0 : _lastSeq + 1}',
      );
      _lines = utf8.decoder
          .bind(channel.output)
          .transform(const LineSplitter())
          .listen(handleLine, onDone: _onDone, onError: (_) => _onDone());
    } catch (e) {
      if (generation != _generation) return;
      _channel = null;
      _scheduleRetry();
    }
  }

  /// The held session's conversation, read from its transcript, again when it
  /// has grown (the session goes on writing it elsewhere).
  Future<void> _loadHeld() async {
    final read = history;
    final sid = sessionId;
    _link = AgentLink.closed;
    if (read == null || sid == null) {
      notifyListeners();
      return;
    }
    final List<String> lines;
    try {
      lines = await read(sid);
    } catch (_) {
      return;
    }
    if (_disposed || lines.length == _heldLines) return;
    _heldLines = lines.length;
    _entries
      ..clear()
      ..addAll(_parse(lines));
    _tools
      ..clear()
      ..addEntries([
        for (final e in _entries.whereType<ChatToolRun>()) MapEntry(e.id, e),
      ]);
    notifyListeners();
  }

  void _onDone() {
    appLog.add('agent chat $tab: attach ended');
    _channel = null;
    unawaited(_lines?.cancel());
    _lines = null;
    if (_disposed) return;
    if (_quiet) {
      _quiet = false;
      notifyListeners();
    }
    if (_link != AgentLink.closed) _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_disposed) return;
    _link = AgentLink.reconnecting;
    notifyListeners();
    _retry?.cancel();
    _retry = Timer(reconnectDelay, () {
      if (canReconnect?.call() == false) return _scheduleRetry();
      unawaited(connect());
    });
  }

  /// Stops following while the agent is stopped and started again: what is
  /// on show stays, and [reopen] goes on from the last event seen.
  void pause() {
    _generation++;
    _retry?.cancel();
    unawaited(_lines?.cancel());
    _lines = null;
    _channel?.close();
    _channel = null;
    _link = AgentLink.reconnecting;
    _quiet = false;
    notifyListeners();
  }

  // Counts the pauses: an attach opened before one is dropped.
  int _generation = 0;

  /// Starts over after the user restarted a stopped agent.
  Future<void> reopen() async {
    pause();
    _link = AgentLink.connecting;
    error = null;
    await connect();
  }

  @override
  void dispose() {
    _disposed = true;
    _holdTimer?.cancel();
    _retry?.cancel();
    unawaited(_lines?.cancel());
    _channel?.close();
    _channel = null;
    super.dispose();
  }

  // ---- input ----------------------------------------------------------------

  bool _write(Map<String, Object?> line) {
    // A message's name: Claude says by it when it takes one up.
    if (line['type'] == 'user') line = {...line, 'uuid': _newUuid()};
    final channel = _channel;
    if (channel == null || _link != AgentLink.live) {
      appLog.add('agent chat $tab: write refused, link ${_link.name}');
      return false;
    }
    appLog.add('agent chat $tab: wrote ${line['type']}');
    channel.write(Uint8List.fromList(utf8.encode('${jsonEncode(line)}\n')));
    return true;
  }

  /// Sends [text] as the user's message. It shows once the relay echoes it,
  /// on every device alike. False when there is no live attach.
  /// The model alias and the effort a device last changed, as the relay
  /// announced them (`settings_changed`), for every device. The mode is
  /// [permission]; Claude's own `system`/`status` carries it too.
  /// Set while a restart for a new mode waits for tasks to finish: "applies
  /// after 2 tasks finish".
  String? get restartWaiting => _restartWaiting;
  String? _restartWaiting;

  static String _modeWord(Object? mode) => switch (mode) {
    'bypassPermissions' => 'Bypass',
    'acceptEdits' => 'Accept edits',
    'plan' => 'Plan',
    'auto' => 'Auto',
    'default' => 'Manual',
    _ => 'the new mode',
  };

  String? get modelAlias => _modelAlias;
  String? _modelAlias;
  String? get effort => _effort;
  String? _effort;

  /// Changes a device asked for, by request id: said when Claude refuses.
  final _changeAsks = <String, String>{};
  int _changeCount = 0;

  /// Whether the mode, model and effort can be changed now: the attach is up.
  bool get canChange => _link == AgentLink.live;

  bool _change(String what, Map<String, Object?> request) {
    final id = 'jeansh-$device-${++_changeCount}';
    _changeAsks[id] = what;
    final sent = _write({
      'type': 'control_request',
      'request_id': id,
      'request': request,
    });
    if (!sent) _changeAsks.remove(id);
    return sent;
  }

  /// Switches Claude's mode for every device: live through
  /// `set_permission_mode`, or, for Bypass, which Claude only takes in a
  /// process started with it, through the relay's own restart with --resume.
  bool setPermission(ChatPermission mode) {
    if (mode == ChatPermission.bypass) {
      return _write({
        'type': 'jeansh_restart',
        'permission_mode': ChatPermission.bypass.flag,
      });
    }
    return _change('mode', {
      'subtype': 'set_permission_mode',
      'mode': mode.flag,
    });
  }

  bool setModel(String alias) {
    final known = ChatModel.known(alias);
    if (known == null) return false;
    return _change('model', {'subtype': 'set_model', 'model': known});
  }

  /// [ChatEffort.defaultLabel] takes a pick back: Claude's own again.
  bool setEffort(String level) {
    final known = ChatEffort.known(level);
    if (known == null && level != ChatEffort.defaultLabel) return false;
    return _change('effort', {
      'subtype': 'apply_flag_settings',
      'settings': {'effortLevel': known},
    });
  }

  bool send(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return false;
    // A plain string: Claude Code takes it as the text of the message, and so
    // does every stand-in.
    return _write({
      'type': 'user',
      'message': {'role': 'user', 'content': clean},
    });
  }

  /// Sends [text] with [images] as one message: each picture an image block
  /// ahead of the text block, as Claude Code takes them. A message may be only
  /// pictures. False when there is nothing to send or no live attach.
  bool sendWith(String text, List<AttachedImage> images) {
    if (images.isEmpty) return send(text);
    return _write(userMessage(text.trim(), images));
  }

  bool _respond(String requestId, Map<String, Object?> response) => _write({
    'type': 'control_response',
    'response': {
      'subtype': 'success',
      'request_id': requestId,
      'response': response,
    },
  });

  /// The rules an Allow with [AllowScope.session] or [AllowScope.project]
  /// would add for [request]: Claude's own suggestions when it made any, else
  /// the narrowest rule for the call. What the card shows before it is added.
  List<PermissionRule> rulesForRequest(ChatPermissionRequest request) =>
      rulesOf(request.suggestions, narrowestRule(request.tool, request.input));

  /// Allow: this call, with its own input. With a [scope] other than
  /// [AllowScope.once] the answer also carries `updatedPermissions`, which has
  /// Claude add the allow rules for this agent or for the project.
  bool allow(
    ChatPermissionRequest request, {
    AllowScope scope = AllowScope.once,
    List<PermissionRule>? rules,
  }) {
    if (!request.pending) return false;
    final updates = updatesFor(rules ?? rulesForRequest(request), scope);
    final sent = _respond(request.requestId, {
      'behavior': 'allow',
      'updatedInput': request.input,
      'updatedPermissions': ?updates,
    });
    if (!sent) return false;
    request.state = PermissionState.allowed;
    request.scopeNote = scope == AllowScope.once ? null : scope.label;
    notifyListeners();
    return true;
  }

  // ---- allow and retry -------------------------------------------------------

  /// Allows given to a refused call, each waiting for the call to be asked
  /// about again, by [callKey]: the retry's request is answered when it comes,
  /// once, and the entry goes with it.
  final Map<String, _Grant> _grants = {};
  static const _grantLife = Duration(minutes: 10);

  /// The card that asked for [run]'s call in this tab, whose suggestions
  /// Claude made, if it still is in memory.
  ChatPermissionRequest? _cardOf(ChatToolRun run) {
    for (final p in _permissions.values) {
      if (p.toolUseId == run.id) return p;
    }
    return null;
  }

  /// The rules "This agent" and "Always in this project" would add for a
  /// refused call, shown before they are.
  List<PermissionRule> rulesForRun(ChatToolRun run) => rulesOf(
    _cardOf(run)?.suggestions ?? const [],
    narrowestRule(run.name, run.input),
  );

  /// "Allow and retry": tells the agent the user now allows [run]'s call and
  /// to try it again, and answers that retry's permission request with Allow
  /// when it arrives, with the rule added for [scope]. False when the call
  /// was not refused or there is no live attach.
  bool retryDenied(ChatToolRun run, AllowScope scope) {
    if (!run.denied) return false;
    final key = callKey(run.name, run.input);
    final before = _grants[key];
    _grants[key] = _Grant(scope, DateTime.now(), rulesForRun(run));
    final what = _shown(run);
    final tail = switch (scope) {
      AllowScope.once => 'once',
      AllowScope.session => 'for this agent',
      AllowScope.project => 'always in this project',
    };
    if (!send('The user now allows `$what` $tail — please retry it.')) {
      if (before == null) {
        _grants.remove(key);
      } else {
        _grants[key] = before;
      }
      return false;
    }
    appLog.add('agent chat $tab: allow and retry, ${scope.name}');
    return true;
  }

  /// `Bash(go test)` for a call: the tool and the one line it is about.
  String _shown(ChatToolRun run) {
    var summary = run.summary.replaceAll('`', "'");
    if (summary.length > 200) summary = '${summary.substring(0, 200)}…';
    return summary.isEmpty ? run.name : '${run.name}($summary)';
  }

  /// Deny: exactly once, with a message Claude reads.
  bool deny(ChatPermissionRequest request, {String? message}) {
    if (!request.pending) return false;
    final callId = request.toolUseId;
    final sent = _respond(request.requestId, {
      'behavior': 'deny',
      'message': message ?? 'The user denied this.',
    });
    if (!sent) return false;
    request.state = PermissionState.denied;
    if (callId != null) _deniedCalls.add(callId);
    notifyListeners();
    return true;
  }

  /// Calls this device denied on their cards: their failed result is a
  /// refusal whatever words Claude gives it.
  final Set<String> _deniedCalls = {};

  /// Answers an AskUserQuestion with [answers] by question text. False when it
  /// cannot be answered now.
  bool answerAsk(ChatAsk ask, Map<String, String> answers) {
    final id = ask.requestId;
    if (id == null || !ask.answerable) return false;
    final texts = {for (final q in ask.questions) q.question};
    if (answers.length != texts.length || !texts.containsAll(answers.keys)) {
      return false;
    }
    final sent = _respond(id, {
      'behavior': 'allow',
      'updatedInput': {...ask.input, 'answers': answers},
    });
    if (!sent) return false;
    ask
      ..requestId = null
      ..answers = Map.of(answers);
    notifyListeners();
    return true;
  }

  bool declineAsk(ChatAsk ask) {
    final id = ask.requestId;
    if (id == null || !ask.answerable) return false;
    final sent = _respond(id, {
      'behavior': 'deny',
      'message': 'The user dismissed the question.',
    });
    if (!sent) return false;
    ask
      ..requestId = null
      ..declined = true;
    notifyListeners();
    return true;
  }

  // ---- events ---------------------------------------------------------------

  /// One line of the attach's output.
  @visibleForTesting
  void handleLine(String line) {
    final text = line.trim();
    if (text.isEmpty || !text.startsWith('{')) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    if (!decoded.containsKey('ev')) {
      // `{"error":...}` from a failed attach.
      final err = decoded['error'];
      if (err is String) {
        _quiet = false;
        error = err;
        _link = AgentLink.closed;
        _entries.add(ChatNotice(err, failed: true));
        notifyListeners();
      }
      return;
    }
    final seq = decoded['seq'];
    if (seq is int && seq > _lastSeq) _lastSeq = seq;
    _eventSeq = seq is int ? seq : 0;
    final ev = decoded['ev'];
    if (ev is! Map<String, dynamic>) return;
    final before = _entries.length;
    if (ev['relay'] is String) {
      _relay(ev['relay'] as String, ev);
    } else {
      _content(ev);
    }
    _stamp(before, parseStamp(decoded['ts']) ?? parseStamp(ev['ts']));
    _trackTurn(decoded['ts']);
    for (var i = before; i < _entries.length; i++) {
      _ids[_entries[i]] ??= 's:$_eventSeq:${i - before}';
    }
    notifyListeners();
  }

  int _eventSeq = 0;

  /// What was said by the event just read is said at [at].
  void _stamp(int from, DateTime? at) {
    if (at == null) return;
    for (var i = from; i < _entries.length; i++) {
      final e = _entries[i];
      if (e is ChatSaid) e.at ??= at;
    }
  }

  void _relay(String kind, Map<String, dynamic> ev) {
    // Only the kind: what a device said is never logged.
    appLog.add('agent chat $tab: relay $kind');
    switch (kind) {
      case 'attached':
        _link = AgentLink.live;
        _replaying = true;
        _quiet = true;
        _quietFrom = _entries.length;
        // A Stop asked over the old attach is not answered on this one.
        _stopAsk = null;
        unawaited(_loadPastPrompts());
      case 'gap':
        _onGap(ev);
      case 'live':
        _link = AgentLink.live;
        _replaying = false;
        _quiet = false;
        _liveMark = _entries.length;
        if (_gapped) _gapLive();
      case 'user':
        final sent = ev['message'];
        if (_working && sent is Map && sent['uuid'] is String) {
          _midTurn.add(sent['uuid'] as String);
        }
        _content(
          ev['message'] is Map<String, dynamic>
              ? {...(ev['message'] as Map<String, dynamic>), '_by': ev['by']}
              : {
                  'type': 'user',
                  'message': {'content': '(a long message)'},
                },
          fromRelay: true,
        );
        _working = true;
      case 'peers':
        _peers = AgentPeer.parseList(ev['peers']);
      case 'schedules':
        _schedules = AgentSchedules.parse(ev);
        // A job that is no longer live is no longer being cancelled.
        _cancelling.removeWhere((id) => _schedules.byId(id)?.active != true);
      case 'background':
        // What runs now, said to a device whose replay began after the task
        // did: it wins over whatever the replay made of it.
        _bg.replaceRunning(ev['tasks']);
      case 'jobs':
        _jobsSaid(ev['jobs']);
      case 'started':
        if (_replaying) {
          _entries.removeWhere(_exits.contains);
          _exits.clear();
        }
        // A new process: none of the old one's tasks run.
        _bg.endAll();
        // The log begins with a session that was resumed: it was made
        // elsewhere (imported), so what was said before is in the transcript
        // and not here.
        if (ev['resumed'] == true &&
            _eventSeq <= 1 &&
            !_gapped &&
            history != null &&
            sessionId != null) {
          _onGap(ev);
        }
        _notSignedIn = false;
        _claudePath = ev['claude_path'] as String?;
        _claudeVersion = ev['claude_version'] as String?;
        _claudeDiag = ev['diag'] as String?;
        // A new process: nothing it waited on is waited on any more.
        for (final p in _permissions.values) {
          if (p.pending) p.state = PermissionState.withdrawn;
        }
        for (final a in _asks.values) {
          if (a.open) {
            a.requestId = null;
            _askHints[a] = 'Claude restarted; ask again if it still matters.';
          }
        }
        _sleep = null;
        _working = false;
        _stopAsk = null;
      case 'interrupted':
        _working = false;
        _stopAsk = null;
        _entries.add(ChatNotice(_interrupted));
      case 'interrupt_failed':
        _stopAsk = null;
        _entries.add(
          ChatNotice('${ev['reason'] ?? 'Not stopped.'}', failed: true),
        );
      case 'interrupt_idle':
        _working = false;
        _stopAsk = null;
      case 'db_ask':
        final request = ev['request_id'];
        if (request is String &&
            request.startsWith('db-') &&
            !_dbAsks.containsKey(request)) {
          _entries.add(
            _dbAsks[request] = ChatDbRequest(request.substring(3), ev),
          );
        }
      case 'answered':
        _onAnswered(ev);
      case 'dropped_answer':
        _onDroppedAnswer(ev['request_id']);
      case 'sleeping':
        _sleep = 'sleeping';
        _working = false;
      case 'waking':
        _sleep = 'waking';
      case 'wake_failed':
        _sleep = null;
        _entries.add(
          ChatNotice(
            'The agent could not wake up: ${ev['error']}',
            failed: true,
          ),
        );
      case 'exited':
        for (final id in _queued.keys.toList()) {
          _release(id, lost: 'The agent stopped before it read this.');
        }
        _midTurn.clear();
        _working = false;
        _stopAsk = null;
        _sleep = null;
        _restartWaiting = null;
        _bg.endAll();
        for (final p in _permissions.values) {
          if (p.pending) p.state = PermissionState.withdrawn;
        }
        final exit = ChatNotice(_exitedText(ev), failed: ev['code'] != 0);
        _entries.add(exit);
        _exits.add(exit);
        if (ev['reason'] == 'running_in_background') _bgRefused = true;
      case 'rejected':
        // Only a relay from before Stop refuses one this way.
        if (_stopAsk != null && ev['request_id'] == _stopAsk) {
          _stopAsk = null;
          _stopUnsupported++;
          break;
        }
        _entries.add(
          ChatNotice('${ev['reason'] ?? 'Rejected.'}', failed: true),
        );
      case 'dropped':
        // Too slow a reader: the channel closes and reattaches by itself.
        break;
      case 'session_changed':
        final actual = ev['actual'];
        if (actual is String) sessionId = actual;
        unawaited(_loadPastPrompts());
      case 'settings_changed':
        _permission =
            ChatPermission.reported(ev['permission_mode']) ?? _permission;
        final model = ev['model'];
        if (model is String) _modelAlias = model;
        final level = ev['effort'];
        // Empty: the pick was taken back.
        if (level is String) _effort = level.isEmpty ? null : level;
      case 'restart_deferred':
        // A restart for a new mode waits for background tasks or scheduled
        // jobs to finish, and applies by itself.
        final n =
            (ev['tasks'] is int ? ev['tasks'] as int : 0) +
            (ev['scheduled'] is int ? ev['scheduled'] as int : 0);
        final text = 'applies after ${n == 1 ? '1 task' : '$n tasks'} finish';
        if (_restartWaiting != text) {
          _entries.add(
            ChatNotice(
              'The restart to ${_modeWord(ev['permission_mode'])} '
              '$text.',
            ),
          );
        }
        _restartWaiting = text;
      case 'restarted':
        _restartWaiting = null;
      case 'claude_reloaded':
        // Started again as the version now installed on the host.
        final version = BackgroundTask.text(ev['version'], 60);
        final number = version.split(' ').first;
        if (number.isEmpty) break;
        _claudeVersion = version;
        // The same version: a reload somebody asked for.
        final from = ev['from'];
        _entries.add(
          ChatNotice(
            from == ev['version'] || from == ''
                ? 'Reloaded'
                : 'Reloaded for Claude Code $number',
            reload: true,
          ),
        );
      case 'restore':
        _restore(ev);
    }
  }

  /// Why the agent went, in words: never a bare "exited".
  static String _exitedText(Map<String, dynamic> ev) {
    if (ev['reason'] == 'running_in_background') {
      return 'Claude would not resume this session here: it is running in '
          'the background elsewhere.';
    }
    final said = ev['stderr'];
    final code = ev['code'];
    if (said is String && said.trim().isNotEmpty) {
      return 'The agent has exited (code $code): ${said.trim()}';
    }
    final signal = ev['signal'];
    if (signal is String) return 'The agent has exited (signal $signal).';
    if (code == 0) return 'The agent has exited.';
    return 'The agent has exited with code $code and said nothing.';
  }

  void _onAnswered(Map<String, dynamic> ev) {
    final id = ev['request_id'];
    if (id is! String) return;
    final by = ev['by'] is String ? ev['by'] as String : null;
    final cancelled = ev['cancelled'] == true;
    _dbAsks[id]
      ?..answered = true
      ..cancelled = cancelled;
    final p = _permissions[id];
    if (p != null && p.pending) {
      p.state = cancelled
          ? PermissionState.withdrawn
          : PermissionState.answeredElsewhere;
      p.answeredBy = by;
    }
    for (final a in _asks.values) {
      if (a.requestId == id) {
        a.requestId = null;
        _askHints[a] = cancelled
            ? 'Claude no longer waits for this answer.'
            : 'Answered on ${by ?? 'another device'}.';
      }
    }
  }

  void _onDroppedAnswer(Object? id) {
    final p = _permissions[id];
    if (p != null && p.state != PermissionState.pending) {
      p.state = PermissionState.answeredElsewhere;
      p.answeredBy ??= 'another device';
    }
  }

  /// The relay's log no longer goes back as far as was asked: the transcript
  /// is read for what is older. What the log still replays is shown as it
  /// comes, so the view is never emptied for a read that fails or comes short.
  void _onGap(Map<String, dynamic> ev) {
    if (history == null || sessionId == null) {
      _entries.add(ChatNotice('Earlier output is no longer kept on the host.'));
      return;
    }
    final asked = ev['requested'];
    _gapAtStart = asked is! int || asked <= 1;
    _gapped = true;
    if (!_replaying) _liveMark = _entries.length;
    _historyDone = false;
    unawaited(_loadHistory());
  }

  List<ChatEntry>? _historyEntries;
  bool _historyFailed = false;

  Future<void> _loadHistory() async {
    List<String>? lines;
    // A connection busy just after a reload refuses a channel for a moment.
    for (var i = 0; i < 3 && lines == null; i++) {
      if (i > 0) await Future<void>.delayed(reconnectDelay);
      if (_disposed) return;
      try {
        lines = await history!(sessionId!);
      } catch (e) {
        // The cause, on one line; the log scrubs what names a host or a path.
        appLog.error(
          'agent chat $tab: history not read: '
          '${'$e'.split('\n').first}',
        );
      }
    }
    if (_disposed) return;
    _historyFailed = lines == null;
    // Nothing at all says nothing by itself: the log keeps that too.
    if (lines != null && lines.isEmpty) {
      appLog.add('agent chat $tab: history read empty');
    }
    _historyEntries = _parse(lines ?? const []);
    _historyDone = true;
    if (!_replaying) _gapLive();
    notifyListeners();
  }

  Future<void> _retryHistory() async {
    _entries.removeWhere((e) => e is ChatNotice && e.retry != null);
    // All that is on show is kept.
    _liveMark = 0;
    _gapAtStart = true;
    _gapped = true;
    _historyDone = false;
    notifyListeners();
    await _loadHistory();
  }

  /// What the same message is named by in the transcript and in the log.
  String? _keyOf(ChatEntry e) => switch (e) {
    ChatToolRun() => 't:${e.id}',
    ChatQuestion() => 't:${e.ask.toolUseId}',
    _ => _uuids[e] == null ? null : 'u:${_uuids[e]}',
  };

  /// The replay is over and the transcript is read: the older turns it has go
  /// above what the log replayed.
  void _gapLive() {
    if (!_historyDone) return;
    final base = _historyEntries ?? const <ChatEntry>[];
    _historyEntries = null;
    _gapped = false;
    final shown = List<ChatEntry>.of(_entries);
    if (base.isEmpty) {
      _entries.insert(
        0,
        _historyFailed
            ? ChatNotice(
                'Earlier turns could not be read from the Claude transcript.',
                failed: true,
                retry: _retryHistory,
              )
            : ChatNotice('Earlier output is no longer kept on the host.'),
      );
      return;
    }
    final at = <String, int>{};
    for (var i = 0; i < shown.length; i++) {
      final k = _keyOf(shown[i]);
      if (k != null) at.putIfAbsent(k, () => i);
    }
    // The first message both have.
    var b = 0;
    int? s;
    for (; b < base.length; b++) {
      s = at[_keyOf(base[b])];
      if (s != null) break;
    }
    // The log may reach back further than the transcript's tail does.
    if (s != null && s >= b && _gapAtStart) {
      _entries.insert(
        0,
        ChatNotice('Earlier output is no longer kept on the host.'),
      );
      return;
    }
    final keys = {for (final e in base) ?_keyOf(e)};
    final mark = math.min(_liveMark, shown.length);
    final next = <ChatEntry>[
      if (s == null)
        ...base
      else ...[
        ...(s > b ? shown.sublist(0, s) : base.sublist(0, b)),
      ],
      ChatNotice('Earlier output is read from the Claude transcript.'),
      if (s != null) ...base.sublist(b),
      for (final e in shown.sublist(mark))
        if (!keys.contains(_keyOf(e))) e,
    ];
    // What still waits for an answer is not lost with what it came among.
    final waiting = [
      for (final e in shown)
        if (((e is ChatPermissionRequest && e.pending) ||
                (e is ChatQuestion && e.ask.open)) &&
            !next.contains(e))
          e,
    ];
    _entries
      ..clear()
      ..addAll(next)
      ..addAll(waiting);
    final runs = _entries.whereType<ChatToolRun>().toList();
    _tools
      ..clear()
      ..addEntries([for (final e in runs) MapEntry(e.id, e)]);
    for (final run in runs) {
      if (run.isSubAgentCall) _registerCall(run);
    }
  }

  List<ChatEntry> _parse(List<String> lines) {
    final saved = List<ChatEntry>.of(_entries);
    final savedTools = Map.of(_tools);
    _entries.clear();
    _dbAsks.clear();
    _tools.clear();
    _noticed.clear();
    String? model;
    for (final line in lines) {
      final t = line.trim();
      if (!t.startsWith('{')) continue;
      try {
        final v = jsonDecode(t);
        if (v is Map<String, dynamic> &&
            v['isSidechain'] != true &&
            v['isMeta'] != true) {
          if (v['type'] == 'user' || v['type'] == 'assistant') {
            final before = _entries.length;
            _content(v, direct: true, transcript: true);
            _stamp(before, parseStamp(v['timestamp']));
          }
          final m = v['type'] == 'assistant' ? v['message'] : null;
          final used = m is Map ? m['model'] : null;
          if (used is String && used.isNotEmpty && !used.startsWith('<')) {
            model = used;
          }
        }
      } on FormatException {
        // A half line at the cut.
      }
    }
    // The model the session last answered with, until Claude says its own: a
    // tab opened on an old session shows it, not "Session".
    _modelId ??= model;
    final parsed = List<ChatEntry>.of(_entries);
    _entries
      ..clear()
      ..addAll(saved);
    _tools
      ..clear()
      ..addAll(savedTools);
    return parsed;
  }

  static String _clean(String s) =>
      s.replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f\x7f-\x9f]'), '');

  void _content(
    Map<String, dynamic> ev, {
    bool fromRelay = false,
    bool direct = false,
    bool transcript = false,
  }) {
    // Seen once, as it arrives, whatever the replay after a gap keeps: a
    // sub-agent's own events, which no transcript of the conversation holds,
    // and the state of the background tasks.
    if (!direct && !transcript && !fromRelay) {
      final parent = ev['parent_tool_use_id'];
      final type = ev['type'];
      if (parent is String &&
          parent.isNotEmpty &&
          (type == 'assistant' || type == 'user')) {
        _subRun(parent).apply(ev);
        return;
      }
      if (type == 'system') _bg.apply(ev);
    }
    final before = _entries.length;
    _dispatch(ev, fromRelay: fromRelay, transcript: transcript);
    final uuid = ev['uuid'];
    if (uuid is String && uuid.isNotEmpty) {
      for (var i = before; i < _entries.length; i++) {
        // An entry taken up from the queue keeps its own message's.
        _uuids.putIfAbsent(_entries[i], () => uuid);
      }
    }
  }

  /// What Claude's own events say of the session, for the composer's chips:
  /// only what they carry, so a figure Claude did not report stays null.
  ChatContext? get context => _context;
  ChatContext? _context;
  String? get modelId => _modelId;
  String? _modelId;
  ChatPermission? get permission => _permission;
  ChatPermission? _permission;

  /// The slash commands this session's own init event listed, for the box's
  /// menu: null until it has.
  List<SlashCommand>? get slashCommands => _slashCommands;
  List<SlashCommand>? _slashCommands;

  double? get costUsd => _costUsd;
  double? _costUsd;
  int? get tokensIn => _tokensIn;
  int? get tokensOut => _tokensOut;
  int? _tokensIn;
  int? _tokensOut;
  ChatQuota? get quota => _quota;
  ChatQuota? _quota;

  void _stats(Map<String, dynamic> ev) {
    switch (ev['type']) {
      case 'system' when ev['subtype'] == 'init' || ev['subtype'] == 'status':
        final model = ev['model'];
        if (model is String && model.isNotEmpty) _modelId = model;
        _permission =
            ChatPermission.reported(ev['permissionMode']) ?? _permission;
        if (ev['subtype'] == 'init') {
          _slashCommands = SlashCommand.fromInit(ev) ?? _slashCommands;
        }
      case 'assistant':
        final message = ev['message'];
        _context = ChatContext.from(message) ?? _context;
        final model = message is Map ? message['model'] : null;
        if (model is String && !model.startsWith('<')) _modelId = model;
        final id = message is Map ? message['id'] : null;
        final usage = message is Map ? message['usage'] : null;
        if (id is String && usage is Map) {
          int count(String key) {
            final value = usage[key];
            return value is int && value > 0 ? value : 0;
          }

          _turnTokens[id] = (
            count('input_tokens') + count('cache_creation_input_tokens'),
            count('output_tokens'),
          );
        }
      case 'rate_limit_event':
        _quota = ChatQuota.fromRateLimitEvent(ev, asOf: chatNow()) ?? _quota;
      case 'control_response':
        // Claude refusing a change a device asked for; a success is told by
        // the relay's settings_changed.
        final response = ev['response'];
        final stopped = response is Map
            ? _stopAsks.remove(response['request_id'])
            : null;
        if (stopped != null &&
            response is Map &&
            response['subtype'] != 'success') {
          // Claude has no such task running: a stop that came too late.
          // Said only when the task is, as far as is known, still running.
          final t = _bg.byId(stopped);
          if (t != null) t.stopping = false;
          if (t != null && t.running) {
            _entries.add(
              ChatNotice(
                'The task was not stopped: '
                '${_clean('${response['error'] ?? 'refused'}')}',
                failed: true,
              ),
            );
          }
        }
        final asked = response is Map
            ? _changeAsks.remove(response['request_id'])
            : null;
        if (asked != null &&
            response is Map &&
            response['subtype'] != 'success') {
          _entries.add(
            ChatNotice(
              'The $asked was not changed: ${_clean('${response['error'] ?? 'refused'}')}',
              failed: true,
            ),
          );
        }
      case 'result':
        final cost = ev['total_cost_usd'];
        if (cost is num && cost.isFinite && cost >= 0) {
          _costUsd = cost.toDouble();
        }
        final usage = ev['usage'];
        if (usage is Map) {
          int count(String key) {
            final value = usage[key];
            return value is int && value > 0 ? value : 0;
          }

          final input =
              count('input_tokens') +
              count('cache_creation_input_tokens') +
              count('cache_read_input_tokens');
          final output = count('output_tokens');
          if (input + output > 0) {
            _tokensIn = (_tokensIn ?? 0) + input;
            _tokensOut = (_tokensOut ?? 0) + output;
          }
        }
        final usages = ev['modelUsage'];
        final window = usages is Map
            ? usages.values
                  .whereType<Map>()
                  .map((u) => u['contextWindow'])
                  .whereType<int>()
                  .firstOrNull
            : null;
        final c = _context;
        if (window != null && window > 0 && c != null) {
          _context = ChatContext(
            tokens: c.tokens,
            model: c.model,
            reportedWindow: window,
          );
        }
    }
  }

  void _dispatch(
    Map<String, dynamic> ev, {
    required bool fromRelay,
    required bool transcript,
  }) {
    if (!transcript) _stats(ev);
    if (!transcript && eventIsNotLoggedIn(ev)) {
      _notSignedIn = true;
      _working = false;
      return;
    }
    if (!transcript && _notSignedIn) {
      final t = ev['type'];
      if (t == 'assistant' || (t == 'result' && ev['is_error'] != true)) {
        _notSignedIn = false;
      }
    }
    switch (ev['type']) {
      case 'command_lifecycle':
        _lifecycle(ev);
      case 'assistant':
        _assistant(ev);
      case 'user':
        _user(ev, fromRelay: fromRelay, transcript: transcript);
      case 'system':
        // Every turn opens with init, also one Claude starts by itself when a
        // background task ends.
        if (!transcript && ev['subtype'] == 'init') _working = true;
        if (ev['subtype'] == 'task_notification') {
          final id = ev['task_id'];
          if (id is String) _note(_bg.byId(id));
        }
      case 'result':
        _working = false;
        _stopAsk = null;
        // A turn another Claude session started by messaging this agent.
        final origin = ev['origin'];
        if (origin is Map && origin['kind'] == 'peer') {
          final from = origin['name'];
          _entries.add(
            ChatNotice(
              from is String && from.trim().isNotEmpty
                  ? 'Answered a message from ${from.trim()}, another Claude '
                        'session.'
                  : 'Answered a message from another Claude session.',
            ),
          );
        }
        if (ev['is_error'] == true && ev['subtype'] != 'success') {
          final r = ev['result'];
          if (r is String && r.isNotEmpty) {
            _entries.add(ChatNotice(_clean(r), failed: true));
          }
        }
      case 'control_request':
        _controlRequest(ev);
      case 'control_cancel_request':
        _controlCancel(ev['request_id']);
    }
  }

  void _assistant(Map<String, dynamic> ev) {
    final message = ev['message'];
    if (message is! Map<String, dynamic>) return;
    final content = message['content'];
    if (content is String) {
      if (content.trim().isNotEmpty) {
        _entries.add(ChatSaid(content, mine: false));
      }
      return;
    }
    if (content is! List) return;
    // Claude is speaking again: what was refused before this stays so.
    if (ev['parent_tool_use_id'] == null) _justRefused.clear();
    for (final block in content) {
      if (block is! Map<String, dynamic>) continue;
      switch (block['type']) {
        case 'text':
          final t = block['text'];
          if (t is String && t.trim().isNotEmpty) {
            _entries.add(ChatSaid(t, mine: false));
          }
        case 'tool_use':
          final id = block['id'];
          final name = block['name'];
          if (id is! String || name is! String) continue;
          final input = block['input'] is Map<String, dynamic>
              ? block['input'] as Map<String, dynamic>
              : <String, dynamic>{};
          if (name == 'AskUserQuestion') {
            final ask = ChatAsk.parse(id, input);
            if (ask != null && !_asks.containsKey(id)) {
              _asks[id] = ask;
              _entries.add(ChatQuestion(ask));
              continue;
            }
          }
          final run = ChatToolRun(id: id, name: name, input: input);
          _tools[id] = run;
          _entries.add(run);
          if (run.isSubAgentCall) _registerCall(run);
      }
    }
  }

  /// A small row for a background task that ended, once: Claude's own words
  /// about it, with the task behind it for a card to draw.
  void _note(BackgroundTask? task) {
    if (task == null || task.running || task.ownedBySubagent) return;
    if (!_noticed.add(task.taskId)) return;
    final said = task.summary;
    final what = task.description.isEmpty
        ? 'A background task'
        : task.description;
    final text = switch (task.status) {
      BgStatus.stopped => 'Stopped: $what',
      BgStatus.failed =>
        said != null && said.isNotEmpty ? _cut(said) : 'Failed: $what',
      _ => said != null && said.isNotEmpty ? _cut(said) : 'Finished: $what',
    };
    final entry = ChatNotice(text, failed: task.status == BgStatus.failed);
    _noteTasks[entry] = task;
    _entries.add(entry);
  }

  static String _cut(String s) {
    final one = s.replaceAll(RegExp(r'\s*\n\s*'), ' ');
    return one.length > 300 ? '${one.substring(0, 300)}…' : one;
  }

  /// A `<task-notification>` a transcript keeps as a user line: the row
  /// [_note] makes of the event, for the history a gap is read from.
  bool _transcriptNotice(String text) {
    final n = TaskNotificationText.parse(text);
    if (n == null) return false;
    final known = _bg.byId(n.taskId);
    final task = known != null && !known.running
        ? known
        : _bg.apply(n.asEvent());
    _note(task);
    return true;
  }

  void _restore(Map<String, dynamic> ev) {
    final id = ev['id'], items = ev['items'];
    if (id is! String || items is! List) return;
    var card = _entries.whereType<ChatRestore>().where((c) => c.id == id);
    final r = card.isEmpty ? ChatRestore(id) : card.first;
    if (card.isEmpty) _entries.add(r);
    final phase = ev['phase'];
    r.phase = phase is String ? phase : 'done';
    final left = ev['left_ms'];
    r.due = r.phase == 'counting' && left is num
        ? chatNow().add(Duration(milliseconds: left.toInt()))
        : null;
    r.items = [
      for (final i in items)
        if (i is Map)
          RestoreItem(
            id: BackgroundTask.text(i['id'], 20),
            kind: BackgroundTask.text(i['kind'], 20),
            label: BackgroundTask.text(i['label'], 220),
            state: BackgroundTask.text(i['state'], 20),
            reason: BackgroundTask.text(i['reason'], 140),
          ),
    ];
    final asked = ev['asked'];
    if (asked is String && !r.asked) {
      r.asked = true;
      _entries.add(ChatAsked(asked));
    }
    // Claude's turn for it is under way, and Stop can end it.
    if (!_replaying && r.phase == 'asking') _working = true;
  }

  void _user(
    Map<String, dynamic> ev, {
    required bool fromRelay,
    required bool transcript,
  }) {
    final message = ev['message'];
    if (message is! Map<String, dynamic>) return;
    final content = message['content'];
    if (content is String) {
      _notRefused(content);
      if (fromRelay || transcript) {
        if (transcript && _transcriptNotice(content)) return;
        if (transcript && _interruptedLine(content)) return;
        if (_localCommand(content)) return;
        if (content.startsWith(restoreAskPrefix)) {
          _entries.add(ChatAsked(content));
        } else if (content.trim().isNotEmpty) {
          _entries.add(ChatSaid(content, mine: true));
        }
      }
      return;
    }
    if (content is! List) return;
    // The pictures of a message the user wrote go with its text. A message
    // too big to hold their bytes names each instead, for [pictureOf].
    var pictures = <ChatPicture>[];
    for (final block in content) {
      if (block is! Map<String, dynamic> || block['type'] != 'image') continue;
      final source = block['source'];
      final data = source is Map ? source['data'] : null;
      final ref = source is Map ? source['ref'] : null;
      Uint8List? bytes;
      if (data is String && data.isNotEmpty) {
        try {
          bytes = base64Decode(data);
        } on FormatException {
          // Not to be had.
        }
      }
      pictures.add(
        ChatPicture(
          bytes: bytes,
          ref: ref is String ? ref : null,
          name: 'picture ${pictures.length + 1}',
          number: pictures.length + 1,
        ),
      );
    }
    final mine = fromRelay || transcript;
    for (final block in content) {
      if (block is! Map<String, dynamic>) continue;
      switch (block['type']) {
        case 'text':
          final t = block['text'];
          if (t is String) _notRefused(t);
          if (t is String && transcript && _transcriptNotice(t)) continue;
          if (t is String && transcript && _interruptedLine(t)) continue;
          if (t is String && mine && _localCommand(t)) continue;
          if (t is String && mine && t.startsWith(restoreAskPrefix)) {
            _entries.add(ChatAsked(t));
            continue;
          }
          if (t is String && t.trim().isNotEmpty && mine) {
            _entries.add(ChatSaid(t, mine: true, pictures: pictures));
            pictures = const [];
          }
        case 'tool_result':
          final id = block['tool_use_id'];
          if (id is! String) continue;
          final result = _resultText(block['content']);
          final run = _tools[id];
          if (run != null) {
            final outcome = ToolOutcome.read(
              result,
              isError: block['is_error'] == true,
            );
            run
              ..rawResult = result
              ..result = outcome.text
              ..skipped = outcome.skipped;
            run.failed = outcome.failed;
            run.denied =
                run.failed &&
                (_deniedCalls.contains(id) || looksDenied(result));
            if (run.denied && !_deniedCalls.contains(id)) {
              _justRefused.add(run);
            }
          }
          final ask = _asks[id];
          if (ask != null && ask.answers == null && !ask.declined) {
            final res = ev['tool_use_result'] ?? ev['toolUseResult'];
            if (res is Map && res['answers'] is Map) {
              ask.answers = {
                for (final e in (res['answers'] as Map).entries)
                  '${e.key}': '${e.value}',
              };
              ask.requestId = null;
            } else {
              ask.declined = true;
              ask.requestId = null;
            }
          }
      }
    }
    if (mine && pictures.isNotEmpty) {
      _entries.add(ChatSaid('', mine: true, pictures: pictures));
    }
  }

  static const _interrupted = 'Interrupted';
  static const _interruptMark = '[Request interrupted by user';

  /// Calls marked refused by their result's words alone since Claude last
  /// spoke: a stopped turn's results read like a refusal and are none.
  final List<ChatToolRun> _justRefused = [];

  /// Claude Code's line after a stopped turn's results: nothing there was
  /// refused, so nothing there is offered to "Allow and retry".
  void _notRefused(String text) {
    if (!text.startsWith(_interruptMark)) return;
    for (final run in _justRefused) {
      run.denied = false;
    }
    _justRefused.clear();
  }

  /// The line a transcript keeps where a turn was stopped: the note the
  /// relay's `interrupted` makes, not something the user said.
  bool _interruptedLine(String text) {
    if (!text.startsWith(_interruptMark)) return false;
    _entries.add(ChatNotice(_interrupted));
    return true;
  }

  /// What Claude Code records for a command run in its own terminal is not a
  /// message of the user's: the caveat it adds is hidden, the command is a
  /// line of its own, and what it printed goes under it. True for those.
  bool _localCommand(String text) {
    if (text.trimLeft().startsWith('<local-command-caveat>')) return true;
    if (CommandTags.output(text) case final output?) {
      final last = _entries.lastOrNull;
      // "(no content)" is a command printing nothing.
      final shown = output.trim() == '(no content)' ? '' : output;
      if (last is ChatCommand && last.output == null) {
        last.output = shown;
      } else if (shown.isNotEmpty) {
        _entries.add(ChatNotice(shown));
      }
      return true;
    }
    if (CommandTags.command(text) case final command?) {
      _entries.add(ChatCommand(command.name, args: command.args));
      return true;
    }
    return false;
  }

  static String _resultText(Object? content) => toolResultText(content);

  void _controlRequest(Map<String, dynamic> ev) {
    final id = ev['request_id'];
    final request = ev['request'];
    if (id is! String || request is! Map<String, dynamic>) return;
    if (request['subtype'] != 'can_use_tool') return;
    final tool = request['tool_name'];
    final callId = request['tool_use_id'] is String
        ? request['tool_use_id'] as String
        : null;
    final input = request['input'] is Map<String, dynamic>
        ? request['input'] as Map<String, dynamic>
        : <String, dynamic>{};
    if (tool == 'AskUserQuestion' && callId != null) {
      var ask = _asks[callId];
      if (ask == null) {
        ask = ChatAsk.parse(callId, input);
        if (ask != null) {
          _asks[callId] = ask;
          _entries.add(ChatQuestion(ask));
        }
      }
      if (ask != null && ask.open) {
        ask.requestId = id;
        _askHints.remove(ask);
        return;
      }
    }
    if (_permissions.containsKey(id)) return;
    final name = tool is String && tool.isNotEmpty ? _clean(tool) : 'a tool';
    final card = ChatPermissionRequest(
      requestId: id,
      tool: name.length > 64 ? name.substring(0, 64) : name,
      input: input,
      toolUseId: callId,
      suggestions: allowSuggestions(request['permission_suggestions']),
    );
    _permissions[id] = card;
    _entries.add(card);
    // The retry of a call the user allowed after it was refused: answered at
    // once, as they chose, and only the one time.
    _grants.removeWhere((_, g) => DateTime.now().difference(g.at) > _grantLife);
    final grant = _grants.remove(callKey(card.tool, card.input));
    if (grant != null) {
      allow(
        card,
        scope: grant.scope,
        rules: card.suggestions.isEmpty ? grant.rules : null,
      );
    }
  }

  void _controlCancel(Object? id) {
    final p = _permissions[id];
    if (p != null && p.pending) p.state = PermissionState.withdrawn;
    for (final a in _asks.values) {
      if (a.requestId == id) {
        a.requestId = null;
        _askHints[a] = 'Claude no longer waits for this answer.';
      }
    }
  }
}
