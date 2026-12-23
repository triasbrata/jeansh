import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../agent/agent_cli.dart';
import '../../agent/agent_ensure.dart';
import '../../agent/agent_install.dart';
import '../../agent/agent_terminals.dart';
import '../../agent/agent_workspaces.dart';
import '../../agent/workspace.dart';
import '../../data/secret_store.dart';
import '../../files/file_browser.dart';
import '../../models/host_profile.dart';
import '../../session/local_transport.dart' show isLocalHostId, localHostId;
import '../../session/session_manager.dart';
import '../agent/agent_dialogs.dart';
import '../agent/agent_shell.dart' show agentDeviceName;
import '../chat_page.dart' show FolderPicker;
import '../connect_sheet.dart';
import '../toast.dart';

/// One connection to a host for the sidebar: what runs jeansh-agent and tmux
/// there.
class HomeLink {
  HomeLink({
    required this.run,
    required this.changes,
    required this.isConnected,
    required this.close,
    this.device = '',
    this.tmux = true,
    this.browser,
    this.commands,
  });

  final AgentRun run;

  /// A command whose output is read line by line; null where there is none.
  final Stream<String> Function(String command)? commands;

  /// Tells when [isConnected] may have changed.
  final Listenable changes;
  final bool Function() isConnected;
  final VoidCallback close;

  /// Who writes a workspace from here.
  final String device;

  /// False on a Windows host, whose terminals are its Agent window's own.
  final bool tmux;

  /// For picking a folder; null where the host's files cannot be read.
  final FileBrowser? browser;
}

/// Connects [host] for the sidebar; null when it did not come to that.
typedef HomeConnect = Future<HomeLink?> Function(
  BuildContext context,
  HostProfile host,
);

/// The connection the app makes: a session of its own, never a tab, with
/// jeansh-agent on the host.
HomeConnect homeConnect(
  SessionManager Function() sessions,
  SecretStore secrets, {
  TransportMaker? transport,
  @visibleForTesting
  Future<AgentInstall> Function(LiveSession session, BuildContext context)?
  ensure,

  /// What this computer's own host connects through.
  TransportMaker? Function()? machine,
}) => (context, host) async {
  final local = host.id == localHostId;
  final session = sessions().create(
    host,
    transport: local ? machine?.call() : transport,
    agentWindow: true,
  );
  // This computer has no address, host key or sign-in: no sheet.
  if (local) await session.connect(secrets: secrets);
  if (!context.mounted) {
    session.dispose();
    return null;
  }
  final kept =
      local ||
      await connectInSheet(context, session, secrets: secrets, inTab: (_) {});
  if (!kept || !session.isConnected || !context.mounted) {
    final why = local
        ? session.error ?? 'A shell on this machine could not start.'
        : null;
    session.dispose();
    if (why != null && context.mounted) {
      showToast(context, why, type: TuiToastType.warning);
    }
    return null;
  }
  final install = await (ensure ?? ((s, c) => ensureAgent(s, ctx: c)))(
    session,
    context,
  );
  if (install.status != AgentStatus.installed) {
    session.dispose();
    final why = install.message;
    if (install.status == AgentStatus.failed && context.mounted) {
      showToast(
        context,
        why ?? 'jeansh-agent could not be set up on this host.',
        type: TuiToastType.warning,
      );
    }
    return null;
  }
  return HomeLink(
    run: LiveAgentRemote(session).exec,
    changes: session,
    isConnected: () => session.isConnected,
    close: session.dispose,
    device: agentDeviceName(),
    tmux: !session.agentOnWindows,
    browser: session.canBrowseFiles ? session.fileBrowser : null,
    commands: session.commands,
  );
};

/// What the sidebar says an agent is doing.
enum HomeAgentStatus {
  working('Working'),
  needsYou('Needs you'),
  done('Done'),

  /// Running under an agent that does not say whether a turn is on.
  running('Running'),
  sleeping('Sleeping'),
  stopped('Stopped'),
  notStarted('Not started');

  const HomeAgentStatus(this.label);

  final String label;
}

/// What is kept of one host between runs: what was picked on it, and its
/// workspaces as last read, shown dimmed while it is not connected.
class _Memo {
  _Memo();

