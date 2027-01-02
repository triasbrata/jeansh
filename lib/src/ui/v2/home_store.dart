import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:shared_preferences/shared_preferences.dart';

import '../../agent/agent_cli.dart';
import '../../agent/agent_ensure.dart';
import '../../agent/agent_idle.dart';
import '../../agent/agent_install.dart';
import '../../agent/agent_search.dart' show AgentSearchOpen;
import '../../agent/agent_wake_hooks.dart';
import '../../agent/agent_terminals.dart';
import '../../agent/terminal_names.dart';
import '../../agent/agent_workspaces.dart';
import '../../agent/workspace.dart';
import '../../data/secret_store.dart';
import '../../files/file_browser.dart';
import '../../models/host_profile.dart';
import '../../models/project_colour.dart';
import '../../notifications/agent_notices.dart';
import '../../poll_round.dart';
import '../../screen_poll.dart';
import '../../session/local_transport.dart' show isLocalHostId, localHostId;
import '../../session/secret_ask.dart';
import '../../session/session_manager.dart';
import '../agent/agent_dialogs.dart';
import '../agent/close_agent.dart' as closing;
import '../agent/agent_shell.dart' show agentDeviceName;
import '../chat_page.dart' show FolderPicker;
import '../connect_sheet.dart';
import '../toast.dart';
import 'workspace_setup.dart';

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
    this.open,
  });

  final AgentRun run;

  /// A channel on the host, which the launcher's search reads; null where
  /// there is none, and then there is no launcher.
  final AgentSearchOpen? open;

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

/// A tab as the right panel reads it: its host, and what says which project
/// it is of.
typedef PanelTab = ({
  String host,
  ({String workspace, String tab})? agent,
  String? folder,
  String? tmux,
});

/// [HomeConnect] that shows the install on a card of the app, [ui], in place
/// of the install dialog and its toast.
typedef HomeConnectUi = Future<HomeLink?> Function(
  BuildContext context,
  HostProfile host,
  AgentInstallUi ui,
);

/// The connection the app makes: a session of its own, never a tab, with
/// jeansh-agent on the host.
HomeConnect homeConnect(
  SessionManager Function() sessions,
  SecretStore secrets, {
  TransportMaker? transport,
  TransportMaker? Function(HostProfile host)? transportFor,
  Future<AgentInstall> Function(LiveSession session, BuildContext context)?
  ensure,
}) {
  final connect = _connector(
    sessions,
    secrets,
    transport: transport,
    transportFor: transportFor,
    ensure: ensure,
  );
  return (context, host) => connect(context, host, null);
}

/// [homeConnect] for a connect nobody asked for: a password or a key that is
/// not saved is not asked for, and comes back as what it needs.
typedef HomeConnectQuiet =
    Future<({HomeLink? link, SecretKind? needs})> Function(
      BuildContext context,
      HostProfile host,
    );

HomeConnectQuiet homeConnectQuiet(
  SessionManager Function() sessions,
  SecretStore secrets, {
  TransportMaker? transport,
  TransportMaker? Function(HostProfile host)? transportFor,
  Future<AgentInstall> Function(LiveSession session, BuildContext context)?
  ensure,
}) {
  final connect = _connector(
    sessions,
    secrets,
    transport: transport,
    transportFor: transportFor,
    ensure: ensure,
  );
  return (context, host) async {
    SecretKind? needs;
    final link = await connect(
      context,
      host,
      null,
      needs: (kind) => needs = kind,
    );
    return (link: link, needs: needs);
  };
}

/// [homeConnect] for the workspace setup card.
HomeConnectUi homeConnectUi(
  SessionManager Function() sessions,
  SecretStore secrets, {
  TransportMaker? transport,
  TransportMaker? Function(HostProfile host)? transportFor,
  Future<AgentInstall> Function(LiveSession session, BuildContext context)?
  ensure,
}) => _connector(
  sessions,
  secrets,
  transport: transport,
  transportFor: transportFor,
  ensure: ensure,
);

Future<HomeLink?> Function(
  BuildContext,
  HostProfile,
  AgentInstallUi?, {
  void Function(SecretKind? needs)? needs,
})
_connector(
  SessionManager Function() sessions,
  SecretStore secrets, {
  TransportMaker? transport,
  TransportMaker? Function(HostProfile host)? transportFor,
  Future<AgentInstall> Function(LiveSession session, BuildContext context)?
  ensure,
}) => (context, host, ui, {needs}) async {
  final session = sessions().create(
    host,
    transport: transport ?? transportFor?.call(host),
    agentWindow: true,
  );
  if (isLocalHostId(host.id)) {
    // This machine and its distros: no address to reach, no host key, no
    // sign-in.
    await session.connect(secrets: secrets);
    if (!session.isConnected) {
      final why = session.error ?? 'A shell on this machine could not start.';
      session.dispose();
      if (ui != null) {
        ui.failed(why);
      } else if (context.mounted) {
        showToast(context, why, type: TuiToastType.warning);
      }
      return null;
    }
  } else {
    final kept = await connectInSheet(
      context,
      session,
      secrets: secrets,
      inTab: (_) {},
      // With [needs], nobody pressed anything.
      ask: needs == null,
    );
    if (!kept || !session.isConnected || !context.mounted) {
      needs?.call(session.needsSecret);
      session.dispose();
      return null;
    }
  }
  if (!context.mounted) {
    session.dispose();
    return null;
  }
  final install = await (ensure ?? ((s, c) => ensureAgent(s, ctx: c, ui: ui)))(
    session,
    context,
  );
  if (install.status != AgentStatus.installed) {
    session.dispose();
    final why = install.message;
    if (install.status == AgentStatus.failed) {
      final said = why ?? 'jeansh-agent could not be set up on this host.';
      if (ui != null) {
        ui.failed(said);
      } else if (context.mounted) {
        showToast(context, said, type: TuiToastType.warning);
      }
    }
    return null;
  }
  return homeLinkOf(session, close: session.dispose);
};

