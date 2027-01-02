// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:math' show Random;

import 'package:fixnum/fixnum.dart';
import 'package:flutter/foundation.dart';

import '../chat/claude_chat.dart';
import '../db/ai/db_result.dart';
import '../telemetry/app_log.dart';
import '../session/terminal_session.dart' show CommandChannel;
import 'agent_attach.dart';
import 'agent_background.dart';
import 'agent_grpc_client.dart';
import 'sub_message.dart';
import 'agent_jobs.dart';
import 'agent_limit.dart';
import 'agent_outbox.dart';
import 'agent_peers.dart';
import 'agent_schedules.dart';
import 'agent_cli.dart';
import 'agent_history.dart';
import 'agent_login.dart';
import 'agent_permission_rules.dart';
import 'message_time.dart';
import 'picture_cache.dart';
import 'proto/wren_agent.pb.dart' as pb;
import 'workspace.dart' show AgentBackend;

/// How far an allowed retry reaches, as its message says it.
const _retryReach = {
  AllowScope.once: 'once',
  AllowScope.session: 'for this agent',
  AllowScope.project: 'always in this project',
};

/// What "Allow and retry" sends the agent in the user's name.
String retryMessage(String what, AllowScope scope) =>
    'The user now allows `$what` ${_retryReach[scope]} — please retry it.';

final _retryWords = RegExp(
  '^The user now allows `[\\s\\S]*` (${_retryReach.values.join('|')}) '
  r'— please retry it\.$',
);

/// Whether [text] is what [retryMessage] wrote: a button's words, which the
/// prompt history leaves out.
bool isRetryMessage(String text) => _retryWords.hasMatch(text);

/// What became of a take-back: the message, back in the person's hands, or why
/// it is not ([refused]).
class TakeBack {
  const TakeBack({this.said = const [], this.refused});
  final List<ChatSaid> said;
  final String? refused;
}

/// The take-back that waits for Claude's answer.
class _TakeBackAsk {
  _TakeBackAsk(this.id, this.uuid, this.said);
  final String id, uuid;
  final List<ChatSaid> said;

  /// Its row's `cancelled` came: the answer says what that was.
  bool held = false;

  /// Events were cut from the log while the answer was awaited.
  bool cut = false;
}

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

/// Why a picture cannot be shown. With [again] a later read may find it,
/// else it would say the same.
class PictureRefused implements Exception {
  const PictureRefused(this.why, {this.again = false});

  final String why;
  final bool again;

  @override
  String toString() => why;
}

/// The last lines of a background task's output, by session and task id.
typedef AgentTaskTail = Future<String> Function(String session, String task);

/// The lines of a session's sub-agent listing (the shape [SubAgent.allIn]
/// reads), and of one sub-agent's transcript by its file name.
typedef AgentSubAgents = Future<List<String>> Function(String session);
typedef AgentSubAgentLines = Future<List<String>> Function(
  String session,
  String file,
);

/// What became of the rule picked for a refused call: none with "Allow once",
/// then as jeansh-agent says it. [notLive] is saved and not taken by the
/// running Claude.
enum RuleSave { none, saving, kept, notLive, unsaved }

/// What was allowed for a refused call, as its row says it.
class Retried {
  Retried(this.scope, {this.rule = RuleSave.none, this.told = true});

  final AllowScope scope;
  RuleSave rule;

  /// The message that asks the agent to try again is on its way, or there.
  bool told;

  /// Why the rule was not saved.
  String why = '';

  /// The request that saves the rule, and whether jeansh-agent has none.
  String? ask;
  bool tooOld = false;
}

/// A retry that was asked for: the refused call's id, the [callKey] of what
/// was allowed, and how far the message that asks has got.
class _Retry {
  _Retry(this.call, this.key);

  final String call;
  final String key;
  bool relayed = false;
  bool started = false;
}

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
/// A row of the log the transcript does not hold: see [AgentChat._placeRows].
typedef _PastRow = ({
  DateTime at,
  List<ChatEntry> entries,
  String? task,
  bool exit,
});

/// Capabilities reported by the relay's `backend_info` seq-0 banner, with
/// Claude Code defaults when absent (older helpers).
class BackendInfo {
  const BackendInfo({
    this.backend = AgentBackend.defaultId,
    this.rawModes = const [
      'default',
      'acceptEdits',
      'plan',
      'auto',
      'bypassPermissions',
    ],
    this.supportsBypass = true,
    this.supportsUltracode = true,
    this.supportsEffort = true,
  });

  /// Defaults for a Claude Code agent or an older relay with no `backend_info`.
  static const claudeDefaults = BackendInfo();

  /// Defaults for an Antigravity (`agy`) agent before `backend_info` arrives.
  static const agyDefaults = BackendInfo(
    backend: AgentBackend.agy,
    rawModes: ['default', 'accept-edits', 'auto', 'plan', 'bypassPermissions'],
    supportsBypass: true,
    supportsUltracode: false,
    supportsEffort: true,
  );

  /// Sensible defaults for [backend] before the relay sends `backend_info`.
  static BackendInfo defaultsFor(String backend) {
    if (backend == AgentBackend.agy) return agyDefaults;
    if (AgentBackend.isClaudeApi(backend)) {
      return BackendInfo(backend: backend);
    }
    if (AgentBackend.isOpenAIHttp(backend)) {
      return BackendInfo(
        backend: backend,
        rawModes: const [
          'default',
          'accept-edits',
          'auto',
          'plan',
          'bypassPermissions',
        ],
        supportsBypass: true,
        supportsUltracode: false,
        supportsEffort: false,
      );
    }
    return claudeDefaults;
  }

  final String backend;

  /// Mode wire values accepted by this backend (e.g. `accept-edits` on `agy`,
  /// `acceptEdits` on `claude`).
  final List<String> rawModes;

  final bool supportsBypass;
  final bool supportsUltracode;
  final bool supportsEffort;

  /// Parsed [ChatPermission] modes supported by this backend, in canonical
  /// composer order, respecting [supportsBypass].
  List<ChatPermission> get modes {
    final parsed = {for (final raw in rawModes) ?ChatPermission.reported(raw)};
    return [
      for (final m in ChatPermission.values)
        if (parsed.contains(m) &&
            (m != ChatPermission.bypass || supportsBypass))
          m,
    ];
  }

  /// Wire value to send back to this backend for [mode].
  String wireMode(ChatPermission mode) {
    for (final raw in rawModes) {
      if (ChatPermission.reported(raw) == mode) return raw;
    }
    if (backend == AgentBackend.agy && mode == ChatPermission.acceptEdits) {
      return 'accept-edits';
    }
    return mode.flag;
  }

  static BackendInfo parse(Map<String, dynamic> ev) {
    final backend = AgentBackend.normalize(ev['backend']);
    final fallback = defaultsFor(backend);
    final raw = ev['modes'];
    final modes = raw is List
        ? [
            for (final m in raw)
              if (m is String && m.isNotEmpty) m,
          ]
        : fallback.rawModes;
    return BackendInfo(
      backend: backend,
      rawModes: modes.isEmpty ? fallback.rawModes : modes,
      supportsBypass: ev['supports_bypass'] is bool
          ? ev['supports_bypass'] as bool
          : fallback.supportsBypass,
      supportsUltracode: ev['supports_ultracode'] is bool
          ? ev['supports_ultracode'] as bool
          : fallback.supportsUltracode,
      supportsEffort: ev['supports_effort'] is bool
          ? ev['supports_effort'] as bool
          : fallback.supportsEffort,
    );
  }
}

class AgentChat extends ChangeNotifier {
  AgentChat({
    required this.open,
    required this.ws,
    required this.tab,
    required this.device,
    this.grpc,
    this.cli,
    this.history,
    this.pages,
    this.tailBytes = agentTailBytes,
    this.prompts,
    this.pictures,
    this.taskTail,
    this.subAgents,
    this.subAgentLines,
    this.sessionId,
    this.forkOf,
    this.hostKey,
    String backend = AgentBackend.defaultId,
    this.reconnectDelay = const Duration(seconds: 2),
    this.canReconnect,
    this.hold,
    this.holdPoll = const Duration(seconds: 5),
    int lastSeq = 0,
    PictureCache? pictureCache,
  }) : _initialBackend = AgentBackend.normalize(backend),
       _backendInfo = BackendInfo.defaultsFor(AgentBackend.normalize(backend)),
       _lastSeq = lastSeq,
       pictureCache = pictureCache ?? hostPictures;

  /// Optional shared per-host gRPC client. When set (directly or via [cli])
  /// and the host advertises `"daemon_grpc"`, [connect] attaches via
  /// [GrpcAgentClient.attachTab] instead of spawning `jeansh-agent attach`.
  final GrpcAgentClient? grpc;

  /// Optional host [AgentCli] whose probed [AgentCli.grpc] client is reused.
  final AgentCli? cli;

  /// Whether this chat is currently attached over a [GrpcTabStream].
  bool get usingGrpc => _grpcStream != null;

  GrpcTabStream? _grpcStream;
  StreamSubscription<pb.AttachServerMessage>? _grpcSub;
  StreamSubscription<GrpcConnectionState>? _grpcStateSub;
  bool? _directGrpcCapable;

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

  /// The host's id, which the model list is kept under.
  final String? hostKey;

  /// This device's name, the attach's `--label`: what other devices read in
  /// "answered on …".
  final String device;
  final AgentHistory? history;

  /// The host's history a page at a time, where its helper has it: the attach
  /// then asks for the last [tailBytes] of the log alone.
  final AgentHistoryPages? pages;
  final int tailBytes;

  /// What reads a picture a message was too big to carry.
  final AgentPictures? pictures;

  /// Asks the host for the prompts of the agent's earlier sessions.
  final Future<List<String>> Function(String ws, String tab)? prompts;

  /// What was typed to this agent before its current session, oldest first;
  /// empty until the host said, and for a helper that cannot.
  /// What was typed first: of a conversation opened by its end, as the
  /// host's index tells it.
  String? get firstSaid => moreBefore
      ? _sessionPrompts.firstOrNull?.text
      : _entries
            .whereType<ChatSaid>()
            .where((e) => e.mine && parseSubMessage(e.text) == null)
            .firstOrNull
            ?.text;

  List<String> get pastPrompts {
    if (_sessionPrompts.isEmpty) return _pastPrompts;
    // This session's own, from before what is loaded.
    final loaded = _uuids.values.toSet();
    return [
      ..._pastPrompts,
      for (final p in _sessionPrompts)
        if (!loaded.contains(p.uuid)) p.text,
    ];
  }

  List<String> _pastPrompts = const [];
  List<AgentPrompt> _sessionPrompts = const [];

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

  /// Where the pictures fetched are kept: one place for all chats. Then
  /// those on their way; those the host does not hand out, true where the
  /// helper is too old to; and those whose read did not go through, which
  /// may yet.
  final PictureCache pictureCache;
  final Map<String, Future<Uint8List?>> _pictureFetches = {};
  final Map<String, bool> _picturesGone = {};

  /// Not got, each with what it was read through when that failed.
  final Map<String, Set<Object?>> _picturesUnread = {};
  final Map<String, String> _pictureWhy = {};

  /// Those [retryPicture] waits for.
  final _picturesWanted = <String>{};

  /// How many pictures are read at once, and those waiting for a turn.
  static const _picturesAtOnce = 3;
  int _picturesReading = 0;
  final _picturesQueued = <Completer<void>>[];

  /// Why [ref] is gone, where its reader said.
  String? pictureProblem(String ref) => _pictureWhy[ref];

  /// How often the relay has become live: a read begun before the last time
  /// is not held against its picture.
  int _lives = 0;

  /// What this host's picture [ref] is kept under.
  PictureKey pictureKey(String ref) => (host: hostKey, ref: ref);

