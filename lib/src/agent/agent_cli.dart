import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:grpc/grpc.dart' show GrpcError, StatusCode;

import '../db/ai/db_identity.dart';
import '../poll_round.dart';
import '../session/terminal_session.dart' show CommandChannel;

import 'agent_grpc_client.dart';
import 'agent_history.dart';
import 'agent_import.dart' show ImportGroup, parseImportList;
import 'agent_jobs.dart';
import 'agent_outbox.dart';
import 'agent_peers.dart';
import 'agent_program.dart';
import 'agent_schedules.dart';
import 'agent_search.dart' show AgentHit;
import 'proto/wren_agent.pb.dart' as pb;
import 'workspace.dart';

/// jeansh-agent said no, or nothing sensible.
class AgentCliException implements Exception {
  const AgentCliException(this.message, {this.code, this.saved = false});
  final String message;

  /// What went wrong, for the app to act on: [helperTooOld], or null.
  final String? code;

  /// The helper kept what was asked for, to apply once the agent is reloaded.
  final bool saved;

  /// The agent's relay is older than the command: a reload brings it up.
  static const helperTooOld = 'helper_too_old';

  /// A stop that was to cut nothing off would have: the agent is working.
  static const busy = 'agent_busy';

  /// `import adopt` found the session running somewhere else.
  static const sessionLive = 'session_live';
  @override
  String toString() => message;
}

/// Whether a Claude session is alive on the host: claude refuses to resume one
/// that runs in the background elsewhere.
class ClaudeSessionStatus {
  const ClaudeSessionStatus({
    this.found = false,
    this.live = false,
    this.busy = false,
    this.id = '',
  });
  final bool found;
  final bool live;
  final bool busy;

  /// The background id `claude stop` takes; empty for a session in a terminal.
  final String id;
}

/// The workspace on the host changed since it was read: reload it.
class WorkspaceConflict extends AgentCliException {
  const WorkspaceConflict(this.updated)
    : super('The workspace was changed from another device.');

  /// What the host has now.
  final String updated;
}

/// One agent backend reported by `jeansh-agent backends`.
class HostBackend {
  const HostBackend({
    required this.id,
    required this.name,
    required this.available,
    this.path = '',
    this.baseUrl = '',
    this.defaultModel = '',
    this.kind = '',
  });

  final String id;
  final String name;
  final bool available;
  final String path;
  final String baseUrl;
  final String defaultModel;
  final String kind;

  /// Legacy fallback when the host helper does not support `jeansh-agent
  /// backends`: Claude alone, assumed available.
  static const List<HostBackend> legacyDefault = [
    HostBackend(id: AgentBackend.claude, name: 'Claude', available: true),
  ];

  static HostBackend? fromJson(Object? json) {
    if (json is! Map) return null;
    final rawId = json['id'];
    if (rawId is! String || rawId.isEmpty) return null;
    final name = json['name'];
    final path = json['path'];
    final baseUrl = json['base_url'];
    final defaultModel = json['default_model'];
    final kind = json['kind'];
    return HostBackend(
      id: rawId,
      name: name is String && name.isNotEmpty
          ? name
          : AgentBackend.label(rawId),
      available: json['available'] == true,
      path: path is String ? path : '',
      baseUrl: baseUrl is String ? baseUrl : '',
      defaultModel: defaultModel is String ? defaultModel : '',
      kind: kind is String ? kind : '',
    );
  }

  /// Resolves a user-facing label for [backendId], preferring a discovered
  /// host backend's display name when present.
  static String labelFor(String backendId, Iterable<HostBackend>? backends) {
    if (backends != null) {
      for (final b in backends) {
        if (b.id == backendId && b.name.isNotEmpty) return b.name;
      }
    }
    return AgentBackend.label(backendId);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is HostBackend &&
          id == other.id &&
          name == other.name &&
          available == other.available &&
          path == other.path &&
          baseUrl == other.baseUrl &&
          defaultModel == other.defaultModel &&
          kind == other.kind);

  @override
  int get hashCode =>
      Object.hash(id, name, available, path, baseUrl, defaultModel, kind);
}

/// One custom API provider stored on a host via `jeansh-agent providers`.
/// Never carries the raw API key.
class ApiProvider {
  const ApiProvider({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.defaultModel = '',
    this.kind = kindAnthropic,
    this.hasKey = false,
  });

  static const kindAnthropic = 'anthropic';
  static const kindOpenAIHttp = 'openai-http';

  final String id;
  final String name;
  final String baseUrl;
  final String defaultModel;
  final String kind;
  final bool hasKey;

  bool get isOpenAIHttp => kind == kindOpenAIHttp;

  String get backendId => isOpenAIHttp
      ? '${AgentBackend.openAIHttpPrefix}$id'
      : '${AgentBackend.claudeApiPrefix}$id';

  static ApiProvider? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    final baseUrl = json['base_url'];
    if (id is! String || id.isEmpty) return null;
    if (name is! String || name.isEmpty) return null;
    if (baseUrl is! String || baseUrl.isEmpty) return null;
    return ApiProvider(
      id: id,
      name: name,
      baseUrl: baseUrl,
      defaultModel: json['default_model'] is String
          ? json['default_model'] as String
          : '',
      kind: json['kind'] is String && (json['kind'] as String).isNotEmpty
          ? json['kind'] as String
          : 'anthropic',
      hasKey: json['has_key'] == true,
    );
  }
}

/// Payload sent over stdin to `jeansh-agent providers set`. Never placed on a
/// command line or logged.
class ApiProviderInput {
  const ApiProviderInput({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.apiKey = '',
    this.clearKey = false,
    this.defaultModel = '',
    this.kind = 'anthropic',
  });

  final String id;
  final String name;
  final String baseUrl;
  final String apiKey;
  final bool clearKey;
  final String defaultModel;
  final String kind;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'base_url': baseUrl,
    if (apiKey.isNotEmpty) 'api_key': apiKey,
    if (clearKey) 'clear_key': true,
    if (defaultModel.isNotEmpty) 'default_model': defaultModel,
    'kind': kind,
  };
}

/// Persistent host daemon status returned by `jeansh-agent daemon status`.
class DaemonStatus {
  const DaemonStatus({
    required this.running,
    this.pid = 0,
    this.version = '',
    this.socket = '',
    this.serviceManager = '',
    this.serviceInstalled,
    this.servicePath = '',
    this.tabCount = 0,
  });

  final bool running;
  final int pid;
  final String version;
  final String socket;

  /// `"launchd"`, `"systemd"`, `"detached"`, or `""`.
  final String serviceManager;

  /// Whether the OS service unit (LaunchAgent plist or systemd user unit) is
  /// currently installed/enabled; `null` when an older helper omits it.
  final bool? serviceInstalled;
  final String servicePath;
  final int tabCount;

  String get serviceLabel => switch (serviceManager) {
    'launchd' => 'LaunchAgent',
    'systemd' => 'systemd',
    'detached' => 'Detached',
    _ => 'Background service',
  };

  factory DaemonStatus.fromJson(Map<String, dynamic> json) {
    final tabs = json['tabs'];
    return DaemonStatus(
      running: json['running'] == true,
      pid: json['pid'] is num ? (json['pid'] as num).toInt() : 0,
      version: json['version'] is String ? json['version'] as String : '',
      socket: json['socket'] is String ? json['socket'] as String : '',
      serviceManager: json['service_manager'] is String
          ? json['service_manager'] as String
          : '',
      serviceInstalled: json['service_installed'] is bool
          ? json['service_installed'] as bool
          : null,
      servicePath: json['service_path'] is String
          ? json['service_path'] as String
          : '',
      tabCount: tabs is List ? tabs.length : 0,
    );
  }
}

/// One agent as `jeansh-agent list` tells it.
class AgentInfo {
  const AgentInfo({
    required this.ws,
    required this.tab,
    required this.state,
    this.session,
    this.forkOf,
    this.idleSecs = 900,
    this.idleSet = '',
    this.bg = 0,
    this.cron = 0,
    this.sleepAt = 0,
    this.restartPending = '',
    this.turn,
    this.asking = 0,
    this.spoken,
    this.needsReload = false,
    this.jobs = 0,
    this.nextRun = 0,
    this.limit = '',
    this.limitAt = 0,
    this.backend = AgentBackend.defaultId,
    this.row = '',
  });
  final String ws;
  final String tab;

