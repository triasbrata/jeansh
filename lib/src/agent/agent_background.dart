import 'dart:convert';

import '../chat/claude_chat.dart';
import '../db/ai/db_result.dart';

/// Background work in an Agent mode conversation: shells started with
/// `run_in_background`, monitors, and sub-agents. Everything here is read
/// from the `system` events Claude Code 2.1.353 writes to stream-json
/// (measured against the real CLI), never from what a tool printed:
///
///  * `task_started` — a task began (`task_type` local_bash or local_agent;
///    `tool_use_id` names the call that started it; a task a sub-agent started
///    has `parent_task_id` and `owned_by_subagent`);
///  * `background_tasks_changed` — the whole list of what still runs;
///  * `task_progress` — a sub-agent's tool count, tokens and last tool;
///  * `task_updated` — `patch.status` (completed, killed, failed) and end time;
///  * `task_notification` — the end, with status (completed, stopped, failed),
///    a summary, the output file and the duration.
///
/// Host data is drawn and never run.

/// How a task stands.
enum BgStatus {
  running,
  completed,
  failed,

  /// Ended by `stop_task`.
  stopped,

  /// Gone with no word of how: its process ended, or the list stopped naming
  /// it.
  ended,
}

enum BgKind {
  /// A shell, `Bash` with `run_in_background`, or a `Monitor`.
  shell,

  /// A sub-agent (`Agent` or `Task`) run as a task.
  agent,
}

/// One background task, by Claude's task id.
class BackgroundTask {
  BackgroundTask({
    required this.taskId,
    required this.kind,
    this.toolUseId,
    this.description = '',
  });

  final String taskId;
  final BgKind kind;

  /// The tool call that started it: how a row of the conversation finds it.
  String? toolUseId;
  String description;
  String? subagentType;

  /// What it was started as: [description] follows a sub-agent's progress
  /// ("Running tests"), this does not.
  String name = '';

  /// The task, a sub-agent's, that started this one.
  String? parentTaskId;

  /// Started by a sub-agent rather than by the conversation itself.
  bool ownedBySubagent = false;

  /// Runs as part of the turn rather than in the background.
  bool foreground = false;

  /// False where Claude said this sub-agent takes no SendMessage.
  bool acceptsMessages = true;

  /// The task of a workflow script, whose agents take none.
  bool workflow = false;
  BgStatus status = BgStatus.running;
  DateTime? startedAt;
  DateTime? endedAt;

  /// Claude's own one line about the end, and where its output is on the host.
  String? summary;
  String? outputFile;

  /// A sub-agent's work so far, from `task_progress` and the final usage.
  int toolCount = 0;
  int totalTokens = 0;
  String? lastTool;

  /// Claude's duration for the whole task, once it ended.
  Duration? duration;

  /// The last lines of its output, as the helper read them from the host,
  /// and when. Empty until asked for ([AgentChat.refreshTaskOutput]).
  List<String> tail = const [];
  DateTime? tailAt;

  /// A stop was asked for and Claude has not yet said the task ended.
  bool stopping = false;

  bool get running => status == BgStatus.running;
  bool get isSubAgent => kind == BgKind.agent;

  /// [at] is when a run of it started: the latest is the present one.
  void since(DateTime? at) {
    final was = startedAt;
    if (at != null && (was == null || at.isAfter(was))) startedAt = at;
  }

  /// It runs again, whatever it had ended as.
  void runAgain() {
    status = BgStatus.running;
    // A stop asked of the run before is over with it.
    stopping = false;
    endedAt = null;
    duration = null;
  }

  /// How long it has run, or ran: Claude's own figure once it ended, else
  /// from its start to [now].
  Duration? elapsed(DateTime now) {
    if (duration != null) return duration;
    final from = startedAt;
    if (from == null) return null;
    final to = endedAt ?? now;
    return to.isBefore(from) ? Duration.zero : to.difference(from);
  }

  /// Plain text of [value], no control characters, at most [max] long.
  static String text(Object? value, int max) {
    final clean = value is String ? stripControls(value).trim() : '';
    return clean.length > max ? clean.substring(0, max) : clean;
  }
}

