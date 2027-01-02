import 'dart:convert';

import '../models/project_colour.dart';

/// Supported agent backends that `jeansh-agent` can launch.
class AgentBackend {
  const AgentBackend._();

  static const claude = 'claude';
  static const agy = 'agy';

  /// Prefix for custom Anthropic-compatible API backends running via Claude
  /// Code (`claude-api:<profile-id>`).
  static const claudeApiPrefix = 'claude-api:';

  /// Prefix for pure-HTTP OpenAI-compatible API backends running directly in
  /// `jeansh-agent` (`openai-http:<profile-id>`).
  static const openAIHttpPrefix = 'openai-http:';

  /// Default backend when none is stored or reported.
  static const defaultId = claude;

  /// Built-in backend ids, in menu order.
  static const ids = [claude, agy];

  /// Whether [id] is a valid custom Anthropic-compatible backend id
  /// (`claude-api:<profile-id>`).
  static bool isClaudeApi(String id) =>
      id.startsWith(claudeApiPrefix) &&
      validAgentId(id.substring(claudeApiPrefix.length));

  /// Extracts `<profile-id>` from `claude-api:<profile-id>`, or null.
  static String? claudeApiProfileId(String id) =>
      isClaudeApi(id) ? id.substring(claudeApiPrefix.length) : null;

  /// Whether [id] is a valid pure-HTTP OpenAI-compatible backend id
  /// (`openai-http:<profile-id>`).
  static bool isOpenAIHttp(String id) =>
      id.startsWith(openAIHttpPrefix) &&
      validAgentId(id.substring(openAIHttpPrefix.length));

  /// Extracts `<profile-id>` from `openai-http:<profile-id>`, or null.
  static String? openAIHttpProfileId(String id) =>
      isOpenAIHttp(id) ? id.substring(openAIHttpPrefix.length) : null;

  /// Whether [id] is any custom API provider backend (`claude-api:<id>` or
  /// `openai-http:<id>`).
  static bool isCustomProvider(String id) =>
      isClaudeApi(id) || isOpenAIHttp(id);

  /// Whether [id] runs on Claude Code (`claude` or `claude-api:<profile-id>`).
  static bool isClaudeFamily(String id) => id == claude || isClaudeApi(id);

  /// Whether [value] is a recognized backend id (`claude`, `agy`,
  /// `claude-api:<profile-id>`, or `openai-http:<profile-id>`).
  static bool isValid(Object? value) =>
      value is String &&
      (ids.contains(value) || isClaudeApi(value) || isOpenAIHttp(value));

  /// Normalizes a backend id from JSON or CLI output, defaulting to [defaultId].
  static String normalize(Object? value) =>
      isValid(value) ? value as String : defaultId;

  /// Returns a valid backend id or null when absent/unrecognized.
  static String? maybeParse(Object? value) =>
      isValid(value) ? value as String : null;

  /// User-facing name for [id].
  static String label(String id) => switch (id) {
    agy => 'Antigravity',
    claude => 'Claude',
    _ when isClaudeApi(id) => id.substring(claudeApiPrefix.length),
    _ when isOpenAIHttp(id) => id.substring(openAIHttpPrefix.length),
    _ => id,
  };
}

/// One-line notice shown in a fork created while its source was mid-turn.
const forkMidTurnNotice =
    'Forked while the source was mid-turn — includes finished messages so far.';

/// Tooltip/subtitle reason shown when Fork is disabled on an empty agent.
const forkDisabledEmptyReason =
    'Nothing said yet — send a message before forking.';

/// Next available sibling name for a fork of [sourceName]:
/// `<name> (fork)`, then `<name> (fork 2)`, `<name> (fork 3)`, and so on.
String nextForkName(String sourceName, Iterable<String> existingNames) {
  final used = existingNames.toSet();
  final first = '$sourceName (fork)';
  if (!used.contains(first)) return first;
  for (var n = 2; ; n++) {
    final candidate = '$sourceName (fork $n)';
    if (!used.contains(candidate)) return candidate;
  }
}