  /// What there is of the picture [ref], and with [ask] the host asked for
  /// it (or [from], for one that is read some other way) where it is not
  /// kept: its bytes, or gone (the host does not keep
  /// it), or unread (it was not got from there), or neither while it is not
  /// here yet. One not got through another [source] than this is asked again.
  ({Uint8List? bytes, bool gone, bool tooOld, bool unread}) pictureOf(
    String ref, {
    bool ask = true,
    AgentPictures? from,
    Object? source,
  }) {
    final bytes = pictureCache.of(pictureKey(ref), _disposed ? null : this);
    final tooOld = _picturesGone[ref];
    final failed = _picturesUnread[ref];
    final unread =
        failed != null && (source == null || failed.contains(source));
    final read = from ?? pictures;
    if (ask && bytes == null && tooOld == null && !unread && read != null) {
      _pictureFetches[ref] ??= _fetchPicture(ref, read, source);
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
  Future<Uint8List?> retryPicture(
    String ref, {
    AgentPictures? from,
    Object? source,
  }) async {
    final again =
        (_picturesUnread.remove(ref) != null) |
        (_picturesGone.remove(ref) != null);
    _pictureWhy.remove(ref);
    _picturesWanted.add(ref);
    final kept = pictureOf(ref, from: from, source: source).bytes;
    final fetch = _pictureFetches[ref];
    if (again && !_disposed) notifyListeners();
    try {
      // The read's own bytes: the cache may have let go of them already.
      return kept ?? await fetch;
    } finally {
      _picturesWanted.remove(ref);
    }
  }

  /// [ref]'s bytes were got and are no picture after all.
  void pictureBroken(String ref, String why) {
    _pictureWhy[ref] = why;
    _picturesGone[ref] = false;
    if (!_disposed) notifyListeners();
  }

  void _pictureTurnOver() {
    if (_picturesQueued.isEmpty) {
      _picturesReading--;
    } else {
      _picturesQueued.removeAt(0).complete();
    }
  }

  Future<Uint8List?> _fetchPicture(
    String ref,
    AgentPictures read,
    Object? source,
  ) async {
    if (_picturesReading < _picturesAtOnce) {
      _picturesReading++;
    } else {
      final turn = Completer<void>();
      _picturesQueued.add(turn);
      await turn.future;
      // Gone from the screen while it waited: asked again when it is back.
      if (_disposed ||
          !(_picturesWanted.contains(ref) ||
              pictureCache.held(pictureKey(ref)))) {
        _pictureFetches.remove(ref);
        _pictureTurnOver();
        return null;
      }
    }
    Uint8List? got;
    final since = _lives;
    // A connection with many channels open refuses one more for a moment.
    for (var i = 0; i < 3; i++) {
      if (i > 0) await Future<void>.delayed(reconnectDelay);
      if (_disposed) break;
      try {
        got = await read(ref);
        _picturesUnread.remove(ref);
        _pictureWhy.remove(ref);
        if (!_disposed) pictureCache.put(pictureKey(ref), got, this);
        break;
      } on PictureRefused catch (e) {
        _pictureWhy[ref] = e.why;
        if (!e.again) {
          _picturesGone[ref] = false;
        } else if (since == _lives) {
          (_picturesUnread[ref] ??= {}).add(source);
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
        // Read while the connection was away: a chip on screen asks again.
        if (i == 2 && since == _lives) {
          (_picturesUnread[ref] ??= {}).add(source);
        }
      }
    }
    _pictureTurnOver();
    _pictureFetches.remove(ref);
    if (!_disposed) notifyListeners();
    return got;
  }

  /// What reads, from the host, what the event stream does not carry: a
  /// background task's last output lines, and a sub-agent's transcript after
  /// a gap in the relay's log.
  final AgentTaskTail? taskTail;
  final AgentSubAgents? subAgents;
  final AgentSubAgentLines? subAgentLines;

  /// The Claude session, for [history].
  String? sessionId;

  /// Source session id while a forked agent has not yet received its own id
  /// from `init` — used read-only to show the source's conversation so far.
  String? forkOf;

  /// The session id to read history from (own id once known, else [forkOf]).
  String? get _historySessionId =>
      (sessionId != null && sessionId!.isNotEmpty) ? sessionId : forkOf;

  /// Whether anything has been said in this conversation yet.
  bool get hasSpoken => _entries.any(
    (e) =>
        e is ChatSaid ||
        e is ChatToolRun ||
        e is ChatCommand ||
        e is ChatQuestion,
  );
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

  /// All active in-process sub-agents (foreground or background) that would be
  /// affected by switching backends mid-flight (#1424).
  List<BackgroundTask> get runningSubAgents => [
    for (final t in _bg.running)
      if (t.isSubAgent) t,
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

  /// Whether a Send now leaves background sub-agents running: the relay must
  /// pass it on (`attached`) and Claude must know it (`init`). Where either is
  /// older it is a plain Stop.
  bool get sendNowKeepsHelpers => _relaySendNow && _claudeSendNow;
  bool _relaySendNow = false, _claudeSendNow = false;

  /// Whether [e] still waits for the running turn.
  bool isQueued(ChatEntry e) => _queuedId(e) != null;

  String? _queuedId(ChatEntry e) {
    for (final held in _queued.entries) {
      if (held.value.contains(e)) return held.key;
    }
    return null;
  }

  /// Send now, as ctrl+x ctrl+s in Claude Code's terminal: the running turn
  /// makes way for what waits, [e] among it, in queue order. Claude says by the
  /// message's `command_lifecycle` when it takes it up. False when [e] no
  /// longer waits or there is no live attach.
  bool sendNow(ChatEntry e) {
    final uuid = _queuedId(e);
    if (uuid == null) return false;
    return _write({
      'type': 'control_request',
      'request_id': 'jeansh-$device-send-now-${++_changeCount}',
      'request': {
        'subtype': 'interrupt',
        'send_now': true,
        'message_uuid': uuid,
      },
    });
  }

  /// Whether a queued message can be taken back: jeansh-agent passes it on
  /// (`attached`) and Claude says what becomes of a message (`init`).
  bool _relayTakeBack = false, _claudeTakeBack = false;
  bool _relayRetryOf = false;

  /// The take-back that waits for Claude's answer: a second one waits for it.
  _TakeBackAsk? _asked;
  bool get takingBack => _asked != null;
  bool isTakingBack(ChatEntry e) =>
      _asked != null && _queuedId(e) == _asked!.uuid;

  /// The message ↑ takes back: the latest queued one the person wrote, not a
  /// button's words. Null where none can be.
  ChatSaid? get toTakeBack {
    if (!_relayTakeBack || !_claudeTakeBack || _asked != null) return null;
    return queued.reversed
        .whereType<ChatSaid>()
        .where(
          (e) =>
              e.mine &&
              !isRetryMessage(e.text) &&
              parseSubMessage(e.text) == null,
        )
        .firstOrNull;
  }

  /// Asks Claude to drop [e] from its queue; [nextTakeBack] says how it went.
  /// False when [e] no longer waits or there is no live attach.
  bool takeBack(ChatEntry e) {
    final uuid = _queuedId(e);
    if (uuid == null || _asked != null) return false;
    _asked = _TakeBackAsk('jeansh-take-back-${_newUuid()}', uuid, [
      ..._queued[uuid]!.whereType<ChatSaid>(),
    ]);
    if (!_askBack()) {
      _asked = null;
      return false;
    }
    notifyListeners();
    return true;
  }

  bool _askBack() => _write({
    'type': 'control_request',
    'request_id': _asked!.id,
    'request': {
      'subtype': 'cancel_async_message',
      'message_uuid': _asked!.uuid,
    },
  });

  /// The answers no view has shown yet, oldest first: kept here, so that a
  /// message taken back reaches a box whichever view is up.
  final _takeBacks = <TakeBack>[];
  TakeBack? nextTakeBack() =>
      _takeBacks.isEmpty ? null : _takeBacks.removeAt(0);

  /// The row of a message that will never run.
  void _drop(String uuid) {
    _queued.remove(uuid);
    _midTurn.remove(uuid);
    _entries.removeWhere((e) => _uuids[e] == uuid);
    if (uuid == _lastSentId) _lastSent = null;
  }

  /// Messages whose take-back answer was cut from the log.
  final _unknown = <String>{};

  /// Claude has the message [uuid] after all: what was not known goes.
  void _nowKnown(String uuid) {
    if (!_unknown.remove(uuid)) return;
    for (final e in _entries) {
      if (e is ChatSaid && _uuids[e] == uuid) {
        e.delivery = null;
        e.why = null;
      }
    }
  }

  /// Claude's answer: only `cancelled` true gives the message back.
  void _takeBackAnswered(Map response) {
    final answered = response['subtype'] == 'success';
    final body = response['response'];
    final gone = answered && body is Map && body['cancelled'] == true;
    final ask = _asked;
    final mine = ask != null && response['request_id'] == ask.id;
    final named = gone ? body['message_uuid'] : null;
    // Ours may be named by the ask alone.
    final uuid = named is String ? named : (gone && mine ? ask.uuid : null);
    // Every device hears a yes, also when the log is read again: the message
    // never runs, so its row goes.
    if (uuid != null) _drop(uuid);
    if (ask == null) return;
    if (uuid == ask.uuid) {
      _asked = null;
      _takeBacks.add(
        mine
            ? TakeBack(said: ask.said)
            : const TakeBack(refused: 'Another device took it back.'),
      );
      return;
    }
    if (!mine) return;
    _asked = null;
    if (!answered) _claudeTakeBack = false;
    if (answered && ask.cut && _queued.containsKey(ask.uuid)) {
      // The answer that said it was dropped may be in what was cut.
      // Unless the transcript's copy of it is on show already.
      if (_entries.any((e) => _uuids[e] == ask.uuid)) {
        _queued.remove(ask.uuid);
        return;
      }
      _unknown.add(ask.uuid);
      _release(
        ask.uuid,
        lost: 'Earlier output was cut: not known whether Claude got this.',
      );
      return;
    }
    if (ask.held) _release(ask.uuid);
    _takeBacks.add(
      TakeBack(
        refused: answered
            ? 'Already sent to Claude'
            : 'Not taken back: this Claude Code cannot.',
      ),
    );
  }

  /// What the plan's usage limit has cut off, as the relay says it; null with
  /// nothing, or under a relay from before it went on by itself. Null too once
  /// claude is gone: the relay goes on only with one running or asleep.
  AgentLimit? get limit => _dead ? null : _limit;
  AgentLimit? _limit;

  /// The agent has exited, or could not wake up, and has not started since.
  bool get exited => _dead;
  bool _dead = false;

  /// Whether this relay knows the limit and takes `jeansh_limit`: one outlives
  /// the helper on disk.
  bool _limitRelay = false;

  /// The number of the event after "a message took the place of the line that
  /// was due": that message, and nothing later.
  int _limitTaken = -1;

  /// "Continue" is on its way: a second one would be refused, in red.
  bool _limitAsked = false;

  /// The Stop that already held the line back, which the relay still says it
  /// could not do while claude wakes.
  String? _limitStopped;

  /// `off`, `on` or `now` for this agent's going on after the limit. False
  /// when it cannot be sent.
  bool chooseLimit(String action) {
    if (!_limitRelay) return false;
    if (action == 'now' && _limitAsked) return true;
    if (!_write({'type': 'jeansh_limit', 'action': action})) return false;
    _limitAsked = action == 'now';
    return true;
  }

  /// Persistent queued prompts held on the host in `outbox.json` (#1402).
  List<OutboxItem> get outbox => List.unmodifiable(_outbox);
  List<OutboxItem> _outbox = const [];

  /// ID of the outbox item currently being delivered to the backend, if any.
  String? get outboxSendingId => _outboxSendingId;
  String? _outboxSendingId;

  /// Whether this relay supports the persistent prompt outbox.
  bool get supportsOutbox => _relayOutbox;
  bool _relayOutbox = false;

  /// Explicitly queues [text] into the host-side persistent outbox.
  bool addOutbox(String text, {List<Object?> attachments = const []}) {
    final clean = text.trim();
    if (clean.isEmpty && attachments.isEmpty) return false;
    return _write({
      'type': 'jeansh_outbox_add',
      'text': clean,
      if (attachments.isNotEmpty) 'attachments': attachments,
    });
  }

  /// Updates the text of queued outbox item [id].
  bool editOutbox(String id, String text) {
    final clean = text.trim();
    if (id.isEmpty || clean.isEmpty) return false;
    return _write({'type': 'jeansh_outbox_edit', 'id': id, 'text': clean});
  }

  /// Deletes queued outbox item [id].
  bool removeOutbox(String id) {
    if (id.isEmpty) return false;
    return _write({'type': 'jeansh_outbox_remove', 'id': id});
  }

  /// Immediately delivers queued outbox item [id] (or the head item if null)
  /// and drains remaining items sequentially.
  bool sendOutboxNow([String? id]) => _write({
    'type': 'jeansh_outbox_send_now',
    if (id != null && id.isNotEmpty) 'id': id,
  });

  void _applyOutbox(Map<String, dynamic> ev) {
    _outbox = OutboxItem.parseList(ev['items']);
    final sending = ev['sending'];
    _outboxSendingId = sending is String && sending.isNotEmpty ? sending : null;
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

  BackgroundTasks _bg = BackgroundTasks();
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
  final Map<String, ({String session, String line})> _subHistoryCache = {};

  /// Reads a sub-agent's own transcript from the host and makes it the run's
  /// conversation, for what the relay's log no longer holds (after a gap, or
  /// on a device that came late): the files are found by the Agent call's id,
  /// as Chat mode finds them. What only the live events have stays
  /// ([mergeSubHistory]). True when the transcript was taken.
  Future<bool> loadSubAgentHistory(String toolUseId) async {
    // Antigravity (`agy`) sub-agents have no Claude internal `.jsonl`
    // transcript; their state comes from official ACP tool payloads and events.
    if (_backendInfo.backend == AgentBackend.agy ||
        _subRuns[toolUseId]?.call?.name == 'invoke_subagent') {
      return false;
    }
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
      SubAgent? found;
      String? foundLine;
      for (final rawLine in await list(session)) {
        final parsed = SubAgent.allIn(
          rawLine,
        ).where((a) => a.toolUseId == toolUseId).firstOrNull;
        if (parsed != null) {
          found = parsed;
          foundLine = rawLine;
          break;
        }
      }
      if (found == null || foundLine == null) return false;
      final cached = _subHistoryCache[toolUseId];
      if (cached != null &&
          cached.session == session &&
          cached.line == foundLine &&
          (_subRuns[toolUseId]?.entries.isNotEmpty ?? false)) {
        return true;
      }
      final read = await lines(session, found.file);
      if (_disposed) return false;
      final fresh = SubAgentRun(
        toolUseId,
        onAgentCall: (call) => _registerCall(call, parent: toolUseId),
      )..call = _subRuns[toolUseId]?.call;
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
      final merged = mergeSubHistory(fresh.entries, run.entries);
      run.entries
        ..clear()
        ..addAll(merged);
      run.tools
        ..clear()
        ..addEntries([
          for (final e in merged.whereType<ChatToolRun>()) MapEntry(e.id, e),
        ]);
      _subHistoryCache[toolUseId] = (session: session, line: foundLine);
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    } finally {
      _loadingSubs.remove(toolUseId);
    }
  }

  void _settleSubRun(BackgroundTask task) {
    if (!task.isSubAgent || task.running) return;
    final call = task.toolUseId;
    if (call != null) _subRuns[call]?.settleUnread();
    for (final r in subRelays([..._entries, ...queued], taskId: task.taskId)) {
      if (r.state == SubRelayState.passed) subSettled[r.entry] = true;
    }
  }

  void _settleEndedSubRuns() {
    for (final task in _bg.all) {
      if (task.isSubAgent && !task.running) _settleSubRun(task);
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
  final Map<String, ChatBusAsk> _busAsks = {};
  final Set<String> _busMsgIds = {};
  bool _busPaused = false;
  String? _busPauseBanner;
  String? _busPauseReason;

  /// Whether the workspace Worker Bus is currently paused (manual or circuit breaker).
  bool get busPaused => _busPaused;

  /// Banner message displayed when the Worker Bus is paused.
  String? get busPauseBanner => _busPauseBanner;

  /// Reason the Worker Bus was paused, when known.
  String? get busPauseReason => _busPauseReason;

  /// Number of held peer messages waiting for human Deliver / Deny approval.
  int get pendingBusAsks => _busAsks.values.where((a) => !a.answered).length;

  /// Pauses all Worker Bus message exchanges in this workspace.
  bool pauseBus({String reason = ''}) => _write({
    'type': 'jeansh_bus_pause',
    if (reason.isNotEmpty) 'text': reason,
  });

  /// Resumes Worker Bus message exchanges in this workspace and resets counters.
  bool resumeBus() => _write({'type': 'jeansh_bus_resume'});

  /// Stops all live bus-spawned worker tabs in this workspace.
  bool stopAllBusWorkers() => _write({'type': 'jeansh_bus_stop_all'});

  /// Resolves a held `relay:bus_ask` message with Deliver ([deliver] true) or
  /// Deny ([deliver] false). Strictly human-initiated.
  bool resolveBusAsk(ChatBusAsk ask, {required bool deliver}) {
    if (ask.answered) return false;
    return _write({
      'type': 'jeansh_bus_resolve',
      'id': ask.msgId,
      'action': deliver ? 'deliver' : 'deny',
    });
  }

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

  /// Whether a message is queued in the agent or outbox, or not yet delivered.
  bool get hasQueuedOrUndelivered =>
      _queued.isNotEmpty ||
      _outbox.isNotEmpty ||
      _outboxSendingId != null ||
      _entries.any(
        (e) =>
            e is ChatSaid &&
            (e.delivery == Delivery.queued || e.delivery == Delivery.sending),
      );

  /// Claude says what became of the message [ev] names
  /// (`command_lifecycle`): `queued`, then `started`.
  void _lifecycle(Map<String, dynamic> ev) {
    final id = ev['command_uuid'];
    if (id is! String) return;
    switch (ev['state']) {
      case 'queued':
        _retries[id]?.relayed = true;
      case 'started':
        _retries[id]?.started = true;
      case 'completed':
        _retries.remove(id);
      case 'cancelled' || 'failed':
        _freeRetries((uuid, _) => uuid == id);
    }
    // Claude has it in hand: a turn that ended meanwhile was not its.
    if (ev['state'] == 'queued' || ev['state'] == 'started') {
      for (final e in _entries) {
        if (e is ChatSaid && _uuids[e] == id) e.turnOver = false;
      }
    }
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
      // A take-back's answer says what becomes of the row.
      final ask = _asked;
      if (ev['state'] == 'cancelled' && ask != null && id == ask.uuid) {
        ask.held = true;
        return;
      }
      _midTurn.remove(id);
      _release(id);
      if (ev['state'] == 'started' || ev['state'] == 'completed') _nowKnown(id);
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

  /// A turn ended: the user's messages it had taken up are done with, one sent
  /// mid-turn and never said to wait among them. One that waits is not in
  /// [entries]. Their ids stay in [_midTurn]: Claude may yet say that one
  /// waits, having crossed the turn's end.
  void _endTurn() {
    for (final e in _entries) {
      if (e is ChatSaid && e.mine) e.turnOver = true;
    }
  }

  /// The entry made from the message [uuid], if it is on show.
  /// A name for each entry that stays the same when the conversation is read
  /// again: its transcript uuid where it has one, else the relay's sequence
  /// number of the event that made it and its place among that event's.
  final Map<ChatEntry, String> _ids = {};

  /// Which of its message's entries one is, for all but the first: several
  /// text blocks of one message carry one uuid.
  final Map<ChatEntry, int> _blocks = {};

  String? idOf(ChatEntry e) {
    final u = _uuids[e];
    if (u == null) return _ids[e];
    final n = _blocks[e];
    return n == null ? 'u:$u' : 'u:$u#$n';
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
    if (await _paginate()) {
      return entryOfUuid(uuid) != null || await _jump(uuid);
    }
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

  Future<GrpcAgentClient?> _resolveGrpc() async {
    final hostCli = cli;
    if (hostCli != null) {
      final resolved = await hostCli.resolveGrpc();
      if (resolved != null) return resolved;
    }
    final client = grpc;
    if (client == null || client.isClosed) return null;
    final cached = _directGrpcCapable;
    if (cached != null) return cached ? client : null;
    try {
      final ver = await client.version();
      final capable = ver.features.contains('daemon_grpc');
      _directGrpcCapable = capable;
      return capable && !client.isClosed ? client : null;
    } catch (_) {
      _directGrpcCapable = false;
      return null;
    }
  }

  void _handleGrpcMessage(pb.AttachServerMessage msg) {
    Map<String, dynamic>? ev;
    switch (msg.whichPayload()) {
      case pb.AttachServerMessage_Payload.rawJson:
        if (msg.rawJson.isEmpty) return;
        final Object? decoded;
        try {
          decoded = jsonDecode(utf8.decode(msg.rawJson, allowMalformed: true));
        } on FormatException {
          return;
        }
        if (decoded is Map<String, dynamic>) {
          if (decoded.containsKey('ev') &&
              decoded['ev'] is Map<String, dynamic>) {
            handleLine(jsonEncode(decoded));
            return;
          }
          ev = decoded;
        }
      case pb.AttachServerMessage_Payload.relayEvent:
        final re = msg.relayEvent;
        if (re.detailJson.isNotEmpty) {
          try {
            final decoded = jsonDecode(
              utf8.decode(re.detailJson, allowMalformed: true),
            );
            if (decoded is Map<String, dynamic>) {
              ev = decoded;
            }
          } on FormatException {
            // Fall through to structured fields below.
          }
        }
        ev ??= <String, dynamic>{
          'relay': re.relayType,
          if (re.backend.isNotEmpty) 'backend': re.backend,
          if (re.reason.isNotEmpty) 'reason': re.reason,
          if (re.requestId.isNotEmpty) 'request_id': re.requestId,
          if (re.hasCapabilities()) ...{
            'modes': re.capabilities.modes,
            'supports_bypass': re.capabilities.supportsBypass,
            'supports_ultracode': re.capabilities.supportsUltracode,
            'supports_effort': re.capabilities.supportsEffort,
          },
        };
      case pb.AttachServerMessage_Payload.pong:
      case pb.AttachServerMessage_Payload.notSet:
        return;
    }
    if (ev == null) return;
    final envelope = <String, Object?>{
      'seq': msg.seq.toInt(),
      if (msg.timestampMs > Int64.ZERO)
        'ts': DateTime.fromMillisecondsSinceEpoch(
          msg.timestampMs.toInt(),
          isUtc: true,
        ).toIso8601String(),
      'ev': ev,
    };
    handleLine(jsonEncode(envelope));
  }

  void _onGrpcDone() {
    appLog.add('agent chat $tab: grpc attach ended');
    final stream = _grpcStream;
    _grpcStream = null;
    unawaited(_grpcSub?.cancel());
    _grpcSub = null;
    unawaited(_grpcStateSub?.cancel());
    _grpcStateSub = null;
    if (stream != null) unawaited(stream.close());
    if (_disposed) return;
    if (_quiet) {
      _quiet = false;
      notifyListeners();
    }
    if (_link != AgentLink.closed) _scheduleRetry();
  }

  /// Opens the attach, from just after the last seq seen.
  Future<void> connect() async {
    if (hold != null) {
      await _loadHeld();
      _holdTimer ??= Timer.periodic(holdPoll, (_) => unawaited(_loadHeld()));
      return;
    }
    if (_disposed || _channel != null || _grpcStream != null) return;
    _retry?.cancel();
    _link = AgentLink.connecting;
    _replaying = true;
    notifyListeners();
    final generation = _generation;
    try {
      var tail = 0;
      // Only a device with nothing yet: one that has read goes on from there.
      if (_lastSeq == 0 && !_noTail && pages != null) {
        if (await pages!.supported()) tail = tailBytes;
        if (_disposed || generation != _generation) return;
      }
      final grpcClient = (cli?.grpc != null || grpc != null)
          ? await _resolveGrpc()
          : null;
      if (_disposed || generation != _generation) return;
      if (grpcClient != null) {
        final stream = grpcClient.attachTab(
          ws: ws,
          tab: tab,
          sinceSeq: Int64(_lastSeq),
          tailBytes: tail > 0 ? Int64(tail) : null,
          deviceLabel: device,
        );
        if (_disposed || generation != _generation) {
          unawaited(stream.close());
          return;
        }
        _grpcStream = stream;
        appLog.add('agent chat $tab: grpc attached from $_lastSeq');
        _grpcStateSub = grpcClient.connectionStateStream.listen((state) {
          if (_disposed || _grpcStream != stream) return;
          if (state == GrpcConnectionState.reconnecting &&
              _link != AgentLink.closed) {
            _link = AgentLink.reconnecting;
            notifyListeners();
          }
        });
        _grpcSub = stream.events.listen(
          _handleGrpcMessage,
          onDone: _onGrpcDone,
          onError: (_) => _onGrpcDone(),
        );
        return;
      }
      final channel = await open(
        AgentCommands.attach(
          ws,
          tab,
          from: _lastSeq == 0 ? 0 : _lastSeq + 1,
          label: device,
          tail: tail,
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
    var changed = false;
    if (_wakeAsk != null || _commandsLoading) {
      _wakeAsk = null;
      _commandsLoading = false;
      _slashCommandsError = 'Disconnected while reading commands.';
      changed = true;
    }
    if (_quiet) {
      _quiet = false;
      changed = true;
    }
    if (changed) notifyListeners();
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
    unawaited(_grpcSub?.cancel());
    _grpcSub = null;
    unawaited(_grpcStateSub?.cancel());
    _grpcStateSub = null;
    final grpcStream = _grpcStream;
    _grpcStream = null;
    if (grpcStream != null) unawaited(grpcStream.close());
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
    pictureCache.forget(this);
    _holdTimer?.cancel();
    _retry?.cancel();
    unawaited(_lines?.cancel());
    _channel?.close();
    _channel = null;
    unawaited(_grpcSub?.cancel());
    _grpcSub = null;
    unawaited(_grpcStateSub?.cancel());
    _grpcStateSub = null;
    final grpcStream = _grpcStream;
    _grpcStream = null;
    if (grpcStream != null) unawaited(grpcStream.close());
    super.dispose();
  }

  // ---- input ----------------------------------------------------------------

  bool _write(Map<String, Object?> line) {
    // A message's name: Claude says by it when it takes one up.
    if (line['type'] == 'user') line = {'uuid': _newUuid(), ...line};
    final grpcStream = _grpcStream;
    if (grpcStream != null) {
      if (_link != AgentLink.live || grpcStream.isClosed) {
        appLog.add('agent chat $tab: grpc write refused, link ${_link.name}');
        return false;
      }
      appLog.add('agent chat $tab: grpc wrote ${line['type']}');
      grpcStream.sendRawJson(utf8.encode(jsonEncode(line)));
      return true;
    }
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
    'acceptEdits' || 'accept-edits' => 'Accept edits',
    'plan' => 'Plan',
    'auto' => 'Auto',
    'default' => 'Manual',
    _ => 'the new mode',
  };

  final String _initialBackend;

  /// Active backend capabilities reported by the relay's `backend_info` banner,
  /// or defaults for the configured backend when absent.
  BackendInfo get backendInfo => _backendInfo;
  BackendInfo _backendInfo;

  /// Active backend id (`claude` or `agy`).
  String get backend => _backendInfo.backend;

  /// Whether the relay advertises live mid-conversation backend switching
  /// (`attached` banner `"switch_backend": true`).
  bool get supportsSwitchBackend => _supportsSwitchBackend;
  bool _supportsSwitchBackend = false;

  /// Request id and target of an in-flight `jeansh_switch_backend` request.
  String? _switchAsk;
  String? _switchTarget;
  bool _drainingForSwitch = false;
  DateTime? _switchDrainDeadline;
  int _switchDrainTimeoutSeconds = 45;
  List<Map<String, dynamic>> _drainingSubAgents = const [];

  /// True while a mid-conversation backend switch is in flight.
  bool get switchingBackend => _switchAsk != null;

  /// Target backend of the in-flight switch, if any.
  String? get switchTarget => _switchTarget;

  /// True while the relay is in `draining_for_switch`, waiting for active
  /// in-process subagents to wrap up before switching (#1424).
  bool get drainingForSwitch => _drainingForSwitch;

  /// Bounded deadline for the active `draining_for_switch` countdown, if any.
  DateTime? get switchDrainDeadline => _switchDrainDeadline;

  /// Total bounded drain timeout in seconds reported by the relay.
  int get switchDrainTimeoutSeconds => _switchDrainTimeoutSeconds;

  /// Snapshot of subagents included in the active `draining_for_switch` event.
  List<Map<String, dynamic>> get drainingSubAgents => _drainingSubAgents;

  void _clearSwitchDrainState() {
    _drainingForSwitch = false;
    _switchDrainDeadline = null;
    _switchDrainTimeoutSeconds = 45;
    _drainingSubAgents = const [];
  }

  /// Last backend switch error reported by the relay, if any.
  String? get switchError => _switchError;
  String? _switchError;

  /// Pending force-switch confirmation when the relay rejected a switch due to
  /// running subagents or background jobs.
  String? _switchNeedsForceTarget;
  String? _switchNeedsForceReason;

  /// Whether any permission request is currently awaiting an answer.
  bool get hasPendingAsk => _permissions.values.any((p) => p.pending);

  /// Consumes a pending force-switch prompt requested after the relay rejected
  /// a switch due to running subagents or background jobs.
  ({String target, String reason})? takeSwitchForcePrompt() {
    final target = _switchNeedsForceTarget;
    if (target == null) return null;
    final reason =
        _switchNeedsForceReason ??
        'Subagents or background jobs are still running.';
    _switchNeedsForceTarget = null;
    _switchNeedsForceReason = null;
    return (target: target, reason: reason);
  }

  /// Clears [switchError] once surfaced to the user.
  void clearSwitchError() {
    if (_switchError == null) return;
    _switchError = null;
    notifyListeners();
  }

  /// Requests a live mid-conversation backend switch to [targetBackend] via
  /// `jeansh_switch_backend`. Refuses client-side while [working], while a
  /// permission request is pending ([hasPendingAsk]), while another switch is
  /// in flight ([switchingBackend]) — except when [mode] is `'harvest'` to
  /// cut short an active `draining_for_switch` countdown — or when the relay
  /// does not support live switching ([supportsSwitchBackend]).
  Future<void> switchBackend(
    String targetBackend, {
    bool force = false,
    String? mode,
  }) async {
    final target = AgentBackend.maybeParse(targetBackend);
    if (target == null || target == backend) return;
    final cancelDrain = mode == 'harvest' && _drainingForSwitch;
    if (!canChange ||
        !_supportsSwitchBackend ||
        (!cancelDrain && (_working || hasPendingAsk || switchingBackend))) {
      return;
    }
    final rid = 'jeansh-$device-switch-${++_changeCount}';
    _switchError = null;
    _switchNeedsForceTarget = null;
    _switchNeedsForceReason = null;
    final payload = <String, dynamic>{
      'type': 'jeansh_switch_backend',
      'request_id': rid,
      'backend': target,
      'force': force,
    };
    if (mode != null && mode.isNotEmpty) {
      payload['mode'] = mode;
    }
    final sent = _write(payload);
    if (!sent) {
      _switchError = 'Not attached to the agent.';
      notifyListeners();
      return;
    }
    if (!cancelDrain) {
      _switchAsk = rid;
      _switchTarget = target;
    }
    notifyListeners();
  }

  static bool _isRunningBgReason(String reason) {
    final lower = reason.toLowerCase();
    return lower.contains('subagent') || lower.contains('background job');
  }

  String? get modelAlias => _modelAlias;
  String? _modelAlias;
  String? get effort => _effort;
  String? _effort;

  /// What the relay says this agent listed (`claude_models`), else the
  /// built-in Claude table (or an empty catalog for other backends).
  ModelCatalog get catalog =>
      _catalog ??
      (_backendInfo.backend == AgentBackend.defaultId
          ? ModelCatalog.fallback
          : ModelCatalog.empty);
  ModelCatalog? _catalog;

  /// The model picked, null for the account's default.
  String? get pickedModel =>
      _modelAlias == ChatModel.defaultAlias ? null : _modelAlias;

  /// The level Claude says it applies, picked or not; null when not known.
  String? get appliedEffort => _appliedEffort;
  String? _appliedEffort;

  /// The level Claude uses with no pick, null when not known.
  String? get recommendedEffort => _recommendedEffort;
  String? _recommendedEffort;

  /// Whether Ultracode is in effect, as reported; null where unsupported or
  /// not offered.
  bool? get ultracode => _backendInfo.supportsUltracode ? _ultracode : null;
  bool? _ultracode;

  /// This device's last Ultracode change, until it is read back.
  (String, bool)? _ultracodeAsk;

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

  /// Switches the agent's permission mode for every device: live through
  /// `set_permission_mode` (using the backend's wire spelling), or, for Bypass
  /// when supported (and when leaving Bypass on `agy`, where Bypass is a
  /// process-level flag), through the relay's own restart with --resume.
  bool setPermission(ChatPermission mode) {
    if (mode == ChatPermission.bypass) {
      if (!_backendInfo.supportsBypass) return false;
      return _write({
        'type': 'jeansh_restart',
        'permission_mode': ChatPermission.bypass.flag,
      });
    }
    if (_backendInfo.backend == AgentBackend.agy &&
        permission == ChatPermission.bypass) {
      return _write({
        'type': 'jeansh_restart',
        'permission_mode': _backendInfo.wireMode(mode),
      });
    }
    return _change('mode', {
      'subtype': 'set_permission_mode',
      'mode': _backendInfo.wireMode(mode),
    });
  }

  bool setModel(String alias) {
    final known = ChatModel.sendable(alias, backend: _backendInfo.backend);
    if (known == null) return false;
    // What an Ultracode ask reads back is no longer only its own doing.
    _ultracodeAsk = null;
    return _change('model', {'subtype': 'set_model', 'model': known});
  }

  /// [ChatEffort.defaultLabel] takes a pick back: Claude's own again.
  bool setEffort(String level) {
    final known = ChatEffort.known(level);
    if (known == null && level != ChatEffort.defaultLabel) return false;
    // Another level turns Ultracode off: not a failure of an ask for it.
    _ultracodeAsk = null;
    return _change('effort', {
      'subtype': 'apply_flag_settings',
      'settings': {'effortLevel': known},
    });
  }

  /// Turns Ultracode on or off for this agent; whether it was asked.
  bool setUltracode(bool on) {
    if (!_backendInfo.supportsUltracode || _ultracode == null || !canChange) {
      return false;
    }
    final sent = _change('Ultracode setting', {
      'subtype': 'apply_flag_settings',
      'settings': {'ultracode': on},
    });
    if (sent) _ultracodeAsk = ('jeansh-$device-$_changeCount', on);
    return sent;
  }

  /// The content of the last message a person sent, as it was sent: what a
  /// sign-in sends again. Null where it cannot go again whole (a picture whose
  /// bytes the echo left out, a message too long to echo).
  Object? get lastSent => _lastSent;
  Object? _lastSent, _lastSentId;

  bool sendAgain(Object content) => _write({
    'type': 'user',
    'message': {'role': 'user', 'content': content},
  });

  static Object? _wholeContent(Object? line) {
    final content = switch (line) {
      {'message': {'content': final Object c}} => c,
      _ => null,
    };
    if (content is String) return content;
    if (content is! List) return null;
    final cut = content.any(
      (b) => b is Map && b['source'] is Map && b['source']['omitted'] == true,
    );
    return cut ? null : content;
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
    final added = rules ?? rulesForRequest(request);
    final updates = updatesFor(added, scope);
    final sent = _respond(request.requestId, {
      'behavior': 'allow',
      'updatedInput': request.input,
      'updatedPermissions': ?updates,
    });
    if (!sent) return false;
    request.state = PermissionState.allowed;
    request.scope = updates == null ? AllowScope.once : scope;
    request.rules = updates == null
        ? const []
        : [for (final r in added) r.text];
    notifyListeners();
    return true;
  }

  // ---- allow and retry -------------------------------------------------------

  /// Allows given to a refused call, each waiting for the call to be asked
  /// about again, by [callKey]: the retry's request is answered when it comes,
  /// once, and the entry goes with it.
  final Map<String, _Grant> _grants = {};
  static const _grantLife = Duration(minutes: 10);

  /// The refused calls a retry was asked for, by the call's id.
  final _retried = <String, Retried>{};

  /// The refused call each retry message in the conversation names, when the
  /// sending device tagged it with `jeansh_retry_of`.
  final Map<ChatEntry, String> _retryCalls = {};

  /// The rules asked to be saved, the call by the request's id.
  final _ruleAsks = <String, ChatToolRun>{};

  /// The retry messages that never reached Claude, by uuid.
  final _lost = <String>{};

  /// Where Claude's shell is, as its init said; changed, and not known by
  /// name, once a command moved it.
  String? _folder;

  /// The retries that may yet come to nothing, by the uuid of the message
  /// that asks.
  final _retries = <String, _Retry>{};

  /// Frees the calls of the retries [lost] names: their words never reached
  /// Claude, or were dropped, so they can be asked for again. What each one
  /// allowed goes too: nobody is left to use it.
  void _freeRetries(bool Function(String uuid, _Retry retry) lost) {
    final gone = <_Retry>[];
    _retries.removeWhere((uuid, retry) {
      if (!lost(uuid, retry)) return false;
      gone.add(retry);
      _lost.add(uuid);
      return true;
    });
    if (gone.isEmpty) return;
    for (final retry in gone) {
      // A saved rule stays, and the row says the agent was not told.
      final r = _retried[retry.call];
      if (r != null &&
          (r.rule == RuleSave.kept || r.rule == RuleSave.notLive)) {
        r.told = false;
      } else {
        _retried.remove(retry.call);
      }
      if (!_retries.values.any((r) => r.key == retry.key)) {
        _grants.remove(retry.key);
      }
    }
    notifyListeners();
  }

  /// [run] was asked to be retried: a second ask would send the message twice.
  bool retried(ChatToolRun run) => retryOf(run) != null;

  Retried? retryOf(ChatToolRun run) => _retried[run.id] ?? _saidOf(run);

  /// The retry of [run] that is in the conversation: asked on another device,
  /// or before the app started again.
  Retried? _saidOf(ChatToolRun run) {
    final at = run.denied ? _entries.indexOf(run) : -1;
    if (at < 0) return null;
    final what = _shown(run);
    for (final e in _entries.skip(at + 1).followedBy(queued)) {
      if (e is! ChatSaid || !e.mine) continue;
      if (e.delivery == Delivery.failed || _lost.contains(_uuids[e])) continue;
      final target = _retryCalls[e];
      if (target != null && target != run.id) continue;
      for (final scope in AllowScope.values) {
        if (e.text != retryMessage(what, scope)) continue;
        if (target == null && _ambiguousRetryBefore(e, run, what)) continue;
        return Retried(
          scope,
          rule: scope == AllowScope.once ? RuleSave.none : RuleSave.kept,
        );
      }
    }
    return null;
  }

  /// Whether another refused call before [said] shares the same short text
  /// [what], making an untagged retry message ambiguous.
  bool _ambiguousRetryBefore(ChatSaid said, ChatToolRun run, String what) {
    final stop = _entries.indexOf(said);
    final limit = stop < 0 ? _entries.length : stop;
    for (var i = 0; i < limit; i++) {
      final e = _entries[i];
      if (e is ChatToolRun &&
          e.denied &&
          !identical(e, run) &&
          _shown(e) == what) {
        return true;
      }
    }
    return false;
  }

  /// The same call, the same tool and input in the same folder, went through
  /// further down: its refusal is over.
  bool allowedLater(ChatToolRun run) {
    final at = _entries.indexOf(run);
    if (at < 0) return false;
    String? key;
    return _entries
        .skip(at + 1)
        .any(
          (e) =>
              e is ChatToolRun &&
              e.name == run.name &&
              e.folder == run.folder &&
              e.done &&
              !e.failed &&
              !e.skipped &&
              callKey(e.name, e.input) ==
                  (key ??= callKey(run.name, run.input)),
        );
  }

  /// The rule "For this agent" and "Always for this project" would add for a
  /// refused call, shown before it is. Never more than the call itself, so
  /// none of Claude's suggestions, and none where no rule names just that or
  /// one would not help.
  List<PermissionRule> rulesForRun(ChatToolRun run) =>
      safetyRefused(run.rawResult ?? run.result ?? '')
      ? const []
      : [?narrowestRule(run.name, run.input)];

  /// Allow after all: tells the agent the user now allows [run]'s call and
  /// to try it again. With a rule of [scope] the rule is saved first, and the
  /// agent told once jeansh-agent says what became of it. False when the call
  /// was not refused or there is no live attach.
  bool retryDenied(ChatToolRun run, AllowScope scope) {
    if (!run.denied) return false;
    final had = retryOf(run);
    if (had != null) {
      // Its words never arrived: sent again, the rule being saved already.
      return had.told || had.rule == RuleSave.saving || _tell(run, had);
    }
    final updates = updatesFor(rulesForRun(run), scope);
    if (updates == null) return _tell(run, Retried(AllowScope.once));
    final ask = 'jeansh-$device-allow-${++_changeCount}';
    if (!_write({
      'type': 'control_request',
      'request_id': ask,
      'request': {
        'subtype': 'jeansh_allow_rules',
        'updatedPermissions': updates,
      },
    })) {
      return false;
    }
    _retried[run.id] = Retried(scope, rule: RuleSave.saving, told: false)
      ..ask = ask;
    _ruleAsks[ask] = run;
    notifyListeners();
    return true;
  }

  /// Sends the message that asks for [run] to be tried again, and lets the
  /// request it may bring through. It says no more than was saved.
  bool _tell(ChatToolRun run, Retried r) {
    final key = callKey(run.name, run.input);
    final before = _grants[key];
    // Should Claude ask again, it may add the rule itself: not one the host
    // refused for what it is.
    final refused = r.rule == RuleSave.unsaved && !r.tooOld;
    _grants[key] = _Grant(
      refused ? AllowScope.once : r.scope,
      DateTime.now(),
      rulesForRun(run),
    );
    final uuid = _newUuid();
    final said = r.rule == RuleSave.kept ? r.scope : AllowScope.once;
    if (!_write({
      'type': 'user',
      'uuid': uuid,
      if (_relayRetryOf && run.id.isNotEmpty) 'jeansh_retry_of': run.id,
      'message': {'role': 'user', 'content': retryMessage(_shown(run), said)},
    })) {
      if (before == null) {
        _grants.remove(key);
      } else {
        _grants[key] = before;
      }
      return false;
    }
    r.told = true;
    _retried[run.id] = r;
    _retries[uuid] = _Retry(run.id, key);
    notifyListeners();
    appLog.add('agent chat $tab: allow and retry, ${r.scope.name}');
    return true;
  }

  /// jeansh-agent saved the rule of a pick: this device's own is then told to
  /// the agent. One read in a replay is not, the person saying when.
  void _ruleKept(Map<String, dynamic> ev) {
    final ask = ev['request_id'];
    final run = _ruleAsks.remove(ask);
    if (run == null) return;
    final r = _retried[run.id] ??= Retried(
      ev['destination'] == 'session' ? AllowScope.session : AllowScope.project,
      told: false,
    )..ask = ask as String;
    if (r.ask != ask) return;
    r.rule = ev['live'] == false ? RuleSave.notLive : RuleSave.kept;
    r.why = ev['reason'] is String ? ev['reason'] as String : '';
    if (!_replaying) _tell(run, r);
  }

  /// jeansh-agent saved nothing: the agent is told to try once, and the row
  /// why. False when [ev] refuses something else.
  bool _ruleRefused(Map<String, dynamic> ev) {
    final ask = ev['request_id'];
    final run = _ruleAsks.remove(ask);
    if (run == null) return false;
    final r = _retried[run.id];
    if (r == null || r.ask != ask) return true;
    final why = '${ev['reason'] ?? 'refused'}';
    r.rule = RuleSave.unsaved;
    r.tooOld = why.contains('not forwarded');
    r.why = r.tooOld ? "this host's jeansh-agent is too old" : why;
    // Nothing saved and nothing sent: the buttons come back.
    if (_replaying || !_tell(run, r)) _retried.remove(run.id);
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

  /// Calls the CLI or relay explicitly reported as refused (via
  /// `system/permission_denied` or `result.permission_denials`).
  final Set<String> _cliDeniedCalls = {};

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
    final at = parseStamp(decoded['ts']) ?? parseStamp(ev['ts']);
    _eventAt = at;
    _insertedReload = false;
    if (ev['relay'] is String) {
      _relay(ev['relay'] as String, ev);
    } else {
      _content(ev);
    }
    _eventAt = null;
    if (!_insertedReload) {
      if (_entries.length > before &&
          ev['relay'] != 'claude_reloaded' &&
          ev['relay'] != 'restore') {
        _reloadNote = null;
      }
      _stamp(before, at);
      for (var i = before; i < _entries.length; i++) {
        _ids[_entries[i]] ??= 's:$_eventSeq:${i - before}';
      }
    }
    _trackTurn(decoded['ts']);
    notifyListeners();
  }

  int _eventSeq = 0;
  DateTime? _eventAt;
  bool _insertedReload = false;

  /// A reload note just added, awaiting a restore card from the same reload.
  ChatNotice? _reloadNote;

  /// Restore cards that arrived before their reload note, waiting in order
  /// for `claude_reloaded` to be inserted right above each.
  final List<ChatRestore> _restoreWaiting = [];

  /// Standalone reload notes / restore cards placed from `state.rows` that
  /// are still awaiting their partner in `_placeRows`.
  final Set<ChatNotice> _pastReloadNotes = {};
  final Set<ChatRestore> _pastRestoreWaiting = {};

  /// What was said by the event just read is said at [at].
  void _stamp(int from, DateTime? at) {
    if (at == null) return;
    for (var i = from; i < _entries.length; i++) {
      final e = _entries[i];
      _timeOf[e] ??= at;
      if (e is ChatSaid) e.at ??= at;
    }
  }

  /// When each entry happened, to put the past rows among them.
  final Expando<DateTime> _timeOf = Expando();

  /// What the log showed before its end that the transcript does not hold
  /// (cards answered, the relay's notes), waiting for the conversation around
  /// it to be loaded.
  final List<_PastRow> _rows = [];

  /// Makes the entries of one such row of a state banner, as the events did
  /// when they were read, and keeps them aside.
  void _pastRow(Map<String, dynamic> row) {
    final at = parseStamp(row['ts']);
    final events = row['ev'];
    if (at == null || events is! List) return;
    final before = _entries.length;
    final tasks = BackgroundTasks();
    String? task;
    var exit = false;
    for (final ev in events.whereType<Map<String, dynamic>>()) {
      final relay = ev['relay'];
      switch (ev['type']) {
        case 'control_request':
          _controlRequest(ev, past: true);
        case 'control_cancel_request':
          _controlCancel(ev['request_id']);
        case 'result':
          _entries.addAll(_resultRows(ev));
        case 'system':
          tasks.apply(ev);
          final id = ev['task_id'];
          if (ev['subtype'] == 'task_notification' && id is String) {
            final known = tasks.byId(id);
            if (known != null) {
              _entries.add(_taskRow(known));
              task = id;
            }
          }
        default:
          if (relay == 'answered') {
            _onAnswered(ev);
          } else if (relay == 'db_ask') {
            _relay('db_ask', ev);
          } else if (relay == 'bus_ask' || relay == 'bus_message') {
            _relay(relay as String, ev);
          } else if (relay == 'restore') {
            _restore(ev, past: true);
          } else if (relay == 'rules_kept') {
            _relay('rules_kept', ev);
          } else if (relay is String) {
            if (_relayRow(relay, ev) case final note?) _entries.add(note);
            exit = relay == 'exited';
          }
      }
    }
    final made = _entries.sublist(before);
    _entries.removeRange(before, _entries.length);
    if (made.isEmpty) return;
    for (var i = 0; i < made.length; i++) {
      _timeOf[made[i]] = at;
      _ids[made[i]] = 'r:${at.millisecondsSinceEpoch}:${_rows.length}:$i';
    }
    if (exit) _exits.addAll(made);
    _rows.add((at: at, entries: made, task: task, exit: exit));
  }

  static bool _isReloadNoteRow(_PastRow row) =>
      row.entries.length == 1 &&
      row.entries.single is ChatNotice &&
      (row.entries.single as ChatNotice).reload;

  static bool _isRestoreRow(_PastRow row) =>
      row.entries.length == 1 && row.entries.single is ChatRestore;

  /// Stably orders `_rows` by timestamp so a restore card that started before
  /// its `claude_reloaded` note is placed before it in `_placeRows`.
  void _sortPastRows() {
    if (_rows.length < 2) return;
    final indexed = [for (var i = 0; i < _rows.length; i++) (i, _rows[i])];
    indexed.sort((a, b) {
      final cmp = a.$2.at.compareTo(b.$2.at);
      return cmp != 0 ? cmp : a.$1.compareTo(b.$1);
    });
    _rows
      ..clear()
      ..addAll([for (final item in indexed) item.$2]);
  }

  /// Puts each past row where it happened, once what is around it is loaded.
  void _placeRows() {
    if (_rows.isEmpty) return;
    // A task's end the transcript told of has its row already.
    final noted = {for (final e in _entries) ?_noteTasks[e]?.taskId};
    _rows.removeWhere((row) {
      if (noted.contains(row.task)) return true;
      var i = _entries.indexWhere((e) => _timeOf[e]?.isAfter(row.at) ?? false);
      if (i < 0) i = _entries.length;
      if (i == 0 ? moreBefore : _entries[i - 1] is ChatHole) return false;
      if (_isRestoreRow(row)) {
        final card = row.entries.single as ChatRestore;
        if (i > 0 &&
            _entries[i - 1] is ChatNotice &&
            (_pastReloadNotes.remove(_entries[i - 1]) ||
                _entries[i - 1] == _reloadNote)) {
          if (_entries[i - 1] == _reloadNote) _reloadNote = null;
          _entries.insert(i, card);
          return true;
        }
        if (i < _entries.length &&
            _entries[i] is ChatNotice &&
            (_pastReloadNotes.remove(_entries[i]) ||
                _entries[i] == _reloadNote)) {
          final note = _entries[i] as ChatNotice;
          if (_reloadNote == note) _reloadNote = null;
          _timeOf[note] = row.at;
          _entries.insert(i + 1, card);
          return true;
        }
        _entries.insert(i, card);
        _pastRestoreWaiting.add(card);
        return true;
      }
      if (_isReloadNoteRow(row)) {
        final note = row.entries.single as ChatNotice;
        var k = i - 1;
        while (k >= 0 && _entries[k] is ChatAsked) {
          k--;
        }
        if (k >= 0 &&
            _entries[k] is ChatRestore &&
            (_pastRestoreWaiting.remove(_entries[k]) ||
                _restoreWaiting.remove(_entries[k]))) {
          final card = _entries[k] as ChatRestore;
          _timeOf[note] = _timeOf[card] ?? row.at;
          _entries.insert(k, note);
          return true;
        }
        _entries.insert(i, note);
        if (i + 1 < _entries.length &&
            _entries[i + 1] is ChatRestore &&
            _restoreWaiting.remove(_entries[i + 1])) {
          return true;
        }
        _pastReloadNotes.add(note);
        return true;
      }
      _entries.insertAll(i, row.entries);
      return true;
    });
  }

  /// A helper from before it kept a pick for the next wake refuses a change to
  /// a sleeping agent (#1212): said plainly. Null for any other refusal.
  ChatNotice? _tooOldForAsleep(Map<String, dynamic> ev) {
    final state = switch (ev['reason']) {
      'claude is sleeping: change it once it is running' => 'asleep',
      'claude is waking: change it once it is running' => 'waking up',
      _ => null,
    };
    if (state == null) return null;
    final what = _changeAsks.remove(ev['request_id']);
    if (what == null) return null;
    if (ev['request_id'] == _ultracodeAsk?.$1) _ultracodeAsk = null;
    return ChatNotice(
      'The $what was not changed: the agent is $state. '
      'It can be changed once the agent runs.',
      failed: true,
    );
  }

  /// The row a relay event leaves, read as it comes or long after.
  ChatNotice? _relayRow(String kind, Map<String, dynamic> ev) {
    switch (kind) {
      case 'interrupt_failed':
        return ChatNotice('${ev['reason'] ?? 'Not stopped.'}', failed: true);
      case 'rejected':
        return ChatNotice('${ev['reason'] ?? 'Rejected.'}', failed: true);
      case 'wake_failed':
        return ChatNotice(
          'The agent could not wake up: ${ev['error']}',
          failed: true,
        );
      case 'exited':
        return ChatNotice(_exitedText(ev), failed: ev['code'] != 0);
      case 'rules_kept':
        final rules = ev['rules'];
        if (rules is! List || rules.isEmpty) return null;
        final where = ev['destination'] == 'session'
            ? 'Allowed for this agent'
            : 'Always allowed in ${BackgroundTask.text(ev['project'], 60)}';
        final what = [for (final r in rules) visibleLine('$r')].join(', ');
        final later = ev['live'] == false
            ? ('${ev['reason'] ?? ''}'.contains('did not confirm')
                  ? '. The running Claude did not confirm it.'
                  : '. The running Claude did not take it; it holds from its '
                        'next start.')
            : '';
        return ChatNotice('$where: $what$later');
      case 'auto_allowed':
        final rule = visibleLine(BackgroundTask.text(ev['rule'], 200));
        if (rule.isEmpty) return null;
        final where = ev['destination'] == 'localSettings'
            ? 'project rule'
            : 'agent rule';
        return ChatNotice('Auto-allowed ($where): $rule');
      case 'restart_deferred':
        return ChatNotice(
          'The restart to ${_modeWord(ev['permission_mode'])} '
          '${_deferred(ev)}.',
        );
      case 'claude_reloaded':
        final number = BackgroundTask.text(ev['version'], 60).split(' ').first;
        if (number.isEmpty) return null;
        // The same version: a reload somebody asked for.
        final from = ev['from'];
        return ChatNotice(
          from == ev['version'] || from == ''
              ? 'Reloaded'
              : 'Reloaded for Claude Code $number',
          reload: true,
        );
      case 'backend_switched':
        final from = AgentBackend.label(AgentBackend.normalize(ev['from']));
        final to = AgentBackend.label(
          AgentBackend.normalize(ev['to'] ?? ev['backend']),
        );
        final notice = ev['notice'] is String
            ? (ev['notice'] as String).trim()
            : '';
        final label = 'Switched backend: $from → $to';
        return ChatNotice(
          notice.isEmpty ? label : '$label — $notice',
          backendSwitch: true,
        );
      case 'switch_failed':
        final target =
            ev['target'] is String && (ev['target'] as String).isNotEmpty
            ? ' to ${AgentBackend.label(AgentBackend.normalize(ev['target']))}'
            : '';
        final reason =
            ev['reason'] is String && (ev['reason'] as String).trim().isNotEmpty
            ? (ev['reason'] as String).trim()
            : 'unknown error';
        return ChatNotice(
          'Could not switch backend$target: $reason',
          failed: true,
        );
    }
    return null;
  }

  static String _deferred(Map<String, dynamic> ev) {
    final n =
        (ev['tasks'] is int ? ev['tasks'] as int : 0) +
        (ev['scheduled'] is int ? ev['scheduled'] as int : 0);
    return 'applies after ${n == 1 ? '1 task' : '$n tasks'} finish';
  }

  void _relay(String kind, Map<String, dynamic> ev) {
    // Only the kind: what a device said is never logged.
    appLog.add('agent chat $tab: relay $kind');
    switch (kind) {
      case 'limit':
        if (!_limitRelay) break;
        _limitAsked = false;
        final was = _limit;
        _limit = AgentLimit.parse(ev);
        if (_limit != null) break;
        final due = was?.at;
        if (ev['why'] == 'stopped') _limitStopped = _stopAsk;
        // By the host's clock, which both are.
        if (ev['why'] == 'answered' &&
            due != null &&
            !(parseStamp(ev['ts']) ?? chatNow()).isBefore(due)) {
          _limitTaken = _eventSeq + 1;
        }
      case 'attached':
        _limitRelay = ev['limit'] == true;
        _relayOutbox = ev['outbox'] == true;
        _limit = null;
        _limitAsked = false;
        _outbox = const [];
        _outboxSendingId = null;
        _link = AgentLink.live;
        _replaying = true;
        _quiet = true;
        _quietFrom = _entries.length;
        // A Stop asked over the old attach is not answered on this one.
        _stopAsk = null;
        _switchAsk = null;
        _switchTarget = null;
        final hadWakeAsk = _wakeAsk != null || _commandsLoading;
        _wakeAsk = null;
        _commandsLoading = false;
        if (hadWakeAsk && _slashCommands == null) {
          _slashCommandsError = 'Connection reset while reading commands.';
        }
        _supportsSwitchBackend = ev['switch_backend'] == true;
        _relaySendNow = ev['send_now'] == true;
        _relayTakeBack = ev['take_back'] == true;
        _relayRetryOf = ev['retry_of'] == true;
        _tail = ev['tail'] == true;
        if (_tail) {
          // The log's end alone follows: the rest is read beside it.
          final sid = ev['session_id'];
          if (sid is String && sid.isNotEmpty) {
            sessionId = sid;
            forkOf = null;
          } else if (ev['fork_of'] case final String f when f.isNotEmpty) {
            forkOf = f;
          }
          _gapped = true;
          _historyDone = false;
          unawaited(_loadHistory());
        } else if (ev['fork_of'] case final String f when f.isNotEmpty) {
          forkOf = f;
          if ((sessionId == null || sessionId!.isEmpty) &&
              _entries.isEmpty &&
              history != null) {
            _historyDone = false;
            unawaited(_loadHistory());
          }
        }
        unawaited(_loadPastPrompts());
      case 'state':
        final before = _entries.length;
        _applyState(ev);
        _stateEntries.addAll(_entries.skip(before));
      case 'gap':
        _onGap(ev);
      case 'live':
        // The log can end on a wait the relay no longer keeps, as after a
        // Stop and a start: what holds is said right after this.
        _limit = null;
        _link = AgentLink.live;
        // What could not be read while it was away may be now.
        _lives++;
        _picturesUnread.clear();
        _replaying = false;
        _liveMark = _entries.length;
        // Asked over the old attach and not answered in the log: asked again.
        // Claude answers a second ask `false`, after the first one's answer.
        if (_asked != null) _askBack();
        // The whole log was read and a retry is not in it: it was lost on the
        // way there.
        if (!_tail) _freeRetries((_, retry) => !retry.relayed);
        // A pick the log says nothing of never reached jeansh-agent.
        _retried.removeWhere((_, r) => r.rule == RuleSave.saving);
        if (_gapped) _gapLive();
        // A tail alone is not shown: it comes with what was before it.
        _quiet = _tail && _gapped;
      case 'user':
        final sent = ev['message'];
        // The relay's own message is not the one a sign-in sends again.
        if (ev['by'] != 'jeansh') {
          _lastSent = _wholeContent(sent);
          _lastSentId = sent is Map ? sent['uuid'] : null;
        }
        if (_working && sent is Map && sent['uuid'] is String) {
          _midTurn.add(sent['uuid'] as String);
        }
        if (sent is Map) _retries[sent['uuid']]?.relayed = true;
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
        if (_eventSeq == _limitTaken && ev['by'] != 'jeansh') {
          _entries.add(
            ChatNotice('Your message was sent instead of continuing by itself'),
          );
        }
      case 'outbox':
        _applyOutbox(ev);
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
        _settleEndedSubRuns();
      case 'jobs':
        _jobsSaid(ev['jobs']);
      case 'started':
        _dead = false;
        _reloadNote = null;
        if (_replaying) {
          _entries.removeWhere(_exits.contains);
          _exits.clear();
          _rows.removeWhere((r) => r.exit);
        }
        // A new process: none of the old one's tasks run.
        _bg.endAll();
        _settleEndedSubRuns();
        // What the old one applied is read again for this one.
        _appliedEffort = _recommendedEffort = null;
        _ultracode = _ultracodeAsk = null;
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
        final stillWaking = ev['waking'] == true;
        _sleep = stillWaking ? 'waking' : null;
        if (!stillWaking) {
          _working = false;
          _stopAsk = null;
        }
      case 'interrupted':
        _endTurn();
        _working = false;
        _stopAsk = null;
        _entries.add(ChatNotice(_interrupted));
      case 'interrupt_failed':
        _stopAsk = null;
        if (_limitStopped != null && ev['request_id'] == _limitStopped) break;
        _entries.add(_relayRow(kind, ev)!);
      case 'interrupt_idle':
        _endTurn();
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
      case 'bus_message':
        final msgId = BackgroundTask.text(ev['msg_id'], 100);
        if (msgId.isNotEmpty && _busMsgIds.add(msgId)) {
          final at = ev['at'];
          _entries.add(
            ChatBusMessage(
              msgId: msgId,
              incoming: ev['direction'] != 'out',
              fromWs: BackgroundTask.text(ev['from_ws'], 64),
              fromTab: BackgroundTask.text(ev['from_tab'], 64),
              fromName: BackgroundTask.text(ev['from_name'], 100),
              fromBackend: BackgroundTask.text(ev['from_backend'], 32),
              fromMode: BackgroundTask.text(ev['from_mode'], 32),
              tainted: ev['tainted'] == true,
              preview: BackgroundTask.text(ev['preview'], 500),
              at: at is num && at > 0
                  ? DateTime.fromMillisecondsSinceEpoch(at.toInt())
                  : null,
            ),
          );
        }
      case 'bus_ask':
        final request = ev['request_id'];
        if (request is String &&
            request.startsWith('bus-') &&
            !_busAsks.containsKey(request)) {
          final ask = ChatBusAsk(
            requestId: request,
            msgId: BackgroundTask.text(ev['msg_id'], 100),
            fromWs: BackgroundTask.text(ev['from_ws'], 64),
            fromTab: BackgroundTask.text(ev['from_tab'], 64),
            fromName: BackgroundTask.text(ev['from_name'], 100),
            fromBackend: BackgroundTask.text(ev['from_backend'], 32),
            fromMode: BackgroundTask.text(ev['from_mode'], 32),
            toWs: BackgroundTask.text(ev['to_ws'], 64),
            toTab: BackgroundTask.text(ev['to_tab'], 64),
            toBackend: BackgroundTask.text(ev['to_backend'], 32),
            toMode: BackgroundTask.text(ev['to_mode'], 32),
            tainted: ev['tainted'] == true,
            reason: BackgroundTask.text(ev['reason'], 300),
            preview: BackgroundTask.text(ev['preview'], 500),
          );
          _busAsks[request] = ask;
          _entries.add(ask);
        }
      case 'bus_paused':
        _busPaused = true;
        final banner = BackgroundTask.text(ev['banner'], 200);
        _busPauseBanner = banner.isEmpty
            ? 'Agent exchange paused — Resume?'
            : banner;
        final reason = BackgroundTask.text(ev['reason'], 300);
        _busPauseReason = reason.isEmpty ? null : reason;
      case 'bus_resumed':
        _busPaused = false;
        _busPauseBanner = null;
        _busPauseReason = null;
      case 'bus_workers_stopped':
        final count = ev['count'] is num ? (ev['count'] as num).toInt() : 0;
        _entries.add(
          ChatNotice('Stopped $count worker${count == 1 ? '' : 's'}.'),
        );
      case 'answered':
        _onAnswered(ev);
      case 'dropped_answer':
        _onDroppedAnswer(ev['request_id']);
      case 'sleeping':
        _sleep = 'sleeping';
        _working = false;
        if (!_replaying && (_wakeAsk != null || _commandsLoading)) {
          _wakeAsk = null;
          _commandsLoading = false;
          _slashCommandsError ??=
              'The agent went to sleep without listing commands.';
        }
      case 'waking':
        _sleep = 'waking';
      case 'running':
        _sleep = null;
      case 'wake_failed':
        // What was to wake it is not read.
        _freeRetries((_, retry) => !retry.started);
        _endTurn();
        _working = false;
        _sleep = null;
        _dead = true;
        if (_wakeAsk != null || _commandsLoading) {
          _wakeAsk = null;
          _commandsLoading = false;
          final err =
              ev['error'] is String && (ev['error'] as String).trim().isNotEmpty
              ? (ev['error'] as String).trim()
              : 'Could not wake the agent.';
          _slashCommandsError = err;
        }
        _entries.add(_relayRow(kind, ev)!);
      case 'exited':
        _dead = true;
        if (_wakeAsk != null || _commandsLoading) {
          _wakeAsk = null;
          _commandsLoading = false;
          _slashCommandsError = 'The agent has exited.';
        }
        // Nobody answers a take-back now. An exit read again from the log
        // before the message came is older than the ask.
        if (_asked case final back?
            when !_replaying || _queued.containsKey(back.uuid)) {
          _asked = null;
        }
        _endTurn();
        for (final id in _queued.keys.toList()) {
          _release(id, lost: 'The agent stopped before it read this.');
        }
        _midTurn.clear();
        _freeRetries((_, retry) => !retry.started);
        _working = false;
        _stopAsk = null;
        _switchAsk = null;
        _switchTarget = null;
        _clearSwitchDrainState();
        _sleep = null;
        _restartWaiting = null;
        _bg.endAll();
        _settleEndedSubRuns();
        for (final p in _permissions.values) {
          if (p.pending) p.state = PermissionState.withdrawn;
        }
        final exit = _relayRow(kind, ev)!;
        _entries.add(exit);
        _exits.add(exit);
        if (ev['reason'] == 'running_in_background') _bgRefused = true;
      case 'rejected':
        _limitAsked = false;
        // Said on the call's own row.
        if (_ruleRefused(ev)) break;
        if (_asked != null && ev['request_id'] == _asked!.id) {
          // What its row's `cancelled` was then stands.
          if (_asked!.held) _release(_asked!.uuid);
          _asked = null;
          _takeBacks.add(TakeBack(refused: 'Not taken back: ${ev['reason']}'));
          break;
        }
        // Only a relay from before Stop refuses one this way.
        if (_stopAsk != null && ev['request_id'] == _stopAsk) {
          _stopAsk = null;
          _stopUnsupported++;
          break;
        }
        // In-flight backend switch rejected (e.g. background subagents/jobs).
        if (_switchAsk != null && ev['request_id'] == _switchAsk) {
          final target = _switchTarget;
          _switchAsk = null;
          _switchTarget = null;
          _clearSwitchDrainState();
          final reason =
              ev['reason'] is String &&
                  (ev['reason'] as String).trim().isNotEmpty
              ? (ev['reason'] as String).trim()
              : 'Backend switch rejected.';
          if (target != null && _isRunningBgReason(reason)) {
            _switchNeedsForceTarget = target;
            _switchNeedsForceReason = reason;
          } else {
            _switchError = reason;
            _entries.add(
              ChatNotice('Backend switch failed: $reason', failed: true),
            );
          }
          break;
        }
        // On-demand wake / slash-command request rejected.
        if (_wakeAsk != null &&
            (ev['request_id'] == _wakeAsk ||
                (ev['request_id'] == null &&
                    '${ev['reason']}'.contains('jeansh_wake')))) {
          _wakeAsk = null;
          _commandsLoading = false;
          final reason =
              ev['reason'] is String &&
                  (ev['reason'] as String).trim().isNotEmpty
              ? (ev['reason'] as String).trim()
              : 'Could not wake the agent.';
          _slashCommandsError =
              ev['request_id'] == null && reason.contains('jeansh_wake')
              ? 'Update jeansh-agent on this host to wake for slash commands.'
              : reason;
          break;
        }
        // Refused because Claude is gone, which the message was not told of.
        if (ev['request_id'] == null &&
            '${ev['reason']}'.startsWith('claude is not running')) {
          _freeRetries((_, retry) => !retry.relayed);
        }
        _entries.add(_tooOldForAsleep(ev) ?? _relayRow(kind, ev)!);
      case 'dropped':
        // Too slow a reader: the channel closes and reattaches by itself.
        break;
      case 'session_changed':
        final actual = ev['actual'];
        if (actual is String && actual.isNotEmpty) {
          sessionId = actual;
          forkOf = null;
        }
        unawaited(_loadPastPrompts());
      case 'settings_changed':
        _permission =
            ChatPermission.reported(ev['permission_mode']) ?? _permission;
        final model = ev['model'];
        if (model is String) {
          _modelAlias = model;
          // Default names no model: the one last reported is not it, until a
          // turn says which it is.
          if (model == ChatModel.defaultAlias) _modelId = model;
        }
        final level = ev['effort'];
        // Empty: the pick was taken back.
        if (level is String) _effort = level.isEmpty ? null : level;
        // Another device's pick, said before this Ultracode ask is read back.
        if (model is String || level is String) _ultracodeAsk = null;
      case 'backend_info':
        final prev = _backendInfo.backend;
        _backendInfo = BackendInfo.parse(ev);
        if (!_backendInfo.supportsUltracode) {
          _ultracode = _ultracodeAsk = null;
        }
        if (_catalog != null && _backendInfo.backend != prev) {
          reportModelCatalog(
            _catalog!,
            host: hostKey,
            backend: _backendInfo.backend,
          );
        }
        if (_slashCommands != null && _backendInfo.backend != prev) {
          _slashCommands = [
            for (final c in _slashCommands!)
              SlashCommand(
                name: c.name,
                description: c.description,
                argumentHint: c.argumentHint,
                aliases: c.aliases,
                group: c.group,
                backend: _backendInfo.backend,
              ),
          ];
        }
      case 'draining_for_switch':
        _drainingForSwitch = true;
        final timeoutSec = ev['timeout_seconds'] is num
            ? (ev['timeout_seconds'] as num).toInt()
            : 45;
        _switchDrainTimeoutSeconds = timeoutSec > 0 ? timeoutSec : 45;
        final deadlineMs = ev['deadline_ms'];
        if (deadlineMs is num && deadlineMs > 0) {
          _switchDrainDeadline = DateTime.fromMillisecondsSinceEpoch(
            deadlineMs.toInt(),
          );
        } else {
          final timeoutMs = ev['timeout_ms'] is num
              ? (ev['timeout_ms'] as num).toInt()
              : _switchDrainTimeoutSeconds * 1000;
          _switchDrainDeadline = DateTime.now().add(
            Duration(milliseconds: timeoutMs),
          );
        }
        final rawSubs = ev['subagents'];
        if (rawSubs is List) {
          _drainingSubAgents = [
            for (final item in rawSubs)
              if (item is Map) Map<String, dynamic>.from(item),
          ];
        } else {
          _drainingSubAgents = const [];
        }
        if (ev['to'] case final String toId when toId.isNotEmpty) {
          _switchTarget = AgentBackend.normalize(toId);
        }
      case 'backend_switched':
        final prevBackend = _backendInfo.backend;
        final fromId = ev['from'] is String && (ev['from'] as String).isNotEmpty
            ? AgentBackend.normalize(ev['from'])
            : prevBackend;
        final capMap = ev['capabilities'] is Map<String, dynamic>
            ? ev['capabilities'] as Map<String, dynamic>
            : ev['capabilities'] is Map
            ? Map<String, dynamic>.from(ev['capabilities'] as Map)
            : ev;
        final info = BackendInfo.parse({
          ...capMap,
          if (capMap['backend'] == null && ev['to'] is String)
            'backend': ev['to'],
        });
        _resetBackendState(info);
        _switchAsk = null;
        _switchTarget = null;
        _switchError = null;
        _switchNeedsForceTarget = null;
        _switchNeedsForceReason = null;
        _clearSwitchDrainState();
        if (ev['session_id'] case final String sid when sid.isNotEmpty) {
          sessionId = sid;
        }
        if (ev['model'] case final String m when m.isNotEmpty) {
          _modelId = m;
          _modelAlias =
              ChatModel.sendable(m, backend: info.backend) ?? _modelAlias;
        }
        if (ev['permission_mode'] case final String pm when pm.isNotEmpty) {
          _permission = ChatPermission.reported(pm) ?? _permission;
        }
        if (ev['effort'] case final String ef when ef.isNotEmpty) {
          _effort = ef;
          _appliedEffort = ChatEffort.known(ef);
        }
        if (_relayRow(kind, {...ev, 'from': fromId, 'to': info.backend})
            case final note?) {
          _entries.add(note);
        }
      case 'switch_failed':
        final reqId = ev['request_id'];
        if (_switchAsk != null && (reqId == null || reqId == _switchAsk)) {
          _switchAsk = null;
          _switchTarget = null;
          _clearSwitchDrainState();
        }
        final reason =
            ev['reason'] is String && (ev['reason'] as String).trim().isNotEmpty
            ? (ev['reason'] as String).trim()
            : 'Backend switch failed.';
        _switchError = reason;
        if (_relayRow(kind, ev) case final note?) _entries.add(note);
      case 'available_commands':
        _applyAvailableCommands(ev['commands']);
      case 'claude_models':
        final found = ModelCatalog.parse(
          ev['models'],
          backend: _backendInfo.backend,
        );
        if (found != null) {
          _catalog = found;
          reportModelCatalog(
            found,
            host: hostKey,
            backend: _backendInfo.backend,
          );
        }
      case 'claude_applied':
        _onApplied(ev);
      case 'restart_deferred':
        // A restart for a new mode waits for background tasks or scheduled
        // jobs to finish, and applies by itself.
        final text = _deferred(ev);
        if (_restartWaiting != text) _entries.add(_relayRow(kind, ev)!);
        _restartWaiting = text;
      case 'restarted':
        _restartWaiting = null;
      case 'claude_reloaded':
        // Started again as the version now installed on the host.
        final note = _relayRow(kind, ev);
        if (note == null) break;
        _claudeVersion = BackgroundTask.text(ev['version'], 60);
        _placeReloadNote(note);
      case 'restore':
        _restore(ev);
      case 'rules_kept':
        if (_relayRow(kind, ev) case final note?) _entries.add(note);
        _ruleKept(ev);
      case 'auto_allowed':
        if (_relayRow(kind, ev) case final note?) _entries.add(note);
    }
  }

  /// Clears backend-specific runtime state when the active backend changes
  /// mid-conversation (#1399) and applies [next].
  void _resetBackendState(BackendInfo next) {
    _backendInfo = next;
    _catalog = null;
    _modelId = null;
    _modelAlias = null;
    _effort = null;
    _appliedEffort = null;
    _recommendedEffort = null;
    _ultracode = null;
    _ultracodeAsk = null;
    _quota = null;
    _context = null;
    _slashCommands = null;
    _wakeAsk = null;
    _commandsLoading = false;
    _slashCommandsError = null;
    _limit = null;
    _limitAsked = false;
    _restartWaiting = null;
    if (_permission != null && !next.modes.contains(_permission)) {
      _permission = next.modes.isNotEmpty ? next.modes.first : null;
    }
  }

  void _onApplied(Map<String, dynamic> ev) {
    final applied = ev['effort'];
    _appliedEffort = ChatEffort.known(applied is String ? applied : null);
    final level = ev['recommended'];
    _recommendedEffort = ChatEffort.known(level is String ? level : null);
    final on = ev['ultracode'] == true;
    _ultracode =
        _backendInfo.supportsUltracode && ev['ultracode_available'] == true
        ? on
        : null;
    final asked = _ultracodeAsk;
    if (asked == null || ev['request_id'] != asked.$1) return;
    _ultracodeAsk = null;
    if (on == asked.$2) return;
    _entries.add(
      ChatNotice(
        'Ultracode did not turn ${asked.$2 ? 'on' : 'off'}: Claude Code '
        'accepted it, and says it is ${on ? 'still on' : 'not in effect'}.',
        failed: true,
      ),
    );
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
    final busAsk = _busAsks[id];
    if (busAsk != null && !busAsk.answered) {
      busAsk.answered = true;
      busAsk.delivered = ev['allow'] == true && !cancelled;
    }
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
    _asked?.cut = true;
    if (history == null || _historySessionId == null) {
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
    AgentHistoryPage? page;
    final epoch = _epoch;
    // A connection busy just after a reload refuses a channel for a moment.
    for (var i = 0; i < 3 && lines == null; i++) {
      if (i > 0) await Future<void>.delayed(reconnectDelay);
      if (_disposed || epoch != _epoch) return;
      try {
        final histSid = _historySessionId;
        if (histSid == null) return;
        final paged = pages;
        if (paged != null && await paged.supported()) {
          try {
            page = await paged.open(histSid);
            lines = page.lines;
          } catch (_) {
            // Where the whole log is here, the transcript's end does as it
            // did before the index.
            if (_tail || history == null) rethrow;
          }
        }
        if (lines == null && history != null) {
          lines = await history!(histSid);
        }
      } catch (e) {
        // The cause, on one line; the log scrubs what names a host or a path.
        appLog.error(
          'agent chat $tab: history not read: '
          '${'$e'.split('\n').first}',
        );
      }
    }
    if (_disposed || epoch != _epoch) return;
    // With no page to go with it, the log's end alone says too little: the
    // whole of it again, as with an older helper.
    if (_tail && page == null) return showAll();
    _historyFailed = lines == null;
    // Nothing at all says nothing by itself: the log keeps that too.
    if (lines != null && lines.isEmpty) {
      appLog.add('agent chat $tab: history read empty');
    }
    _historyEntries = _parse(lines ?? const []);
    _historyPage = page;
    _historyDone = true;
    if (!_replaying) {
      _gapLive();
      _quiet = false;
    }
    notifyListeners();
  }

  // ---- history a page at a time ----------------------------------------------

  /// This attach sends the log's end alone; and history could not be had for
  /// one, so the whole log is asked for from then on.
  bool _tail = false, _noTail = false;

  /// The page read for the merge at the end of a replay.
  AgentHistoryPage? _historyPage;

  /// Set once the conversation came from pages: [_firstAt] and [_firstId] are
  /// then the number and name of the oldest message loaded.
  bool _paged = false;
  int _firstAt = 0;
  String _firstId = '';
  String _pageGeneration = '';

  /// The messages loaded from pages: the log saying one again adds nothing.
  final Set<String> _historyUuids = {};

  /// What the state banner put on show, not the log's own lines.
  final Set<ChatEntry> _stateEntries = {};

  /// Whether there are older messages to read, and whether they are being.
  bool get moreBefore => _paged && _firstAt > 0;
  bool get loadingOlder => _olderRead != null;
  Future<bool>? _olderRead;
  DateTime? _olderFailed;

  /// How many of the messages said came from older pages: not news.
  int get olderSaid => _olderSaid;
  int _olderSaid = 0;

  /// The calls that wrote files before what is loaded, then what is on show:
  /// what "changed by the agent" is made of.
  List<ChatEntry> get fileHistory {
    if (_earlierRuns.isEmpty) return entries;
    final earlier = {for (final r in _earlierRuns) r.id};
    return [
      ..._earlierRuns,
      for (final e in _entries)
        if (e is! ChatToolRun || !earlier.contains(e.id)) e,
    ];
  }

  List<ChatToolRun> _earlierRuns = const [];

  /// Whether a permission card, a question or a database question waits for
  /// an answer from this device.
  bool get waitsForAnswer => _entries.any(
    (e) =>
        e is ChatPermissionRequest && e.pending ||
        e is ChatQuestion && e.ask.open && e.ask.requestId != null ||
        e is ChatDbRequest && !e.answered ||
        e is ChatBusAsk && !e.answered,
  );

  /// What still waits for an answer.
  static bool _isWaiting(ChatEntry e) =>
      (e is ChatPermissionRequest && e.pending) ||
      (e is ChatQuestion && e.ask.open);

  static String _lineUuid(String line) {
    try {
      final v = jsonDecode(line);
      if (v is Map && v['uuid'] is String) return v['uuid'] as String;
    } on FormatException {
      // Not one of the helper's lines.
    }
    return '';
  }

  /// The log's end and the newest page of history, as one conversation: the
  /// page's messages from before the log's end go above it.
  void _mergePage(AgentHistoryPage page) {
    // What claude was asked after a reload is in both, and has no id in the
    // log: the log's copy stands.
    final asked = [
      for (final e in _entries)
        if (e is ChatAsked) e.text,
    ];
    final base = [
      for (final e in (_historyEntries ?? const <ChatEntry>[]).reversed)
        if (e is! ChatAsked || !asked.remove(e.text)) e,
    ].reversed.toList();
    _historyEntries = null;
    _historyPage = null;
    _gapped = false;
    final shown = List<ChatEntry>.of(_entries);
    final at = <String, int>{
      for (var i = 0; i < base.length; i++) ?_keyOf(base[i]): i,
    };
    // Where the log's own messages meet the page.
    var s = -1, b = base.length;
    for (var i = 0; i < shown.length; i++) {
      if (_stateEntries.contains(shown[i])) continue;
      final found = at[_keyOf(shown[i])];
      if (found != null) {
        s = i;
        b = found;
        break;
      }
    }
    // The log may reach back further than the page: those of its messages are
    // paged in. What says something of its own stays.
    final log = [
      for (var i = 0; i < shown.length; i++)
        if (i >= s ||
            _stateEntries.contains(shown[i]) ||
            _isWaiting(shown[i]) ||
            (b > 0 && _keyOf(shown[i]) == null))
          shown[i],
    ];
    final older = base.sublist(0, b);
    final olderKeys = {for (final e in older) ?_keyOf(e)};
    // A question that waits and that the page has from before that place
    // stands where the page has it, not below what was said after it.
    final waiting = {
      for (final e in log)
        if (e is ChatQuestion && e.ask.open && olderKeys.contains(_keyOf(e)))
          _keyOf(e)!: e,
    };
    log.removeWhere(waiting.containsValue);
    bool held(ChatEntry e) => _stateEntries.contains(e) && e is ChatSaid;
    final logKeys = {
      for (final e in log)
        if (!held(e)) ?_keyOf(e),
    };
    // What the transcript has past the log's last message: written between
    // the attach and the read.
    var last = base.length - 1;
    if (s >= 0) {
      last = b;
      for (final e in log) {
        last = math.max(last, at[_keyOf(e)] ?? last);
      }
    }
    final next = <ChatEntry>[
      for (final e in older)
        if (waiting[_keyOf(e)] case final asked?)
          asked
        else if (!logKeys.contains(_keyOf(e)))
          e,
      for (final e in log)
        if (!held(e) || !olderKeys.contains(_keyOf(e))) e,
      for (final e in base.skip(last + 1))
        if (_keyOf(e) != null && !logKeys.contains(_keyOf(e))) e,
    ];
    _entries
      ..clear()
      ..addAll(next);
    _stateEntries.clear();
    _indexRuns();
    _paged = true;
    _firstAt = page.at;
    _firstId = page.lines.isEmpty ? '' : _lineUuid(page.lines.first);
    _pageGeneration = page.generation;
    _historyUuids.addAll([for (final l in page.lines) _lineUuid(l)]);
    _historyUuids.remove('');
    _placeRows();
    _pruneReloadWaiters();
    if (moreBefore) unawaited(_loadEarlier());
  }

  void _indexRuns() {
    for (final run in _entries.whereType<ChatToolRun>().toList()) {
      _tools[run.id] = run;
      if (run.isSubAgentCall) _registerCall(run);
    }
  }

  /// What the pages not loaded hold that the app shows all the same: what was
  /// typed (for ↑) and which files were written.
  Future<void> _loadEarlier() async {
    final read = pages;
    final sid = sessionId;
    if (read == null || sid == null) return;
    try {
      _sessionPrompts = await read.prompts(sid);
      final lines = await read.changes(sid);
      if (_disposed) return;
      final shown = [
        for (final e in _subRuns.entries) (e.key, e.value, e.value.call),
      ];
      final entries = _parse(lines);
      _earlierRuns = [for (final e in entries.whereType<ChatToolRun>()) e];
      // Only calls that succeeded are given.
      for (final run in _earlierRuns) {
        run.result ??= '';
      }
      // Reading them told of their sub-agents: those from before go ahead of
      // the ones on show, which keep the calls on show.
      final told = Map.of(_subRuns);
      _subRuns.clear();
      _subHistoryCache.clear();
      for (final (id, run, call) in shown) {
        told.remove(id);
        run.call = call ?? run.call;
      }
      _subRuns
        ..addAll(told)
        ..addEntries([for (final (id, run, _) in shown) MapEntry(id, run)]);
      notifyListeners();
    } catch (e) {
      appLog.add(
        'agent chat $tab: earlier turns not summed (${e.runtimeType})',
      );
    }
  }

  /// The entries of a page's [lines] that are not on show yet; a result among
  /// them for a call that is goes to it.
  List<ChatEntry> _pageEntries(List<String> lines) {
    final have = {for (final e in _entries) ?_keyOf(e)};
    final parsed = [
      for (final e in _parse(lines, onto: true))
        if (!have.contains(_keyOf(e))) e,
    ];
    _historyUuids.addAll([for (final l in lines) _lineUuid(l)]);
    _historyUuids.remove('');
    _olderSaid += parsed.whereType<ChatSaid>().length;
    return parsed;
  }

  /// True when [page] was numbered by another index than what is loaded: the
  /// conversation is then read again from its end.
  bool _renumbered(AgentHistoryPage page) {
    if (page.generation == _pageGeneration) return false;
    _restart();
    return true;
  }

  /// Reads the page of messages before the oldest loaded; one already being
  /// read is waited for. False where it could not be read, or the chat is
  /// gone. After a failure it is not tried again at once, unless the reader
  /// [asked].
  Future<bool> loadOlder({bool asked = false}) {
    if (_disposed) return Future.value(false);
    if (_olderRead case final reading?) return reading;
    final read = pages;
    final sid = sessionId;
    final failed = _olderFailed;
    if (read == null || sid == null || !moreBefore) return Future.value(true);
    if (!asked &&
        failed != null &&
        DateTime.now().difference(failed) < reconnectDelay) {
      return Future.value(false);
    }
    final reading = _olderRead = _readOlder(read, sid).whenComplete(() {
      _olderRead = null;
      if (!_disposed) notifyListeners();
    });
    notifyListeners();
    return reading;
  }

  Future<bool> _readOlder(AgentHistoryPages read, String sid) async {
    try {
      final page = await read.before(sid, _firstId);
      if (_disposed) return false;
      if (_renumbered(page)) return true;
      final lines = page.lines.take(math.max(0, _firstAt - page.at)).toList();
      _entries.insertAll(0, _pageEntries(lines));
      _indexRuns();
      // A page with nothing new would be asked for over and over.
      _firstAt = lines.isEmpty ? 0 : page.at;
      if (lines.isNotEmpty) _firstId = _lineUuid(lines.first);
      _placeRows();
      _olderFailed = null;
      return true;
    } catch (e) {
      _olderFailed = DateTime.now();
      appLog.add('agent chat $tab: older turns not read (${e.runtimeType})');
      return false;
    }
  }

  final Map<ChatHole, Future<bool>> _filling = {};

  /// Reads into [hole] the page after what is above it ([down]), or before
  /// what is below it; one already being read is waited for. False where it
  /// could not be read, or the chat is gone.
  Future<bool> fillHole(ChatHole hole, {required bool down}) {
    if (_disposed) return Future.value(false);
    if (_filling[hole] case final reading?) return reading;
    final read = pages;
    final sid = sessionId;
    if (read == null || sid == null) return Future.value(false);
    if (!_entries.contains(hole)) return Future.value(true);
    final reading = _filling[hole] = _readHole(
      read,
      sid,
      hole,
      down: down,
    ).whenComplete(() {
      _filling.remove(hole);
    });
    return reading;
  }

  Future<bool> _readHole(
    AgentHistoryPages read,
    String sid,
    ChatHole hole, {
    required bool down,
  }) async {
    try {
      final page = down
          ? await read.after(sid, hole.afterId)
          : await read.before(sid, hole.beforeId);
      if (_disposed) return false;
      if (!_entries.contains(hole) || _renumbered(page)) return true;
      final from = math.max(page.at, hole.from);
      final to = math.min(page.end, hole.to);
      if (to <= from) {
        _entries.remove(hole);
      } else {
        final lines = page.lines.sublist(from - page.at, to - page.at);
        final entries = _pageEntries(lines);
        _entries.insertAll(_entries.indexOf(hole) + (down ? 0 : 1), entries);
        _indexRuns();
        if (down) {
          hole
            ..from = to
            ..afterId = _lineUuid(lines.last);
        } else {
          hole
            ..to = from
            ..beforeId = _lineUuid(lines.first);
        }
        if (hole.from >= hole.to) _entries.remove(hole);
      }
      _placeRows();
      notifyListeners();
      return true;
    } catch (e) {
      appLog.add('agent chat $tab: missing turns not read (${e.runtimeType})');
      return false;
    }
  }

  /// Loads the message [uuid] and those around it from its page, leaving a
  /// [ChatHole] between it and what was loaded when they do not meet.
  Future<bool> _jump(String uuid) async {
    final AgentHistoryPage page;
    try {
      page = await pages!.jump(sessionId!, uuid);
    } catch (_) {
      return false;
    }
    if (_disposed || _renumbered(page) || page.lines.isEmpty) return false;
    if (page.at < _firstAt) {
      final upTo = math.min(page.end, _firstAt) - page.at;
      final lines = page.lines.sublist(0, upTo);
      final hole = page.end < _firstAt
          ? ChatHole(
              from: page.end,
              to: _firstAt,
              afterId: _lineUuid(lines.last),
              beforeId: _firstId,
            )
          : null;
      _entries.insertAll(0, [..._pageEntries(lines), ?hole]);
      _firstAt = page.at;
      _firstId = _lineUuid(lines.first);
    } else {
      for (final hole in _entries.whereType<ChatHole>().toList()) {
        final from = math.max(page.at, hole.from);
        final to = math.min(page.end, hole.to);
        if (to <= from) continue;
        final lines = page.lines.sublist(from - page.at, to - page.at);
        final i = _entries.indexOf(hole);
        _entries.replaceRange(i, i + 1, [
          if (from > hole.from)
            ChatHole(
              from: hole.from,
              to: from,
              afterId: hole.afterId,
              beforeId: _lineUuid(lines.first),
            ),
          ..._pageEntries(lines),
          if (to < hole.to)
            ChatHole(
              from: to,
              to: hole.to,
              afterId: _lineUuid(lines.last),
              beforeId: hole.beforeId,
            ),
        ]);
      }
    }
    _indexRuns();
    _placeRows();
    notifyListeners();
    return entryOfUuid(uuid) != null;
  }

  /// Makes the conversation a paged one, where it can be: true once it is. A
  /// replay or a history read under way is waited for.
  Future<bool> _paginate() async {
    final read = pages;
    // A held session is read whole, from its transcript.
    if (read == null ||
        hold != null ||
        sessionId == null ||
        !await read.supported()) {
      return false;
    }
    final until = DateTime.now().add(const Duration(seconds: 30));
    while (!_disposed && (_replaying || _gapped)) {
      if (DateTime.now().isAfter(until)) return false;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (_disposed) return false;
    if (!_paged) {
      _gapped = true;
      _historyDone = false;
      await _loadHistory();
    }
    return !_disposed && _paged;
  }

  // Counts those: what was asked for before one is dropped.
  int _epoch = 0;

  /// Forgets what was read and attaches again from nothing.
  void _restart() {
    _epoch++;
    pause();
    _entries.clear();
    _tools.clear();
    _permissions.clear();
    _asks.clear();
    _askHints.clear();
    _uuids.clear();
    _retryCalls.clear();
    _ids.clear();
    _blocks.clear();
    _queued.clear();
    _midTurn.clear();
    _unknown.clear();
    _exits.clear();
    _noticed.clear();
    _noteTasks.clear();
    _rows.clear();
    _reloadNote = null;
    _restoreWaiting.clear();
    _pastReloadNotes.clear();
    _pastRestoreWaiting.clear();
    _subRuns.clear();
    _subHistoryCache.clear();
    _dbAsks.clear();
    _stateEntries.clear();
    _historyUuids.clear();
    _filling.clear();
    _bg = BackgroundTasks();
    _lastSeq = 0;
    _quietFrom = 0;
    _tail = _gapped = _paged = _working = _notSignedIn = false;
    _sleep = _restartWaiting = _lastSent = null;
    _limit = _limitStopped = null;
    _limitRelay = _limitAsked = _dead = false;
    _limitTaken = -1;
    _outbox = const [];
    _outboxSendingId = null;
    _relayOutbox = false;
    _historyDone = true;
    _historyEntries = null;
    _historyPage = null;
    _sessionPrompts = const [];
    _earlierRuns = const [];
    _costUsd = null;
    _tokensIn = _tokensOut = null;
    _catalog = null;
    _backendInfo = BackendInfo.defaultsFor(_initialBackend);
    _appliedEffort = _recommendedEffort = null;
    _ultracode = _ultracodeAsk = null;
    _link = AgentLink.connecting;
    notifyListeners();
    unawaited(connect());
  }

  /// The whole log again, as a device reads it from an older helper: for what
  /// a tail leaves out, as the turn of a scheduled job's old run.
  void showAll() {
    _noTail = true;
    _restart();
  }

  /// What the relay says is still true of the part of its log it left out.
  void _applyState(Map<String, dynamic> ev) {
    _rows.clear();
    _reloadNote = null;
    _restoreWaiting.clear();
    _pastReloadNotes.clear();
    _pastRestoreWaiting.clear();
    Map<String, dynamic>? map(Object? v) =>
        v is Map<String, dynamic> ? v : null;
    List<Map<String, dynamic>> list(Object? v) => [
      if (v is List)
        for (final m in v)
          if (m is Map<String, dynamic>) m,
    ];
    final started = map(ev['started']);
    if (started != null) {
      _claudePath = started['claude_path'] as String?;
      _claudeVersion = started['claude_version'] as String?;
      _claudeDiag = started['diag'] as String?;
    }
    final init = map(ev['init']);
    if (init != null) _stats(init);
    final context = map(ev['context']);
    if (context != null) {
      _stats({'type': 'assistant', 'message': context});
    }
    final status = map(ev['status']);
    if (status != null) _stats(status);
    final rate = map(ev['rate']);
    if (rate != null) _stats(rate);
    final outbox = map(ev['outbox']);
    if (outbox != null) _applyOutbox(outbox);
    // Changes the relay was told of since Claude last said how things stand.
    final settings = map(ev['settings']);
    if (settings != null) {
      _relay('settings_changed', settings);
    }
    final usage = map(ev['usage']);
    if (usage != null) {
      final cost = usage['cost'];
      _stats({
        'type': 'result',
        'total_cost_usd': cost,
        'usage': {
          'input_tokens': usage['input'],
          'output_tokens': usage['output'],
        },
        'modelUsage': {
          '': {'contextWindow': usage['window']},
        },
      }, fromState: true);
    }
    for (final e in list(ev['bg'])) {
      if (e['type'] == 'end_all') {
        _bg.endAll();
      } else {
        _bg.apply(e);
      }
    }
    _settleEndedSubRuns();
    // The sub-agents that run: known, without a row of their own here.
    for (final call in list(ev['calls'])) {
      final content = map(call['message'])?['content'];
      for (final block in list(content)) {
        final id = block['id'];
        final name = block['name'];
        if (block['type'] != 'tool_use' || id is! String || name is! String) {
          continue;
        }
        final run = ChatToolRun(
          id: id,
          name: name,
          input: map(block['input']) ?? {},
        );
        if (run.isSubAgentCall) {
          _tools[id] = run;
          _registerCall(run);
        }
      }
    }
    // Its note is among the rows; the relay says it again once live.
    final restart = map(ev['restart']);
    if (restart != null) _restartWaiting = _deferred(restart);
    final rows = ev['rows'];
    if (rows is List) {
      rows.whereType<Map<String, dynamic>>().forEach(_pastRow);
      _sortPastRows();
    }
    // The asks that wait, and the messages said while a turn ran that are not
    // read yet, as they came.
    for (final item in list(ev['open'])) {
      final message = map(item['message']);
      if (message == null) {
        final at = _entries.length;
        // A database card waits among Claude's own asks.
        final relay = item['relay'];
        relay is String ? _relay(relay, item) : _controlRequest(item);
        _stamp(at, parseStamp(item['_at']));
        continue;
      }
      final id = message['uuid'];
      if (id is! String) continue;
      _midTurn.add(id);
      _retries[id]?.relayed = true;
      final before = _entries.length;
      _content(message, fromRelay: true);
      _stamp(before, parseStamp(message['_at']));
      if (item['queued'] == true) {
        _lifecycle({'command_uuid': id, 'state': 'queued'});
      }
    }
    final availableCommands = map(ev['available_commands']);
    if (availableCommands != null) {
      _applyAvailableCommands(availableCommands['commands']);
    }
    // The message and the init above name a model each: the later of them.
    final model = ev['model'];
    if (model is String) _modelId = model;
    _working = ev['working'] == true;
    _sleep = ev['sleep'] as String?;
    _notSignedIn = ev['not_signed_in'] == true;
    _bgRefused = _bgRefused || ev['bg_refused'] == true;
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
    for (final e in _historyEntries ?? const <ChatEntry>[]) {
      if (_uuids[e] case final id?) _nowKnown(id);
    }
    final page = _historyPage;
    if (page != null) return _mergePage(page);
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
    _pruneReloadWaiters();
  }

  /// The entries of transcript [lines], what is on show left as it is. [onto]
  /// keeps the calls known, so that a result among the lines goes to its own.
  List<ChatEntry> _parse(List<String> lines, {bool onto = false}) {
    final saved = List<ChatEntry>.of(_entries);
    final savedTools = Map.of(_tools);
    _entries.clear();
    if (!onto) _tools.clear();
    _onto = onto;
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
    if (!onto) {
      _tools
        ..clear()
        ..addAll(savedTools);
    }
    _onto = false;
    return parsed;
  }

  bool _onto = false;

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
      if (type == 'system') {
        _bg.apply(ev);
        final sub = ev['subtype'];
        if (sub == 'task_notification' ||
            sub == 'task_updated' ||
            sub == 'background_tasks_changed') {
          _settleEndedSubRuns();
        }
      }
    }
    final uuid = ev['uuid'];
    // Said by the log after a page already brought it: it is on show.
    if (!direct && !transcript && _historyUuids.contains(uuid)) {
      _stats(ev);
      return;
    }
    final before = _entries.length;
    _dispatch(ev, fromRelay: fromRelay, transcript: transcript);
    if (uuid is String && uuid.isNotEmpty) {
      var n = 0;
      for (var i = before; i < _entries.length; i++) {
        final e = _entries[i];
        // An entry taken up from the queue keeps its own message's.
        if (_uuids.containsKey(e)) continue;
        _uuids[e] = uuid;
        if (n > 0) _blocks[e] = n;
        n++;
      }
    }
    final retryOf = ev['jeansh_retry_of'];
    if (retryOf is String && retryOf.isNotEmpty) {
      for (var i = before; i < _entries.length; i++) {
        final e = _entries[i];
        if (e is ChatSaid && e.mine) _retryCalls[e] = retryOf;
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

  /// The slash commands this session's own init event or host listing
  /// provided, for the box's menu: null until known.
  List<SlashCommand>? get slashCommands => _slashCommands;
  List<SlashCommand>? _slashCommands;

  /// Error from the last wake / slash-command fetch, if any.
  String? get slashCommandsError => _slashCommandsError;
  String? _slashCommandsError;

  String? _wakeAsk;
  bool _commandsLoading = false;

  /// Whether slash commands are currently being loaded from the host.
  bool get loadingSlashCommands => _commandsLoading;

  /// Ensures slash commands are loaded from the host. When [slashCommands] is
  /// not yet populated (or [refresh] is true), sends `jeansh_wake` so a
  /// sleeping agent wakes, emits its command list, and sleeps again after
  /// `--idle` if no prompt is sent.
  bool requestSlashCommands({bool refresh = false}) {
    if (!refresh && _slashCommands != null) return true;
    if (_commandsLoading && _wakeAsk != null) return true;
    if (_dead) {
      _commandsLoading = false;
      _slashCommandsError = 'The agent has exited.';
      notifyListeners();
      return false;
    }
    if (!canChange) {
      _commandsLoading = false;
      _slashCommandsError = 'Not attached to the agent yet.';
      notifyListeners();
      return false;
    }
    final rid = 'jeansh-$device-wake-${++_changeCount}';
    final sent = _write({
      'type': 'jeansh_wake',
      'request_id': rid,
      if (refresh) 'refresh': true,
    });
    if (!sent) {
      _commandsLoading = false;
      _slashCommandsError = 'Not attached to the agent yet.';
      notifyListeners();
      return false;
    }
    _wakeAsk = rid;
    _commandsLoading = true;
    _slashCommandsError = null;
    notifyListeners();
    return true;
  }

  void _applyAvailableCommands(Object? raw) {
    final parsed = SlashCommand.fromAvailableCommands(
      raw,
      backend: _backendInfo.backend,
    );
    if (parsed == null) return;
    _slashCommands = parsed;
    _wakeAsk = null;
    _commandsLoading = false;
    _slashCommandsError = null;
  }

  double? get costUsd => _costUsd;
  double? _costUsd;
  int? get tokensIn => _tokensIn;
  int? get tokensOut => _tokensOut;
  int? _tokensIn;
  int? _tokensOut;
  ChatQuota? get quota => _quota;
  ChatQuota? _quota;

  void _stats(Map<String, dynamic> ev, {bool fromState = false}) {
    switch (ev['type']) {
      case 'system' when ev['subtype'] == 'init' || ev['subtype'] == 'status':
        final cwd = ev['cwd'];
        if (cwd is String && cwd.isNotEmpty) _folder = cwd;
        final model = ev['model'];
        if (model is String && model.isNotEmpty) _modelId = model;
        _permission =
            ChatPermission.reported(ev['permissionMode']) ?? _permission;
        if (ev['subtype'] == 'init') {
          final initCommands = SlashCommand.fromInit(ev);
          if (initCommands != null) {
            _slashCommands = SlashCommand.merge(_slashCommands, initCommands);
            _wakeAsk = null;
            _commandsLoading = false;
            _slashCommandsError = null;
          }
          final can = ev['capabilities'];
          if (can is List) {
            _claudeSendNow = can.contains('interrupt_send_now_v1');
            _claudeTakeBack = can.contains('msg_lifecycle_v1');
          }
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
        if (response is Map) _takeBackAnswered(response);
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
        var resultTokens = 0;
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
          resultTokens = input + output;
          if (resultTokens > 0) {
            _tokensIn = (_tokensIn ?? 0) + input;
            _tokensOut = (_tokensOut ?? 0) + output;
          }
        }
        final usages = ev['modelUsage'];
        int? window;
        String? usageModel;
        if (usages is Map) {
          for (final entry in usages.entries) {
            final u = entry.value;
            if (u is Map && u['contextWindow'] is int) {
              final w = u['contextWindow'] as int;
              if (w > 0) {
                window = w;
                if (entry.key is String && (entry.key as String).isNotEmpty) {
                  usageModel = entry.key as String;
                }
                break;
              }
            }
          }
        }
        final c = _context;
        if (c != null) {
          if (window != null && window > 0) {
            _context = ChatContext(
              tokens: c.tokens,
              model: c.model ?? usageModel ?? _modelId,
              reportedWindow: window,
            );
          }
        } else if (!fromState && resultTokens > 0) {
          final model = usageModel ?? _modelId;
          if (!(model?.startsWith('<') ?? false)) {
            _context = ChatContext(
              tokens: resultTokens,
              model: model,
              reportedWindow: window,
            );
          }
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
      _endTurn();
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
        _assistant(ev, transcript: transcript);
      case 'user':
        _user(ev, fromRelay: fromRelay, transcript: transcript);
      case 'system':
        // Every turn opens with init, also one Claude starts by itself when a
        // background task ends.
        if (!transcript && ev['subtype'] == 'init') _working = true;
        if (ev['subtype'] == 'permission_denied') {
          final id = ev['tool_use_id'];
          if (id is String) {
            _cliDeniedCalls.add(id);
            final run = _tools[id];
            if (run != null && run.failed) {
              run.denied = true;
              _justRefused.remove(run);
              _turnTextDenied.remove(run);
            }
          }
        }
        if (ev['subtype'] == 'task_notification') {
          final id = ev['task_id'];
          if (id is String) _note(_bg.byId(id));
        }
      case 'result':
        _reconcileDenials(ev);
        // The turn that ran a retry's words is over: one that did not wait
        // for a later turn reached Claude.
        _retries.removeWhere(
          (uuid, retry) => retry.relayed && !_midTurn.contains(uuid),
        );
        _endTurn();
        _working = false;
        _stopAsk = null;
        _entries.addAll(_resultRows(ev));
      case 'control_request':
        _controlRequest(ev);
      case 'control_cancel_request':
        _controlCancel(ev['request_id']);
    }
  }

  /// A shell command that may have moved Claude's shell, or a tool that moves
  /// the session.
  static final _moves = RegExp(r'(^|[;&|(\n{]\s*)(cd|pushd|popd)(\s|$|;)');

  static bool _movesFolder(ChatToolRun run) => switch (run.name) {
    'Bash' => _moves.hasMatch('${run.input['command'] ?? ''}'),
    'EnterWorktree' || 'ExitWorktree' => true,
    _ => false,
  };

  void _assistant(Map<String, dynamic> ev, {required bool transcript}) {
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
          // A page reaching back over what is loaded says the call again: the
          // one on show keeps its place and takes the result.
          if (_onto && _tools.containsKey(id)) continue;
          final run = ChatToolRun(id: id, name: name, input: input)
            ..folder = ev['cwd'] is String
                ? ev['cwd'] as String
                : (transcript ? null : _folder);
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
    _entries.add(_taskRow(task));
  }

  /// The row a background task's end leaves.
  ChatNotice _taskRow(BackgroundTask task) {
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
    return entry;
  }

  static String _cut(String s) {
    final one = s.replaceAll(RegExp(r'\s*\n\s*'), ' ');
    return one.length > 300 ? '${one.substring(0, 300)}…' : one;
  }

  /// A `<task-notification>` a transcript keeps as a user line: the row
  /// [_note] makes of the event, for the history a gap is read from.
  bool _transcriptNotice(String text, DateTime? at) {
    final n = TaskNotificationText.parse(text);
    if (n == null) return false;
    final known = _bg.byId(n.taskId);
    // The end of an earlier run says nothing of the one that runs now.
    final since = known?.startedAt;
    if (known != null &&
        known.running &&
        at != null &&
        since != null &&
        at.isBefore(since)) {
      return true;
    }
    final task = known != null && !known.running
        ? known
        : _bg.apply(n.asEvent());
    if (task != null) _settleSubRun(task);
    _note(task);
    return true;
  }

  void _placeReloadNote(ChatNotice note) {
    _pruneReloadWaiters();
    if (_restoreWaiting.isNotEmpty) {
      final card = _restoreWaiting.removeAt(0);
      final idx = _entries.indexOf(card);
      _timeOf[note] ??= _timeOf[card] ?? _eventAt;
      _ids[note] ??= 's:$_eventSeq:0';
      _entries.insert(idx, note);
      _insertedReload = true;
      _reloadNote = null;
      return;
    }
    _entries.add(note);
    _reloadNote = note;
  }

  void _pruneReloadWaiters() {
    _restoreWaiting.removeWhere((r) => !_entries.contains(r));
    _pastReloadNotes.removeWhere((n) => !_entries.contains(n));
    _pastRestoreWaiting.removeWhere((r) => !_entries.contains(r));
    if (_reloadNote != null && !_entries.contains(_reloadNote)) {
      _reloadNote = null;
    }
  }

  /// The card for what a reload stopped, updated in place. A [past] one, read
  /// long after, leaves what claude was asked to the transcript.
  void _restore(Map<String, dynamic> ev, {bool past = false}) {
    final id = ev['id'], items = ev['items'];
    if (id is! String || items is! List) return;
    var card = _entries.whereType<ChatRestore>().where((c) => c.id == id);
    final r = card.isEmpty ? ChatRestore(id) : card.first;
    if (card.isEmpty) {
      _entries.add(r);
      if (!past) {
        if (_reloadNote != null) {
          _reloadNote = null;
        } else {
          _restoreWaiting.add(r);
        }
      }
    }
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
    if (past) return;
    final asked = ev['asked'];
    if (asked is String && !r.asked) {
      r.asked = true;
      _entries.add(ChatAsked(asked));
    }
    // Claude's turn for it is under way, and Stop can end it.
    if (!_replaying && r.phase == 'asking') _working = true;
  }

  /// The notes a turn's end leaves: who it answered, or how it failed.
  List<ChatNotice> _resultRows(Map<String, dynamic> ev) {
    final origin = ev['origin'];
    final result = ev['result'];
    final from = origin is Map ? origin['name'] : null;
    return [
      // A turn another Claude session started by messaging this agent.
      if (origin is Map && origin['kind'] == 'peer')
        ChatNotice(
          from is String && from.trim().isNotEmpty
              ? 'Answered a message from ${from.trim()}, another Claude '
                    'session.'
              : 'Answered a message from another Claude session.',
        ),
      if (ev['is_error'] == true &&
          ev['subtype'] != 'success' &&
          result is String &&
          result.isNotEmpty)
        ChatNotice(_clean(result), failed: true),
    ];
  }

  void _user(
    Map<String, dynamic> ev, {
    required bool fromRelay,
    required bool transcript,
  }) {
    final message = ev['message'];
    if (message is! Map<String, dynamic>) return;
    final content = message['content'];
    // Live, the relay says whose a message is; a transcript only by the words.
    final by = fromRelay ? ev['_by'] : null;
    if (content is String) {
      _notRefused(content);
      if (fromRelay || transcript) {
        if (transcript &&
            _transcriptNotice(content, parseStamp(ev['timestamp']))) {
          return;
        }
        if (transcript && _interruptedLine(content)) return;
        if (_localCommand(content)) return;
        if (_relaySaid(content, by: by, transcript: transcript)) return;
        if (content.startsWith(restoreAskPrefix)) {
          _entries.add(ChatAsked(content));
        } else if (content.trim().isNotEmpty) {
          _entries.add(ChatSaid(content, mine: true)..past = transcript);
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
          if (t is String &&
              transcript &&
              _transcriptNotice(t, parseStamp(ev['timestamp']))) {
            continue;
          }
          if (t is String && transcript && _interruptedLine(t)) continue;
          if (t is String && mine && _localCommand(t)) continue;
          if (t is String &&
              mine &&
              _relaySaid(t, by: by, transcript: transcript)) {
            continue;
          }
          if (t is String && mine && t.startsWith(restoreAskPrefix)) {
            _entries.add(ChatAsked(t));
            continue;
          }
          if (t is String && t.trim().isNotEmpty && mine) {
            _entries.add(
              ChatSaid(t, mine: true, pictures: pictures)..past = transcript,
            );
            pictures = const [];
          }
        case 'tool_result':
          final id = block['tool_use_id'];
          if (id is! String) continue;
          final raw = toolResultRawText(block['content']);
          final result = truncateToolResult(raw);
          final run = _tools[id];
          if (run != null) {
            final first = !run.done;
            final outcome = ToolOutcome.read(
              result,
              isError: block['is_error'] == true,
            );
            run
              ..rawResult = result
              ..result = outcome.text
              ..pictures = toolResultPictures(block['content'])
              ..skipped = outcome.skipped
              ..dbResult = parseDbToolResult(
                run.name,
                raw,
                failed: outcome.failed,
                skipped: outcome.skipped,
              );
            final metaDenied = toolResultMetaDenied(ev, id);
            final localDenied = _deniedCalls.contains(id);
            final cliDenied = _cliDeniedCalls.contains(id);
            run.failed = outcome.failed;
            run.denied =
                run.failed &&
                (localDenied ||
                    cliDenied ||
                    (metaDenied ?? looksDenied(result)));
            if (run.denied &&
                !localDenied &&
                !cliDenied &&
                metaDenied != true) {
              _justRefused.add(run);
              _turnTextDenied.add(run);
            }
            if (first && !transcript) _toldSubAgent(run);
            // The next init says where the shell is now; until then a call
            // is not taken for one made where it was.
            if (first && !transcript && !run.failed && _movesFolder(run)) {
              _folder = '${_folder ?? ''}>${run.id}';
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

  /// A message passed on to a sub-agent stands in its conversation where it
  /// was passed on; its transcript says later where it was read. A page of the
  /// transcript is out of that order.
  void _toldSubAgent(ChatToolRun run) {
    final isAgy = run.name == 'send_message';
    final to = isAgy ? run.input['Recipient'] : run.input['to'];
    final message = isAgy ? run.input['Message'] : run.input['message'];
    if ((!isAgy && run.name != 'SendMessage') ||
        to is! String ||
        message is! String ||
        run.failed ||
        undelivered(run)) {
      return;
    }
    final task = _bg.byId(to);
    final call = task?.toolUseId;
    if (task == null || !task.isSubAgent || call == null) return;
    final norm = normalTold(message);
    var sent = 0;
    for (final e in _entries) {
      if (e is! ChatToolRun) continue;
      final eAgy = e.name == 'send_message';
      if (!eAgy && e.name != 'SendMessage') continue;
      final eTo = eAgy ? e.input['Recipient'] : e.input['to'];
      final eMsg = eAgy ? e.input['Message'] : e.input['message'];
      if (eTo == to &&
          eMsg is String &&
          e.done &&
          !e.failed &&
          !undelivered(e) &&
          normalTold(eMsg) == norm) {
        sent++;
      }
      if (identical(e, run)) break;
    }
    if (sent == 0) sent = 1;
    final sub = _subRun(call);
    if ((!_gapped || _replaying) && sub.toldCount(norm) >= sent) return;
    sub.tell(message);
  }

  /// The rows of a message that is jeansh-agent's own and not the user's:
  /// true when [text] was one. A message from another device stays theirs,
  /// whatever it reads.
  bool _relaySaid(String text, {Object? by, required bool transcript}) {
    if (!transcript && by != 'jeansh') return false;
    var rows = relayRows(text);
    // A wakeup's prompt that went unmarked: a slash command, or an older
    // helper's.
    if (by == 'jeansh') {
      rows ??= [ChatNotice('Scheduled wakeup', details: text)];
    }
    if (rows == null) return false;
    _entries.addAll(rows);
    return true;
  }

  static const _interrupted = 'Interrupted';
  static const _interruptMark = '[Request interrupted by user';

  /// Calls marked refused by their result's words alone since Claude last
  /// spoke: a stopped turn's results read like a refusal and are none.
  final List<ChatToolRun> _justRefused = [];

  /// Calls in the current turn marked refused by their result's words alone
  /// (no local deny, no `system/permission_denied`, no `tool_result_meta`
  /// reject). Reconciled against `result.permission_denials` at turn end so
  /// older CLIs without `tool_result_meta` cannot turn spoofed command output
  /// into a refusal row.
  final List<ChatToolRun> _turnTextDenied = [];

  /// Uses the turn result's authoritative `permission_denials` list (when
  /// present) to confirm genuine denials and clear false positives guessed
  /// from tool output text alone.
  void _reconcileDenials(Map<String, dynamic> ev) {
    final raw = ev['permission_denials'];
    if (raw is List) {
      final deniedIds = <String>{
        for (final item in raw)
          if (item is Map && item['tool_use_id'] is String)
            item['tool_use_id'] as String,
      };
      for (final id in deniedIds) {
        _cliDeniedCalls.add(id);
        final run = _tools[id];
        if (run != null && run.failed && !run.denied) {
          run.denied = true;
          _justRefused.remove(run);
        }
      }
      for (final run in _turnTextDenied) {
        if (!deniedIds.contains(run.id) &&
            !_deniedCalls.contains(run.id) &&
            !_cliDeniedCalls.contains(run.id)) {
          run.denied = false;
        }
      }
    }
    _turnTextDenied.clear();
  }

  /// Claude Code's line after a stopped turn's results: nothing there was
  /// refused, so nothing there is offered a retry.
  void _notRefused(String text) {
    if (!text.startsWith(_interruptMark)) return;
    for (final run in _justRefused) {
      run.denied = false;
      _turnTextDenied.remove(run);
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

  void _controlRequest(Map<String, dynamic> ev, {bool past = false}) {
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
    final existing = _permissions[id];
    if (existing != null &&
        existing.pending &&
        (callId == null || existing.toolUseId == callId)) {
      return;
    }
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
    if (past) return;
    // The retry of a call the user allowed after it was refused: answered at
    // once, as they chose, and only the one time.
    _grants.removeWhere((_, g) => DateTime.now().difference(g.at) > _grantLife);
    final grant = _grants.remove(callKey(card.tool, card.input));
    if (grant != null) {
      // The rules the user was shown, not the ones this request suggests.
      allow(card, scope: grant.scope, rules: grant.rules);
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