/// [s] without the control characters a host could use to draw over the
/// screen; tab and newline stay.
String stripControls(String s) =>
    s.replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f\x7f-\x9f]'), '');

/// [text] as both sides of a message to a sub-agent are compared: line ends and
/// control characters are not the same on every way it travels.
String normalTold(String text) =>
    stripControls(text.replaceAll('\r\n', '\n')).trim();

/// A SendMessage whose result says the message did not arrive.
bool undelivered(ChatToolRun run) {
  final text = (run.rawResult ?? run.result)?.trim() ?? '';
  if (!text.startsWith('{')) return false;
  try {
    final v = jsonDecode(text);
    return v is Map && v['success'] == false;
  } on FormatException {
    return false;
  }
}

/// A sub-agent's conversation as its transcript was [read], with what only the
/// [live] events have: the file is cut at the front and may be behind. What it
/// was told that the transcript lacks goes after the last of its own that came
/// before.
List<ChatEntry> mergeSubHistory(List<ChatEntry> read, List<ChatEntry> live) {
  bool told(ChatEntry e) => e is ChatSaid && e.mine;
  bool same(ChatEntry a, ChatEntry b) => a is ChatToolRun && b is ChatToolRun
      ? a.id == b.id
      : a is ChatSaid && b is ChatSaid && a.mine == b.mine && a.text == b.text;
  // A call that ended since the file was written keeps its result.
  final ended = {
    for (final e in live.whereType<ChatToolRun>())
      if (e.done) e.id: e,
  };
  final own = [
    for (final e in live)
      if (!told(e)) e,
  ];
  final readOwnIdx = [
    for (var i = 0; i < read.length; i++)
      if (!told(read[i])) i,
  ];
  // Skip equal prefix and equal suffix first so the common unchanged or
  // append-only case is O(n) with no DP table allocated.
  var prefix = 0;
  final minLen = readOwnIdx.length < own.length ? readOwnIdx.length : own.length;
  while (prefix < minLen && same(read[readOwnIdx[prefix]], own[prefix])) {
    prefix++;
  }
  var suffix = 0;
  final maxSuffix = minLen - prefix;
  while (suffix < maxSuffix &&
      same(
        read[readOwnIdx[readOwnIdx.length - 1 - suffix]],
        own[own.length - 1 - suffix],
      )) {
    suffix++;
  }
  final midReadLen = readOwnIdx.length - prefix - suffix;
  final midOwnLen = own.length - prefix - suffix;
  final pairs = <int, int>{};
  for (var k = 0; k < prefix; k++) {
    pairs[readOwnIdx[k]] = k;
  }
  if (midReadLen > 0 && midOwnLen > 0) {
    // The most both have in the same order, each entry once: a text said twice
    // is two entries. most[i][j] counts it from the remaining middle slices.
    final most = List.generate(
      midReadLen + 1,
      (_) => List.filled(midOwnLen + 1, 0),
    );
    for (var i = midReadLen - 1; i >= 0; i--) {
      final r = read[readOwnIdx[prefix + i]];
      final row = most[i];
      final nextRow = most[i + 1];
      for (var j = midOwnLen - 1; j >= 0; j--) {
        row[j] = same(r, own[prefix + j])
            ? nextRow[j + 1] + 1
            : nextRow[j] > row[j + 1]
            ? nextRow[j]
            : row[j + 1];
      }
    }
    for (var i = 0, j = 0; i < midReadLen && j < midOwnLen;) {
      if (same(read[readOwnIdx[prefix + i]], own[prefix + j])) {
        pairs[readOwnIdx[prefix + i]] = prefix + j;
        i++;
        j++;
      } else if (most[i + 1][j] >= most[i][j + 1]) {
        i++;
      } else {
        j++;
      }
    }
  }
  for (var k = 0; k < suffix; k++) {
    pairs[readOwnIdx[readOwnIdx.length - suffix + k]] =
        own.length - suffix + k;
  }
  final out = <ChatEntry>[];
  // The entry of [out] that stands for each of [own].
  final kept = Map<ChatEntry, ChatEntry>.identity();
  var next = 0;
  void ownUpTo(int end) {
    for (; next < end; next++) {
      out.add(kept[own[next]] = own[next]);
    }
  }

  // What came before the first line the file still has.
  if (pairs.isNotEmpty) ownUpTo(pairs.values.first);
  for (var i = 0; i < read.length; i++) {
    final e = read[i];
    final j = pairs[i];
    if (j != null) ownUpTo(j);
    out.add(e is ChatToolRun && !e.done ? ended[e.id] ?? e : e);
    if (j != null) {
      kept[own[j]] = out.last;
      next = j + 1;
    }
  }
  ownUpTo(own.length);
  final have = <String, int>{};
  for (final e in out) {
    if (told(e)) {
      final key = normalTold((e as ChatSaid).text);
      have[key] = (have[key] ?? 0) + 1;
    }
  }
  ChatEntry? before;
  // Where the last one went, so two after one entry keep their order.
  var from = 0;
  for (final e in live) {
    if (!told(e)) {
      before = e;
      continue;
    }
    final key = normalTold((e as ChatSaid).text);
    final left = have[key] ?? 0;
    if (left > 0) {
      have[key] = left - 1;
      continue;
    }
    final after = before == null ? null : kept[before];
    var at = after == null ? 0 : out.indexWhere((o) => identical(o, after)) + 1;
    if (at < from) at = from;
    out.insert(at, e);
    from = at + 1;
  }
  return out;
}