  /// The host's own row of the list: two readings say the same when it is, a
  /// field added later included.
  final String row;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AgentInfo && row.isNotEmpty && row == other.row);

  @override
  int get hashCode => row.isEmpty ? identityHashCode(this) : row.hashCode;

  /// `running`, `sleeping` or `exited`.
  final String state;
  final String? session;

  /// Source session id while a forked agent has not yet received its own id.
  final String? forkOf;

  /// What it sleeps after, in seconds (0 never), and its own setting ("" when
  /// it follows the host's).
  final int idleSecs;
  final String idleSet;

  /// What holds it awake: background tasks and scheduled jobs; when it will
  /// sleep (unix ms, 0 when something holds it or it never does); and a
  /// permission mode waiting for them to finish.
  final int bg;
  final int cron;
  final int sleepAt;
  final String restartPending;

  /// Whether a turn is running now; null when the host's agent does not say
  /// (one started by an older jeansh-agent).
  final bool? turn;

  /// Permission asks nobody has answered.
  final int asking;

  /// Whether the agent has any conversation messages yet; null when unknown.
  final bool? spoken;

  /// Its relay runs a helper too old to take the one on the host's disk by
  /// itself: stopping and starting it does.
  final bool needsReload;

  /// Commands running under the host's supervisor, which stopping the agent
  /// stops.
  final int jobs;

  /// When its soonest scheduled job runs next, unix milliseconds; 0 when
  /// there is none or the helper does not say.
  final int nextRun;

  /// What the plan's usage limit cut off: `waiting` until [limitAt] (unix
  /// milliseconds), else why it does not go on by itself; "" with nothing.
  final String limit;
  final int limitAt;

  /// Which backend runs this agent (`claude` or `agy`).
  final String backend;
}

/// Quotes [value] as one argument for `sh`.
String agentQuote(String value) => "'${value.replaceAll("'", r"'\''")}'";

/// The program on the host: every command, as a line to run on an exec
/// channel. Pure strings, so a test reads exactly what would be sent.
class AgentCommands {
  const AgentCommands._();

  static const program = agentProgramToken;

  static String wsList() => '$program ws list';

  /// `claude auth login` (or `agy login --no-browser` when [backend] is
  /// [AgentBackend.agy]) on the host: what is typed goes in on stdin, and
  /// closing the channel stops it.
  static String login({String backend = AgentBackend.defaultId}) {
    final normalized = AgentBackend.normalize(backend);
    if (normalized == AgentBackend.agy) {
      return '$program login --backend ${agentQuote(normalized)}';
    }
    return '$program login';
  }

  /// The database questions' channel (#548); an old agent has no such verb.
  static String dbBridge(String label) =>
      '$program db-bridge --label ${agentQuote(label)}';
  static String dbGrants(String ws) =>
      '$program db grants --ws ${agentQuote(ws)}';

  /// The grant goes in on stdin, as [wsPut]'s body does.
  static String dbGrant(String ws, String? tab, String grant) =>
      'printf %s ${agentQuote(grant)} | $program db grant --ws '
      '${agentQuote(ws)}${tab == null ? '' : ' --tab ${agentQuote(tab)}'}';
  static String dbRevoke(String ws, String? tab, String fp) =>
      '$program db revoke --ws ${agentQuote(ws)}'
      '${tab == null ? '' : ' --tab ${agentQuote(tab)}'}'
      ' --fp ${agentQuote(fp)}';

  /// The body goes through printf into stdin: an exec channel has no way to
  /// say end-of-input, which `ws put` reads to.
  static String wsPut(String id, String body, {String? ifUpdated}) =>
      'printf %s ${agentQuote(body)} | $program ws put ${agentQuote(id)}'
      '${ifUpdated == null ? '' : ' --if-updated ${agentQuote(ifUpdated)}'}';
  static String wsDelete(String id) => '$program ws delete ${agentQuote(id)}';

  static String wsPref(String ws, WorkspaceChange change, String project) =>
      '$program ws pref ${agentQuote(ws)} ${change.word} '
      '${agentQuote(project)}';
  static String list([String? ws]) =>
      '$program list${ws == null ? '' : ' --ws ${agentQuote(ws)}'}';

  /// With [reload], jobs run on and what else stops is written down for the
  /// agent started next to start again. With [ifIdle] a working agent is not
  /// stopped.
  static String stop(
    String ws,
    String tab, {
    bool reload = false,
    bool ifIdle = false,
  }) =>
      '$program stop --ws ${agentQuote(ws)} --tab ${agentQuote(tab)}'
      '${reload ? ' --reload' : ''}'
      '${ifIdle ? ' --if-idle' : ''}';

  static String _job(String op, String ws, String tab) =>
      '$program jobs $op --ws ${agentQuote(ws)} --tab ${agentQuote(tab)}';

  static String jobsList(String ws, String tab) => _job('list', ws, tab);

  static String jobStop(String ws, String tab, String id) =>
      '${_job('stop', ws, tab)} --id ${agentQuote(id)}';

  static String jobTail(String ws, String tab, String id, {int lines = 20}) =>
      '${_job('tail', ws, tab)} --id ${agentQuote(id)} --lines $lines';

  /// A new agent when [resume] is null, else the saved session brought back.
  /// Only passes `--backend` when [backend] is non-default (`!= 'claude'`),
  /// keeping older `jeansh-agent` binaries working seamlessly.
  static String start({
    required String ws,
    required String tab,
    required String cwd,
    required String name,
    String? model,
    String? permissionMode,
    String? effort,
    String? resume,
    bool fork = false,
    String? via,
    String? backend,
  }) =>
      '$program start --ws ${agentQuote(ws)} --tab ${agentQuote(tab)}'
      ' --cwd ${agentQuote(cwd)} --name ${agentQuote(name)}'
      '${backend == null || backend.isEmpty || backend == AgentBackend.defaultId ? '' : ' --backend ${agentQuote(backend)}'}'
      '${model == null || model.isEmpty ? '' : ' --model ${agentQuote(model)}'}'
      '${permissionMode == null || permissionMode.isEmpty ? '' : ' --permission-mode ${agentQuote(permissionMode)}'}'
      '${effort == null || effort.isEmpty ? '' : ' --effort ${agentQuote(effort)}'}'
      '${resume == null ? '' : ' --resume ${agentQuote(resume)}'}'
      // Where the relay is started from (see jeansh-agent's `--via`).
      '${via == null || via.isEmpty ? '' : ' --via ${agentQuote(via)}'}'
      // A copy of a session that runs elsewhere, under an id of its own.
      '${fork ? ' -- --fork-session' : ''}';

  /// The helper's version and what it can do (`features`).
  static String get version => '$program version';

  /// The agent backends installed (or missing) on the host.
  static String backends() => '$program backends';

  /// Custom Anthropic-compatible API providers stored on the host.
  static String providersList() => '$program providers list';

  /// Writes a custom API provider; JSON payload (including api_key) goes
  /// strictly on stdin, NEVER in argv.
  static String providersSet() => '$program providers set';

  static String providersRemove(String id) =>
      '$program providers remove --id ${agentQuote(id)}';

  /// A verb of the history index; [args] are its flags, already quoted.
  static String history(String verb, String session, [String args = '']) =>
      '$program history $verb --session ${agentQuote(session)}$args';

  /// The conversation of a Claude session, as the lines of its transcript.
  static String transcript(String session) =>
      '$program transcript --session ${agentQuote(session)}';

  static String prompts(String ws, String tab) =>
      '$program prompts --ws ${agentQuote(ws)} --tab ${agentQuote(tab)}';

  /// A picture a message carried, too big to be echoed, by its `ref`.
  static String picture(String ref) =>
      '$program picture --ref ${agentQuote(ref)}';

  /// The idle time of every agent that has none of its own; [value] is
  /// `5m`, `1h`, `never`…
  static String idleDefault(String value) =>
      '$program idle --default ${agentQuote(value)}';

  /// One agent's own idle time; `default` makes it follow the host again.
  static String idleSet(String ws, String tab, String value) =>
      '$program idle --ws ${agentQuote(ws)} --tab ${agentQuote(tab)}'
      ' --set ${agentQuote(value)}';

  /// The host's idle time and whether anyone set it.
  static String idleShow() => '$program idle';

  /// The host's "continue when the usage limit resets", set first where [on]
  /// is given.
  static String limit([bool? on]) => on == null
      ? '$program limit'
      : '$program limit --default ${on ? 'on' : 'off'}';

  /// The end of a background task's output, by ids alone: the helper looks
  /// the file up in Claude's own task folder and takes no path.
  static String taskTail(String session, String task, {int lines = 20}) =>
      '$program tasktail --session ${agentQuote(session)}'
      ' --task ${agentQuote(task)} --lines $lines';

  /// A background task's output as it is written, ending with the task: the
  /// helper asks the agent's relay whether it still runs. By ids alone.
  static String taskFollow(
    String ws,
    String tab,
    String session,
    String task, {
    int lines = 20,
  }) =>
      '$program taskfollow --session ${agentQuote(session)}'
      ' --task ${agentQuote(task)} --ws ${agentQuote(ws)}'
      ' --tab ${agentQuote(tab)} --lines $lines';