  String? workspace;

  /// By workspace id.
  final Map<String, String> open = {};

  /// The host's defaults and archived projects, as last read.
  WorkspacePrefs prefs = const WorkspacePrefs();

  /// Null while the host was never read.
  List<Workspace>? cache;

  Map<String, dynamic> toJson() => {
    'ws': ?workspace,
    'open': open,
    'prefs': prefs.toJson(),
    if (cache != null) 'cache': [for (final w in cache!) w.toJson()],
  };

  static _Memo fromJson(Object? json) {
    final memo = _Memo();
    if (json is! Map) return memo;
    if (json['ws'] case final String ws) memo.workspace = ws;
    void strings(Object? from, Map<String, String> into) {
      if (from is! Map) return;
      for (final e in from.entries) {
        if (e.value case final String v) into['${e.key}'] = v;
      }
    }

    strings(json['open'], memo.open);
    memo.prefs = WorkspacePrefs.fromJson(json['prefs']);
    if (json['cache'] case final List cache) {
      memo.cache = [for (final w in cache) ?Workspace.fromJson(w)];
    }
    return memo;
  }
}

/// A host the sidebar is connected to.
class _Live {
  _Live(this.host, this.link)
    : model = AgentWorkspaces(AgentCli(link.run, device: link.device));

  HostProfile host;
  final HomeLink link;
  final AgentWorkspaces model;

  /// By `workspace/project`.
  final Map<String, AgentTerminals> terminals = {};
  late VoidCallback listener;
  bool up = true;

  void dispose() {
    link.changes.removeListener(listener);
    for (final t in terminals.values) {
      t.dispose();
    }
    model.dispose();
    link.close();
  }
}

/// The sidebar's Home: which host, workspace and project are picked, per
/// profile, and the connections they are read over. One for the app, so that
/// changing profile closes nothing.
class HomeStore extends ChangeNotifier {
  HomeStore({
    required this.connect,
    this.pollEvery = const Duration(seconds: 5),
    this.machine,
  });

  /// This computer's own shells as a host, by id (`local`, `wsl:<distro>`);
  /// null where it has none, as on a phone. Saved nowhere, so no profile
  /// lists it.
  final HostProfile? Function(String id)? machine;

  static const key = 'sshbox.v2.home';

  final HomeConnect connect;
  final Duration pollEvery;

  String _profile = '';
  List<HostProfile> _hosts = const [];