/// The pictures of a tool result's content, by the names jeansh-agent keeps
/// them under (it takes their bytes out of what it sends); '' for one it could
/// not keep. One sent with its bytes, by an older helper, is not held.
List<String> toolResultPictures(Object? content) => [
  if (content is List)
    for (final block in content)
      if (block case {'type': 'image', 'source': final Map source})
        if (source['ref'] case final String ref)
          ref
        else if (source['omitted'] == true)
          '',
];

/// The full text of a tool result's content, which is a string or a list of
/// blocks, with control characters stripped.
String toolResultRawText(Object? content) {
  final text = switch (content) {
    String s => s,
    List l => [
      for (final b in l)
        if (b is Map && b['type'] == 'text' && b['text'] is String)
          b['text'] as String,
    ].join('\n'),
    _ => '',
  };
  return stripControls(text);
}

/// Truncates [text] at 4000 characters for display in a tool row.
String truncateToolResult(String text) =>
    text.length > 4000 ? '${text.substring(0, 4000)}…' : text;

/// The text of a tool result's content, which is a string or a list of
/// blocks, cut at 4000 characters.
String toolResultText(Object? content) =>
    truncateToolResult(toolResultRawText(content));

/// What the background holds, rebuilt from events alone: a device that
/// attaches late, or again, reaches the same state by reading the same events
/// (or the relay's `background` snapshot), in any order the relay replays
/// them.
class BackgroundTasks {
  final Map<String, BackgroundTask> _tasks = {};

  /// Every task seen, oldest first.
  List<BackgroundTask> get all => List.unmodifiable(_tasks.values);

  List<BackgroundTask> get running => [
    for (final t in _tasks.values)
      if (t.running) t,
  ];

  List<BackgroundTask> get finished => [
    for (final t in _tasks.values)
      if (!t.running) t,
  ];

  BackgroundTask? byId(String taskId) => _tasks[taskId];

  BackgroundTask? byToolUse(String toolUseId) {
    for (final t in _tasks.values) {
      if (t.toolUseId == toolUseId) return t;
    }
    return null;
  }

  /// How many of the conversation's own tasks run: the shells and sub-agents
  /// it started, not what a sub-agent started under it.
  int get runningCount =>
      _tasks.values.where((t) => t.running && !t.ownedBySubagent).length;

  /// How many sub-agents run, however deep.
  int get runningSubAgents =>
      _tasks.values.where((t) => t.running && t.isSubAgent).length;

  static const _maxKept = 300;

  /// Applies one stream-json event. Returns the task a `task_notification`
  /// ended — for a row in the conversation — and null for anything else.
  BackgroundTask? apply(Map<String, dynamic> ev) {
    if (ev['type'] != 'system') return null;
    switch (ev['subtype']) {
      case 'task_started':
        _started(ev);
      case 'task_progress':
        _progress(ev);
      case 'task_updated':
        _updated(ev);
      case 'background_tasks_changed':
        replaceRunning(ev['tasks']);
      case 'task_notification':
        return _notified(ev);
    }
    return null;
  }