/// One agent of a workspace: an agent session kept alive on the host by
/// jeansh-agent, as `ws list` stores it.
class AgentTab {
  const AgentTab({
    required this.id,
    required this.name,
    this.session,
    this.model,
    this.permission,
    this.effort,
    this.forkOf,
    this.forkNotice,
    this.backend = AgentBackend.defaultId,
    this.autoName = false,
  });

  /// `[a-z0-9-]{1,64}`: what `--tab` is given.
  final String id;
  final String name;

  /// The backend session id, once `start` printed one (or `init` assigned one
  /// for a fork).
  final String? session;
  final String? model;

  /// The `--permission-mode` the agent was made with, passed again when it
  /// is resumed; null asks for each tool.
  final String? permission;

  /// The reasoning effort level (`low`/`medium`/`high`/`xhigh`/`max`).
  final String? effort;

  /// Source session id while a forked agent has not yet received its own
  /// session id from Claude's `init` event.
  final String? forkOf;

  /// Optional one-line notice shown in a forked tab (e.g. forked mid-turn).
  final String? forkNotice;

  /// Which backend runs this agent (`claude` or `agy`).
  final String backend;

  /// The name was made by the app (Agent N) and is still to be replaced by a
  /// title from the first prompt: true until then, and never for a name a
  /// person typed or renamed.
  final bool autoName;

  AgentTab copyWith({
    String? name,
    String? session,
    String? model,
    String? permission,
    String? effort,
    String? forkOf,
    bool clearForkOf = false,
    String? forkNotice,
    bool clearForkNotice = false,
    String? backend,
    bool? autoName,
  }) => AgentTab(
    id: id,
    name: name ?? this.name,
    session: session ?? this.session,
    model: model ?? this.model,
    permission: permission ?? this.permission,
    effort: effort ?? this.effort,
    forkOf: clearForkOf ? null : (forkOf ?? this.forkOf),
    forkNotice: clearForkNotice ? null : (forkNotice ?? this.forkNotice),
    backend: backend ?? this.backend,
    autoName: autoName ?? this.autoName,
  );

  /// Copy without `effort`, `fork_of`, or `fork_notice` for older hosts.
  AgentTab withoutForkFields() => AgentTab(
    id: id,
    name: name,
    session: session,
    model: model,
    permission: permission,
    backend: backend,
    autoName: autoName,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'session': session,
    'model': ?model,
    'permission': ?permission,
    'effort': ?effort,
    'fork_of': ?forkOf,
    'fork_notice': ?forkNotice,
    if (backend != AgentBackend.defaultId) 'backend': backend,
    if (autoName) 'auto_name': true,
  };

  static AgentTab? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String || !validAgentId(id)) return null;
    return AgentTab(
      id: id,
      name: json['name'] is String ? json['name'] as String : id,
      session: json['session'] is String ? json['session'] as String : null,
      model: json['model'] is String ? json['model'] as String : null,
      permission: json['permission'] is String
          ? json['permission'] as String
          : null,
      effort: json['effort'] is String ? json['effort'] as String : null,
      forkOf: json['fork_of'] is String ? json['fork_of'] as String : null,
      forkNotice: json['fork_notice'] is String
          ? json['fork_notice'] as String
          : null,
      backend: AgentBackend.normalize(json['backend']),
      autoName: json['auto_name'] == true,
    );
  }
}

/// The ids jeansh-agent takes for workspaces and tabs.
final _idPattern = RegExp(r'^[a-z0-9-]{1,64}$');
bool validAgentId(String id) => _idPattern.hasMatch(id);

