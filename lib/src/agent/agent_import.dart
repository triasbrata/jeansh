import '../models/project_colour.dart';
import 'workspace.dart';

/// Importing Claude Code sessions into a workspace (issue #538), on top of
/// jeansh-agent's `import list` and `import adopt`: what the host lists, what
/// a pick becomes (a project for each folder, an agent tab for each session),
/// and the words of the summary. Nothing here talks to the host.

/// One Claude Code session as `import list` gives it.
class ImportSession {
  const ImportSession({
    required this.sessionId,
    required this.cwd,
    this.id = '',
    this.name = '',
    this.startedAt = 0,
    this.state = '',
    this.status = '',
    this.live = false,
    this.busy = false,
  });

  /// The Claude session's uuid, which a workspace's tab keeps.
  final String sessionId;

  /// The folder it runs in.
  final String cwd;

  /// The background id (empty for a session in a terminal).
  final String id;
  final String name;

  /// Epoch milliseconds, or seconds (told apart by size); 0 when unknown.
  final int startedAt;
  final String state;
  final String status;

  /// Its process is still there: it is never stopped.
  final bool live;
  final bool busy;

  DateTime? get started => startedAt <= 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(
          startedAt > 100000000000 ? startedAt : startedAt * 1000,
        );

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
              startedAt: r['startedAt'] is int ? r['startedAt'] as int : 0,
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
  List<ImportSession> picks,
) {
  var draft = base;
  var made = 0;
  final steps = <ImportStep>[];
  final ordered = [...picks]
    ..sort((a, b) {
      final c = a.cwd.compareTo(b.cwd);
      return c != 0 ? c : b.startedAt.compareTo(a.startedAt);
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
      id: newAgentTabId(draft, project, s.title),
      name: s.title,
      session: s.sessionId,
    );
    draft = draft.withProject(project.copyWith(tabs: [...project.tabs, tab]));
    steps.add((session: s, project: project.id, tab: tab.id));
  }
  return (draft: draft, steps: steps, newProjects: made);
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