  static BgKind _kind(Object? type) =>
      type == 'local_agent' ? BgKind.agent : BgKind.shell;

  static DateTime? _ms(Object? v) => v is int
      ? DateTime.fromMillisecondsSinceEpoch(v)
      : v is num
      ? DateTime.fromMillisecondsSinceEpoch(v.toInt())
      : null;

  static String? _id(Object? v) {
    if (v is! String || !_shape.hasMatch(v)) return null;
    return v;
  }

  static final _shape = RegExp(r'^[0-9A-Za-z_-]{1,100}$');

  BackgroundTask? _task(
    String id,
    Map<String, dynamic> ev, {
    required bool create,
    BgKind? kind,
  }) {
    var t = _tasks[id];
    if (t == null && create) {
      t = BackgroundTask(taskId: id, kind: kind ?? _kind(ev['task_type']));
      _tasks[id] = t;
      _trim();
    }
    return t;
  }

  /// Keeps the list bounded: the oldest finished tasks go first.
  void _trim() {
    if (_tasks.length <= _maxKept) return;
    final drop = [
      for (final e in _tasks.entries)
        if (!e.value.running) e.key,
    ].take(_tasks.length - _maxKept).toList();
    for (final k in drop) {
      _tasks.remove(k);
    }
  }

  void _fill(BackgroundTask t, Map<String, dynamic> ev) {
    final tool = _id(ev['tool_use_id']);
    // A sub-agent started again is reported under the SendMessage call, and
    // speaks under its Agent call still: the first one stays.
    if (tool != null && (t.toolUseId == null || !t.isSubAgent)) {
      t.toolUseId = tool;
    }
    if (ev['accepts_messages'] == false) t.acceptsMessages = false;
    if (ev['task_type'] == 'local_workflow') t.workflow = true;
    final desc = BackgroundTask.text(ev['description'], 300);
    if (desc.isNotEmpty) t.description = desc;
    final sub = BackgroundTask.text(ev['subagent_type'], 60);
    if (sub.isNotEmpty) t.subagentType = sub;
    final parent = _id(ev['parent_task_id']);
    if (parent != null) t.parentTaskId = parent;
    if (ev['owned_by_subagent'] == true) t.ownedBySubagent = true;
    if (ev['is_backgrounded'] == false) t.foreground = true;
    t.since(_ms(ev['start_time']));
  }

  static void _name(BackgroundTask t, Map<String, dynamic> ev) {
    if (t.name.isEmpty) t.name = BackgroundTask.text(ev['description'], 300);
  }

  void _started(Map<String, dynamic> ev) {
    final id = _id(ev['task_id']);
    if (id == null) return;
    final ended = _tasks[id]?.running == false;
    final t = _task(id, ev, create: true)!;
    // A task started again, as a SendMessage does to an ended sub-agent.
    if (ended && t.isSubAgent) t.runAgain();
    _fill(t, ev);
    _name(t, ev);
    final written = ev['written_at'];
    if (written is String) t.since(DateTime.tryParse(written));
    // A task started again under one id is running again.
    if (!t.running && t.endedAt == null) t.status = BgStatus.running;
  }

  void _progress(Map<String, dynamic> ev) {
    final id = _id(ev['task_id']);
    if (id == null) return;
    // A replay that began after the task did still has its progress.
    // Only a sub-agent reports progress.
    final t = _task(id, ev, create: true, kind: BgKind.agent)!;
    _fill(t, ev);
    final usage = ev['usage'];
    if (usage is Map) {
      final tools = usage['tool_uses'];
      final tokens = usage['total_tokens'];
      if (tools is int && tools >= t.toolCount) t.toolCount = tools;
      if (tokens is int && tokens >= t.totalTokens) t.totalTokens = tokens;
    }
    final last = BackgroundTask.text(ev['last_tool_name'], 80);
    if (last.isNotEmpty) t.lastTool = last;
  }