/// A name made into an id: lower case, letters, digits and dashes, at most 40
/// long, or [fallback] when nothing is left.
String agentIdFrom(String name, {String fallback = 'item'}) {
  final slug = name
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  final cut = slug.length > 40 ? slug.substring(0, 40) : slug;
  final clean = cut.replaceAll(RegExp(r'-+$'), '');
  return clean.isEmpty ? fallback : clean;
}

/// [wanted] when no id in [taken] is it, else `wanted-2`, `wanted-3`…
String uniqueAgentId(String wanted, Iterable<String> taken) {
  final used = taken.toSet();
  if (!used.contains(wanted)) return wanted;
  for (var n = 2; ; n++) {
    final candidate = '$wanted-$n';
    if (!used.contains(candidate)) return candidate;
  }
}

/// A project of a workspace: any folder on the host, and the agents that work
/// in it.
class AgentProject {
  const AgentProject({
    required this.id,
    required this.name,
    required this.path,
    this.tabs = const [],
    this.colour,
    this.defaultBackend,
  });

  final String id;
  final String name;
  final String path;
  final List<AgentTab> tabs;

  /// What the person picked for it, the same on every device; null for none.
  final ProjectColour? colour;

  /// Preferred backend (`claude` or `agy`) for new agents in this project;
  /// null uses [AgentBackend.defaultId].
  final String? defaultBackend;

  AgentProject copyWith({
    String? name,
    String? path,
    List<AgentTab>? tabs,
    ProjectColour? colour,
    String? defaultBackend,
  }) => AgentProject(
    id: id,
    name: name ?? this.name,
    path: path ?? this.path,
    tabs: tabs ?? this.tabs,
    colour: colour ?? this.colour,
    defaultBackend: defaultBackend ?? this.defaultBackend,
  );

  AgentProject withDefaultBackend(String? backend) => AgentProject(
    id: id,
    name: name,
    path: path,
    tabs: tabs,
    colour: colour,
    defaultBackend: backend,
  );

  AgentProject withoutColour() => AgentProject(
    id: id,
    name: name,
    path: path,
    tabs: tabs,
    defaultBackend: defaultBackend,
  );

  /// Returns a copy without backend metadata (`default_backend` and non-default
  /// tab `backend`) for older `jeansh-agent` binaries that reject unknown fields.
  AgentProject withoutBackends() => AgentProject(
    id: id,
    name: name,
    path: path,
    tabs: [
      for (final t in tabs)
        t.backend == AgentBackend.defaultId
            ? t
            : t.copyWith(backend: AgentBackend.defaultId),
    ],
    colour: colour,
  );

  /// Returns a copy without fork/effort tab metadata for older `jeansh-agent`
  /// binaries that reject unknown fields.
  AgentProject withoutForkFields() => AgentProject(
    id: id,
    name: name,
    path: path,
    tabs: [for (final t in tabs) t.withoutForkFields()],
    colour: colour,
    defaultBackend: defaultBackend,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'path': path,
    'tabs': [for (final t in tabs) t.toJson()],
    'colour': ?colour?.toJson(),
    'default_backend': ?defaultBackend,
  };

  static AgentProject? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final path = json['path'];
    if (id is! String || !validAgentId(id) || path is! String) return null;
    return AgentProject(
      id: id,
      name: json['name'] is String && (json['name'] as String).isNotEmpty
          ? json['name'] as String
          : id,
      path: path,
      tabs: [
        if (json['tabs'] case final List tabs)
          for (final t in tabs) ?AgentTab.fromJson(t),
      ],
      colour: ProjectColour.fromJson(json['colour']),
      defaultBackend: AgentBackend.maybeParse(json['default_backend']),
    );
  }
}

/// By project id, what each of [projects] is shown in: the colour saved, or,
/// for one from before colours, the one its place in the list gives it, the
/// same on every device.
Map<String, ProjectColour> projectColours(List<AgentProject> projects) {
  final byPlace = <ProjectColour>[];
  final shown = <String, ProjectColour>{};
  for (final p in projects) {
    byPlace.add(newProjectColour(byPlace));
    shown[p.id] = p.colour ?? byPlace.last;
  }
  return shown;
}