  /// Who an agent messaged and who messaged it, read from its transcript.
  static String peers(String ws, String tab) =>
      '$program peers --ws ${agentQuote(ws)} --tab ${agentQuote(tab)}';

  /// What an agent and one session said to each other, whole: the session the
  /// line [of] is a message with, else the one called [name].
  static String peerMessages(
    String ws,
    String tab, {
    required String of,
    required String name,
  }) =>
      '$program peermessages --ws ${agentQuote(ws)} --tab ${agentQuote(tab)}'
      ' --of ${agentQuote(of)} --name ${agentQuote(name)}';

  /// An agent's scheduled jobs and their runs, as its relay last wrote them.
  static String schedules(String ws, String tab) =>
      '$program schedules --ws ${agentQuote(ws)} --tab ${agentQuote(tab)}';

  /// A session's sub-agents, a line each, as Chat mode's listing prints them.
  static String subAgents(String session) =>
      '$program subagents --session ${agentQuote(session)}';

  /// The conversation of one sub-agent of a session, by its file name.
  static String subAgent(String session, String file) =>
      '$program subagent --session ${agentQuote(session)}'
      ' --file ${agentQuote(file)}';

  /// Whether a Claude or Antigravity session is still alive on the host.
  static String importStatus(String session, {String? backend}) =>
      '$program import status --session ${agentQuote(session)}'
      '${backend == null || backend.isEmpty ? '' : ' --backend ${agentQuote(backend)}'}';

  /// Search of the conversations of this host's agents; [query] after `--`
  /// so a query that starts with a dash is a query.
  static String search(String query, {int limit = 50}) =>
      '$program search --limit $limit -- ${agentQuote(query)}';

  /// The File and Git panel's questions, answered by the agent running git
  /// itself, where there is no sh to run [gitProbeCommand]'s script (Windows).
  static String gitProbe(String folder) =>
      '$program gitprobe --cwd ${agentQuote(folder)}';
  static String gitList(String folder, String dir) =>
      '$program gitlist --cwd ${agentQuote(folder)} --dir ${agentQuote(dir)}';
  static String gitDiff(String folder, String file) =>
      '$program gitdiff --cwd ${agentQuote(folder)} --file ${agentQuote(file)}';

  /// Keeps [pattern] out of the repository's status through its own
  /// .git/info/exclude; nothing in a folder that is no repository.
  static String exclude(String folder, String pattern) =>
      '$program exclude --cwd ${agentQuote(folder)} --pattern ${agentQuote(pattern)}';

  /// What the composer's "@" offers: the project's files, one a line.
  static String files(String folder, {int max = 5000}) =>
      '$program files --cwd ${agentQuote(folder)} --max $max';

  /// The Claude Code sessions on the host, by folder (issue #538). [folders]
  /// are resolved to their real paths too, and [peer] asks which session an
  /// agent's peer of that name is (helpers with `bring`).
  static String importList({
    Iterable<String> folders = const [],
    ({String ws, String tab, String name})? peer,
  }) => [
    '$program import list',
    for (final f in folders) '--folder ${agentQuote(f)}',
    if (peer != null)
      '--ws ${agentQuote(peer.ws)} --tab ${agentQuote(peer.tab)}'
          ' --peer ${agentQuote(peer.name)}',
  ].join(' ');
  static String hookStatus() => '$program hook status';
  static String hookInstall() => '$program hook install';
  static String hookUninstall() => '$program hook uninstall';
  static String daemonStatus() => '$program daemon status';
  static String daemonInstall() => '$program daemon install';
  static String daemonUninstall() => '$program daemon uninstall';
  static String daemonStop() => '$program daemon stop';
  static String daemonRestart() => '$program daemon restart';

  /// Resumes one finished session as the agent [tab] of [ws]; never stops a
  /// running one (the agent refuses it without --stop, which is not sent).
  static String importAdopt({
    required String session,
    required String ws,
    required String tab,
    String? backend,
    String? name,
    bool stop = false,
    bool force = false,
  }) =>
      '$program import adopt --session ${agentQuote(session)}'
      ' --ws ${agentQuote(ws)} --tab ${agentQuote(tab)}'
      '${backend == null || backend.isEmpty ? '' : ' --backend ${agentQuote(backend)}'}'
      '${name == null || name.isEmpty ? '' : ' --name ${agentQuote(name)}'}'
      '${stop ? ' --stop' : ''}${force ? ' --force' : ''}';

  static String attach(
    String ws,
    String tab, {
    int from = 0,
    String? label,
    int tail = 0,
  }) =>
      '$program attach --ws ${agentQuote(ws)} --tab ${agentQuote(tab)}'
      ' --from $from${label == null ? '' : ' --label ${agentQuote(label)}'}'
      // Only for a helper that names `tail` among its features.
      '${tail > 0 ? ' --tail $tail' : ''}';
}

/// Runs [command] on the host and gives its stdout.
typedef AgentRun = Future<String> Function(String command);

/// An [AgentRun] that can end a command: its channel is closed once [end]
/// completes, whether or not it has answered.
typedef AgentEndingRun = Future<String> Function(
  String command, {
  Future<void>? end,
});

/// What `ws pref` changes about a project.
enum WorkspaceChange {
  /// The project, and with it its workspace, is the default.
  defaultProject('default'),
  archive('archive'),
  restore('restore');

  const WorkspaceChange(this.word);

  final String word;
}

/// Opens a raw bidirectional channel for [command] (for stdin payloads that
/// must never appear on a command line, such as API keys).
typedef AgentOpenChannel = Future<CommandChannel> Function(String command);

/// The workspaces and agents of one host, over gRPC when the host daemon
/// advertises `daemon_grpc` and is reachable, falling back transparently to
/// exec channels of one connection.
class AgentCli {
  AgentCli(this._run, {this.device = '', this.host, this.open, this.grpc});
  final AgentRun _run;
  final AgentOpenChannel? open;

  /// Optional shared per-host gRPC client. When provided and the host
  /// advertises `"daemon_grpc"`, supported operations route through gRPC
  /// without spawning CLI exec processes, falling back transparently to [_run]
  /// when unavailable.
  final GrpcAgentClient? grpc;

  /// The id of the host asked, so that polls of one round ask it for the
  /// agents once; null shares with none.
  final String? host;

  /// Who is writing, stored as a workspace's `by`.
  final String device;

  /// The host's conversations a page at a time.
  late final AgentHistoryPages pages = _CliPages(this, _run);

  bool? _grpcCapable;
  pb.VersionResponse? _grpcVersion;
  Future<bool>? _grpcProbe;

  /// Whether gRPC capability probing succeeded and [grpc] is currently active.
  bool get usingGrpc => _grpcCapable == true && grpc != null && !grpc!.isClosed;

  /// Active transport label for UI status (`"daemon_grpc"` vs `"legacy"`).
  String get activeTransportLabel => usingGrpc ? 'daemon_grpc' : 'legacy';

  /// Resets the cached gRPC capability probe so the next operation re-probes
  /// the host daemon (e.g. after upgrading `jeansh-agent` or reconnecting).
  void resetGrpcProbe() {
    _grpcCapable = null;
    _grpcVersion = null;
    _grpcProbe = null;
  }

  /// Resolves the active [GrpcAgentClient] if [grpc] was provided, is not
  /// closed, and the host daemon is reachable and advertises `"daemon_grpc"`.
  /// Returns `null` to trigger seamless legacy CLI/SSH-exec fallback.
  Future<GrpcAgentClient?> resolveGrpc() async {
    final client = grpc;
    if (client == null || client.isClosed) return null;
    final cached = _grpcCapable;
    if (cached != null) return cached ? client : null;
    final ok = await (_grpcProbe ??= _probeGrpc(client));
    return ok && !client.isClosed ? client : null;
  }

  Future<bool> _probeGrpc(GrpcAgentClient client) async {
    try {
      final ver = await client.version();
      if (ver.features.contains('daemon_grpc')) {
        _grpcVersion = ver;
        _grpcCapable = true;
        return true;
      }
      _grpcCapable = false;
      return false;
    } catch (_) {
      _grpcCapable = false;
      return false;
    } finally {
      _grpcProbe = null;
    }
  }

  static bool _isGrpcFallbackError(Object error) {
    if (error is SocketException || error is IOException) return true;
    if (error is GrpcError) {
      return switch (error.code) {
        StatusCode.unavailable ||
        StatusCode.unimplemented ||
        StatusCode.deadlineExceeded ||
        StatusCode.cancelled ||
        StatusCode.unknown => true,
        _ => false,
      };
    }
    return false;
  }