  static BgStatus _statusOf(Object? s) => switch (s) {
    'completed' || 'done' || 'success' => BgStatus.completed,
    'killed' || 'stopped' || 'cancelled' || 'canceled' => BgStatus.stopped,
    'failed' || 'error' => BgStatus.failed,
    _ => BgStatus.ended,
  };

  void _updated(Map<String, dynamic> ev) {
    final id = _id(ev['task_id']);
    final t = id == null ? null : _tasks[id];
    final patch = ev['patch'];
    if (t == null || patch is! Map) return;
    final status = patch['status'];
    if (status is String && status != 'running') {
      t.status = _statusOf(status);
    }
    t.endedAt ??= _ms(patch['end_time']);
    if (patch['is_backgrounded'] == true) t.foreground = false;
  }

  BackgroundTask? _notified(Map<String, dynamic> ev) {
    final id = _id(ev['task_id']);
    if (id == null) return null;
    // A task whose start the replay did not include is still worth its row.
    final t = _task(id, ev, create: true)!;
    _fill(t, ev);
    t.status = _statusOf(ev['status']);
    final summary = BackgroundTask.text(ev['summary'], 1000);
    if (summary.isNotEmpty) t.summary = summary;
    final out = ev['output_file'];
    if (out is String && out.isNotEmpty && !out.contains('\n')) {
      t.outputFile = BackgroundTask.text(out, 500);
    }
    final ms = ev['duration_ms'];
    if (ms is num && ms >= 0) t.duration = Duration(milliseconds: ms.toInt());
    final usage = ev['usage'];
    if (usage is Map) {
      final tools = usage['tool_uses'];
      final tokens = usage['total_tokens'];
      if (tools is int && tools >= t.toolCount) t.toolCount = tools;
      if (tokens is int && tokens >= t.totalTokens) t.totalTokens = tokens;
    }
    return t;
  }

  /// Makes [list], Claude's `tasks` of a `background_tasks_changed` or the
  /// relay's `background` snapshot, what runs: each task in it runs, and a
  /// task still marked running that is not in it ended without a word. A
  /// task a sub-agent started is not in Claude's list, so it is left to its
  /// own events.
  void replaceRunning(Object? list) {
    if (list is! List) return;
    final named = <String>{};
    for (final item in list) {
      if (item is! Map<String, dynamic>) continue;
      final id = _id(item['task_id']);
      if (id == null) continue;
      named.add(id);
      final t = _task(id, item, create: true)!;
      _fill(t, item);
      _name(t, item);
      if (!t.running && t.endedAt == null) t.runAgain();
    }
    for (final t in _tasks.values) {
      if (t.running && !t.ownedBySubagent && !named.contains(t.taskId)) {
        t.status = BgStatus.ended;
      }
    }
  }

  /// Claude's process ended or started again: nothing it ran runs.
  void endAll() {
    for (final t in _tasks.values) {
      if (t.running) t.status = BgStatus.ended;
    }
  }
}

/// A sub-agent's own conversation: what its events, which carry the
/// `parent_tool_use_id` of the Agent call that started it, say. Kept apart
/// from the main conversation, one per Agent call, and nested by the call it
/// was started from.
class SubAgentRun {
  SubAgentRun(this.toolUseId, {this.taskOf, this.onAgentCall});

  /// Finds the task Claude reported for this sub-agent, once it has.
  final BackgroundTask? Function()? taskOf;

  /// Told of each Agent or Task call this sub-agent makes, which start
  /// sub-agents of their own.
  final void Function(ChatToolRun call)? onAgentCall;

  BackgroundTask? get task => taskOf?.call();

  SubAgentState get state => subAgentState(task, call);

  /// The Agent or Task call that started it.
  final String toolUseId;

  /// The call, in the conversation or in another sub-agent's.
  ChatToolRun? call;

  /// The sub-agent whose own conversation holds [call], or null for the main
  /// conversation's.
  String? parentToolUseId;

  /// The sub-agents this one started, by their calls.
  final List<String> children = [];

  final List<ChatEntry> entries = [];
  final Map<String, ChatToolRun> tools = {};

  String get type {
    final t = call?.input['subagent_type'] ?? call?.input['TypeName'];
    if (t is String && t.trim().isNotEmpty) return BackgroundTask.text(t, 60);
    final fromTask = task?.subagentType;
    return fromTask != null && fromTask.isNotEmpty ? fromTask : 'agent';
  }