/// Whether [path] is one a host takes for a folder: absolute, `~`-relative,
/// or a Windows drive or share path (this machine, or a Windows host).
bool isHostPath(String path) =>
    path.startsWith('/') ||
    path.startsWith('~') ||
    RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path) ||
    path.startsWith(r'\\');

/// The last folder name of [path], for a project named after its folder.
String folderName(String path) {
  final parts = path
      .split(RegExp(r'[\\/]'))
      .where((p) => p.isNotEmpty && p != '~');
  return parts.isEmpty ? 'home' : parts.last;
}

/// A workspace, the host's `~/.local/share/jeansh/workspaces/<id>.json`
/// (schema v2: projects, each with its folder and agents). [updated] is
/// stamped by the host on every put and is what a write names with
/// `--if-updated`. A v1 file, one folder and its tabs, is read as one project
/// named after the folder, and written back as v2.
class Workspace {
  const Workspace({
    required this.id,
    required this.name,
    this.projects = const [],
    this.updated = '',
    this.by = '',
  });

  final String id;
  final String name;
  final List<AgentProject> projects;
  final String updated;
  final String by;

  Iterable<AgentTab> get allTabs sync* {
    for (final p in projects) {
      yield* p.tabs;
    }
  }

  AgentProject? project(String id) {
    for (final p in projects) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// The project that holds the tab [tabId].
  AgentProject? projectOfTab(String tabId) {
    for (final p in projects) {
      if (p.tabs.any((t) => t.id == tabId)) return p;
    }
    return null;
  }

  Workspace copyWith({
    String? name,
    List<AgentProject>? projects,
    String? by,
  }) => Workspace(
    id: id,
    name: name ?? this.name,
    projects: projects ?? this.projects,
    updated: updated,
    by: by ?? this.by,
  );

  /// This workspace with [change] applied to every tab.
  Workspace mapTabs(AgentTab Function(AgentTab tab) change) => copyWith(
    projects: [
      for (final p in projects)
        p.copyWith(tabs: [for (final t in p.tabs) change(t)]),
    ],
  );

  Workspace withProject(AgentProject next) => copyWith(
    projects: [for (final p in projects) p.id == next.id ? next : p],
  );

  Map<String, dynamic> toJson() => {
    'v': 2,
    'id': id,
    'name': name,
    'projects': [for (final p in projects) p.toJson()],
    'updated': updated,
    'by': by,
  };

  String encode() => jsonEncode(toJson());

  static Workspace? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String || !validAgentId(id)) return null;
    final name = json['name'] is String && (json['name'] as String).isNotEmpty
        ? json['name'] as String
        : id;
    final updated = json['updated'] is String ? json['updated'] as String : '';
    final by = json['by'] is String ? json['by'] as String : '';
    if (json['v'] == 1 ||
        (json['projects'] == null && json['folder'] != null)) {
      final folder = json['folder'];
      if (folder is! String) return null;
      final label = folderName(folder);
      return Workspace(
        id: id,
        name: name,
        projects: [
          AgentProject(
            id: agentIdFrom(label, fallback: 'project'),
            name: label,
            path: folder,
            tabs: [
              if (json['tabs'] case final List tabs)
                for (final t in tabs) ?AgentTab.fromJson(t),
            ],
          ),
        ],
        updated: updated,
        by: by,
      );
    }
    return Workspace(
      id: id,
      name: name,
      projects: [
        if (json['projects'] case final List ps)
          for (final p in ps) ?AgentProject.fromJson(p),
      ],
      updated: updated,
      by: by,
    );
  }
}

/// The tmux session a tab's terminal runs in, the same from every device:
/// `ade-<workspace>-<tab id>`, the tab id being `<project>-<tab>`.
String agentTmuxName(String workspaceId, String tabId) =>
    'ade-$workspaceId-$tabId';