  Future<T> _grpcOrFallback<T>(
    Future<T> Function(GrpcAgentClient client) viaGrpc,
    Future<T> Function() viaCli,
  ) {
    final configured = grpc;
    if (configured == null || configured.isClosed || _grpcCapable == false) {
      return viaCli();
    }
    return _grpcOrFallbackAsync(viaGrpc, viaCli);
  }

  Future<T> _grpcOrFallbackAsync<T>(
    Future<T> Function(GrpcAgentClient client) viaGrpc,
    Future<T> Function() viaCli,
  ) async {
    final client = await resolveGrpc();
    if (client != null) {
      try {
        return await viaGrpc(client);
      } catch (e) {
        if (!_isGrpcFallbackError(e)) rethrow;
      }
    }
    return viaCli();
  }

  Map<String, dynamic> _json(String out) {
    final line = out.trim().split('\n').where((l) => l.trim().isNotEmpty);
    if (line.isEmpty) throw const AgentCliException('The host said nothing.');
    try {
      final v = jsonDecode(line.last);
      if (v is Map<String, dynamic>) {
        if (v['error'] == 'conflict') {
          throw WorkspaceConflict(v['updated'] as String? ?? '');
        }
        if (v['error'] is String) {
          throw AgentCliException(
            v['error'] as String,
            code: v['code'] is String ? v['code'] as String : null,
            saved: v['saved'] == true,
          );
        }
        return v;
      }
    } on FormatException {
      // fall through
    }
    throw AgentCliException(
      'jeansh-agent answered something unexpected: ${out.trim()}',
    );
  }

  /// What [ws]'s agents may use, as the host keeps it.
  Future<DbGrants> dbGrants(String ws) async =>
      DbGrants.parse(jsonEncode(_json(await _run(AgentCommands.dbGrants(ws)))));

  /// Throws where the host would not.
  Future<void> dbGrant(String ws, String? tab, DbGrant grant) async {
    final out = await _run(
      AgentCommands.dbGrant(ws, tab, jsonEncode(grant.toJson())),
    );
    if (out.trim().isNotEmpty) _json(out);
  }

  Future<void> dbRevoke(String ws, String? tab, String fp) async {
    final out = await _run(AgentCommands.dbRevoke(ws, tab, fp));
    if (out.trim().isNotEmpty) _json(out);
  }

  /// The host's workspaces and what every device shows alike of them; an
  /// older agent keeps none of that.
  Future<({List<Workspace> workspaces, WorkspacePrefs prefs})>
  workspaces() async => _grpcOrFallback(
    (client) async {
      final resp = await client.getWorkspaces(pb.GetWorkspacesRequest());
      final list = <Workspace>[];
      for (final doc in resp.workspaces) {
        if (doc.jsonPayload.isEmpty) continue;
        final decoded = jsonDecode(utf8.decode(doc.jsonPayload));
        final ws = Workspace.fromJson(decoded);
        if (ws != null) list.add(ws);
      }
      WorkspacePrefs prefs = const WorkspacePrefs();
      if (resp.prefsJson.isNotEmpty) {
        try {
          prefs = WorkspacePrefs.fromJson(
            jsonDecode(utf8.decode(resp.prefsJson)),
          );
        } on FormatException {
          // Keep default prefs when malformed.
        }
      }
      return (workspaces: list, prefs: prefs);
    },
    () async {
      final v = _json(await _run(AgentCommands.wsList()));
      return (
        workspaces: [
          if (v['workspaces'] case final List l)
            for (final w in l) ?Workspace.fromJson(w),
        ],
        prefs: WorkspacePrefs.fromJson(v['prefs']),
      );
    },
  );

  /// Sets a default or archives, and returns what the host now keeps.
  Future<WorkspacePrefs> setPref(
    String ws,
    WorkspaceChange change,
    String project,
  ) async => WorkspacePrefs.fromJson(
    _json(await _run(AgentCommands.wsPref(ws, change, project)))['prefs'],
  );

  /// Whether a write found the host's agent too old to keep project colours.
  bool coloursRefused = false;

  /// Whether a write found the host's agent too old to keep backend fields.
  bool backendsRefused = false;

  /// Writes [ws]. [ifUpdated] is the `updated` read before ('new' for one
  /// that must not exist yet); a [WorkspaceConflict] says the host's copy has
  /// moved on. Returns the stored copy, with the host's stamp.
  Future<Workspace> put(Workspace ws, {required String ifUpdated}) {
    final stamped = ws.copyWith(by: device.isEmpty ? ws.by : device);
    return _grpcOrFallback(
      (grpcClient) => _putViaGrpc(grpcClient, stamped, ifUpdated: ifUpdated),
      () => _putViaCli(stamped, ifUpdated: ifUpdated),
    );
  }

  Future<Workspace> _putViaGrpc(
    GrpcAgentClient client,
    Workspace stamped, {
    required String ifUpdated,
  }) async {
    final resp = await client.putWorkspaces(
      pb.WorkspacesPayload(
        workspaces: [
          pb.WorkspaceDocument(
            id: stamped.id,
            ifUpdated: ifUpdated,
            jsonPayload: utf8.encode(stamped.encode()),
          ),
        ],
      ),
    );
    if (resp.conflict) {
      throw WorkspaceConflict(resp.conflictUpdated);
    }
    if (resp.error.isNotEmpty) {
      throw AgentCliException(resp.error);
    }
    if (resp.workspaces.isEmpty || resp.workspaces.first.jsonPayload.isEmpty) {
      throw const AgentCliException('The host stored something odd.');
    }
    final decoded = jsonDecode(utf8.decode(resp.workspaces.first.jsonPayload));
    return Workspace.fromJson(decoded) ??
        (throw const AgentCliException('The host stored something odd.'));
  }

  Future<Workspace> _putViaCli(
    Workspace stamped, {
    required String ifUpdated,
  }) async {
    Future<Map<String, dynamic>> send(Workspace w) async => _json(
      await _run(AgentCommands.wsPut(w.id, w.encode(), ifUpdated: ifUpdated)),
    );
    var body = stamped;
    if (backendsRefused) {
      body = body.copyWith(
        projects: [for (final p in body.projects) p.withoutBackends()],
      );
    }
    Map<String, dynamic> v;
    for (var attempt = 0; ; attempt++) {
      try {
        v = await send(body);
        // Taken, colours/backends and all: the agent has been updated since it refused.
        if (body.projects.any((p) => p.colour != null)) coloursRefused = false;
        if (body.projects.any(
          (p) =>
              p.defaultBackend != null ||
              p.tabs.any((t) => t.backend != AgentBackend.defaultId),
        )) {
          backendsRefused = false;
        }
        break;
      } on AgentCliException catch (e) {
        if (attempt >= 2) rethrow;
        // An agent from before project colours refuses a document that holds
        // one: that host keeps the workspace without them.
        if (e.message.contains('unknown field "colour"')) {
          coloursRefused = true;
          body = body.copyWith(
            projects: [for (final p in body.projects) p.withoutColour()],
          );
          continue;
        }
        // An older agent without multi-backend schema refuses backend fields:
        // strip them so ws put still succeeds on older hosts.
        if (e.message.contains('unknown field "backend"') ||
            e.message.contains('unknown field "default_backend"')) {
          backendsRefused = true;
          body = body.copyWith(
            projects: [for (final p in body.projects) p.withoutBackends()],
          );
          continue;
        }
        if (e.message.contains('unknown field "effort"') ||
            e.message.contains('unknown field "fork_of"') ||
            e.message.contains('unknown field "fork_notice"')) {
          body = body.copyWith(
            projects: [for (final p in body.projects) p.withoutForkFields()],
          );
          continue;
        }
        rethrow;
      }
    }
    return Workspace.fromJson(v) ??
        (throw const AgentCliException('The host stored something odd.'));
  }

  /// The host's Claude Code sessions, as `import list` groups them.
  Future<List<ImportGroup>> importList() async =>
      (await importSources()).groups;

  /// [importList] with the host's home folder; the real path of [folders] and
  /// of each session's folder; and the sessions [peer] is proven to be, with
  /// whether one of those may be a copy of another. An older agent says none
  /// of that.
  Future<
    ({
      List<ImportGroup> groups,
      String home,
      Map<String, String> real,
      Set<String> peer,
      bool peerCopies,
    })
  >
  importSources({
    Iterable<String> folders = const [],
    ({String ws, String tab, String name})? peer,
  }) async {
    final v = _json(
      await _run(AgentCommands.importList(folders: folders, peer: peer)),
    );
    return (
      groups: parseImportList(v),
      home: v['home'] is String ? v['home'] as String : '',
      real: {
        if (v['real'] case final Map real)
          for (final e in real.entries)
            if (e.value case final String path) '${e.key}': path,
      },
      peer: {if (v['peer'] case final List ids) ...ids.whereType<String>()},
      peerCopies: v['peerCopies'] == true,
    );
  }