  /// What it was asked to do, not what it does now
  /// ([BackgroundTask.description]).
  String get description {
    final d = call?.input['description'] ?? call?.input['Role'];
    if (d is String && d.trim().isNotEmpty) return BackgroundTask.text(d, 200);
    return task?.name ?? '';
  }

  /// How many tools it has called: Claude's count where it gave one, else
  /// what this view saw.
  int get toolCount {
    final reported = task?.toolCount ?? 0;
    return reported > tools.length ? reported : tools.length;
  }

  static const maxEntries = 1000;

  /// How many messages [apply] was given: a view tells from it that the
  /// sub-agent did something, also once [entries] is at [maxEntries].
  int heard = 0;

  /// Applies one of its events; true when it changed what is on show.
  bool apply(Map<String, dynamic> ev) {
    final message = ev['message'];
    if (message is! Map<String, dynamic>) return false;
    heard++;
    final content = message['content'];
    if (ev['type'] == 'assistant') {
      if (content is String) {
        if (content.trim().isEmpty) return false;
        entries.add(ChatSaid(content, mine: false));
        _cap();
        return true;
      }
      if (content is! List) return false;
      var changed = false;
      for (final block in content) {
        if (block is! Map<String, dynamic>) continue;
        switch (block['type']) {
          case 'text':
            final t = block['text'];
            if (t is String && t.trim().isNotEmpty) {
              entries.add(ChatSaid(t, mine: false));
              changed = true;
            }
          case 'tool_use':
            final id = block['id'];
            final name = block['name'];
            if (id is! String || name is! String) continue;
            final input = block['input'] is Map<String, dynamic>
                ? block['input'] as Map<String, dynamic>
                : <String, dynamic>{};
            final run = ChatToolRun(id: id, name: name, input: input);
            tools[id] = run;
            entries.add(run);
            if (run.isSubAgentCall) onAgentCall?.call(run);
            changed = true;
        }
      }
      _cap();
      return changed;
    }
    if (ev['type'] == 'user') {
      // What the main agent sends it Claude Code keeps as a meta line.
      final origin = ev['origin'];
      var changed =
          (ev['isMeta'] != true ||
              (origin is Map && origin['kind'] == 'coordinator')) &&
          ev['isCompactSummary'] != true &&
          _told(content);
      if (content is! List) return changed;
      for (final block in content) {
        if (block is! Map<String, dynamic> || block['type'] != 'tool_result') {
          continue;
        }
        final id = block['tool_use_id'];
        final run = id is String ? tools[id] : null;
        if (run == null) continue;
        final raw = toolResultRawText(block['content']);
        final failed = block['is_error'] == true;
        run
          ..result = truncateToolResult(raw)
          ..pictures = toolResultPictures(block['content'])
          ..failed = failed
          ..dbResult = parseDbToolResult(run.name, raw, failed: failed);
        changed = true;
      }
      return changed;
    }
    return false;
  }

  /// What Claude Code puts in a user line by itself.
  static const _notTold = [
    '<system-reminder>',
    '<task-notification>',
    '<local-command-',
    '[Request interrupted by user',
    'Caveat: ',
  ];

  /// How Claude Code words a message that started it again.
  static final _wrapped = RegExp(
    r'^The coordinator sent a message while you were working:\n'
    r'([\s\S]*)\n\n'
    r'(?:Address this before|After) completing your current task[^\n]*$',
  );

  bool _prompted = false;

  /// A message the main agent passed to it, at once, where it was passed on.
  void tell(String words) {
    entries.add(ChatSaid(stripControls(words), mine: true)..unread = true);
    _cap();
  }

  /// How many messages matching [normalized] this run already holds (read or
  /// unread).
  int toldCount(String normalized) => entries
      .where((e) => e is ChatSaid && e.mine && normalTold(e.text) == normalized)
      .length;

  /// Marks messages passed to this run as no longer waiting once the run has
  /// ended, so a later restart does not show older messages as Waiting again.
  void settleUnread() {
    for (final e in entries) {
      if (e is ChatSaid && e.unread) e.unread = false;
    }
  }

