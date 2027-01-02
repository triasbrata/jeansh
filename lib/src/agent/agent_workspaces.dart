import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/project_colour.dart';
import 'agent_cli.dart';
import 'agent_idle.dart';
import 'agent_import.dart';
import 'workspace.dart';

/// What [AgentWorkspaces.restoreTab] did: put the agent back, or not, its
/// project or its id being gone, or its conversation open already.
enum TabRestore { back, gone, alreadyOpen }

/// The workspaces of one host as an Agent mode window shows them: read from
/// the host, changed only through `ws put --if-updated`, so two devices never
/// overwrite each other. A write that lost the race reloads and says so in
/// [notice].
class AgentWorkspaces extends ChangeNotifier {
  AgentWorkspaces(this.cli);

  final AgentCli cli;

  /// Whether host workspace/tab operations are currently routing over gRPC.
  bool get usingGrpc => cli.usingGrpc;

  List<Workspace> _workspaces = const [];
  List<Workspace> get workspaces => _workspaces;

  /// The defaults and archived projects the host keeps.
  WorkspacePrefs get prefs => _prefs;
  WorkspacePrefs _prefs = const WorkspacePrefs();

  Map<String, String> _states = const {};
  Map<String, AgentInfo> _infos = const {};

  /// Every agent the host last spoke of.
  Iterable<AgentInfo> get infos => _infos.values;

  List<HostBackend> _backends = const [];
  bool _backendsLoaded = false;

  /// Backends discovered on this host via `jeansh-agent backends`.
  List<HostBackend> get backends => _backends;

  /// Whether [refreshBackends] has completed at least once for this host.
  bool get backendsLoaded => _backendsLoaded;

  /// Told of each reading of the agents that came back, with its number:
  /// readings are numbered in the order they were asked, over all hosts.
  void Function(int reading)? onStates;
  static int _readings = 0;

  /// The newest reading that has answered here.
  int _answered = 0;

  /// What the host last said of a tab's agent: its idle time, what holds it
  /// and when it will sleep. Null when it has not been started.
  AgentInfo? infoOf(String ws, String tab) => _infos['$ws/$tab'];

  /// `running`, `sleeping` or `exited` of a tab's agent, or null when it has
  /// not been started.
  String? stateOf(String ws, String tab) => _states['$ws/$tab'];

  String? _selected;
  String? get selectedId => _selected;
  Workspace? get selected {
    for (final w in _workspaces) {
      if (w.id == _selected) return w;
    }
    return null;
  }

  /// The project picked in the rail; null when the workspace's own name was,
  /// which shows every agent of every project.
  String? _selectedProject;
  String? get selectedProjectId => _selectedProject;
  AgentProject? get selectedProject =>
      _selectedProject == null ? null : selected?.project(_selectedProject!);

  String? _selectedTab;
  String? get selectedTabId => _selectedTab;

  /// The tabs on show: the project's agents, or all the workspace's.
  List<({AgentProject project, AgentTab tab})> get visibleTabs {
    final ws = selected;
    if (ws == null) return const [];
    return [
      for (final p in ws.projects)
        if (_selectedProject == null || p.id == _selectedProject)
          for (final t in p.tabs) (project: p, tab: t),
    ];
  }

  ({AgentProject project, AgentTab tab})? get selectedTab {
    for (final v in visibleTabs) {
      if (v.tab.id == _selectedTab) return v;
    }
    return null;
  }

  /// Said once and cleared by whoever shows it (a toast).
  String? notice;

  bool _loaded = false;
  bool get loaded => _loaded;
  String? error;

  bool _disposed = false;
  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// What the listeners were last told of, so that a reading that says the
  /// same again tells nobody and draws nothing.
  String? _told;
  Map<String, String> _toldStates = const {};
  Map<String, AgentInfo> _toldInfos = const {};

  static String _docs(List<Workspace> workspaces, WorkspacePrefs prefs) =>
      jsonEncode([for (final w in workspaces) w.toJson(), prefs.toJson()]);

  String _shown() => jsonEncode([
    _loaded,
    error,
    notice,
    _selected,
    _selectedProject,
    _selectedTab,
    _docs(_workspaces, _prefs),
    // The one word of a row that the clock alone changes.
    [for (final a in _infos.values) agentLimitNote(a)],
    [
      _backendsLoaded,
      for (final b in _backends) [b.id, b.name, b.available, b.path],
    ],
  ]);

  void _changed() {
    if (_disposed) return;
    _told = _shown();
    _toldStates = _states;
    _toldInfos = _infos;
    notifyListeners();
  }

  /// [_changed], unless this is what the listeners have already.
  void _changedIfNew() {
    if (_told == _shown() &&
        mapEquals(_toldStates, _states) &&
        mapEquals(_toldInfos, _infos)) {
      return;
    }
    _changed();
  }

  void _fixTab() {
    final tabs = visibleTabs;
    if (!tabs.any((v) => v.tab.id == _selectedTab)) {
      _selectedTab = tabs.firstOrNull?.tab.id;
    }
  }

  /// The workspace's own name: all its agents.
  void selectWorkspace(String id) {
    _selected = id;
    _selectedProject = null;
    _fixTab();
    _changed();
  }

  void selectProject(String wsId, String projectId, {String? tabId}) {
    _selected = wsId;
    _selectedProject = projectId;
    if (tabId != null) _selectedTab = tabId;
    _fixTab();
    _changed();
  }

  void selectTab(String id) {
    if (_selectedTab == id) return;
    _selectedTab = id;
    _changed();
  }

  /// A tab shown in the workspace-wide view that belongs to another project
  /// than the one picked: not needed, the view shows all.