  /// Whether the helper advertises persistent gRPC daemon support
  /// (`"daemon_grpc"` in `version` features).
  Future<bool> supportsDaemonGrpc() async {
    if (await resolveGrpc() != null) return true;
    final v = _json(await _run(AgentCommands.version));
    return v['features'] is List &&
        (v['features'] as List).contains('daemon_grpc');
  }

  /// Whether the helper can take a session over: one before it has no lock
  /// against a second copy and stops a session without looking.
  Future<bool> canBring() async {
    if (await resolveGrpc() != null) {
      return _grpcVersion?.features.contains('bring') ?? false;
    }
    final v = _json(await _run(AgentCommands.version));
    return v['features'] is List && (v['features'] as List).contains('bring');
  }

  /// Whether the helper supports multiple agent backends (`--backend`).
  Future<bool> supportsBackends() async {
    if (await resolveGrpc() != null) {
      return _grpcVersion?.features.contains('backends') ?? false;
    }
    final v = _json(await _run(AgentCommands.version));
    return v['features'] is List &&
        (v['features'] as List).contains('backends');
  }

  /// Whether the helper supports live mid-conversation backend switching and
  /// `jeansh-agent backends`.
  Future<bool> supportsSwitchBackend() async {
    if (await resolveGrpc() != null) {
      return _grpcVersion?.features.contains('switch_backend') ?? false;
    }
    final v = _json(await _run(AgentCommands.version));
    return v['features'] is List &&
        (v['features'] as List).contains('switch_backend');
  }

  /// Discovers which agent backends are installed on the host via gRPC
  /// `ListBackends` or `jeansh-agent backends`. Falls back gracefully to
  /// [HostBackend.legacyDefault] on older helpers that do not support it.
  Future<List<HostBackend>> backends() async {
    try {
      return await _grpcOrFallback(
        (client) async {
          final resp = await client.listBackends();
          final parsed = [
            for (final b in resp.backends)
              if (b.id.isNotEmpty)
                HostBackend(
                  id: b.id,
                  name: b.name.isNotEmpty ? b.name : AgentBackend.label(b.id),
                  available: b.available,
                  path: b.path,
                ),
          ];
          return parsed.isEmpty ? HostBackend.legacyDefault : parsed;
        },
        () async {
          final out = await _run(AgentCommands.backends());
          final lines = out
              .trim()
              .split('\n')
              .where((l) => l.trim().isNotEmpty)
              .toList();
          if (lines.isEmpty) return HostBackend.legacyDefault;
          final decoded = jsonDecode(lines.last);
          final rawList = switch (decoded) {
            final List l => l,
            {'backends': final List l} => l,
            _ => null,
          };
          if (rawList == null) return HostBackend.legacyDefault;
          final parsed = [
            for (final item in rawList) ?HostBackend.fromJson(item),
          ];
          return parsed.isEmpty ? HostBackend.legacyDefault : parsed;
        },
      );
    } catch (_) {
      return HostBackend.legacyDefault;
    }
  }

  /// Lists custom API providers stored on this host (`jeansh-agent providers
  /// list`). Returns null when the host's helper is too old to support
  /// `providers`.
  Future<List<ApiProvider>?> providersList() async {
    final out = await _run(AgentCommands.providersList());
    final trimmed = out.trim();
    if (trimmed.isEmpty || trimmed.startsWith('usage:')) return null;
    try {
      final v = _json(out);
      return [
        if (v['providers'] case final List l)
          for (final item in l) ?ApiProvider.fromJson(item),
      ];
    } on AgentCliException catch (e) {
      if (e.message.contains('usage:')) return null;
      rethrow;
    }
  }