/// A tab's id: the project's, then the tab's own name, unique in the
/// workspace since the agent's state is keyed by workspace and tab. [taken]
/// are ids of agents the host still keeps that the workspace does not list.
String newAgentTabId(
  Workspace ws,
  AgentProject project,
  String name, {
  Iterable<String> taken = const [],
}) => uniqueAgentId(
  agentIdFrom('${project.id}-${agentIdFrom(name, fallback: 'agent')}'),
  [...ws.allTabs.map((t) => t.id), ...taken],
);

/// The first "Agent N" no agent of [names] has, N from 1.
String nextAgentName(Iterable<String> names) {
  final taken = {for (final n in names) n.trim().toLowerCase()};
  for (var n = 1; ; n++) {
    if (!taken.contains('agent $n')) return 'Agent $n';
  }
}

/// A short title for an agent from its first prompt: its first line that says
/// anything, without markdown, links or code fences, cut to about six words
/// and at most 48 characters. Empty when the prompt holds nothing to name it
/// by.
String agentTitleFrom(String prompt) {
  var lines = prompt.split(RegExp(r'\r?\n'));
  // A fenced block is code, not what the prompt is about; it names the agent
  // only when there is nothing else.
  final outside = <String>[];
  final inside = <String>[];
  var fenced = false;
  for (final line in lines) {
    if (line.trimLeft().startsWith('```')) {
      fenced = !fenced;
      continue;
    }
    (fenced ? inside : outside).add(line);
  }
  lines = outside.any((l) => l.trim().isNotEmpty) ? outside : inside;
  for (final line in lines) {
    var text = line
        .replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (m) => m[1] ?? '')
        .replaceAll(RegExp(r'https?://\S+'), '')
        .replaceAll(RegExp(r'^\s*(?:#{1,6}|>|[-*+]|\d+[.)])\s+'), '')
        .replaceAll(RegExp(r'[`*_~]+'), '')
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (text.isEmpty) continue;
    final words = text.split(' ');
    text = words.take(6).join(' ');
    if (text.length > 48) {
      final cut = text.substring(0, 48);
      final space = cut.lastIndexOf(' ');
      text = space > 12 ? cut.substring(0, space) : cut;
    }
    text = text.replaceAll(RegExp(r'[\s.,;:!?\-–—]+$'), '');
    if (text.isEmpty) continue;
    return text[0].toUpperCase() + text.substring(1);
  }
  return '';
}

/// "1 agent", "2 agents": the count with its noun.
String agentsLabel(int n) => n == 1 ? '1 agent' : '$n agents';

/// What every device shows the same way, kept by the host beside its
/// workspaces: the workspace and projects set as default, and the projects
/// archived.
class WorkspacePrefs {
  const WorkspacePrefs({
    this.defaultWorkspace,
    this.defaultProject = const {},
    this.archived = const {},
  });

  final String? defaultWorkspace;

  /// By workspace id.
  final Map<String, String> defaultProject;
  final Map<String, Set<String>> archived;

  static WorkspacePrefs fromJson(Object? json) {
    if (json is! Map) return const WorkspacePrefs();
    return WorkspacePrefs(
      defaultWorkspace: switch (json['default_workspace']) {
        final String id => id,
        _ => null,
      },
      defaultProject: {
        if (json['default'] case final Map byWorkspace)
          for (final e in byWorkspace.entries)
            if (e.value case final String id) '${e.key}': id,
      },
      archived: {
        if (json['archived'] case final Map byWorkspace)
          for (final e in byWorkspace.entries)
            if (e.value case final List ids)
              '${e.key}': ids.whereType<String>().toSet(),
      },
    );
  }

  Map<String, dynamic> toJson() => {
    'default_workspace': ?defaultWorkspace,
    'default': defaultProject,
    'archived': {for (final e in archived.entries) e.key: e.value.toList()},
  };
}