  /// The host picked, by profile.
  final Map<String, String> _picked = {};
  final Map<String, _Memo> _memos = {};
  final Map<String, _Live> _live = {};
  final Set<String> _connecting = {};
  Timer? _poll;
  bool _polling = false;
  bool _disposed = false;
  Future<void>? _loading;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final raw = (await SharedPreferences.getInstance()).getString(key);
    if (raw != null) {
      try {
        final json = jsonDecode(raw) as Map<String, dynamic>;
        for (final e in (json['picked'] as Map).entries) {
          _picked['${e.key}'] = '${e.value}';
        }
        for (final e in (json['hosts'] as Map).entries) {
          _memos['${e.key}'] = _Memo.fromJson(e.value);
        }
      } catch (_) {
        // Unreadable: the picks are made again.
      }
    }
    _tell();
  }

  String? _written;

  /// Writes the picks and what was read, when either changed.
  Future<void> _save() async {
    await load();
    final next = jsonEncode({
      'picked': _picked,
      'hosts': {for (final e in _memos.entries) e.key: e.value.toJson()},
    });
    if (next == _written) return;
    _written = next;
    await (await SharedPreferences.getInstance()).setString(key, next);
  }

  /// The profile showing and its hosts.
  void show(String profile, List<HostProfile> hosts) {
    _profile = profile;
    _hosts = hosts;
    for (final host in hosts) {
      _live[host.id]?.host = host;
    }
    unawaited(load());
    _tell();
  }

  /// Forgets what is kept of hosts that are no longer saved.
  void prune(Set<String> saved) {
    unawaited(() async {
      await load();
      // This computer's host is saved nowhere.
      final gone = {
        ..._memos.keys,
        ..._live.keys,
      }.difference(saved).where((id) => !isLocalHostId(id)).toSet();
      if (gone.isEmpty) return;
      for (final id in gone) {
        _memos.remove(id);
        _live.remove(id)?.dispose();
      }
      _picked.removeWhere((_, host) => gone.contains(host));
      await _save();
      _tell();
    }());
  }

  // ---- what is picked -------------------------------------------------------

  /// The host whose workspaces show: the one picked, else the first with
  /// Agent mode on, else the first.
  HostProfile? get host {
    final picked = _picked[_profile];
    return (picked != null && isLocalHostId(picked)
            ? machine?.call(picked)
            : _hosts.where((h) => h.id == picked).firstOrNull) ??
        _hosts.where((h) => h.agentMode).firstOrNull ??
        _hosts.firstOrNull;
  }

  /// The host showing is this computer itself.
  bool get onMachine => isLocalHostId(host?.id ?? '');

  List<HostProfile> get otherHosts => [
    if (host?.id != localHostId) ?machine?.call(localHostId),
    for (final h in _hosts)
      if (h.id != host?.id) h,
  ];

  /// A shell was opened on [id]: this computer's brings its sidebar up, and
  /// while that shows, another host's takes its place. Nothing is connected.
  void opened(String id) {
    if (!isLocalHostId(id) && !onMachine) return;
    if (_picked[_profile] == id) return;
    _picked[_profile] = id;
    _changed();
  }

  /// Whether a mode may connect the host showing without being asked. This
  /// computer is connected only for its workspaces, once it has been.
  bool get connectsUnasked => !onMachine || known;

  _Memo get _memo => _memos.putIfAbsent(host?.id ?? '', _Memo.new);
  _Live? get _here => _live[host?.id];

  /// The connection to [hostId], where the sidebar has one.
  HomeLink? linkTo(String hostId) => _live[hostId]?.link;

  bool get connected => _here?.link.isConnected() ?? false;
  bool get connecting => _connecting.contains(host?.id);

  /// Whether the host's workspaces have ever been read.
  bool get known => _memo.cache != null;

  /// Why the last reading failed; null when it did not.
  String? get error => _here?.model.error;

  List<Workspace> get workspaces => _memo.cache ?? const [];

  /// The one picked here, else the host's default, else the first.
  Workspace? get workspace =>
      workspaces.where((w) => w.id == _memo.workspace).firstOrNull ??
      workspaces
          .where((w) => w.id == _memo.prefs.defaultWorkspace)
          .firstOrNull ??
      workspaces.firstOrNull;

  Set<String> get _hidden => _memo.prefs.archived[workspace?.id] ?? const {};

  List<AgentProject> get projects => [
    for (final p in workspace?.projects ?? const <AgentProject>[])
      if (!_hidden.contains(p.id)) p,
  ];

  List<AgentProject> get archived => [
    for (final p in workspace?.projects ?? const <AgentProject>[])
      if (_hidden.contains(p.id)) p,
  ];

  /// The workspace and project of [hostId] that the file at [path] lies in,
  /// by what was last read of them; null where it is in none.
  ({String workspace, String project})? placeOf(String hostId, String path) {
    for (final ws in _memos[hostId]?.cache ?? const <Workspace>[]) {
      for (final p in ws.projects) {
        // A folder from home is known here only by how it ends.
        final within = p.path.startsWith('~/')
            ? path.contains('${p.path.substring(1)}/')
            : path.startsWith('${p.path}/');
        if (within) return (workspace: ws.name, project: p.name);
      }
    }
    return null;
  }

  String? get defaultProject => _memo.prefs.defaultProject[workspace?.id];

  /// The one project open: the one opened last, else the default, else the
  /// first.
  AgentProject? get project {
    final all = projects;
    final ws = workspace?.id;
    return all.where((p) => p.id == _memo.open[ws]).firstOrNull ??
        all.where((p) => p.id == defaultProject).firstOrNull ??
        all.firstOrNull;
  }

  bool get tmux => _here?.link.tmux ?? true;

  /// The open project's terminals; empty until read.
  List<TerminalTab> get terminals => _terminalsOf()?.tabs ?? const [];

  AgentTerminals? _terminalsOf() {
    final live = _here;
    final ws = workspace;
    final p = project;
    if (live == null || ws == null || p == null || !live.link.tmux) return null;
    return live.terminals.putIfAbsent('${ws.id}/${p.id}', () {
      final made = AgentTerminals(live.link.run, ws.id, p.id, p.path)
        ..addListener(_tell);
      if (live.link.isConnected()) unawaited(made.refresh());
      return made;
    });
  }

  HomeAgentStatus statusOf(AgentTab tab) {
    final ws = workspace?.id;
    final info = ws == null ? null : _here?.model.infoOf(ws, tab.id);
    if (info == null) return HomeAgentStatus.notStarted;
    return switch (info.state) {
      'sleeping' => HomeAgentStatus.sleeping,
      'running' when info.asking > 0 => HomeAgentStatus.needsYou,
      'running' => switch (info.turn) {
        true => HomeAgentStatus.working,
        false => HomeAgentStatus.done,
        null => HomeAgentStatus.running,
      },
      _ => HomeAgentStatus.stopped,
    };
  }

  /// Whether an agent of [profile] waits for the user, on a host the sidebar
  /// is connected to.
  bool waiting(String profile) => _live.values.any(
    (live) =>
        live.host.profile == profile &&
        live.link.isConnected() &&
        live.model.workspaces.any(
          (w) => w.allTabs.any(
            (t) => (live.model.infoOf(w.id, t.id)?.asking ?? 0) > 0,
          ),
        ),
  );

  // ---- picking --------------------------------------------------------------

  void pickWorkspace(String id) {
    _memo.workspace = id;
    _changed();
  }

  void openProject(String id) {
    final ws = workspace?.id;
    if (ws == null) return;
    _memo.open[ws] = id;
    _changed();
  }

  /// For every device: [id] is the project its workspace opens on, and that
  /// workspace the one the host opens on.
  Future<void> setDefault(BuildContext context, String id) =>
      _setPref(context, WorkspaceChange.defaultProject, id);

  /// Hides a project on every device; its agents and folder stay.
  Future<void> archive(BuildContext context, String id) =>
      _setPref(context, WorkspaceChange.archive, id);

  Future<void> restore(BuildContext context, String id) =>
      _setPref(context, WorkspaceChange.restore, id);

  Future<void> _setPref(
    BuildContext context,
    WorkspaceChange change,
    String project,
  ) async {
    final ws = workspace?.id;
    if (ws == null || !await ensureConnected(context) || !context.mounted) {
      return;
    }
    final live = _here!;
    await _guard(context, live, () async {
      await live.model.setPref(ws, change, project);
      return null;
    });
  }

  void _changed() {
    unawaited(_save());
    _tell();
  }

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  // ---- the host -------------------------------------------------------------

  /// Picks another host and connects it.
  Future<void> pickHost(BuildContext context, String id) async {
    _picked[_profile] = id;
    _changed();
    if (connectsUnasked) await ensureConnected(context);
  }

  Future<bool> ensureConnected(BuildContext context) async {
    await load();
    final host = this.host;
    if (host == null || !context.mounted) return false;
    if (_live[host.id]?.link.isConnected() ?? false) return true;
    if (!_connecting.add(host.id)) return false;
    _tell();
    try {
      final link = await connect(context, host);
      if (link == null) return false;
      if (_disposed) {
        link.close();
        return false;
      }
      _live.remove(host.id)?.dispose();
      final live = _Live(host, link);
      live.listener = () => _linkChanged(live);
      link.changes.addListener(live.listener);
      live.model.addListener(() => _read(live));
      _live[host.id] = live;
      _poll ??= Timer.periodic(pollEvery, (_) => unawaited(refresh()));
      await live.model.load();
      return true;
    } finally {
      _connecting.remove(host.id);
      _tell();
    }
  }

  void _linkChanged(_Live live) {
    final up = live.link.isConnected();
    if (up == live.up) return;
    live.up = up;
    if (up) unawaited(live.model.load());
    _tell();
  }

  void _read(_Live live) {
    final model = live.model;
    if (model.loaded && model.error == null) {
      _memos.putIfAbsent(live.host.id, _Memo.new)
        ..cache = model.workspaces
        ..prefs = model.prefs;
      unawaited(_save());
    }
    _tell();
  }

  /// Reads the connected hosts again: another window or device may have
  /// changed them, and agents move on.
  Future<void> refresh() async {
    if (_polling) return;
    _polling = true;
    try {
      for (final live in [..._live.values]) {
        if (live.link.isConnected()) await live.model.load();
      }
      if (!_disposed && connected) await _terminalsOf()?.refresh();
    } finally {
      _polling = false;
    }
  }

  // ---- changing what is on the host -----------------------------------------

  /// Runs a change of the workspaces and says what went wrong.
  Future<T?> _guard<T>(
    BuildContext context,
    _Live live,
    Future<T?> Function() change,
  ) async {
    String? why;
    T? made;
    try {
      made = await change();
      why = live.model.notice;
      live.model.notice = null;
    } on AgentCliException catch (e) {
      why = e.message;
    } catch (_) {
      why = 'The host could not be changed.';
    }
    if (why != null && context.mounted) {
      showToast(context, why, type: TuiToastType.warning);
    }
    return made;
  }

  Future<String?> _pickFolder(
    BuildContext context,
    _Live live,
    String start,
  ) async {
    final browser = live.link.browser;
    String? home;
    try {
      home = await browser?.resolveHome();
    } catch (_) {}
    if (!context.mounted) return null;
    return showDialog<String>(
      context: context,
      builder: (_) => FolderPicker(
        start: start,
        browser: browser,
        recent: [
          for (final w in live.model.workspaces)
            for (final p in w.projects) p.path,
        ].take(8).toList(),
        home: home,
      ),
    );
  }

  /// New workspace…; with [onlyIfNone], nothing is asked when connecting
  /// shows that the host has one.
  Future<void> newWorkspace(
    BuildContext context, {
    bool onlyIfNone = false,
  }) async {
    if (!await ensureConnected(context) || !context.mounted) return;
    final live = _here!;
    if (onlyIfNone && live.model.workspaces.isNotEmpty) return;
    final made = await askNameAndFolder(
      context,
      title: 'New workspace',
      nameLabel: 'Workspace name',
      confirmLabel: 'Create',
      pickFolder: (start) => _pickFolder(context, live, start),
      startFolder: '~',
    );
    if (made == null || !context.mounted) return;
    final ws = await _guard(
      context,
      live,
      () => live.model.create(name: made.name, path: made.path),
    );
    if (ws != null) pickWorkspace(ws.id);
  }

  Future<void> addProject(BuildContext context) async {
    if (!await ensureConnected(context) || !context.mounted) return;
    final live = _here!;
    final ws = workspace;
    if (ws == null) return;
    final made = await askNameAndFolder(
      context,
      title: 'New project',
      nameLabel: 'Project name (blank: the folder\'s)',
      confirmLabel: 'Add project',
      pickFolder: (start) => _pickFolder(context, live, start),
      startFolder: '~',
      nameRequired: false,
    );
    if (made == null || !context.mounted) return;
    final added = await _guard(
      context,
      live,
      () => live.model.addProject(ws.id, name: made.name, path: made.path),
    );
    if (added != null) openProject(added.id);
  }

  Future<void> renameProject(BuildContext context, AgentProject p) async {
    final ws = workspace;
    if (ws == null || !await ensureConnected(context) || !context.mounted) {
      return;
    }
    final live = _here!;
    final name = await askText(
      context,
      title: 'Rename project',
      label: 'Name',
      initial: p.name,
    );
    if (name == null || name.isEmpty || !context.mounted) return;
    await _guard(
      context,
      live,
      () => live.model.renameProject(ws.id, p.id, name),
    );
  }

  /// A new terminal on the open project; its number, or null.
  Future<int?> newTerminal(BuildContext context) async {
    if (!await ensureConnected(context) || !context.mounted) return null;
    final terminals = _terminalsOf();
    if (terminals == null) return null;
    await terminals.refresh();
    final made = await terminals.add();
    if (made == null && context.mounted) {
      showToast(
        context,
        terminals.error ?? 'The terminal could not be made.',
        type: TuiToastType.warning,
      );
    }
    return made?.n;
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    for (final live in _live.values) {
      live.dispose();
    }
    _live.clear();
    super.dispose();
  }
}