  /// Adds or updates a custom API provider on this host. Sends the JSON
  /// payload strictly via channel stdin so the API key never appears in argv.
  Future<ApiProvider> setProvider(ApiProviderInput input) async {
    final opener = open;
    if (opener == null) {
      throw const AgentCliException(
        'This connection cannot send secrets over stdin.',
      );
    }
    final channel = await opener(AgentCommands.providersSet());
    final completer = Completer<String>();
    final buffer = StringBuffer();
    final sub = channel.output.listen(
      (bytes) {
        buffer.write(utf8.decode(bytes, allowMalformed: true));
        final text = buffer.toString();
        if (text.contains('\n') && !completer.isCompleted) {
          completer.complete(text);
        }
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete(buffer.toString());
      },
      onError: (Object err, StackTrace st) {
        if (!completer.isCompleted) completer.completeError(err, st);
      },
    );
    try {
      channel.write(
        Uint8List.fromList(utf8.encode('${jsonEncode(input.toJson())}\n')),
      );
      final out = await completer.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw const AgentCliException(
          'Timed out waiting for the host to save the provider.',
        ),
      );
      final v = _json(out);
      final provider = ApiProvider.fromJson(v['provider']);
      if (provider == null) {
        throw const AgentCliException('The host saved something unexpected.');
      }
      return provider;
    } finally {
      unawaited(sub.cancel());
      channel.close();
    }
  }

  /// Removes a custom API provider (and its host-side secret key) by [id].
  Future<bool> removeProvider(String id) async {
    final v = _json(await _run(AgentCommands.providersRemove(id)));
    return v['removed'] == true;
  }

  /// Resumes a finished session as an agent tab. Throws an
  /// [AgentCliException] saying why it would not (a running session is
  /// refused, never stopped).
  ///
  /// Gives the session the agent holds, and whether that agent was there
  /// before this call.
  Future<({String session, bool wasRunning})> importAdopt({
    required String session,
    required String ws,
    required String tab,
    String? backend,
    String? name,
    bool stop = false,
    bool force = false,
  }) async {
    final v = _json(
      await _run(
        AgentCommands.importAdopt(
          session: session,
          ws: ws,
          tab: tab,
          backend: backend,
          name: name,
          stop: stop,
          force: force,
        ),
      ),
    );
    return (
      session: v['session_id'] is String ? v['session_id'] as String : '',
      wasRunning: v['was_running'] == true,
    );
  }

  /// Whether the Claude or Antigravity session is still alive on the host.
  Future<ClaudeSessionStatus> sessionStatus(
    String session, {
    String? backend,
  }) async {
    final v = _json(
      await _run(AgentCommands.importStatus(session, backend: backend)),
    );
    return ClaudeSessionStatus(
      found: v['found'] == true,
      live: v['live'] == true,
      busy: v['busy'] == true,
      id: v['id'] is String ? v['id'] as String : '',
    );
  }

  /// The lines of the session's transcript (the conversation only, its tail);
  /// none for a session with no transcript.
  Future<List<String>> transcript(String session) async {
    final out = await _run(AgentCommands.transcript(session));
    return const LineSplitter().convert(out);
  }

  /// What was typed to the agent in its sessions before the current one,
  /// oldest first; throws for a helper without the command.
  Future<List<String>> prompts(String ws, String tab) async => _grpcOrFallback(
    (client) async {
      final resp = await client.listPrompts(
        pb.ListPromptsRequest(ws: ws, tab: tab),
      );
      return List<String>.of(resp.prompts);
    },
    () async {
      final list = _json(await _run(AgentCommands.prompts(ws, tab)))['prompts'];
      return list is List ? [...list.whereType<String>()] : const [];
    },
  );

  /// Searches across workspace transcripts and tab metadata, preferring gRPC
  /// `Search` when active and falling back to `jeansh-agent search`.
  Future<({List<AgentHit> hits, bool truncated})> search(
    String query, {
    String? ws,
    int limit = 50,
  }) async => _grpcOrFallback(
    (client) async {
      final resp = await client.search(
        pb.SearchRequest(ws: ws ?? '', query: query, limit: limit),
      );
      final hits = <AgentHit>[
        for (final h in resp.hits)
          AgentHit(
            ws: h.ws,
            wsName: h.wsName.isEmpty ? h.ws : h.wsName,
            project: h.project,
            projectName: h.projectName.isEmpty ? h.project : h.projectName,
            tab: h.tab,
            tabName: h.tabName.isEmpty ? h.tab : h.tabName,
            uuid: h.uuid,
            role: const {'user', 'assistant', 'meta'}.contains(h.role)
                ? h.role
                : 'meta',
            time: DateTime.tryParse(h.time),
            snippet: h.snippet,
            match: [
              for (final m in h.matches)
                if (m.start >= 0 &&
                    m.end > m.start &&
                    m.end <= h.snippet.length)
                  (m.start, m.end),
            ],
          ),
      ];
      return (hits: hits, truncated: resp.truncated);
    },
    () async {
      final out = await _run(AgentCommands.search(query, limit: limit));
      final hits = <AgentHit>[];
      var truncated = false;
      for (final rawLine in const LineSplitter().convert(out)) {
        final t = rawLine.trim();
        if (!t.startsWith('{')) continue;
        try {
          final v = jsonDecode(t);
          if (v is Map && v['done'] == true) {
            truncated = v['truncated'] == true;
            continue;
          }
          if (v is Map && v['error'] is String) {
            throw AgentCliException(v['error'] as String);
          }
          final hit = AgentHit.fromJson(v);
          if (hit != null) hits.add(hit);
        } on FormatException {
          // Ignore non-JSON lines.
        }
      }
      return (hits: hits, truncated: truncated);
    },
  );

  /// Switches a running tab between backends via gRPC `SwitchBackend`.
  Future<pb.SwitchBackendResponse> switchBackend({
    required String ws,
    required String tab,
    required String targetBackend,
    bool force = false,
    String requestId = '',
  }) async {
    final client = await resolveGrpc();
    if (client == null) {
      throw const AgentCliException(
        'Backend switching RPC requires a gRPC daemon.',
        code: AgentCliException.helperTooOld,
      );
    }
    try {
      final resp = await client.switchBackend(
        pb.SwitchBackendRequest(
          ws: ws,
          tab: tab,
          targetBackend: targetBackend,
          force: force,
          requestId: requestId,
          deviceLabel: device,
        ),
      );
      if (resp.error.isNotEmpty) {
        throw AgentCliException(resp.error);
      }
      return resp;
    } on GrpcError catch (e) {
      throw AgentCliException(e.message ?? '$e');
    }
  }

  static OutboxItem _outboxFromProto(pb.OutboxItem item) {
    List<Object?> atts = const [];
    if (item.attachmentsJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(utf8.decode(item.attachmentsJson));
        if (decoded is List) {
          atts = List<Object?>.unmodifiable(decoded);
        }
      } on FormatException {
        // Ignore malformed attachments payload.
      }
    }
    return OutboxItem(
      id: item.id,
      text: item.text,
      attachments: atts,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        item.createdAtMs.toInt() > 0 ? item.createdAtMs.toInt() : 0,
      ),
      by: item.deviceLabel,
    );
  }

  /// Lists persistent outbox items for [ws]/[tab] via gRPC `OutboxList`.
  Future<List<OutboxItem>> outboxList(String ws, String tab) async {
    final client = await resolveGrpc();
    if (client == null) return const [];
    try {
      final resp = await client.outboxList(
        pb.OutboxListRequest(ws: ws, tab: tab),
      );
      return [for (final item in resp.items) _outboxFromProto(item)];
    } catch (e) {
      if (_isGrpcFallbackError(e)) return const [];
      rethrow;
    }
  }

  /// Adds an item to [ws]/[tab]'s persistent outbox via gRPC `OutboxAdd`.
  Future<OutboxItem?> outboxAdd(
    String ws,
    String tab,
    String text, {
    List<Object?> attachments = const [],
  }) async {
    final client = await resolveGrpc();
    if (client == null) return null;
    try {
      final resp = await client.outboxAdd(
        pb.OutboxAddRequest(
          ws: ws,
          tab: tab,
          text: text,
          deviceLabel: device,
          attachmentsJson: attachments.isEmpty
              ? const []
              : utf8.encode(jsonEncode(attachments)),
        ),
      );
      return _outboxFromProto(resp.item);
    } catch (e) {
      if (_isGrpcFallbackError(e)) return null;
      rethrow;
    }
  }

  /// Edits a persistent outbox item via gRPC `OutboxEdit`.
  Future<OutboxItem?> outboxEdit(
    String ws,
    String tab,
    String id,
    String text, {
    List<Object?> attachments = const [],
  }) async {
    final client = await resolveGrpc();
    if (client == null) return null;
    try {
      final resp = await client.outboxEdit(
        pb.OutboxEditRequest(
          ws: ws,
          tab: tab,
          id: id,
          text: text,
          attachmentsJson: attachments.isEmpty
              ? const []
              : utf8.encode(jsonEncode(attachments)),
        ),
      );
      return _outboxFromProto(resp.item);
    } catch (e) {
      if (_isGrpcFallbackError(e)) return null;
      rethrow;
    }
  }

  /// Removes a persistent outbox item via gRPC `OutboxRemove`.
  Future<bool> outboxRemove(String ws, String tab, String id) async {
    final client = await resolveGrpc();
    if (client == null) return false;
    try {
      final resp = await client.outboxRemove(
        pb.OutboxRemoveRequest(ws: ws, tab: tab, id: id),
      );
      return resp.removed;
    } catch (e) {
      if (_isGrpcFallbackError(e)) return false;
      rethrow;
    }
  }

  /// The bytes of the picture the host keeps as [ref]. A helper that has no
  /// such command says nothing: [AgentCliException.helperTooOld].
  Future<Uint8List> picture(String ref) async {
    final out = await _run(AgentCommands.picture(ref));
    if (out.trim().isEmpty) {
      throw const AgentCliException(
        'The helper on the host is older.',
        code: AgentCliException.helperTooOld,
      );
    }
    final data = _json(out)['data'];
    if (data is! String) {
      throw const AgentCliException('The host sent no picture.');
    }
    return base64Decode(data);
  }

  /// Sets the host's idle time (`5m`, `1h`, `never`).
  Future<void> setIdleDefault(String value) async {
    _json(await _run(AgentCommands.idleDefault(value)));
  }

  /// Sets one agent's idle time, or `default` to follow the host again.
  /// A running agent takes it at once.
  Future<void> setIdle(String ws, String tab, String value) async {
    _json(await _run(AgentCommands.idleSet(ws, tab, value)));
  }

  /// The host's idle time in seconds (0 never), and whether it was set; null
  /// for a jeansh-agent that has no such setting.
  Future<({int secs, bool set})?> idleDefault() async {
    try {
      final v = _json(await _run(AgentCommands.idleShow()));
      if (v['default_secs'] is! int) return null;
      return (secs: v['default_secs'] as int, set: v['default_set'] == true);
    } catch (_) {
      return null;
    }
  }

  /// Whether agents of this host go on by themselves once the plan's usage
  /// limit resets; null where its jeansh-agent has no such thing.
  Future<bool?> limitDefault() async {
    try {
      return _json(await _run(AgentCommands.limit()))['on'] == true;
    } on AgentCliException {
      // A helper from before has no such command and says nothing: only then
      // is it asked what it has.
      final features = _json(await _run(AgentCommands.version))['features'];
      if (features is List && features.contains('limit')) rethrow;
      return null;
    }
  }

  /// Sets it, and gives what the host then holds.
  Future<bool> setLimitDefault(bool on) async =>
      _json(await _run(AgentCommands.limit(on)))['on'] == true;

  /// The sessions an agent talks with, from the host.
  Future<List<AgentPeer>> peers(String ws, String tab) async =>
      AgentPeer.parseList(
        _json(await _run(AgentCommands.peers(ws, tab)))['peers'],
      );

  /// One session's messages with an agent. A helper that has no such command
  /// says nothing: [AgentCliException.helperTooOld].
  Future<PeerMessages> peerMessages(
    String ws,
    String tab, {
    required String of,
    required String name,
  }) async {
    final out = await _run(
      AgentCommands.peerMessages(ws, tab, of: of, name: name),
    );
    if (out.trim().isEmpty) {
      throw const AgentCliException(
        'The helper on the host is older.',
        code: AgentCliException.helperTooOld,
      );
    }
    return PeerMessages.parse(_json(out));
  }

  /// An agent's scheduled jobs, from the host (what its relay last wrote).
  Future<AgentSchedules> schedules(String ws, String tab) async =>
      AgentSchedules.parse(_json(await _run(AgentCommands.schedules(ws, tab))));

  /// The last lines of a background task's output ('' when it has none).
  Future<String> taskTail(String session, String task) =>
      _run(AgentCommands.taskTail(session, task, lines: 200));

  /// The session's sub-agents, the lines `SubAgent.allIn` reads.
  Future<List<String>> subAgents(String session) async => const LineSplitter()
      .convert(await _run(AgentCommands.subAgents(session)));

  /// The lines of one sub-agent's transcript.
  Future<List<String>> subAgentLines(String session, String file) async =>
      const LineSplitter().convert(
        await _run(AgentCommands.subAgent(session, file)),
      );

  Future<void> delete(String id) async {
    _json(await _run(AgentCommands.wsDelete(id)));
  }

  Future<List<AgentInfo>> agents([String? ws]) async {
    final command = AgentCommands.list(ws);
    return _grpcOrFallback(
      (client) async {
        final raw = await PollRound.shared(host, 'grpc:$command', () async {
          final resp = await client.listTabs(pb.ListTabsRequest(ws: ws ?? ''));
          return jsonEncode([
            for (final ti in resp.tabs)
              <String, Object?>{
                'ws': ti.ws,
                'tab': ti.tab,
                'state': ti.state.isNotEmpty ? ti.state : 'exited',
                if (ti.session.isNotEmpty) 'session': ti.session,
                'idle_secs': ti.idleSecs.toInt(),
                'idle_set': ti.idleSet,
                'bg': ti.bg,
                'cron': ti.cron,
                'sleep_at': ti.sleepAtMs.toInt(),
                'needs_reload': ti.needsReload,
                'jobs': ti.jobs,
                'next_run': ti.nextRunMs.toInt(),
                'limit': ti.limit,
                'limit_at': ti.limitAtMs.toInt(),
                'restart_pending': ti.restartPending,
                if (ti.hasTurn()) 'turn': ti.turn,
                'asking': ti.asking,
                'backend': AgentBackend.normalize(ti.backend),
              },
          ]);
        }, over: this);
        final decoded = jsonDecode(raw);
        return [
          if (decoded is List)
            for (final a in decoded)
              if (a is Map && a['ws'] is String && a['tab'] is String)
                AgentInfo(
                  ws: a['ws'] as String,
                  tab: a['tab'] as String,
                  state: a['state'] as String? ?? 'exited',
                  session: a['session'] as String?,
                  forkOf: a['fork_of'] is String && (a['fork_of'] as String).isNotEmpty
                      ? a['fork_of'] as String
                      : null,
                  idleSecs: a['idle_secs'] is int ? a['idle_secs'] as int : 900,
                  idleSet: a['idle_set'] is String
                      ? a['idle_set'] as String
                      : '',
                  bg: a['bg'] is int ? a['bg'] as int : 0,
                  cron: a['cron'] is int ? a['cron'] as int : 0,
                  sleepAt: a['sleep_at'] is int ? a['sleep_at'] as int : 0,
                  needsReload: a['needs_reload'] == true,
                  jobs: a['jobs'] is int ? a['jobs'] as int : 0,
                  nextRun: a['next_run'] is int ? a['next_run'] as int : 0,
                  limit: a['limit'] is String ? a['limit'] as String : '',
                  limitAt: a['limit_at'] is int ? a['limit_at'] as int : 0,
                  restartPending: a['restart_pending'] is String
                      ? a['restart_pending'] as String
                      : '',
                  turn: a['turn'] is bool ? a['turn'] as bool : null,
                  asking: a['asking'] is int ? a['asking'] as int : 0,
                  spoken: a['spoken'] is bool ? a['spoken'] as bool : null,
                  backend: AgentBackend.normalize(a['backend']),
                  row: jsonEncode(a),
                ),
        ];
      },
      () async {
        final v = _json(
          await PollRound.shared(
            host,
            command,
            () => _run(command),
            over: this,
          ),
        );
        return [
          if (v['agents'] case final List l)
            for (final a in l)
              if (a is Map && a['ws'] is String && a['tab'] is String)
                AgentInfo(
                  ws: a['ws'] as String,
                  tab: a['tab'] as String,
                  state: a['state'] as String? ?? 'exited',
                  session: a['session'] as String?,
                  forkOf: a['fork_of'] is String && (a['fork_of'] as String).isNotEmpty
                      ? a['fork_of'] as String
                      : null,
                  idleSecs: a['idle_secs'] is int ? a['idle_secs'] as int : 900,
                  idleSet: a['idle_set'] is String
                      ? a['idle_set'] as String
                      : '',
                  bg: a['bg'] is int ? a['bg'] as int : 0,
                  cron: a['cron'] is int ? a['cron'] as int : 0,
                  sleepAt: a['sleep_at'] is int ? a['sleep_at'] as int : 0,
                  needsReload: a['needs_reload'] == true,
                  jobs: a['jobs'] is int ? a['jobs'] as int : 0,
                  nextRun: a['next_run'] is int ? a['next_run'] as int : 0,
                  limit: a['limit'] is String ? a['limit'] as String : '',
                  limitAt: a['limit_at'] is int ? a['limit_at'] as int : 0,
                  restartPending: a['restart_pending'] is String
                      ? a['restart_pending'] as String
                      : '',
                  turn: a['turn'] is bool ? a['turn'] as bool : null,
                  asking: a['asking'] is int ? a['asking'] as int : 0,
                  spoken: a['spoken'] is bool ? a['spoken'] as bool : null,
                  backend: AgentBackend.normalize(a['backend']),
                  row: jsonEncode(a),
                ),
        ];
      },
    );
  }

  /// The agent's background jobs. Answered whether its claude runs or not.
  Future<List<AgentJob>> jobs(String ws, String tab) async => AgentJob.parse(
    _json(await _run(AgentCommands.jobsList(ws, tab)))['jobs'],
  );

  /// Stops one job. False when it had ended already.
  Future<bool> stopJob(String ws, String tab, String id) async =>
      _json(await _run(AgentCommands.jobStop(ws, tab, id)))['stopped'] == true;

  /// The end of a running job's output.
  Future<String> jobTail(String ws, String tab, String id) async {
    final out = await _run(AgentCommands.jobTail(ws, tab, id, lines: 200));
    // The output is the command's own text; only the helper's refusal is not.
    if (out.startsWith('{"error":"jobs ')) _json(out);
    return out;
  }

  /// Starts the agent (a no-op when it runs) and gives its session id.
  Future<String> start({
    required String ws,
    required String tab,
    required String cwd,
    required String name,
    String? model,
    String? permissionMode,
    String? effort,
    String? resume,
    bool fork = false,
    String? via,
    String? backend,
  }) async => _grpcOrFallback(
    (client) async {
      try {
        final extraArgs = <String>[
          if (fork) '--fork-session',
          if (effort != null && effort.isNotEmpty) ...['--effort', effort],
        ];
        final resp = await client.startTab(
          pb.StartTabRequest(
            ws: ws,
            tab: tab,
            cwd: cwd,
            name: name,
            model: model ?? '',
            permissionMode: permissionMode ?? '',
            backend:
                backend == null ||
                    backend.isEmpty ||
                    backend == AgentBackend.defaultId
                ? ''
                : backend,
            resume: resume ?? '',
            via: via ?? '',
            extraArgs: extraArgs,
          ),
        );
        if (resp.session.isEmpty && !fork) {
          throw const AgentCliException('The agent did not say its session.');
        }
        return resp.session;
      } on GrpcError catch (e) {
        if (_isGrpcFallbackError(e)) rethrow;
        throw AgentCliException(e.message ?? '$e');
      }
    },
    () async {
      final v = _json(
        await _run(
          AgentCommands.start(
            ws: ws,
            tab: tab,
            cwd: cwd,
            name: name,
            model: model,
            permissionMode: permissionMode,
            effort: effort,
            resume: resume,
            fork: fork,
            via: via,
            backend: backend,
          ),
        ),
      );
      final id = v['session_id'];
      if (fork && id is String && id.isEmpty) {
        return '';
      }
      if (id is! String || id.isEmpty) {
        throw const AgentCliException('The agent did not say its session.');
      }
      return id;
    },
  );

  /// With [ifIdle] the host looks and stops in one step, and throws
  /// [AgentCliException.busy] where the agent is working; a helper without
  /// the flag stops it as without.
  Future<void> stop(
    String ws,
    String tab, {
    bool reload = false,
    bool ifIdle = false,
  }) async => _grpcOrFallback(
    (client) async {
      try {
        final resp = await client.stopTab(
          pb.StopTabRequest(ws: ws, tab: tab, reload: reload, ifIdle: ifIdle),
        );
        if (resp.busy) {
          throw AgentCliException(
            resp.error.isNotEmpty ? resp.error : 'Agent is busy.',
            code: AgentCliException.busy,
          );
        }
        if (resp.error.isNotEmpty) {
          throw AgentCliException(resp.error);
        }
      } on GrpcError catch (e) {
        if (_isGrpcFallbackError(e)) rethrow;
        throw AgentCliException(e.message ?? '$e');
      }
    },
    () async {
      try {
        _json(
          await _run(
            AgentCommands.stop(ws, tab, reload: reload, ifIdle: ifIdle),
          ),
        );
      } on AgentCliException catch (e) {
        if (!ifIdle || !e.message.contains('not defined: -if-idle')) rethrow;
        _json(await _run(AgentCommands.stop(ws, tab, reload: reload)));
      }
    },
  );

  /// Whether the hooks that wake a sleeping agent for another Claude
  /// session's message are in the host's ~/.claude/settings.json; null when
  /// the host's jeansh-agent has no such hooks or the file cannot be read.
  Future<bool?> hookStatus() async {
    try {
      return await hookState();
    } catch (_) {
      return null;
    }
  }

  /// [hookStatus] that says why it could not tell.
  Future<bool> hookState() async =>
      _json(await _run(AgentCommands.hookStatus()))['installed'] == true;

  /// Adds the hooks to the host's settings.json, keeping everything else and
  /// the old file as settings.json.jeansh-bak; an [AgentCliException] says why
  /// it would not (a file that is not JSON is left alone).
  Future<void> hookInstall() async {
    _json(await _run(AgentCommands.hookInstall()));
  }

  /// Takes only jeansh-agent's own hooks out again.
  Future<void> hookUninstall() async {
    _json(await _run(AgentCommands.hookUninstall()));
  }

  /// Queries `jeansh-agent daemon status` on the host.
  Future<DaemonStatus> daemonStatus() async =>
      DaemonStatus.fromJson(_json(await _run(AgentCommands.daemonStatus())));

  /// Restarts the host daemon via `jeansh-agent daemon restart`, resets the
  /// gRPC probe, triggers reconnect on [grpc] if attached, and returns the
  /// refreshed [DaemonStatus].
  Future<DaemonStatus> daemonRestart() =>
      _runDaemonMutation(AgentCommands.daemonRestart(), reconnectGrpc: true);

  /// Installs and starts the OS service (LaunchAgent / systemd) or detached
  /// daemon via `jeansh-agent daemon install` and returns refreshed status.
  Future<DaemonStatus> daemonInstall() =>
      _runDaemonMutation(AgentCommands.daemonInstall(), probeGrpc: true);

  /// Stops and removes the OS service unit via `jeansh-agent daemon uninstall`
  /// and returns refreshed status.
  Future<DaemonStatus> daemonUninstall() =>
      _runDaemonMutation(AgentCommands.daemonUninstall());

  /// Stops the host daemon via `jeansh-agent daemon stop` and returns
  /// refreshed status.
  Future<DaemonStatus> daemonStop() =>
      _runDaemonMutation(AgentCommands.daemonStop());

  Future<DaemonStatus> _runDaemonMutation(
    String command, {
    bool reconnectGrpc = false,
    bool probeGrpc = false,
  }) async {
    _json(await _run(command));
    resetGrpcProbe();
    final client = grpc;
    if (client != null && !client.isClosed) {
      if (reconnectGrpc) {
        client.triggerReconnect();
      }
      if (reconnectGrpc || probeGrpc) {
        try {
          await resolveGrpc();
        } catch (_) {}
      }
    }
    return daemonStatus();
  }
}

