import '../models/project_colour.dart';
import 'agent_peers.dart' show peersUnnamed;
import 'workspace.dart';

/// Importing Claude Code sessions into a workspace (issue #538), on top of
/// jeansh-agent's `import list` and `import adopt`: what the host lists, what
/// a pick becomes (a project for each folder, an agent tab for each session),
/// and the words of the summary. Nothing here talks to the host.

/// One session (Claude Code or Antigravity) as `import list` gives it.
class ImportSession {
  const ImportSession({
    required this.sessionId,
    required this.cwd,
    this.id = '',
    this.name = '',
    this.backend = AgentBackend.defaultId,
    this.startedAt = 0,
    this.updatedAt = 0,
    this.state = '',
    this.status = '',
    this.live = false,
    this.busy = false,
  });

  /// The session's id, which a workspace's tab keeps.
  final String sessionId;

  /// The folder it runs in.
  final String cwd;

  /// The background id (empty for a terminal or agy session).
  final String id;
  final String name;

  /// Which backend owns this session (`claude` or `agy`).
  final String backend;

  /// Epoch milliseconds, or seconds (told apart by size); 0 when unknown.
  final int startedAt;
  final int updatedAt;
  final String state;
  final String status;

  /// Its process is still there: it is never stopped.
  final bool live;
  final bool busy;

  int get effectiveTimestamp => startedAt > 0 ? startedAt : updatedAt;

  DateTime? get started {
    final ts = effectiveTimestamp;
    return ts <= 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            ts > 100000000000 ? ts : ts * 1000,
          );
  }

  /// Display label for [backend] (`Claude`, `Antigravity`).
  String get backendLabel => AgentBackend.label(backend);

  /// It waits on a question, which stopping it loses.
  bool get blocked => state == 'blocked' || status == 'waiting';

  /// `busy`, `idle` or `done`, the three words the list shows.
  String get stateLabel => busy ? 'busy' : (live ? 'idle' : 'done');

  /// What the row says it is: its name, else the start of its id.
  String get title => name.trim().isNotEmpty
      ? name.trim()
      : 'Session ${sessionId.substring(0, sessionId.length < 8 ? sessionId.length : 8)}';
}

/// The sessions of one folder.
class ImportGroup {
  const ImportGroup(this.cwd, this.sessions);
  final String cwd;
  final List<ImportSession> sessions;
}

/// `import list`'s answer as groups; a session with no id or folder is left
/// out, as is anything that is not the shape.
List<ImportGroup> parseImportList(Map<String, dynamic> json) {
  final groups = <ImportGroup>[];
  if (json['groups'] case final List list) {
    for (final g in list) {
      if (g is! Map || g['cwd'] is! String) continue;
      final sessions = <ImportSession>[];
      if (g['sessions'] case final List rows) {
        for (final r in rows) {
          if (r is! Map || r['sessionId'] is! String) continue;
          sessions.add(
            ImportSession(
              sessionId: r['sessionId'] as String,
              cwd: g['cwd'] as String,
              id: r['id'] is String ? r['id'] as String : '',
              name: r['name'] is String ? r['name'] as String : '',
              backend: AgentBackend.normalize(r['backend']),
              startedAt: r['startedAt'] is int ? r['startedAt'] as int : 0,
              updatedAt: r['updatedAt'] is int ? r['updatedAt'] as int : 0,
              state: r['state'] is String ? r['state'] as String : '',
              status: r['status'] is String ? r['status'] as String : '',
              live: r['live'] == true,
              busy: r['busy'] == true,
            ),
          );
        }
      }
      if (sessions.isNotEmpty) {
        groups.add(ImportGroup(g['cwd'] as String, sessions));
      }
    }
  }
  return groups;
}

/// The name of the workspace that already holds [sessionId] as an agent, or
/// null.
String? importedInto(String sessionId, Iterable<Workspace> workspaces) {
  for (final w in workspaces) {
    for (final t in w.allTabs) {
      if (t.session == sessionId) return w.name;
    }
  }
  return null;
}