  /// Reads the workspaces and the agents' states; keeps the selection where
  /// it still exists.
  Future<void> load() async {
    int? reading;
    try {
      final read = await cli.workspaces();
      // The same again keeps what the views hold, which are not told of it.
      if (_docs(read.workspaces, read.prefs) != _docs(_workspaces, _prefs)) {
        _workspaces = read.workspaces;
        _prefs = read.prefs;
      }
      error = null;
      reading = await _readStates();
    } on AgentCliException catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Could not read the workspaces from the host.';
    }
    _loaded = true;
    _fixSelection();
    _changedIfNew();
    // After the selection is settled: what is on show decides what is said.
    if (reading != null) onStates?.call(reading);
  }

  void _fixSelection() {
    if (selected == null) {
      _selected = _workspaces.firstOrNull?.id;
      _selectedProject = null;
    } else if (_selectedProject != null && selectedProject == null) {
      _selectedProject = null;
    }
    _fixTab();
  }

  /// Reads the files again before a change of them, so that it is not made on
  /// an old copy: the sidebar and the card each keep their own. Listeners are
  /// left to the change that follows, since a view told before it would start
  /// an agent that is being removed. A read that fails is left to the change
  /// to say.
  /// False where it could not be read.
  Future<bool> _reread() async {
    try {
      final read = await cli.workspaces();
      _workspaces = read.workspaces;
      _prefs = read.prefs;
      _fixSelection();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// False where the host could not be asked, or a later question answered
  /// first.
  Future<bool> refreshStates() async {
    final reading = await _readStates();
    if (reading == null) return false;
    _changedIfNew();
    onStates?.call(reading);
    return true;
  }

  /// Refreshes the list of backends available on this host via
  /// `jeansh-agent backends`, caching the result for the launcher and
  /// mid-conversation switch menu.
  Future<List<HostBackend>> refreshBackends() async {
    final found = await cli.backends();
    _backends = List.unmodifiable(found);
    _backendsLoaded = true;
    _changedIfNew();
    return _backends;
  }

  /// Returns cached host backends, discovering them once if not yet loaded.
  Future<List<HostBackend>> ensureBackends() =>
      _backendsLoaded ? Future.value(_backends) : refreshBackends();

  /// Reads the agents' states; the reading's number, or null when it failed or
  /// is older than what is held, as on a slow host.
  Future<int?> _readStates() async {
    final reading = ++_readings;
    try {
      final agents = await cli.agents();
      if (reading < _answered) return null;
      _answered = reading;
      _states = {for (final a in agents) '${a.ws}/${a.tab}': a.state};
      _infos = {for (final a in agents) '${a.ws}/${a.tab}': a};
      return reading;
    } catch (_) {
      // States are a nicety; the lists stand without them.
      return null;
    }
  }

  /// Sets how long one agent may idle before it sleeps ([value] `5m`, `never`,
  /// or `default` for the host's), then reads the host's answer back.
  Future<void> setIdle(String ws, String tab, String value) async {
    await cli.setIdle(ws, tab, value);
    await refreshStates();
  }

  /// A relay told a tab's agent went to sleep, woke or exited.
  void setState(String ws, String tab, String state) {
    _states = {..._states, '$ws/$tab': state};
    _changed();
  }

  /// Sets a default, or archives or restores, for every device.
  Future<void> setPref(
    String ws,
    WorkspaceChange change,
    String project,
  ) async {
    _prefs = await cli.setPref(ws, change, project);
    _changed();
  }

  Future<void> _conflicted() async {
    notice = 'This workspace was changed from another device. Reloaded.';
    await load();
  }

  /// Applies [change] to the host's workspace [id] as it is now and stores it.
  /// Null when the host's copy moved on while that was done, or [project] or
  /// [tab], which the change is about, is gone from it (it is reloaded and
  /// [notice] set).
  Future<Workspace?> _mutate(
    String id,
    Workspace Function(Workspace current) change, {
    String? project,
    String? tab,
  }) async {
    await _reread();
    final current = _workspaces.where((w) => w.id == id).firstOrNull;
    if (current == null ||
        (project != null && current.project(project) == null) ||
        (tab != null && current.projectOfTab(tab) == null)) {
      await _conflicted();
      return null;
    }
    try {
      final stored = await cli.put(change(current), ifUpdated: current.updated);
      _workspaces = [for (final w in _workspaces) w.id == id ? stored : w];
      _changed();
      return stored;
    } on WorkspaceConflict {
      await _conflicted();
      return null;
    }
  }

  /// A new workspace with its first project, named after the folder, and
  /// that project's first agent tab, "main", unless [firstAgent] is false
  /// and the project starts with none; selected.
  Future<Workspace?> create({
    required String name,
    required String path,
    String? projectName,
    bool firstAgent = true,
  }) async {
    await _reread();
    final id = uniqueAgentId(
      agentIdFrom(name, fallback: 'workspace'),
      _workspaces.map((w) => w.id),
    );
    final label = projectName == null || projectName.trim().isEmpty
        ? folderName(path)
        : projectName.trim();
    final pid = agentIdFrom(label, fallback: 'project');
    final base = Workspace(
      id: id,
      name: name,
      projects: [
        AgentProject(
          id: pid,
          name: label,
          path: path,
          colour: newProjectColour(const []),
        ),
      ],
    );
    final first = AgentTab(
      id: newAgentTabId(base, base.projects.first, 'main'),
      name: 'main',
    );
    final ws = firstAgent
        ? base.withProject(base.projects.first.copyWith(tabs: [first]))
        : base;
    try {
      final stored = await cli.put(ws, ifUpdated: 'new');
      _workspaces = [..._workspaces, stored];
      _selected = id;
      _selectedProject = pid;
      _selectedTab = firstAgent ? first.id : null;
      _changed();
      return stored;
    } on WorkspaceConflict {
      await _conflicted();
      return null;
    }
  }

  Future<bool> rename(String id, String name) async =>
      await _mutate(id, (w) => w.copyWith(name: name)) != null;

  /// Deletes the workspace after stopping its agents. One whose agent does not
  /// stop is kept, [notice] saying so.
  Future<bool> delete(String id) async {
    // An agent added to it since the last read is stopped too.
    await _reread();
    final ws = _workspaces.where((w) => w.id == id).firstOrNull;
    if (ws == null) return false;
    for (final tab in ws.allTabs) {
      try {
        await cli.stop(id, tab.id);
      } catch (_) {
        notice =
            '${tab.name} could not be stopped, so ${ws.name} was not deleted.';
        _changed();
        return false;
      }
    }
    await cli.delete(id);
    _workspaces = [
      for (final w in _workspaces)
        if (w.id != id) w,
    ];
    if (_selected == id) {
      _selected = _workspaces.firstOrNull?.id;
      _selectedProject = null;
      _fixTab();
    }
    _changed();
    return true;
  }

  /// Adds a project (any folder on the host) to [wsId].
  Future<AgentProject?> addProject(
    String wsId, {
    required String name,
    required String path,
  }) async {
    final label = name.trim().isEmpty ? folderName(path) : name.trim();
    late AgentProject project;
    final stored = await _mutate(wsId, (w) {
      project = AgentProject(
        id: uniqueAgentId(
          agentIdFrom(label, fallback: 'project'),
          w.projects.map((p) => p.id),
        ),
        name: label,
        path: path,
        colour: newProjectColour(projectColours(w.projects).values),
      );
      return w.copyWith(projects: [...w.projects, project]);
    });
    if (stored == null) return null;
    selectProject(wsId, project.id);
    return project;
  }

  /// The stored workspace, which lacks the colour where the host's agent is
  /// too old to keep one; null when the write lost a race.
  Future<Workspace?> setProjectColour(
    String wsId,
    String projectId,
    ProjectColour colour,
  ) => _mutate(
    wsId,
    (w) => w.copyWith(
      projects: [
        for (final p in w.projects)
          p.id == projectId ? p.copyWith(colour: colour) : p,
      ],
    ),
    project: projectId,
  );

  Future<bool> renameProject(
    String wsId,
    String projectId,
    String name,
  ) async =>
      await _mutate(
        wsId,
        (w) => w.copyWith(
          projects: [
            for (final p in w.projects)
              p.id == projectId ? p.copyWith(name: name) : p,
          ],
        ),
        project: projectId,
      ) !=
      null;

  /// Removes a project, its agents stopped first. One whose agent does not
  /// stop is kept, [notice] saying so.
  Future<bool> removeProject(String wsId, String projectId) async {
    // An agent added to it since the last read is stopped too.
    await _reread();
    final ws = _workspaces.where((w) => w.id == wsId).firstOrNull;
    final project = ws?.project(projectId);
    if (ws == null || project == null) return false;
    for (final t in project.tabs) {
      try {
        await cli.stop(wsId, t.id);
      } catch (_) {
        notice =
            '${t.name} could not be stopped, so ${project.name} was not removed.';
        _changed();
        return false;
      }
    }
    final stored = await _mutate(
      wsId,
      (w) => w.copyWith(
        projects: [
          for (final p in w.projects)
            if (p.id != projectId) p,
        ],
      ),
    );
    if (stored == null) return false;
    if (_selectedProject == projectId) _selectedProject = null;
    _fixTab();
    _changed();
    return true;
  }

  /// Adds the agent [name] to [projectId] of [wsId] and starts it. Null when
  /// the write lost a race. It is picked, unless [onlyIfShown] and the user
  /// has moved off the project while it was being written.
  Future<AgentTab?> addTab(
    String wsId,
    String projectId, {
    String? name,
    String? model,
    String? permissionMode,
    String? backend,
    bool onlyIfShown = false,
    void Function()? onListed,
  }) async {
    // No name typed: "Agent N", to be replaced by a title from the first
    // prompt (see [nameFromPrompt]).
    final typed = name?.trim() ?? '';
    final auto = typed.isEmpty;
    late AgentTab tab;
    final stored = await _mutate(wsId, (w) {
      final project = w.project(projectId)!;
      final label = auto
          ? nextAgentName([for (final t in w.allTabs) t.name])
          : typed;
      final effectiveBackend = AgentBackend.normalize(
        backend ?? project.defaultBackend,
      );
      tab = AgentTab(
        id: newAgentTabId(w, project, label),
        name: label,
        autoName: auto,
        model: model == null || model == 'default' ? null : model,
        permission: permissionMode == null || permissionMode == 'default'
            ? null
            : permissionMode,
        backend: effectiveBackend,
      );
      return w.withProject(project.copyWith(tabs: [...project.tabs, tab]));
    }, project: projectId);
    if (stored == null) return null;
    if (!onlyIfShown || (_selected == wsId && _selectedProject == projectId)) {
      _selected = wsId;
      _selectedTab = tab.id;
    }
    onListed?.call();
    _changed();
    await ensureStarted(wsId, tab.id, permissionMode: permissionMode);
    return tab;
  }

  /// Forks [sourceTabId] in [wsId] into a new sibling agent placed right after
  /// it in the same project. The source is untouched. Returns the created tab,
  /// or null if the source has no conversation yet or the write lost a race.
  Future<AgentTab?> forkTab(
    String wsId,
    String sourceTabId, {
    String? model,
    String? permissionMode,
    String? effort,
    bool midTurn = false,
    void Function()? onListed,
  }) async {
    AgentTab? forked;
    String? effectivePerm;
    String? projectId;
    final stored = await _mutate(wsId, (w) {
      final project = w.projectOfTab(sourceTabId);
      if (project == null) return w;
      final index = project.tabs.indexWhere((t) => t.id == sourceTabId);
      if (index < 0) return w;
      final source = project.tabs[index];
      final sourceSession = (source.session?.isNotEmpty ?? false)
          ? source.session!
          : (source.forkOf?.isNotEmpty ?? false ? source.forkOf! : null);
      if (sourceSession == null) return w;
      projectId = project.id;
      final label = nextForkName(source.name, [for (final t in w.allTabs) t.name]);
      final rawModel = model ?? source.model;
      final rawPerm = permissionMode ?? source.permission;
      final rawEffort = effort ?? source.effort;
      effectivePerm = rawPerm == null || rawPerm == 'default' ? null : rawPerm;
      forked = AgentTab(
        id: newAgentTabId(w, project, label),
        name: label,
        autoName: false,
        session: null,
        forkOf: sourceSession,
        forkNotice: midTurn ? forkMidTurnNotice : null,
        model: rawModel == null || rawModel == 'default' ? null : rawModel,
        permission: effectivePerm,
        effort: rawEffort == null || rawEffort.isEmpty ? null : rawEffort,
        backend: source.backend,
      );
      final tabs = [...project.tabs];
      tabs.insert(index + 1, forked!);
      return w.withProject(project.copyWith(tabs: tabs));
    }, tab: sourceTabId);
    if (stored == null || forked == null) return null;
    _selected = wsId;
    _selectedProject = projectId;
    _selectedTab = forked!.id;
    onListed?.call();
    _changed();
    await ensureStarted(
      wsId,
      forked!.id,
      permissionMode: effectivePerm,
      fork: true,
    );
    return forked;
  }

  /// Dismisses the one-line fork notice on [tabId] in [wsId].
  Future<bool> dismissForkNotice(String wsId, String tabId) async {
    final stored = await _mutate(wsId, (w) {
      final p = w.projectOfTab(tabId);
      if (p == null) return w;
      return w.withProject(
        p.copyWith(
          tabs: [
            for (final t in p.tabs)
              t.id == tabId ? t.copyWith(clearForkNotice: true) : t,
          ],
        ),
      );
    }, tab: tabId);
    return stored != null;
  }

  /// Imports Claude Code [picks] into the workspace [wsId], or into a new one
  /// named [newName] (issue #538): a project for each folder (one with the
  /// same path reused), an agent tab for each session. A finished session is
  /// resumed by `import adopt`; one still running is added as a tab and left
  /// alone, never stopped. A session that will not come in is listed with the
  /// reason and the others still do. The workspace is written once, at the
  /// end, with only what came in.
  Future<ImportOutcome> importSessions(
    List<ImportSession> picks, {
    String? wsId,
    String? newName,
  }) async {
    const movedOn = ImportOutcome(
      error: 'The workspace was changed from another device. Nothing was imported; try again.',
    );
    final read = await _reread();
    final existing = wsId == null
        ? null
        : _workspaces.where((w) => w.id == wsId).firstOrNull;
    if (existing == null && (newName == null || newName.trim().isEmpty)) {
      if (wsId != null) {
        await _conflicted();
        return movedOn;
      }
      return const ImportOutcome(error: 'Pick a workspace, or name a new one.');
    }
    final base =
        existing ??
        Workspace(
          id: uniqueAgentId(
            agentIdFrom(newName!, fallback: 'workspace'),
            _workspaces.map((w) => w.id),
          ),
          name: newName.trim(),
        );
    var agents = const <AgentInfo>[];
    try {
      agents = await cli.agents();
    } catch (_) {
      // The host says at the adopt what it will not do.
    }
    // Of a workspace that is gone: theirs is the claude that makes the session
    // look live, and `import adopt` stops them for this one.
    final ids = {for (final w in _workspaces) w.id};
    final orphaned = {
      if (read)
        for (final a in agents)
          if (a.state != 'exited' && !ids.contains(a.ws)) ?a.session,
    };
    final plan = planImport(
      base,
      picks,
      taken: _held(agents, base.id, {for (final s in picks) s.sessionId}),
    );
    final failures = <ImportFailure>[];
    final started = <ImportStep>[];
    final kept = <ImportStep>[];
    for (final step in plan.steps) {
      final s = step.session;
      if (s.live && !orphaned.contains(s.sessionId)) {
        // Running elsewhere: a tab, nothing started, nothing stopped.
        kept.add(step);
        continue;
      }
      try {
        await cli.importAdopt(
          session: s.sessionId,
          ws: base.id,
          tab: step.tab,
          backend: s.backend == AgentBackend.defaultId ? null : s.backend,
          name: s.name,
        );
        started.add(step);
      } catch (e) {
        // The orphan is gone and the session runs elsewhere too: kept, as any
        // running one.
        if (s.live &&
            e is AgentCliException &&
            e.code == AgentCliException.sessionLive) {
          kept.add(step);
        } else {
          failures.add(ImportFailure(s.title, '$e'));
        }
      }
    }
    final ok = {
      for (final s in [...started, ...kept]) s.tab,
    };
    // The draft minus the tabs that did not come in, and the new projects
    // left empty by that.
    var draft = plan.draft;
    for (final p in draft.projects.toList()) {
      final tabs = [
        for (final t in p.tabs)
          if (ok.contains(t.id) || base.allTabs.any((b) => b.id == t.id)) t,
      ];
      final isNew = base.project(p.id) == null;
      draft = isNew && tabs.isEmpty
          ? draft.copyWith(
              projects: [
                for (final q in draft.projects)
                  if (q.id != p.id) q,
              ],
            )
          : draft.withProject(p.copyWith(tabs: tabs));
    }
    if (ok.isEmpty) {
      return ImportOutcome(failures: failures, workspaceName: base.name);
    }
    try {
      final stored = await cli.put(
        draft,
        ifUpdated: existing?.updated ?? 'new',
      );
      _workspaces = existing == null
          ? [..._workspaces, stored]
          : [for (final w in _workspaces) w.id == base.id ? stored : w];
      _selected = base.id;
      final first = [...started, ...kept].first;
      _selectedProject = first.project;
      _selectedTab = first.tab;
      for (final s in started) {
        _states = {..._states, '${base.id}/${s.tab}': 'running'};
      }
      _changed();
    } on WorkspaceConflict {
      // Another device moved the workspace on: nothing is saved, and what was
      // resumed is let go again.
      for (final s in started) {
        try {
          await cli.stop(base.id, s.tab);
        } catch (_) {}
      }
      await _conflicted();
      return movedOn;
    }
    return ImportOutcome(
      imported: ok.length,
      projects: {
        for (final s in [...started, ...kept]) s.project,
      }.length,
      failures: failures,
      keptRunning: kept.length,
      workspaceName: base.name,
    );
  }

  /// The sessions stopped to be brought in, by the agent and the name they
  /// were asked by: where the new agent did not come to be, the next look goes
  /// to the same one.
  final _takenOver = <String, String>{};

  /// What bringing the session that the agent [tabId] of [wsId] calls [name]
  /// into Wren would take, read from the host now (#1147).
  Future<BringCheck> checkBring(String wsId, String tabId, String name) async {
    await _reread();
    final ws = _workspaces.where((w) => w.id == wsId).firstOrNull;
    if (ws == null) throw const AgentCliException('The workspace is gone.');
    if (!await cli.canBring()) return const BringCheck(BringState.oldHelper);
    final from = ws.projectOfTab(tabId)?.id ?? '';
    final list = await cli.importSources(
      folders: {
        for (final w in _workspaces)
          for (final p in w.projects) p.path,
      },
      peer: (ws: wsId, tab: tabId, name: name),
    );
    final listed = {
      for (final w in _workspaces)
        for (final t in w.allTabs) ?t.session,
    };
    final tabs = {
      for (final w in _workspaces)
        for (final t in w.allTabs) '${w.id}/${t.id}',
    };
    // An agent whose relay holds a session, asleep too: listed in a workspace
    // or, where the takeover was never written down, in none.
    final wren = {...listed};
    final unlisted = <String, AgentInfo>{};
    final agents = await cli.agents();
    for (final a in agents) {
      final session = a.session;
      if (a.state == 'exited' || session == null) continue;
      if (listed.contains(session) || tabs.contains('${a.ws}/${a.tab}')) {
        wren.add(session);
      } else if (unlisted[session]?.state != 'running') {
        unlisted[session] = a;
      }
    }
    final before = _takenOver['$wsId/$tabId/$name'];
    final found = sessionToBring(
      name,
      list.groups,
      proven: {...list.peer, ?before},
      wren: wren,
      prefer: before,
      unclear: list.peerCopies,
    );
    final session = found.session;
    var held = unlisted[session?.sessionId];
    // A running agent's own claude is listed as a terminal would be: no
    // matter. One that sleeps has none, so what runs the session is somebody
    // else's, and is asked about or refused as for any.
    final asleep = held?.state == 'sleeping' && (session?.live ?? false);
    if (session == null ||
        found.state != BringState.ready && (held == null || asleep)) {
      return BringCheck(found.state, session: session);
    }
    final heldIn = held?.ws;
    var into = held == null
        ? ws
        : _workspaces.where((w) => w.id == heldIn).firstOrNull;
    if (into == null) {
      if (!asleep) return BringCheck(BringState.orphan, session: session);
      // The host stops an agent of a gone workspace for the one asked for.
      held = null;
      into = ws;
    }
    final taken = _held(agents, into.id, {session.sessionId});
    final archived = _prefs.archived[into.id] ?? const <String>{};
    final plan = planBring(
      into,
      into.id == wsId ? from : '',
      session,
      home: list.home,
      real: list.real,
      archived: archived,
      tab: held?.tab,
      taken: taken,
    );
    return BringCheck(
      held == null || asleep ? BringState.ready : BringState.unlisted,
      session: session,
      home: list.home,
      real: list.real,
      project: plan.project.name,
      workspace: into.id == wsId ? '' : into.name,
      addsProject: plan.added,
      restores: archived.contains(plan.project.id),
      elsewhere: into.id != wsId || plan.project.id != from,
      held: held == null ? null : (ws: held.ws, tab: held.tab),
      taken: taken,
      renamed: peerNameKey(session.title) != peerNameKey(name),
    );
  }

  /// The tab ids of [wsId] whose agents the host keeps for a session that is
  /// none of [sessions].
  Set<String> _held(
    List<AgentInfo> agents,
    String wsId,
    Set<String> sessions,
  ) => {
    for (final a in agents)
      if (a.ws == wsId && a.state != 'exited' && !sessions.contains(a.session))
        a.tab,
  };

  /// Makes the session of [check] an agent of Wren, stopping it where it runs
  /// with [stop], a turn and all with [force], and picks it. The workspace is
  /// written only once the agent runs, so nothing is left behind by a takeover
  /// that fails; one an agent holds already is only written down. Gives the
  /// agent; throws with the reason.
  Future<({String ws, String tab})> bringIn(
    String wsId,
    String tabId,
    String name,
    BringCheck check, {
    bool stop = false,
    bool force = false,
  }) async {
    final session = check.session!;
    final key = '$wsId/$tabId/$name';
    await _reread();
    final ws = _workspaces.where((w) => w.id == wsId).firstOrNull;
    if (ws == null) throw const AgentCliException('The workspace is gone.');
    // Another device may have brought it in since: that agent is opened, and
    // nothing is stopped for it.
    final there = _listing(session.sessionId);
    if (there != null) {
      _takenOver.remove(key);
      return _brought(there.ws, there.tab);
    }
    final from = ws.projectOfTab(tabId)?.id ?? '';
    final into = check.held?.ws ?? wsId;
    final target = _workspaces.where((w) => w.id == into).firstOrNull;
    if (target == null) {
      throw const AgentCliException('The workspace is gone.');
    }
    ({Workspace draft, AgentProject project, String tab, bool added}) plan(
      Workspace w,
      String? tab,
    ) => planBring(
      w,
      into == wsId ? from : '',
      session,
      home: check.home,
      real: check.real,
      archived: _prefs.archived[into] ?? const {},
      tab: tab,
      taken: check.taken,
    );
    final tab = check.held?.tab ?? plan(target, null).tab;
    // Whether the agent is one this call made, and so may stop again.
    var made = false;
    if (check.state != BringState.unlisted) {
      if (stop) _takenOver[key] = session.sessionId;
      try {
        final said = await cli.importAdopt(
          session: session.sessionId,
          ws: into,
          tab: tab,
          backend: session.backend == AgentBackend.defaultId
              ? null
              : session.backend,
          name: session.name,
          stop: stop,
          force: force,
        );
        if (said.session != session.sessionId) {
          throw const AgentCliException(
            'That agent already runs another session.',
          );
        }
        made = !said.wasRunning;
      } catch (_) {
        // The answer may have been lost after the agent started; who started
        // it is then not known.
        if (!await _runsSession(into, tab, session.sessionId)) rethrow;
      }
    }
    try {
      var taken = false;
      Workspace add(Workspace w) {
        if (w.allTabs.any((t) => t.session == session.sessionId)) return w;
        taken = w.allTabs.any((t) => t.id == tab);
        return taken ? w : plan(w, tab).draft;
      }

      // Once more where another device wrote in between.
      final stored = await _mutate(into, add) ?? await _mutate(into, add);
      final listed = _listing(session.sessionId);
      if (stored == null || taken || listed == null) {
        throw const AgentCliException('The workspace could not be written.');
      }
      _takenOver.remove(key);
      // The writes that lost the race said so; this one did not.
      notice = null;
      return await _brought(
        listed.ws,
        listed.tab,
        // Where an agent was there already, the host says what it does.
        state: check.held == null ? 'running' : null,
      );
    } catch (_) {
      // Nothing lists it: an agent made here is let go again.
      if (made) await _letGo(into, tab, session.sessionId);
      rethrow;
    }
  }

  /// The agent a workspace lists [session] as.
  ({String ws, String tab})? _listing(String session) {
    for (final w in _workspaces) {
      for (final t in w.allTabs) {
        if (t.session == session) return (ws: w.id, tab: t.id);
      }
    }
    return null;
  }

  /// Picks the agent brought in, its project back from the archive.
  Future<({String ws, String tab})> _brought(
    String wsId,
    String tabId, {
    String? state,
  }) async {
    final project = _workspaces
        .firstWhere((w) => w.id == wsId)
        .projectOfTab(tabId)!;
    if (_prefs.archived[wsId]?.contains(project.id) ?? false) {
      try {
        _prefs = await cli.setPref(wsId, WorkspaceChange.restore, project.id);
      } catch (_) {
        notice =
            'The project ${project.name} is still archived. Restore it to '
            'see the agent.';
      }
    }
    // Before it is picked: an agent with no state yet would have its own
    // claude taken for a session that runs elsewhere.
    if (state != null) {
      _states = {..._states, '$wsId/$tabId': state};
    } else {
      await _readStates();
    }
    _selected = wsId;
    _selectedProject = project.id;
    _selectedTab = tabId;
    _changed();
    return (ws: wsId, tab: tabId);
  }

  /// Stops the agent [tabId] where it still holds [session] and no workspace
  /// came to list it.
  Future<void> _letGo(String wsId, String tabId, String session) async {
    try {
      // Where the list cannot be read it may well be listed, the answer of
      // the write lost: nothing is stopped.
      if (!await _reread() || _listing(session) != null) return;
      final holds = (await cli.agents()).any(
        (a) => a.ws == wsId && a.tab == tabId && a.session == session,
      );
      if (holds) await cli.stop(wsId, tabId);
    } catch (_) {}
  }

  Future<bool> _runsSession(String wsId, String tabId, String session) async {
    try {
      return (await cli.agents()).any(
        (a) =>
            a.ws == wsId &&
            a.tab == tabId &&
            a.session == session &&
            a.state == 'running',
      );
    } catch (_) {
      return false;
    }
  }

  /// Sets [projectId]'s default backend (`claude`, `agy`, or null for default).
  Future<bool> setProjectDefaultBackend(
    String wsId,
    String projectId,
    String? backend,
  ) async {
    final normalized = AgentBackend.maybeParse(backend);
    final stored = await _mutate(wsId, (w) {
      final project = w.project(projectId);
      return project == null
          ? w
          : w.withProject(project.withDefaultBackend(normalized));
    }, project: projectId);
    return stored != null;
  }

  /// Points a project at another folder of the host, for every device. Its
  /// agents start there from now on.
  Future<bool> setProjectPath(
    String wsId,
    String projectId,
    String path,
  ) async {
    final stored = await _mutate(wsId, (w) {
      final project = w.project(projectId);
      return project == null ? w : w.withProject(project.copyWith(path: path));
    }, project: projectId);
    return stored != null;
  }

  /// Renames an agent to [name] (trimmed; a blank one changes nothing). The
  /// name is a person's, so the title from the first prompt never replaces
  /// it. Kept in the workspace file, so every device sees it.
  Future<bool> renameTab(String wsId, String tabId, String name) async {
    final typed = name.trim();
    if (typed.isEmpty) return false;
    final ws = _workspaces.where((w) => w.id == wsId).firstOrNull;
    if (ws == null || !ws.allTabs.any((t) => t.id == tabId)) return false;
    final stored = await _mutate(
      wsId,
      (w) => w.mapTabs(
        (t) => t.id == tabId ? t.copyWith(name: typed, autoName: false) : t,
      ),
      tab: tabId,
    );
    return stored != null;
  }

  /// Gives an agent the automatic name back: the title from [firstPrompt]
  /// when there is one, else "Agent N", which the first prompt then replaces.
  Future<bool> resetTabName(
    String wsId,
    String tabId, {
    String? firstPrompt,
  }) async {
    final ws = _workspaces.where((w) => w.id == wsId).firstOrNull;
    if (ws == null || !ws.allTabs.any((t) => t.id == tabId)) return false;
    final title = agentTitleFrom(firstPrompt ?? '');
    final stored = await _mutate(wsId, (w) {
      final label = title.isNotEmpty
          ? title
          : nextAgentName([
              for (final t in w.allTabs)
                if (t.id != tabId) t.name,
            ]);
      return w.mapTabs(
        (t) => t.id == tabId
            ? t.copyWith(name: label, autoName: title.isEmpty)
            : t,
      );
    }, tab: tabId);
    return stored != null;
  }

  /// Gives an agent that still has the name the app made (Agent N) a short
  /// title from its first prompt, once, kept in the workspace file for every
  /// device. Nothing for a name a person typed, for one already replaced, or
  /// for a prompt that holds nothing to name it by.
  Future<bool> nameFromPrompt(String wsId, String tabId, String prompt) async {
    final ws = _workspaces.where((w) => w.id == wsId).firstOrNull;
    final tab = ws?.allTabs.where((t) => t.id == tabId).firstOrNull;
    if (ws == null || tab == null || !tab.autoName) return false;
    final title = agentTitleFrom(prompt);
    if (title.isEmpty) return false;
    try {
      final stored = await _mutate(
        wsId,
        (w) => w.mapTabs(
          (t) => t.id == tabId && t.autoName
              ? t.copyWith(name: title, autoName: false)
              : t,
        ),
        tab: tabId,
      );
      return stored != null;
    } catch (_) {
      // Nobody asked for this and nobody waits on it: a dropped connection or
      // a closing app leaves the agent to be named another time.
      return false;
    }
  }

  /// Removes a tab: its agent is stopped first, and one that does not stop
  /// keeps its row, [notice] saying so. With [ifIdle] a working one is not
  /// stopped either: thrown as [AgentCliException.busy].
  ///
  /// [removed] is told the tab as the host had it, and where.
  Future<bool> removeTab(
    String wsId,
    String tabId, {
    bool ifIdle = false,
    void Function(AgentTab tab, String projectId, int at)? removed,
  }) async {
    try {
      await cli.stop(wsId, tabId, ifIdle: ifIdle);
    } catch (e) {
      if (e is AgentCliException && e.code == AgentCliException.busy) rethrow;
      final name = _workspaces
          .where((w) => w.id == wsId)
          .expand((w) => w.allTabs)
          .where((t) => t.id == tabId)
          .firstOrNull
          ?.name;
      notice =
          '${name ?? 'The agent'} could not be stopped, so it was not closed.';
      return false;
    }
    final stored = await _mutate(wsId, (w) {
      for (final p in w.projects) {
        final at = p.tabs.indexWhere((t) => t.id == tabId);
        if (at >= 0) removed?.call(p.tabs[at], p.id, at);
      }
      return w.copyWith(
        projects: [
          for (final p in w.projects)
            p.copyWith(
              tabs: [
                for (final t in p.tabs)
                  if (t.id != tabId) t,
              ],
            ),
        ],
      );
    });
    if (stored == null) return false;
    _fixTab();
    _changed();
    return true;
  }

  /// Puts [tab], closed a moment ago, back into [projectId] at [at], not
  /// started. Not where its id was taken since, or any agent of the host has
  /// its session: two on one conversation would write over each other.
  Future<TabRestore> restoreTab(
    String wsId,
    String projectId,
    AgentTab tab,
    int at,
  ) async {
    var done = TabRestore.gone;
    final stored = await _mutate(wsId, (w) {
      final project = w.project(projectId)!;
      // Read by [_mutate] just now.
      done =
          tab.session != null &&
              _workspaces.any(
                (other) => other.allTabs.any((t) => t.session == tab.session),
              )
          ? TabRestore.alreadyOpen
          : w.allTabs.any((t) => t.id == tab.id)
          ? TabRestore.gone
          : TabRestore.back;
      if (done != TabRestore.back) return w;
      final tabs = [...project.tabs];
      tabs.insert(at.clamp(0, tabs.length), tab);
      return w.withProject(project.copyWith(tabs: tabs));
    }, project: projectId);
    return stored == null ? TabRestore.gone : done;
  }

  /// Drops [tabId], closed from another view, without writing. Nothing is
  /// picked in its place, so no other agent is started by it.
  void forget(String wsId, String tabId) {
    final ws = _workspaces.where((w) => w.id == wsId).firstOrNull;
    final project = ws?.projectOfTab(tabId);
    if (ws == null || project == null) return;
    final left = ws.withProject(
      project.copyWith(
        tabs: [
          for (final t in project.tabs)
            if (t.id != tabId) t,
        ],
      ),
    );
    _workspaces = [for (final w in _workspaces) w.id == wsId ? left : w];
    _changed();
  }

  /// Makes sure the tab's agent runs: a new one, or the saved session
  /// resumed (a no-op where it already runs), in its project's folder. Saves
  /// the session id the first time. Gives the session id.
  Future<String?> ensureStarted(
    String wsId,
    String tabId, {
    String? permissionMode,
    bool fork = false,
    String? via,
  }) {
    // One start of a tab at a time: a second `start` that finds the first
    // still setting the agent up is refused by the host.
    final key = '$wsId/$tabId';
    return _starting[key] ??=
        _ensureStarted(
          wsId,
          tabId,
          permissionMode: permissionMode,
          fork: fork,
          via: via,
        ).whenComplete(() {
          // A block: a returned future would make this wait for itself.
          _starting.remove(key);
        });
  }

  final Map<String, Future<String?>> _starting = {};

  Future<String?> _ensureStarted(
    String wsId,
    String tabId, {
    String? permissionMode,
    bool fork = false,
    String? via,
  }) async {
    final ws = _workspaces.where((w) => w.id == wsId).firstOrNull;
    final project = ws?.projectOfTab(tabId);
    final tab = project?.tabs.where((t) => t.id == tabId).firstOrNull;
    if (ws == null || project == null || tab == null) return null;
    final pendingFork =
        (tab.session == null || tab.session!.isEmpty) &&
        (tab.forkOf?.isNotEmpty ?? false);
    final effectiveFork = fork || pendingFork;
    final resumeSession = (tab.session?.isNotEmpty ?? false)
        ? tab.session
        : tab.forkOf;
    final session = await cli.start(
      ws: wsId,
      tab: tabId,
      cwd: project.path,
      name: '${project.name} · ${tab.name}',
      model: tab.model,
      permissionMode: _wireMode(permissionMode ?? tab.permission, tab.backend),
      effort: tab.effort,
      resume: resumeSession,
      fork: effectiveFork,
      via: via,
      backend: tab.backend,
    );
    // Already running or sleeping stays as it is: start is a no-op then.
    _states = {
      ..._states,
      '$wsId/$tabId': _states['$wsId/$tabId'] ?? 'running',
    };
    if (session.isNotEmpty && (tab.session != session || tab.forkOf != null)) {
      await _mutate(wsId, (w) {
        final p = w.projectOfTab(tabId);
        if (p == null) return w;
        return w.withProject(
          p.copyWith(
            tabs: [
              for (final t in p.tabs)
                t.id == tabId
                    ? t.copyWith(session: session, clearForkOf: true)
                    : t,
            ],
          ),
        );
      }, tab: tabId);
    } else {
      _changed();
    }
    return session.isEmpty ? null : session;
  }

  /// Keeps [session] as the Claude session of the tab, for every device: a
  /// fork of a session that runs elsewhere has an id of its own.
  Future<bool> setTabSession(String wsId, String tabId, String session) async {
    final stored = await _mutate(wsId, (w) {
      final p = w.projectOfTab(tabId);
      if (p == null) return w;
      return w.withProject(
        p.copyWith(
          tabs: [
            for (final t in p.tabs)
              t.id == tabId
                  ? t.copyWith(session: session, clearForkOf: true)
                  : t,
          ],
        ),
      );
    }, tab: tabId);
    return stored != null;
  }

  /// Updates the backend recorded for [tabId] in [wsId] after a live switch.
  Future<bool> setTabBackend(String wsId, String tabId, String backend) async {
    final normalized = AgentBackend.normalize(backend);
    final stored = await _mutate(wsId, (w) {
      final p = w.projectOfTab(tabId);
      if (p == null) return w;
      return w.withProject(
        p.copyWith(
          tabs: [
            for (final t in p.tabs)
              t.id == tabId ? t.copyWith(backend: normalized) : t,
          ],
        ),
      );
    }, tab: tabId);
    return stored != null;
  }

  /// `default` is the absence of a flag; maps permission mode wire spellings
  /// per backend (`acceptEdits` <-> `accept-edits`).
  static String? _wireMode(String? m, String backend) {
    if (m == null || m == 'default') return null;
    if (backend == AgentBackend.agy) {
      if (m == 'acceptEdits') return 'accept-edits';
      return m;
    }
    return m == 'accept-edits' ? 'acceptEdits' : m;
  }

  /// Agents of [projectId] by state: (running or working, sleeping).
  ({int agents, int sleeping}) counts(String wsId, AgentProject project) {
    var sleeping = 0;
    for (final t in project.tabs) {
      if (stateOf(wsId, t.id) == 'sleeping') sleeping++;
    }
    return (agents: project.tabs.length, sleeping: sleeping);
  }
}