class _CliPages implements AgentHistoryPages {
  _CliPages(this._cli, this._run);
  final AgentCli _cli;
  final AgentRun _run;

  /// A page is small, but the first of a long conversation waits for its
  /// index to be built; the question of what the helper can do does not, and
  /// an attach waits on it. Where it has no answer in time it is asked once
  /// more, and either answer will do; only with neither in as long again is
  /// the helper taken for an older one, which would have the attach send the
  /// whole log.
  static const _patience = Duration(seconds: 60);
  static const _asking = Duration(seconds: 15);

  Future<String> _exec(String command, [Duration within = _patience]) =>
      _run(command).timeout(within);

  // Only a yes is kept: a helper is replaced under a running app.
  bool _supported = false;

  @override
  Future<bool> supported() async {
    if (_supported) return true;
    final grpcClient = await _cli.resolveGrpc();
    if (grpcClient != null) {
      final features = _cli._grpcVersion?.features ?? const <String>[];
      if (features.contains('history') && features.contains('tail')) {
        return _supported = true;
      }
      return false;
    }
    try {
      final out = await _askVersion();
      final v = jsonDecode(
        const LineSplitter().convert(out).lastWhere((l) => l.startsWith('{')),
      );
      return _supported =
          v is Map &&
          v['features'] is List &&
          (v['features'] as List).contains('history') &&
          (v['features'] as List).contains('tail');
    } catch (_) {
      return false;
    }
  }