/// What the sidebar reads a host over, on [session], a connection that is up
/// and has jeansh-agent there; [close] is what giving it up does.
HomeLink homeLinkOf(LiveSession session, {required VoidCallback close}) =>
    HomeLink(
      run: LiveAgentRemote(session).exec,
      changes: session,
      isConnected: () => session.isConnected,
      close: close,
      device: agentDeviceName(),
      tmux: !session.agentOnWindows,
      browser: session.canBrowseFiles ? session.fileBrowser : null,
      commands: session.commands,
      open: session.openChannel,
    );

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

/// What an agent's tab shows of its agent: see [HomeStore.agentOn].
typedef HomeAgent = ({
  String? name,
  HomeAgentStatus? status,
  bool lost,
  bool canFork,
});

/// What is kept of one host between runs: what was picked on it, and its
/// workspaces as last read, shown dimmed while it is not connected.
class _Memo {
  _Memo();

  String? workspace;

  /// By workspace id: the project picked, or opened last under [all].
  final Map<String, String> open = {};

  /// The workspaces whose sidebar is on All projects, by id.
  final Set<String> all = {};

  /// The host's defaults and archived projects, as last read.
  WorkspacePrefs prefs = const WorkspacePrefs();

  /// Null while the host was never read.
  List<Workspace>? cache;

  Map<String, dynamic> toJson() => {
    'ws': ?workspace,
    'open': open,
    if (all.isNotEmpty) 'all': [...all],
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
    if (json['all'] case final List ids) {
      memo.all.addAll(ids.whereType<String>());
    }
    // What was kept before one project or all of them was the pick: several
    // unfolded at once are All projects now.
    if (json['unfolded'] case final Map unfolded) {
      for (final e in unfolded.entries) {
        if (e.value case final List ids when ids.length > 1) {
          memo.all.add('${e.key}');
        }
      }
    }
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
    : model = AgentWorkspaces(
        AgentCli(link.run, device: link.device, host: host.id, open: link.open),
      );

  HostProfile host;
  final HomeLink link;
  final AgentWorkspaces model;

  /// By `workspace/project`, the project empty for those of none.
  final Map<String, AgentTerminals> terminals = {};

  /// By workspace id: its terminals listed elsewhere than their session names
  /// say, and where (see [movedTerminals]).
  final moved = <String, Map<String, String>>{};
  late VoidCallback listener;
  bool up = true;

  /// Takes [AgentWakeHooks]'s loan of this connection back.
  VoidCallback? dropHookLink;

  void dispose() {
    dropHookLink?.call();
    link.changes.removeListener(listener);
    model.onStates = null;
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
/// The hosts a sidebar mode has shown. One whose connection is down when the
/// mode first shows it is connected by the mode; a connection that failed or
/// dropped later is Retry's, not asked again at every build.
class ShownHosts {
  ShownHosts(this.store);

  final HomeStore store;
  final _shown = <String>{};

  /// Connects [host], the one showing, the first time it is shown, as a
  /// terminal's Git button does: after the frame, a connection tells its
  /// listeners. True while that is to come or under way and nothing of the
  /// host is known yet, so the mode says it is connecting and not that there
  /// is no workspace.
  bool connecting(BuildContext context, HostProfile? host) {
    if (host == null) return false;
    final first = _shown.add(host.id);
    if (store.connected || !store.connectsUnasked) return false;
    if (first) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Nobody asked for this one: it puts no question for a password.
        if (context.mounted) {
          unawaited(store.ensureConnected(context, ask: false));
        }
      });
      return !store.known;
    }
    return store.connecting && !store.known;
  }
}

class HomeStore extends ChangeNotifier {
  HomeStore({
    required this.connect,
    this.connectUi,
    this.connectQuietly,
    this.openTerminal,
    this.pollEvery = const Duration(seconds: 5),
    this.machine,
  });

  /// This computer's own shells as a host, by id (`local`, `wsl:<distro>`);
  /// null where it has none, as on a phone. Saved nowhere, so no profile
  /// lists it.
  final HostProfile? Function(String id)? machine;

  static const key = 'sshbox.v2.home';

  final HomeConnect connect;

  /// [connect] that shows an install on the setup card; null falls back to
  /// [connect], which asks in its own dialog.
  final HomeConnectUi? connectUi;

  /// [connect] for a connect nobody asked for; null falls back to [connect].
  final HomeConnectQuiet? connectQuietly;

  /// Opens [host]'s plain terminal, which the setup card offers in place of
  /// Agent mode; null where there is nowhere to open one.
  final void Function(HostProfile host)? openTerminal;
  final Duration pollEvery;

  /// The hosts whose last such connect stopped for a secret not saved.
  final _needs = <String, SecretKind>{};

  /// What the picked host's connect needs asking for, or null. A button that
  /// says so asks: [ensureConnected].
  SecretKind? get needsSecret {
    final id = host?.id;
    return id == null || isLive(id) ? null : _needs[id];
  }

  String _profile = '';
  List<HostProfile> _hosts = const [];

  /// Hosts the sidebar was given that no profile lists, such as this machine
  /// once Agent mode was set up on it; for this run.
  final Map<String, HostProfile> _extra = {};

  List<HostProfile> get _all => [
    ..._hosts,
    for (final h in _extra.values)
      if (!_hosts.any((s) => s.id == h.id)) h,
  ];

  /// The saved hosts of every profile, by which a tab or an agent of another
  /// profile's host is followed to it.
  List<HostProfile> _saved = const [];

  /// Such a host, while the sidebar is on it: it is no profile's pick.
  HostProfile? _visit;

  /// The host picked, by profile.
  final Map<String, String> _picked = {};
  final Map<String, _Memo> _memos = {};
  final Map<String, _Live> _live = {};
  final Set<String> _connecting = {};
  ScreenPoll? _poll;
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