  /// Keeps what it was told after its prompt, as a message passed on to it;
  /// true when there is such a text.
  bool _told(Object? content) {
    final said = switch (content) {
      String s => s,
      List l => [
        for (final b in l)
          if (b is Map && b['type'] == 'text' && b['text'] is String)
            b['text'] as String,
      ].join('\n'),
      _ => '',
    }.trim();
    final text = _wrapped.firstMatch(said)?[1] ?? said;
    final asked = call?.input['prompt'];
    final prompt = asked is String ? asked.trim() : '';
    if (text.isEmpty || _notTold.any(text.startsWith)) return false;
    // With no call known, the first thing said to it is its prompt all the
    // same.
    if (prompt.isEmpty && entries.isEmpty && !_prompted) {
      _prompted = true;
      return false;
    }
    if (text == prompt ||
        (entries.isEmpty && prompt.isNotEmpty && text.contains(prompt))) {
      return false;
    }
    // The one shown where it was passed on gives way to where it was read.
    final shown = entries.indexWhere(
      (e) =>
          e is ChatSaid && e.unread && normalTold(e.text) == normalTold(text),
    );
    if (shown >= 0) entries.removeAt(shown);
    entries.add(ChatSaid(stripControls(text), mine: true));
    _cap();
    return true;
  }

  /// The oldest go, but not what it was told: a message no longer here would
  /// be taken for one it never read.
  void _cap() {
    var over = entries.length - maxEntries;
    if (over > 0) {
      entries.removeWhere((e) => !(e is ChatSaid && e.mine) && over-- > 0);
    }
  }
}

/// How a sub-agent stands, for its card: from its task when Claude reported
/// one, else from its call's own result, which for an Agent call run as a
/// task says only that it was launched.
enum SubAgentState { running, done, failed, stopped }

SubAgentState subAgentState(BackgroundTask? task, ChatToolRun? call) {
  if (task != null) {
    return switch (task.status) {
      BgStatus.running => SubAgentState.running,
      BgStatus.completed => SubAgentState.done,
      BgStatus.failed => SubAgentState.failed,
      BgStatus.stopped => SubAgentState.stopped,
      BgStatus.ended => SubAgentState.stopped,
    };
  }
  if (call == null || !call.done) return SubAgentState.running;
  return call.failed ? SubAgentState.failed : SubAgentState.done;
}

/// The two ways a `<task-notification>` is told: as the system event the
/// stream carries, and as the XML a transcript keeps in a user line.
class TaskNotificationText {
  const TaskNotificationText({
    required this.taskId,
    required this.status,
    this.toolUseId,
    this.summary = '',
    this.outputFile,
  });

  final String taskId;
  final String status;
  final String? toolUseId;
  final String summary;
  final String? outputFile;

  /// What a transcript's user line holds, when it is one:
  /// `<task-notification><task-id>…</task-id><tool-use-id>…`.
  static TaskNotificationText? parse(String content) {
    final text = content.trimLeft();
    if (!text.startsWith('<task-notification>')) return null;
    String? tag(String name) {
      final m = RegExp('<$name>([\\s\\S]*?)</$name>').firstMatch(text);
      return m?.group(1)?.trim();
    }

    final id = tag('task-id');
    if (id == null || !RegExp(r'^[0-9A-Za-z_-]{1,100}$').hasMatch(id)) {
      return null;
    }
    final tool = tag('tool-use-id');
    final out = tag('output-file');
    return TaskNotificationText(
      taskId: id,
      status: tag('status') ?? 'completed',
      toolUseId:
          tool != null && RegExp(r'^[0-9A-Za-z_-]{1,100}$').hasMatch(tool)
          ? tool
          : null,
      summary: BackgroundTask.text(tag('summary'), 1000),
      outputFile: out != null && out.isNotEmpty
          ? BackgroundTask.text(out, 500)
          : null,
    );
  }

  /// The same, as the `system` event the stream carries.
  Map<String, dynamic> asEvent() => {
    'type': 'system',
    'subtype': 'task_notification',
    'task_id': taskId,
    'status': status,
    'tool_use_id': ?toolUseId,
    'summary': summary,
    'output_file': ?outputFile,
  };
}