  /// What `version` answers, asked a second time past [_asking] without
  /// giving the first up; while the other runs, only an answer with its JSON
  /// line counts. Whatever still runs when this ends is ended.
  Future<String> _askVersion() async {
    final end = Completer<void>();
    final answer = Completer<String>();
    var asked = 0, ended = 0;
    void ask() {
      asked++;
      final run = _run;
      (run is AgentEndingRun
              ? run(AgentCommands.version, end: end.future)
              : run(AgentCommands.version))
          .then(
            (out) {
              final json = const LineSplitter()
                  .convert(out)
                  .any((l) => l.startsWith('{'));
              if ((++ended == asked || json) && !answer.isCompleted) {
                answer.complete(out);
              }
            },
            onError: (Object e, StackTrace s) {
              if (++ended == asked && !answer.isCompleted) {
                answer.completeError(e, s);
              }
            },
          );
    }

    try {
      ask();
      return await answer.future.timeout(
        _asking,
        onTimeout: () {
          ask();
          return answer.future.timeout(_asking);
        },
      );
    } finally {
      end.complete();
    }
  }

  static AgentHistoryPage _parseGrpcPage(pb.GetHistoryResponse resp) {
    final buf = StringBuffer();
    if (resp.metaJson.isNotEmpty) {
      buf.writeln(utf8.decode(resp.metaJson));
    }
    for (final entry in resp.entriesJson) {
      if (entry.isNotEmpty) buf.writeln(utf8.decode(entry));
    }
    return AgentHistoryPage.parse(buf.toString());
  }

  Future<AgentHistoryPage> _page(
    String verb,
    String session, {
    String args = '',
    String beforeId = '',
    String afterId = '',
    String jumpId = '',
  }) async => _cli._grpcOrFallback(
    (client) async {
      final resp = await client.getHistory(
        pb.GetHistoryRequest(
          session: session,
          verb: verb,
          beforeId: beforeId,
          afterId: afterId,
          jumpId: jumpId,
        ),
      );
      return _parseGrpcPage(resp);
    },
    () async => AgentHistoryPage.parse(
      await _exec(AgentCommands.history(verb, session, args)),
    ),
  );

  @override
  Future<AgentHistoryPage> open(String session) => _page('open', session);

  @override
  Future<AgentHistoryPage> before(String session, String id) =>
      _page('page', session, args: ' --before ${agentQuote(id)}', beforeId: id);

  @override
  Future<AgentHistoryPage> after(String session, String id) =>
      _page('page', session, args: ' --after ${agentQuote(id)}', afterId: id);

  @override
  Future<AgentHistoryPage> jump(String session, String id) =>
      _page('jump', session, args: ' --id ${agentQuote(id)}', jumpId: id);

  @override
  Future<List<AgentPrompt>> prompts(
    String session,
  ) async => _cli._grpcOrFallback(
    (client) async {
      final resp = await client.getHistory(
        pb.GetHistoryRequest(session: session, verb: 'prompts', limit: 100),
      );
      if (resp.entriesJson.isNotEmpty) {
        final out = <AgentPrompt>[];
        for (final raw in resp.entriesJson) {
          final p = jsonDecode(utf8.decode(raw));
          if (p case {'uuid': final String uuid, 'text': final String text}) {
            out.add((uuid: uuid, text: text));
          }
        }
        return out;
      }
      if (resp.metaJson.isNotEmpty) {
        final v = jsonDecode(utf8.decode(resp.metaJson));
        return [
          if (v case {'prompts': final List list})
            for (final p in list)
              if (p case {'uuid': final String uuid, 'text': final String text})
                (uuid: uuid, text: text),
        ];
      }
      return const <AgentPrompt>[];
    },
    () async {
      final v = jsonDecode(
        await _exec(AgentCommands.history('prompts', session, ' --limit 100')),
      );
      return [
        if (v case {'prompts': final List list})
          for (final p in list)
            if (p case {'uuid': final String uuid, 'text': final String text})
              (uuid: uuid, text: text),
      ];
    },
  );

  @override
  Future<List<String>> changes(String session) async => _cli._grpcOrFallback(
    (client) async {
      final resp = await client.getHistory(
        pb.GetHistoryRequest(session: session, verb: 'changes'),
      );
      return [
        for (final entry in resp.entriesJson)
          if (entry.isNotEmpty) utf8.decode(entry),
      ];
    },
    () async => const LineSplitter()
        .convert(await _exec(AgentCommands.history('changes', session)))
        .skip(1)
        .toList(),
  );
}