  /// The profile showing, its hosts, and the [saved] ones of every profile.
  void show(
    String profile,
    List<HostProfile> hosts, [
    List<HostProfile> saved = const [],
  ]) {
    final switched = profile != _profile;
    _profile = profile;
    _hosts = hosts;
    _saved = saved;
    for (final host in hosts) {
      _live[host.id]?.host = host;
    }
    if (_visit case final visit?) {
      if (hosts.any((h) => h.id == visit.id)) {
        // Its profile came with the tab: it is that profile's pick now.
        _picked[profile] = visit.id;
        _visit = null;
        unawaited(_save());
      } else {
        _visit = switched
            ? null
            : saved.where((h) => h.id == visit.id).firstOrNull;
      }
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
    if (_visit case final visit?) return visit;
    final picked = _picked[_profile];
    return _all.where((h) => h.id == picked).firstOrNull ??
        (picked != null && isLocalHostId(picked)
            ? machine?.call(picked)
            : null) ??
        _hosts.where((h) => h.agentMode).firstOrNull ??
        _hosts.firstOrNull;
  }

  /// The host showing is this computer itself.
  bool get onMachine => isLocalHostId(host?.id ?? '');

  List<HostProfile> get otherHosts {
    // This computer first, set up or not.
    final mine = _extra[localHostId] ?? machine?.call(localHostId);
    return [
      if (mine != null && mine.id != host?.id) mine,
      for (final h in _all)
        if (h.id != host?.id && h.id != localHostId) h,
    ];
  }

  /// What the picker lists: this computer first, set up or not, then the
  /// profile's hosts, and what else is showing.
  List<HostProfile> get machines {
    final mine = _extra[localHostId] ?? machine?.call(localHostId);
    final shown = host;
    return [
      ?mine,
      for (final h in _all)
        if (h.id != localHostId) h,
      if (shown != null &&
          shown.id != localHostId &&
          !_all.any((h) => h.id == shown.id))
        shown,
    ];
  }

  /// [hostId]'s workspaces, as last read: nothing is asked of it.
  List<Workspace> workspacesOf(String hostId) =>
      _memos[hostId]?.cache ?? const [];

  bool connectingTo(String hostId) => _connecting.contains(hostId);

  /// Why [hostId]'s last reading failed; null when it did not.
  String? errorOf(String hostId) => _live[hostId]?.model.error;

  /// The picker's choice: the sidebar moves to [hostId] and [workspaceId],
  /// and connects as [pickHost] does.
  Future<void> pickPlace(
    BuildContext context,
    String hostId,
    String workspaceId,
  ) {
    _memos.putIfAbsent(hostId, _Memo.new).workspace = workspaceId;
    return pickHost(context, hostId);
  }

  /// A tab of [place] on [hostId] is showing: where one project is picked
  /// there, it is that one now, so that the tab has its row.
  void followProject(
    String hostId,
    ({String workspace, String project}) place,
  ) {
    final memo = _memos[hostId];
    final (:workspace, :project) = place;
    if (memo == null ||
        memo.all.contains(workspace) ||
        memo.open[workspace] == project ||
        (memo.prefs.archived[workspace]?.contains(project) ?? false)) {
      return;
    }
    memo.open[workspace] = project;
    _changed();
  }

  /// Whether the profile showing has [id], or this computer does.
  bool _own(String id) =>
      _all.any((h) => h.id == id) ||
      (isLocalHostId(id) && machine?.call(id) != null);

  /// Whether the sidebar can be put on [id]: a saved host of any profile.
  bool _follows(String id) => _own(id) || _saved.any((h) => h.id == id);

  /// Puts the sidebar on [id]: the profile's pick, or, for a host saved in
  /// another profile, a visit.
  void _go(String id) {
    _visit = _own(id) ? null : _saved.where((h) => h.id == id).firstOrNull;
    if (_visit == null) _picked[_profile] = id;
  }

  String? get _goneTo => _visit?.id ?? _picked[_profile];

  /// Ends a visit to [id], back to the profile's own pick. False where the
  /// sidebar was not visiting it.
  bool leaveVisit(String id) {
    if (_visit?.id != id) return false;
    _visit = null;
    _tell();
    return true;
  }

  /// The sidebar is where the tab showing is: on its machine, and on its
  /// workspace where the tab says which. Nothing is connected. [anyProfile]
  /// is an agent's: it takes the sidebar to a machine another profile saved,
  /// where anything else stays.
  void follow(String hostId, [String? workspaceId, bool anyProfile = false]) {
    if (!(anyProfile ? _follows(hostId) : _own(hostId))) return;
    final memo = workspaceId == null
        ? null
        : _memos.putIfAbsent(hostId, _Memo.new);
    // A pick may name a host that does not show, one moved to another
    // profile since: that one is gone to again.
    if (_goneTo == hostId &&
        host?.id == hostId &&
        memo?.workspace == workspaceId) {
      return;
    }
    if (host?.id != hostId) _followed = hostId;
    _go(hostId);
    memo?.workspace = workspaceId;
    _changed();
  }

  /// The profile's saved hosts, for the setup card's other machines.
  List<HostProfile> get hosts => List.unmodifiable(_hosts);

  /// A shell was opened on [id]: this computer's brings its sidebar up, and
  /// while that shows, another host's takes its place. Nothing is connected.
  void opened(String id) {
    if (id == _followed) _followed = null;
    if (!isLocalHostId(id) && !onMachine) return;
    if (_goneTo == id) return;
    _go(id);
    _changed();
  }

  /// Whether a mode may connect the host showing without being asked. This
  /// computer is connected only for its workspaces, once it has been, and so
  /// is a host the sidebar only followed a tab to: connecting a new one can
  /// ask to install jeansh-agent, which changing tabs must not.
  bool get connectsUnasked => known || (!onMachine && host?.id != _followed);

  /// The host a tab brought the sidebar to, until it is picked.
  String? _followed;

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

  /// Whether [hostId] is the profile's and was read to have no workspace:
  /// Files and Git follow its terminal there.
  bool hasNoWorkspace(String hostId) =>
      _hosts.any((h) => h.id == hostId) &&
      (_memos[hostId]?.cache?.isEmpty ?? false);

  /// Whether [hostId] is the profile's and has a project, by what was last
  /// read of it.
  bool hasProjects(String hostId) =>
      _hosts.any((h) => h.id == hostId) &&
      (_memos[hostId]?.cache ?? const []).any((w) => w.projects.isNotEmpty);

  /// The workspace and project of [hostId] that hold [folder], by their ids:
  /// the deepest, where one lies in another.
  ({String workspace, String project})? projectAt(
    String hostId,
    String folder,
  ) {
    ({String workspace, String project})? found;
    var depth = -1;
    for (final ws in _memos[hostId]?.cache ?? const <Workspace>[]) {
      for (final p in ws.projects) {
        // A folder from home is known here only by how it ends.
        final within = p.path.startsWith('~')
            ? '$folder/'.contains('${p.path.substring(1)}/')
            : '$folder/'.startsWith('${p.path}/');
        if (within && p.path.length > depth) {
          depth = p.path.length;
          found = (workspace: ws.id, project: p.id);
        }
      }
    }
    return found;
  }

  /// The workspace and project of [hostId] that a tab is of: an agent's by
  /// its [agent]; a file, a diff or a database by the [folder] it is about;
  /// else a project's terminal, and what was opened beside it, by its [tmux]
  /// session. Null where it is of none.
  ({String workspace, String project})? placeOfTab(
    String hostId, {
    ({String workspace, String tab})? agent,
    String? folder,
    String? tmux,
  }) {
    if (agent != null) {
      final ws = _memos[hostId]?.cache
          ?.where((w) => w.id == agent.workspace)
          .firstOrNull;
      final project = ws?.projectOfTab(agent.tab);
      return project == null ? null : (workspace: ws!.id, project: project.id);
    }
    if (folder != null) return projectAt(hostId, folder);
    final parts = tmux?.split('_') ?? const [];
    if (parts.length != 4 || parts.first != 'ade') return null;
    // Where it was moved to, else the project it is named for, if any.
    final project = _live[hostId]?.moved[parts[1]]?[tmux] ?? parts[2];
    return project.isEmpty ? null : (workspace: parts[1], project: project);
  }

  /// The project at [place] where it is one of those listed: on [hostId] the
  /// sidebar's, in its workspace, and not archived.
  String? listedProject(
    String hostId,
    ({String workspace, String project})? place,
  ) {
    if (place == null ||
        hostId != host?.id ||
        place.workspace != workspace?.id) {
      return null;
    }
    return projects.any((p) => p.id == place.project) ? place.project : null;
  }

  /// Shows [hostId], on the project at [place], without connecting.
  void showPlace(String hostId, [({String workspace, String project})? place]) {
    _followed = null;
    _go(hostId);
    if (place != null) {
      final memo = _memos[hostId]!;
      memo.workspace = place.workspace;
      final there = memo.cache
          ?.where((w) => w.id == place.workspace)
          .firstOrNull;
      if (_several(memo, there)) memo.all.remove(place.workspace);
      memo.open[place.workspace] = place.project;
    }
    _changed();
  }

  /// Colours picked that the stored workspace does not hold, by host,
  /// workspace and project: one a host's agent is too old to keep stays until
  /// the app closes.
  final _colours = <String, ProjectColour>{};

  /// [projectColours] of each list of projects asked about, which takes longer
  /// than a row can give: a tree asks for thousands. A list with a project or a
  /// saved colour changed is a new one, and is worked out again.
  final _savedColours = Expando<Map<String, ProjectColour>>();

  /// The colour of [project] of [ws] on [hostId]; null where there is none.
  ProjectColour? projectColourOf(String hostId, Workspace ws, String project) =>
      _colours['$hostId/${ws.id}/$project'] ??
      (_savedColours[ws.projects] ??= projectColours(ws.projects))[project];

  /// The colour of the project at [place] on [hostId], whichever machine is
  /// picked; null where [place] is of none.
  Color? colourAt(String hostId, ({String workspace, String project})? place) {
    final ws = _memos[hostId]?.cache
        ?.where((w) => w.id == place?.workspace)
        .firstOrNull;
    return ws == null
        ? null
        : projectColourOf(hostId, ws, place!.project)?.picked;
  }

  /// Whether [hostId]'s agent was found too old to keep a project's colour.
  bool coloursLost(String hostId) =>
      _live[hostId]?.model.cli.coloursRefused ?? false;

  Future<void> _colourWrites = Future.value();

  /// Shows [project] in [colour] at once and writes it, one write at a time,
  /// the newest colour alone.
  Future<void> setProjectColour(
    BuildContext context,
    String hostId,
    String ws,
    String project,
    ProjectColour colour,
  ) {
    final key = '$hostId/$ws/$project';
    _colours[key] = colour;
    _tell();
    return _colourWrites = _colourWrites.then((_) async {
      final live = _live[hostId];
      if (live == null || _colours[key] != colour || !context.mounted) return;
      await _guard(
        context,
        live,
        () => live.model.setProjectColour(ws, project, colour),
      );
      // Where the host keeps none, what is shown is all there is of it.
      if (!live.model.cli.coloursRefused && _colours[key] == colour) {
        _colours.remove(key);
      }
      _tell();
    });
  }

  String? get defaultProject => _memo.prefs.defaultProject[workspace?.id];

  /// Whether All projects is there to pick: with two or more not archived.
  bool get offersAll => _several(_memo, workspace);

  /// Whether the sidebar is on All projects, which is Files' and Git's every
  /// root; else it is on [project] alone. A pick of it is kept, and waits,
  /// while there is one project.
  bool get allProjects => offersAll && _memo.all.contains(workspace?.id);

  /// The project picked; null on All projects.
  AgentProject? get picked => allProjects ? null : project;

  /// The projects whose tabs the sidebar lists, and whose roots Files and Git
  /// show.
  List<AgentProject> get shownProjects => [
    if (allProjects) ...projects else ?project,
  ];

  /// The project something new goes in: the one picked, and on All projects
  /// the default, else the first.
  AgentProject? get project => _projectOf(_memo, workspace);

  static bool _several(_Memo memo, Workspace? ws) {
    final hidden = memo.prefs.archived[ws?.id] ?? const {};
    return (ws?.projects.where((p) => !hidden.contains(p.id)).length ?? 0) > 1;
  }

  static AgentProject? _projectOf(_Memo memo, Workspace? ws) {
    final hidden = memo.prefs.archived[ws?.id] ?? const {};
    final all = [
      for (final p in ws?.projects ?? const <AgentProject>[])
        if (!hidden.contains(p.id)) p,
    ];
    final open = memo.all.contains(ws?.id) ? null : memo.open[ws?.id];
    return all.where((p) => p.id == open).firstOrNull ??
        all
            .where((p) => p.id == memo.prefs.defaultProject[ws?.id])
            .firstOrNull ??
        all.firstOrNull;
  }

  // ---- what the right panel shows ------------------------------------------

  /// What the tab on screen is of, as the right panel's Files and Git follow
  /// it (#1138): its project is theirs, on All projects too. A pick by hand
  /// takes it away until another tab is shown. Null on a phone.
  PanelTab? _onTab;

  void onTab(PanelTab? tab) {
    if (tab == _onTab) return;
    _onTab = tab;
    _tell();
  }

  String? get _tabProject => switch (_onTab) {
    null => null,
    final t => listedProject(
      t.host,
      placeOfTab(t.host, agent: t.agent, folder: t.folder, tmux: t.tmux),
    ),
  };

  /// The project Files and Git are on: the tab's, else the sidebar's.
  AgentProject? get panelProject {
    final tab = _tabProject;
    return projects.where((p) => p.id == tab).firstOrNull ?? project;
  }

  /// Whether they show every project, as the sidebar's All projects does.
  bool get panelAll => _tabProject == null && allProjects;

  /// The projects whose roots they show.
  List<AgentProject> get panelProjects => [
    if (panelAll) ...projects else ?panelProject,
  ];

  bool get tmux => _here?.link.tmux ?? true;

  /// The terminals of [project] with a row in the sidebar, see
  /// [sidebarTerminals]; empty until read.
  List<TerminalTab> terminalsOf(AgentProject project) => sidebarTerminals(
    _terminalsFor(project)?.tabs ?? const [],
    hasPanel: project.tabs.isNotEmpty,
  );

  /// The terminals of no project; empty until read.
  List<TerminalTab> get looseTerminals => _loose?.tabs ?? const [];

  AgentTerminals? _terminalsFor(AgentProject? p) =>
      p == null ? null : _terminalsIn(p.id, p.path);

  /// A workspace has no folder of its own: they open in the host's home.
  AgentTerminals? get _loose => _terminalsIn('', '~');

  AgentTerminals? _terminalsIn(String project, String folder) {
    final live = _here;
    final ws = workspace;
    if (live == null || ws == null || !live.link.tmux) return null;
    return live.terminals.putIfAbsent('${ws.id}/$project', () {
      final made =
          AgentTerminals(
              live.link.run,
              ws.id,
              project,
              folder,
              names: TerminalNames.of(live.host.id),
              open: live.link.open,
              host: live.host.id,
            )
            ..onMoved = ((moved) => live.moved[ws.id] = moved)
            ..addListener(_tell);
      if (project.isEmpty) {
        made.known = () => _memos[live.host.id]?.cache
            ?.where((w) => w.id == ws.id)
            .firstOrNull
            ?.projects
            .map((p) => p.id)
            .toSet();
      }
      if (live.link.isConnected()) unawaited(made.refresh());
      return made;
    });
  }

  /// Whether [tab]'s helper on the host is older than the one installed.
  bool needsReload(AgentTab tab) {
    final ws = workspace?.id;
    return ws != null &&
        (_here?.model.infoOf(ws, tab.id)?.needsReload ?? false);
  }

  /// Whether [project]'s folder is not on the host: false until it is read.
  bool missing(AgentProject project) =>
      _folderOk['${_here?.host.id}\n${project.path}'] == false;

  /// What was found of each project's folder, by host and path.
  final _folderOk = <String, bool>{};
  final _probing = <String>{};

  /// Looks once for each project's folder, as the agent window does. A host
  /// that cannot be asked is not warned about.
  void _probeFolders(_Live live) {
    final browser = live.link.browser;
    if (browser == null) return;
    for (final w in live.model.workspaces) {
      for (final p in w.projects) {
        final key = '${live.host.id}\n${p.path}';
        if (_folderOk.containsKey(key) || !_probing.add(key)) continue;
        unawaited(() async {
          try {
            var at = p.path;
            if (at == '~' || at.startsWith('~/')) {
              at = (await browser.resolveHome()) + at.substring(1);
            }
            final kind = await browser.stat(at);
            _folderOk[key] = kind == RemoteEntryKind.directory;
            _tell();
          } catch (_) {
          } finally {
            _probing.remove(key);
          }
        }());
      }
    }
  }

  HomeAgentStatus statusOf(AgentTab tab) {
    final ws = workspace?.id;
    return _statusOf(ws == null ? null : _here?.model.infoOf(ws, tab.id));
  }

  /// [statusOf] in words, or the wait for the plan's usage limit where an
  /// agent that would else read as done or asleep waits for it.
  String statusWords(AgentTab tab) {
    final ws = workspace?.id;
    final status = statusOf(tab);
    final quiet = switch (status) {
      HomeAgentStatus.done ||
      HomeAgentStatus.running ||
      HomeAgentStatus.sleeping => true,
      _ => false,
    };
    final wait = ws == null || !quiet
        ? null
        : agentLimitNote(_here?.model.infoOf(ws, tab.id));
    return wait ?? status.label;
  }

  /// What an agent's tab shows of the agent [tabId] in [workspaceId] of
  /// [hostId], by what was last read of it: nothing is asked of the host for
  /// it. [name] is null where the agent is not among what was read, [status]
  /// where the host was not connected in this run or its connection is gone,
  /// which [lost] says.
  /// Whether [tab] has any conversation to fork yet.
  bool canFork(AgentTab tab) {
    final ws = workspace?.id;
    final info = ws == null ? null : _here?.model.infoOf(ws, tab.id);
    return _canForkWith(tab, info);
  }

  static bool _canForkWith(AgentTab tab, AgentInfo? info) {
    if (tab.forkOf != null && tab.forkOf!.isNotEmpty) return true;
    if (info?.turn == true || info?.spoken == true) return true;
    if (info?.spoken == false) return false;
    return tab.session != null && tab.session!.isNotEmpty;
  }

  HomeAgent agentOn(String hostId, String workspaceId, String tabId) {
    final live = _live[hostId];
    final up = live?.link.isConnected() ?? false;
    final tab = _memos[hostId]?.cache
        ?.where((w) => w.id == workspaceId)
        .firstOrNull
        ?.allTabs
        .where((t) => t.id == tabId)
        .firstOrNull;
    final info = up ? live!.model.infoOf(workspaceId, tabId) : null;
    return (
      name: tab?.name,
      status: up ? _statusOf(info) : null,
      lost: live != null && !up,
      canFork: tab != null && _canForkWith(tab, info),
    );
  }

  static HomeAgentStatus _statusOf(AgentInfo? info) {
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

  /// The agents of [hostId] by the sidebar's own connection to it: how many
  /// there are, work and wait for the user. Null where it has none up.
  ({int agents, int working, int needsYou})? countsOf(String hostId) {
    final live = _live[hostId];
    if (live == null || !live.link.isConnected()) return null;
    final all = [
      for (final ws in live.model.workspaces)
        for (final tab in ws.allTabs)
          _statusOf(live.model.infoOf(ws.id, tab.id)),
    ];
    int of(HomeAgentStatus status) => all.where((s) => s == status).length;
    return (
      agents: all.length,
      working: of(HomeAgentStatus.working),
      needsYou: of(HomeAgentStatus.needsYou),
    );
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
    _onTab = null;
    _memo.workspace = id;
    _changed();
  }

  /// Picks the project [id]: the sidebar lists it alone, and Files and Git
  /// are on it.
  void openProject(String id) {
    final ws = workspace?.id;
    if (ws == null) return;
    _onTab = null;
    // With one project there is no All projects to leave.
    if (offersAll) _memo.all.remove(ws);
    _memo.open[ws] = id;
    _changed();
  }

  /// Something of the project [id] was opened: it is picked, unless All
  /// projects is, which lists it already.
  void showProject(String id) {
    if (!allProjects) openProject(id);
  }

  void pickAllProjects() {
    final ws = workspace?.id;
    if (ws == null) return;
    _onTab = null;
    _memo.all.add(ws);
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

  /// Picks another host, connecting nothing.
  void reveal(String id) {
    _followed = null;
    _go(id);
    _changed();
  }

  /// Picks another host and connects it.
  Future<void> pickHost(BuildContext context, String id) async {
    _followed = null;
    _go(id);
    _changed();
    if (connectsUnasked) await ensureConnected(context);
  }

  Future<bool> ensureConnected(BuildContext context, {bool ask = true}) async {
    await load();
    final host = this.host;
    if (host == null || !context.mounted) return false;
    return connectHost(context, host, ask: ask);
  }

  /// Whether the sidebar holds a live connection to [hostId].
  bool isLive(String hostId) => _live[hostId]?.link.isConnected() ?? false;

  /// Whether [hostId] was read, as it was last time, and had no workspace.
  bool knownEmpty(String hostId) => _memos[hostId]?.cache?.isEmpty ?? false;

  /// Whether [hostId] was read, as it was last time, and had a workspace.
  bool hadWorkspaces(String hostId) =>
      _memos[hostId]?.cache?.isNotEmpty ?? false;

  /// Whether the connected [hostId] has a workspace.
  bool hasWorkspaces(String hostId) =>
      _live[hostId]?.model.workspaces.isNotEmpty ?? false;

  /// For picking a folder on [hostId]; null where it is not connected or its
  /// files cannot be read.
  FileBrowser? browserOf(String hostId) => _live[hostId]?.link.browser;

  /// The folders already used by [hostId]'s projects, newest last read first.
  List<String> foldersOf(String hostId) => [
    for (final w in _live[hostId]?.model.workspaces ?? const <Workspace>[])
      for (final p in w.projects) p.path,
  ];

  /// Connects [host], over [ui] when the setup card shows the install.
  Future<bool> connectHost(
    BuildContext context,
    HostProfile host, {
    AgentInstallUi? ui,
    bool ask = true,
  }) async {
    if (_live[host.id]?.link.isConnected() ?? false) return true;
    if (!_connecting.add(host.id)) return false;
    _needs.remove(host.id);
    _tell();
    try {
      final HomeLink? link;
      final quietly = ask ? null : connectQuietly;
      if (quietly != null) {
        final made = await quietly(context, host);
        link = made.link;
        if (made.needs case final kind?) _needs[host.id] = kind;
      } else {
        link = ui != null && connectUi != null
            ? await connectUi!(context, host, ui)
            : await connect(context, host);
      }
      if (link == null) return false;
      if (_disposed) {
        link.close();
        return false;
      }
      // Another profile's saved host is not one more of this one's.
      if (!_hosts.any((h) => h.id == host.id) &&
          !_saved.any((h) => h.id == host.id)) {
        _extra[host.id] = host;
      }
      await _hold(host, link).model.load();
      return true;
    } finally {
      _connecting.remove(host.id);
      _tell();
    }
  }

  /// Reads [host] over [link], a connection somebody else made and has up,
  /// which the store does not close. The call answered gives it back.
  VoidCallback lend(HostProfile host, HomeLink link) {
    _needs.remove(host.id);
    final live = _hold(host, link);
    unawaited(live.model.load());
    _tell();
    return () {
      if (_disposed || _live[host.id] != live) return;
      _live.remove(host.id)!.dispose();
      _tell();
    };
  }

  /// Takes [link] as the connection to [host], in the place of the last.
  _Live _hold(HostProfile host, HomeLink link) {
    _live.remove(host.id)?.dispose();
    final live = _Live(host, link);
    live.listener = () => _linkChanged(live);
    link.changes.addListener(live.listener);
    live.model.addListener(() => _read(live));
    live.model.onStates = (reading) =>
        agentNotices.read(live.host, live.model, reading);
    _live[host.id] = live;
    live.dropHookLink = AgentWakeHooks.register(
      AgentHookLink(
        host: host,
        cli: live.model.cli,
        isConnected: link.isConnected,
        changes: link.changes,
      ),
    );
    // What the agents say feeds the notifications too, so that part goes on
    // behind a hidden window while anyone is to be told.
    _poll ??= ScreenPoll(
      pollEvery,
      () => unawaited(refresh()),
      whileHidden: () => agentNotices.listening,
      ahead: true,
    );
    return live;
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
      _probeFolders(live);
    }
    _tell();
  }

  /// Reads the connected hosts again: another window or device may have
  /// changed them, and agents move on.
  Future<void> refresh() async {
    if (_polling) return;
    _polling = true;
    try {
      // In a round the agents are asked for at the tick itself, ahead of the
      // views: a view's connection that stopped answering is then never waited
      // for, so "needs you" is told as soon as ever. [load] takes the answer.
      if (PollRound.current != null) {
        for (final live in _live.values) {
          if (live.link.isConnected()) live.model.cli.agents().ignore();
        }
      }
      for (final live in [..._live.values]) {
        if (!live.link.isConnected()) continue;
        await live.model.load();
        // A folder that could not be asked about is asked about again.
        if (!_disposed) _probeFolders(live);
      }
      if (!_disposed && connected && ScreenPoll.shown) {
        await _loose?.refresh();
        for (final p in shownProjects) {
          await _terminalsFor(p)?.refresh();
        }
      }
    } finally {
      _polling = false;
    }
  }

  /// The window brought the agent [tabId] of [workspaceId] in (an import) and
  /// shows it: [hostId] is read at once, as a [refresh] already under way may
  /// have read it before that was written, and the agent's project is opened,
  /// so that the sidebar lists it.
  Future<void> showImported(
    String hostId,
    String workspaceId,
    String tabId,
  ) async {
    final live = _live[hostId];
    if (live == null || !live.link.isConnected()) return;
    await live.model.load();
    final project = live.model.workspaces
        .where((w) => w.id == workspaceId)
        .firstOrNull
        ?.projectOfTab(tabId);
    if (_disposed || project == null) return;
    _memos.putIfAbsent(hostId, _Memo.new).open[workspaceId] = project.id;
    _changed();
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

  /// The "Create a workspace" and "New workspace…" of every mode: the setup
  /// card for [host], which installs jeansh-agent where it is not and asks
  /// for the workspace's name and its first project. With [onlyIfNone],
  /// nothing is made when connecting shows that the host has a workspace.
  Future<void> createWorkspaceFor(
    BuildContext context,
    HostProfile host, {
    bool onlyIfNone = false,
  }) => showWorkspaceSetup(context, this, host, onlyIfNone: onlyIfNone);

  /// Picks [host] and the workspace just made on it, and makes the project
  /// its default; the toast says so. Null when the host would not.
  Future<Workspace?> createFirst(
    BuildContext context,
    HostProfile host, {
    required String name,
    required String path,
    required String projectName,
  }) async {
    final live = _live[host.id];
    if (live == null) return null;
    final ws = await _guard(
      context,
      live,
      () => live.model.create(
        name: name,
        path: path,
        projectName: projectName,
        firstAgent: false,
      ),
    );
    if (ws == null) return null;
    _go(host.id);
    _memos.putIfAbsent(host.id, _Memo.new).workspace = ws.id;
    final project = ws.projects.first;
    if (!context.mounted) return ws;
    await _guard(context, live, () async {
      await live.model.setPref(
        ws.id,
        WorkspaceChange.defaultProject,
        project.id,
      );
      return null;
    });
    _changed();
    if (context.mounted) {
      showToast(
        context,
        'Default set: ${ws.name} / ${project.name}',
        type: TuiToastType.success,
        logAs: 'default set',
      );
    }
    return ws;
  }

  /// Adds the hooks that wake a sleeping agent, as installing it means to
  /// do; a refusal is a toast and nothing more.
  Future<void> installWakeHooks(BuildContext context, HostProfile host) async {
    final live = _live[host.id];
    if (live == null) return;
    try {
      await live.model.cli.hookInstall();
      await AgentWakeHooks.remember(host.id, 'installed');
    } catch (_) {
      if (context.mounted) {
        showToast(
          context,
          'The wake hooks could not be added on ${host.displayName}. '
          'Add them in Settings › Agents or the workspace menu.',
          type: TuiToastType.warning,
          logAs: 'wake hooks',
        );
      }
    }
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
    // All projects picked and waiting for a second one: this is it.
    final waiting = !offersAll && _memo.all.contains(ws.id);
    final added = await _guard(
      context,
      live,
      () => live.model.addProject(ws.id, name: made.name, path: made.path),
    );
    if (added != null && !waiting) openProject(added.id);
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

  /// A new terminal of the project [of] that is a tab of its own, in no
  /// panel: a session of no project, started in its folder and bound to it.
  /// Its shell runs [run] where one is given. The session's name, or null
  /// where none was made.
  Future<String?> newProjectTerminal(
    BuildContext context,
    AgentProject of, {
    String run = '',
    TerminalTypeGuard? guard,
  }) async {
    AgentTerminals? loose;
    final made = await _newTerminal(
      context,
      () => loose = _loose,
      folder: of.path,
      run: run,
      guard: guard,
    );
    if (made == null) return null;
    // The list it goes to is made, so that it shows there at once.
    _terminalsFor(of);
    // Where it is not bound it is one of no project, still opened.
    if (!await loose!.move(made, of.id) && context.mounted) {
      showToast(
        context,
        'The terminal could not be listed under ${of.name}.',
        type: TuiToastType.warning,
      );
    }
    await refreshTerminals();
    return made.session;
  }

  /// Reads every terminal list of the host [hostId], else the one shown,
  /// again: one was made, moved or renamed.
  Future<void> refreshTerminals([String? hostId]) async {
    final live = hostId == null ? _here : _live[hostId];
    if (live == null) return;
    for (final list in [...live.terminals.values]) {
      await list.refresh();
    }
  }

  /// A new terminal of no project; null where none was made.
  Future<TerminalTab?> newLooseTerminal(
    BuildContext context, {
    String run = '',
    TerminalTypeGuard? guard,
  }) => _newTerminal(context, () => _loose, run: run, guard: guard);

  /// Lists [terminal] under the project [to], '' for none, on every device.
  Future<void> moveTerminal(
    BuildContext context,
    TerminalTab terminal,
    String to,
  ) async {
    if (!await ensureConnected(context) || !context.mounted) return;
    final from = _loose;
    if (from == null) return;
    // The list it goes to is made, so that it shows there at once.
    _terminalsFor(projects.where((p) => p.id == to).firstOrNull);
    if (!await from.move(terminal, to)) {
      if (context.mounted) {
        showToast(
          context,
          'The terminal could not be moved.',
          type: TuiToastType.warning,
        );
      }
      return;
    }
    await refreshTerminals();
  }

  /// Closes the agent [tab] of the workspace on show, as the agent window
  /// does; false where it was not closed.
  Future<bool> closeAgent(BuildContext context, AgentTab tab) async {
    final live = _here;
    final ws = workspace?.id;
    if (live == null || ws == null) return false;
    return closing.closeAgent(
      context,
      live.model,
      hostId: live.host.id,
      workspace: ws,
      tab: tab,
      undone: () => unawaited(refresh()),
    );
  }

  /// Asks for a name for [terminal] and gives it to its session, for every
  /// device; blank for the default.
  Future<void> renameTerminal(
    BuildContext context,
    TerminalTab terminal,
  ) async {
    if (!await ensureConnected(context) || !context.mounted) return;
    final list = _loose;
    if (list == null) return;
    final title = await askText(
      context,
      title: 'Rename terminal',
      label: terminal.renameLabel,
      initial: terminal.title,
    );
    if (title == null) return;
    try {
      if (await list.rename(terminal, title)) return await refreshTerminals();
    } catch (_) {}
    if (context.mounted) {
      showToast(
        context,
        'The terminal could not be renamed.',
        type: TuiToastType.warning,
      );
    }
  }

  /// Ends [terminal], of the project [of] or of none, and what runs in it;
  /// false where the host would not.
  Future<bool> closeTerminal(TerminalTab terminal, [AgentProject? of]) async {
    final list = _listOf(of);
    if (list == null) return false;
    try {
      return await list.close(terminal);
    } catch (_) {
      return false;
    }
  }

  /// Whether something runs in [terminal], of the project [of] or of none;
  /// true where the host does not say.
  Future<bool> terminalBusy(TerminalTab terminal, [AgentProject? of]) async {
    try {
      return await _listOf(of)?.busy(terminal) ?? false;
    } catch (_) {
      return true;
    }
  }

  AgentTerminals? _listOf(AgentProject? p) =>
      p == null ? _loose : _terminalsFor(p);

  Future<TerminalTab?> _newTerminal(
    BuildContext context,
    AgentTerminals? Function() list, {
    String? folder,
    String run = '',
    TerminalTypeGuard? guard,
  }) async {
    if (!await ensureConnected(context) || !context.mounted) {
      guard?.finish();
      return null;
    }
    final terminals = list();
    if (terminals == null) {
      guard?.finish();
      return null;
    }
    await terminals.refresh();
    final made = await terminals.add(folder: folder);
    if (made == null && context.mounted) {
      guard?.finish();
      final why = terminals.error ?? 'The terminal could not be made.';
      if (run.isEmpty) {
        showToast(context, why, type: TuiToastType.warning);
      } else {
        _notRun(context, why, run);
      }
    }
    // Not waited for: the terminal shows meanwhile, where a start file may be
    // asking something.
    if (made != null && run.isNotEmpty && context.mounted) {
      unawaited(_typeInto(context, terminals, made, run, guard: guard));
    } else {
      guard?.finish();
    }
    return made;
  }

  Future<void> _typeInto(
    BuildContext context,
    AgentTerminals terminals,
    TerminalTab tab,
    String run, {
    TerminalTypeGuard? guard,
  }) async {
    if (await terminals.type(tab, run, guard: guard) || !context.mounted) {
      return;
    }
    _notRun(
      context,
      'The command was not typed: the terminal\'s shell did not reach its '
      'prompt.',
      run,
    );
  }

  /// Says why [command] was not run, long enough to take it from there.
  void _notRun(BuildContext context, String why, String command) => showToast(
    context,
    why,
    type: TuiToastType.warning,
    duration: const Duration(seconds: 30),
    action: (
      label: 'Copy command',
      onPressed: () =>
          unawaited(Clipboard.setData(ClipboardData(text: command))),
    ),
  );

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