String _samePath(String p) {
  var s = p.trim().replaceAll(r'\', '/');
  while (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// A session and where it goes in the draft: the project and the tab id.
typedef ImportStep = ({ImportSession session, String project, String tab});

/// What importing [picks] into [base] makes: a project for each distinct
/// folder (an existing project with the same path reused), an agent tab for
/// each session. Pure: the result is a draft workspace and the order to adopt
/// the sessions in.
({Workspace draft, List<ImportStep> steps, int newProjects}) planImport(
  Workspace base,
  List<ImportSession> picks, {
  Set<String> taken = const {},
}) {
  var draft = base;
  var made = 0;
  final steps = <ImportStep>[];
  final ordered = [...picks]
    ..sort((a, b) {
      final c = a.cwd.compareTo(b.cwd);
      return c != 0 ? c : b.effectiveTimestamp.compareTo(a.effectiveTimestamp);
    });
  for (final s in ordered) {
    var project = draft.projects
        .where((p) => _samePath(p.path) == _samePath(s.cwd))
        .firstOrNull;
    if (project == null) {
      final label = folderName(s.cwd);
      project = AgentProject(
        id: uniqueAgentId(
          agentIdFrom(label, fallback: 'project'),
          draft.projects.map((p) => p.id),
        ),
        name: label,
        path: s.cwd,
        colour: newProjectColour(projectColours(draft.projects).values),
      );
      draft = draft.copyWith(projects: [...draft.projects, project]);
      made++;
    }
    final tab = AgentTab(
      id: newAgentTabId(draft, project, s.title, taken: taken),
      name: s.title,
      session: s.sessionId,
      backend: s.backend,
    );
    draft = draft.withProject(project.copyWith(tabs: [...project.tabs, tab]));
    steps.add((session: s, project: project.id, tab: tab.id));
  }
  return (draft: draft, steps: steps, newProjects: made);
}

/// Why a session another one talks with can or cannot be brought into Wren.
enum BringState {
  ready,

  /// It runs in a terminal, with no id to stop it by.
  terminal,

  /// More than one session goes by the name.
  several,

  /// No session of this host does.
  missing,

  /// Some go by the name, and none is proven to be the one the agent talked
  /// with: a sub-agent can have a session's name.
  unsure,

  /// Wren runs it already, here or from another device.
  inWren,

  /// An agent of Wren holds it that no workspace lists, one whose takeover
  /// was not written down. It is added, with nothing stopped or started.
  unlisted,

  /// Such an agent of a workspace that is gone.
  orphan,

  /// The host's helper cannot take a session over.
  oldHelper,
}

/// A peer's name as two spellings of it compare: on one line, and no longer
/// than the host keeps it.
String peerNameKey(String name) {
  final line = name.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), ' ').trim();
  return (line.length > 100 ? line.substring(0, 100) : line).toLowerCase();
}

/// The session of [groups] that the agent's peer [name] is: one of [proven],
/// the sessions the host shows it exchanged messages with, never one that
/// only has the name. The running one where only one of them runs, else the
/// only one. None of [wren]'s, the sessions Wren already runs. [prefer] is one
/// picked before. [unclear]: the host cannot tell which of the proven is a
/// copy of another.
({BringState state, ImportSession? session}) sessionToBring(
  String name,
  List<ImportGroup> groups, {
  Set<String> proven = const {},
  Set<String> wren = const {},
  String? prefer,
  bool unclear = false,
}) {
  ({BringState state, ImportSession? session}) no(BringState state) =>
      (state: state, session: null);
  final asked = peerNameKey(name);
  if (asked.isEmpty || name == peersUnnamed) return no(BringState.missing);
  // A session listed twice (its old row beside a running one) is one.
  final all = <String, ImportSession>{};
  for (final g in groups) {
    for (final s in g.sessions) {
      final seen = all[s.sessionId];
      if (seen == null || s.live && !seen.live) all[s.sessionId] = s;
    }
  }
  final named = [
    for (final s in all.values)
      if (proven.contains(s.sessionId)) s,
  ];
  if (named.isEmpty) {
    final same = [
      for (final s in all.values)
        if (peerNameKey(s.name) == asked) s.sessionId,
    ];
    if (same.isEmpty) return no(BringState.missing);
    return no(
      same.every(wren.contains) ? BringState.inWren : BringState.unsure,
    );
  }
  final free = [
    for (final s in named)
      if (!wren.contains(s.sessionId)) s,
  ];
  if (free.isEmpty) return no(BringState.inWren);
  var picked = [
    for (final s in free)
      if (s.sessionId == prefer) s,
  ];
  if (picked.isEmpty) {
    if (unclear && named.length > 1) return no(BringState.several);
    final live = [
      for (final s in free)
        if (s.live) s,
    ];
    picked = live.isEmpty ? free : live;
  }
  if (picked.length > 1) return no(BringState.several);
  final s = picked.single;
  return (
    state: s.live && s.id.isEmpty ? BringState.terminal : BringState.ready,
    session: s,
  );
}

/// Where [session] goes in [ws]: the project [from] when the session works in
/// its folder, else the one of that folder, made where there is none, as
/// Import does. [real] is what the host says a path really is, [home] what the
/// "~" of one stands for otherwise, and [tab] the id of an agent already
/// started for it. A project in [archived] is taken only where no other has
/// the folder.
({Workspace draft, AgentProject project, String tab, bool added}) planBring(
  Workspace ws,
  String from,
  ImportSession session, {
  String home = '',
  Map<String, String> real = const {},
  Set<String> archived = const {},
  String? tab,
  Set<String> taken = const {},
}) {
  String full(String path) =>
      real[path] ??
      (home.isNotEmpty && (path == '~' || path.startsWith('~/'))
          ? '$home${path.substring(1)}'
          : path);
  final there = [
    for (final p in ws.projects)
      if (_samePath(full(p.path)) == _samePath(full(session.cwd))) p,
  ];
  final open = [
    for (final p in there)
      if (!archived.contains(p.id)) p,
  ];
  final same = open.isEmpty ? there : open;
  final project =
      same.where((p) => p.id == from).firstOrNull ?? same.firstOrNull;
  if (project == null) {
    final plan = planImport(ws, [session], taken: taken);
    final step = plan.steps.single;
    var made = plan.draft.project(step.project)!;
    final id = tab ?? step.tab;
    made = made.copyWith(
      tabs: [
        for (final t in made.tabs)
          t.id == step.tab
              ? AgentTab(
                  id: id,
                  name: t.name,
                  session: t.session,
                  backend: t.backend,
                )
              : t,
      ],
    );
    return (
      draft: plan.draft.withProject(made),
      project: made,
      tab: id,
      added: true,
    );
  }
  final agent = AgentTab(
    id: tab ?? newAgentTabId(ws, project, session.title, taken: taken),
    name: session.title,
    session: session.sessionId,
    backend: session.backend,
  );
  final with_ = project.copyWith(tabs: [...project.tabs, agent]);
  return (
    draft: ws.withProject(with_),
    project: with_,
    tab: agent.id,
    added: false,
  );
}

/// What bringing a session in would take, as the host says it now.
class BringCheck {
  const BringCheck(
    this.state, {
    this.session,
    this.home = '',
    this.real = const {},
    this.project = '',
    this.workspace = '',
    this.addsProject = false,
    this.restores = false,
    this.elsewhere = false,
    this.held,
    this.taken = const {},
    this.renamed = false,
  });

  final BringState state;

  /// The session; null where none was told apart.
  final ImportSession? session;
  final String home;
  final Map<String, String> real;

  /// The name of the project it goes into, whether that one is made, and
  /// whether it is brought back from the archive.
  final String project;
  final bool addsProject;
  final bool restores;

  /// The name of the workspace it goes into, where that is not the one asked
  /// from.
  final String workspace;

  /// It does not go into the project it is asked from.
  final bool elsewhere;

  /// The agent no workspace lists that holds it already, or sleeps on it
  /// while it runs elsewhere and is taken over into.
  final ({String ws, String tab})? held;

  /// Ids of that workspace's agents the host still keeps, for other sessions.
  final Set<String> taken;

  /// The session goes by another name than the one asked for.
  final bool renamed;

  bool get ready => state == BringState.ready || state == BringState.unlisted;

  /// Taking it over stops it where it runs.
  bool get stops => state == BringState.ready && session!.live;

  /// The person is asked before anything is done: where it runs, or goes
  /// somewhere other than where it was asked from, or is called otherwise.
  bool get asks => stops || elsewhere || restores || renamed;

  /// Whether more is at stake now than when [asked] was put to the person.
  bool moreThan(BringCheck asked) {
    final now = session!, then = asked.session!;
    return state != asked.state ||
        now.sessionId != then.sessionId ||
        stops && !asked.stops ||
        stops && now.busy && !then.busy ||
        stops && now.blocked && !then.blocked ||
        project != asked.project ||
        workspace != asked.workspace ||
        addsProject != asked.addsProject ||
        restores != asked.restores ||
        held != asked.held ||
        renamed && !asked.renamed;
  }

  /// Why it cannot be brought in, in one line; empty where nothing need be
  /// said.
  String get why => switch (state) {
    BringState.ready || BringState.unlisted || BringState.inWren => '',
    BringState.terminal => 'It runs in a terminal. End it there first.',
    BringState.several =>
      'Several sessions here have this name. Pick one in Import Claude '
          'sessions.',
    BringState.unsure =>
      'Wren cannot tell which session this is. Pick it in Import Claude '
          'sessions.',
    BringState.missing => 'Claude Code lists no session of this name here.',
    BringState.orphan =>
      'Wren holds it for a workspace that is gone. Pick it in Import Claude '
          'sessions.',
    BringState.oldHelper =>
      'The Wren helper on this host is older. Reconnect to update it first.',
  };
}

/// One session that did not come in, and why.
class ImportFailure {
  const ImportFailure(this.title, this.reason);
  final String title;
  final String reason;
}

/// What an import did.
class ImportOutcome {
  const ImportOutcome({
    this.imported = 0,
    this.projects = 0,
    this.failures = const [],
    this.keptRunning = 0,
    this.workspaceName = '',
    this.error,
  });

  final int imported;

  /// Distinct projects the imported sessions are in, new or reused.
  final int projects;
  final List<ImportFailure> failures;

  /// Sessions still running elsewhere: added as agents, never stopped or
  /// resumed from here.
  final int keptRunning;
  final String workspaceName;

  /// Nothing was saved, and why.
  final String? error;

  String get summary {
    String n(int c, String one) => '$c $one${c == 1 ? '' : 's'}';
    return 'Imported ${n(imported, 'session')} into ${n(projects, 'project')}';
  }
}
