import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_import.dart';
import '../../agent/agent_search.dart';
import '../../agent/workspace.dart';
import '../../chat/claude_chat.dart' show ChatModel;
import '../composer_chips.dart' show composerModes, confirmBypass;
import '../tui.dart';
import 'agent_defaults.dart';

/// What the launcher returns.
sealed class LauncherChoice {
  const LauncherChoice();
}

/// A new agent in [projectId], [text] its first message (empty: an empty
/// agent). [model] and [permission] are what applies to this one.
class LaunchNew extends LauncherChoice {
  const LaunchNew({
    required this.projectId,
    required this.text,
    required this.model,
    required this.permission,
  });
  final String projectId;
  final String text;
  final String model;
  final String permission;
}

/// "Import several sessions…": the multi-select import, with the choice of
/// the workspace they go into.
class LaunchImportSeveral extends LauncherChoice {
  const LaunchImportSeveral();
}

/// An agent of this host, to switch to.
class LaunchSwitch extends LauncherChoice {
  const LaunchSwitch(this.ws, this.tab);
  final String ws;
  final String tab;
}

/// A Claude Code session of this machine that ADE does not hold, to import
/// and resume.
class LaunchImport extends LauncherChoice {
  const LaunchImport(this.session);
  final ImportSession session;
}

/// An agent the launcher can switch to, as the window knows it.
class LauncherAgent {
  const LauncherAgent({
    required this.ws,
    required this.tab,
    required this.name,
    required this.where,
    this.status = '',
  });
  final String ws;
  final String tab;
  final String name;

  /// `workspace › project`.
  final String where;
  final String status;
}

/// ⌘T / Ctrl+T and +: a bar in the middle of the window, as a browser's
/// address bar, to start an agent with a first message or to find one that
/// exists, an agent of this host or a Claude Code session of this machine.
Future<LauncherChoice?> showAgentLauncher(
  BuildContext context, {
  required List<AgentProject> projects,
  AgentProject? project,
  required List<LauncherAgent> agents,
  required AgentSearch search,
  required Future<List<ImportSession>> Function() loadSessions,
  AgentDefaults? defaults,
  bool sessionsOnly = false,
}) => showDialog<LauncherChoice>(
  context: context,
  barrierColor: TermulThemeData.of(context).palette.text
      .withValues(alpha: 0.25),
  builder: (ctx) => AgentLauncher(
    projects: projects,
    project: project,
    agents: agents,
    search: search,
    loadSessions: loadSessions,
    defaults: defaults ?? agentDefaults,
    sessionsOnly: sessionsOnly,
  ),
);

enum _Kind { newAgent, agent, session }

class _Item {
  const _Item(
    this.id,
    this.kind,
    this.icon,
    this.title,
    this.subtitle,
    this.action,
    this.choice,
  );
  final String id;
  final _Kind kind;
  final IconData icon;
  final String title;
  final String subtitle;
  final String action;
  final LauncherChoice? choice;
}

class AgentLauncher extends StatefulWidget {
  const AgentLauncher({
    super.key,
    required this.projects,
    required this.agents,
    required this.search,
    required this.loadSessions,
    required this.defaults,
    this.project,
    this.sessionsOnly = false,
  });

  final List<AgentProject> projects;
  final AgentProject? project;
  final List<LauncherAgent> agents;
  final AgentSearch search;
  final Future<List<ImportSession>> Function() loadSessions;
  final AgentDefaults defaults;
  final bool sessionsOnly;

  @override
  State<AgentLauncher> createState() => _AgentLauncherState();
}

class _AgentLauncherState extends State<AgentLauncher> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  int _index = 0;
  List<ImportSession>? _sessions;
  late bool _sessionsOnly = widget.sessionsOnly;

  // The overrides for this agent only: null is "what Settings says".
  String? _project;
  String? _model;
  String? _permission;

  @override
  void initState() {
    super.initState();
    widget.search.addListener(_changed);
    widget.loadSessions().then(
      (s) {
        if (mounted) setState(() => _sessions = s);
      },
      onError: (_) {
        if (mounted) setState(() => _sessions = const []);
      },
    );
  }

  @override
  void dispose() {
    widget.search.removeListener(_changed);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  String get _typed => _text.text.trim();

  String get _projectId =>
      _project ?? (widget.project ?? widget.projects.first).id;
  String get _modelAlias => _model ?? widget.defaults.value.model;
  String get _permissionFlag => _permission ?? widget.defaults.value.permission;

  bool _matches(String q, Iterable<String> fields) {
    final hay = fields.join('\n').toLowerCase();
    return q
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .every(hay.contains);
  }

  List<_Item> _items() {
    final q = _typed;
    final items = <_Item>[];
    if (!_sessionsOnly) {
      items.add(
        _Item(
          'new',
          _Kind.newAgent,
          Icons.add,
          q.isEmpty ? 'New agent' : "Start a new agent: '$q'",
          q.isEmpty
              ? 'An empty agent in ${_projectName()}'
              : 'in ${_projectName()}',
          'Start',
          LaunchNew(
            projectId: _projectId,
            text: q,
            model: _modelAlias,
            permission: _permissionFlag,
          ),
        ),
      );
      final seen = <String>{};
      void agent(LauncherAgent a, [String extra = '']) {
        if (!seen.add('${a.ws}/${a.tab}')) return;
        items.add(
          _Item(
            'agent-${a.ws}-${a.tab}',
            _Kind.agent,
            Icons.smart_toy_outlined,
            a.name,
            [
              a.where,
              if (a.status.isNotEmpty) a.status,
              if (extra.isNotEmpty) extra,
            ].join(' · '),
            'Switch to agent',
            LaunchSwitch(a.ws, a.tab),
          ),
        );
      }

      if (q.isEmpty) {
        widget.agents.take(5).forEach(agent);
      } else {
        for (final a in widget.agents) {
          if (_matches(q, [a.name, a.where])) agent(a);
        }
        for (final h in widget.search.state.hits) {
          final known = widget.agents
              .where((a) => a.ws == h.ws && a.tab == h.tab)
              .firstOrNull;
          agent(
            known ??
                LauncherAgent(
                  ws: h.ws,
                  tab: h.tab,
                  name: h.tabName,
                  where: '${h.wsName} › ${h.projectName}',
                ),
            h.isMeta ? '' : h.snippet,
          );
        }
      }
    }
    final sessions = [...?_sessions]
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    final pool = q.isEmpty
        ? sessions.take(_sessionsOnly ? 30 : 5)
        : sessions.where((s) => _matches(q, [s.title, s.cwd, s.name]));
    for (final s in pool) {
      items.add(
        _Item(
          'session-${s.sessionId}',
          _Kind.session,
          Icons.history,
          s.title,
          [
            folderName(s.cwd),
            if (s.started != null) agentAgo(s.started),
            s.stateLabel,
          ].join(' · '),
          'Import & resume',
          LaunchImport(s),
        ),
      );
    }
    if (items.any((i) => i.kind == _Kind.session) || _sessionsOnly) {
      items.add(
        const _Item(
          'import-several',
          _Kind.session,
          Icons.library_add_outlined,
          'Import several sessions…',
          'Pick sessions and the workspace they go into',
          'Open',
          LaunchImportSeveral(),
        ),
      );
    }
    return items;
  }

  String _projectName() =>
      widget.projects.firstWhere((p) => p.id == _projectId).name;

  void _move(int by) {
    final count = _items().length;
    if (count == 0) return;
    setState(() => _index = (_index + by).clamp(0, count - 1));
  }

  void _run() {
    final items = _items();
    if (_index < 0 || _index >= items.length) return;
    final c = items[_index].choice;
    if (c != null) Navigator.pop(context, c);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final items = _items();
    if (_index >= items.length) _index = items.isEmpty ? 0 : items.length - 1;
    final body = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.enter): () => _run(),
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.pop(context),
      },
      child: Column(
        mainAxisSize: narrow ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
            child: TextField(
              key: const ValueKey('launcher-field'),
              controller: _text,
              focusNode: _focus,
              autofocus: true,
              style: Theme.of(context).textTheme.titleMedium,
              decoration: const InputDecoration(
                hintText: 'Start a new agent or find a session…',
                border: InputBorder.none,
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 20),
              ),
              onChanged: (v) {
                widget.search.query(v);
                setState(() => _index = 0);
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: _chips(context),
          ),
          Divider(height: 1, color: p.border),
          Flexible(child: _list(context, items)),
        ],
      ),
    );
    if (narrow) {
      return Dialog.fullscreen(
        backgroundColor: p.panel,
        child: SafeArea(child: body),
      );
    }
    return Dialog(
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.fromLTRB(16, 72, 16, 16),
      backgroundColor: p.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: p.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 560),
        child: body,
      ),
    );
  }

  Widget _chips(BuildContext context) {
    final modelLabel = ChatModel.choices
        .firstWhere(
          (m) => m.alias == _modelAlias,
          orElse: () => ChatModel.choices.first,
        )
        .label;
    final modeLabel = composerModes
        .firstWhere(
          (m) => m.flag == _permissionFlag,
          orElse: () => composerModes.first,
        )
        .label;
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (!_sessionsOnly && widget.projects.length > 1)
          _Chip<String>(
            keyName: 'project',
            label: _projectName(),
            overridden: _project != null,
            options: [for (final p in widget.projects) (p.id, p.name)],
            onPicked: (v) {
              setState(() => _project = v);
              _focus.requestFocus();
            },
          )
        else if (!_sessionsOnly)
          _Chip<String>(
            keyName: 'project',
            label: _projectName(),
            overridden: false,
            options: const [],
            onPicked: (_) {},
          ),
        if (!_sessionsOnly) ...[
          _Chip<String>(
            keyName: 'model',
            label: '$modelLabel model',
            overridden: _model != null,
            options: [for (final m in ChatModel.choices) (m.alias, m.label)],
            onPicked: (v) {
              setState(() => _model = v);
              _focus.requestFocus();
            },
          ),
          _Chip<String>(
            keyName: 'permission',
            label: modeLabel,
            overridden: _permission != null,
            options: [for (final m in composerModes) (m.flag, m.label)],
            onPicked: (v) async {
              if (v == 'bypassPermissions' &&
                  !await confirmBypass(context, restarts: false)) {
                return;
              }
              if (!mounted) return;
              setState(() => _permission = v);
              _focus.requestFocus();
            },
          ),
        ],
        FilterChip(
          key: const ValueKey('launcher-filter-sessions'),
          label: const Text('Sessions'),
          selected: _sessionsOnly,
          visualDensity: VisualDensity.compact,
          onSelected: (v) => setState(() {
            _sessionsOnly = v;
            _index = 0;
          }),
        ),
      ],
    );
  }

  Widget _list(BuildContext context, List<_Item> items) {
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: TuiText(
          _sessions == null ? 'Looking for sessions…' : 'No match.',
          tone: TuiTextTone.muted,
        ),
      );
    }
    return ListView(
      shrinkWrap: true,
      children: [
        for (final (i, it) in items.indexed)
          _LauncherRow(
            key: ValueKey('launcher-row-$i'),
            selected: i == _index,
            item: it,
            onTap: () {
              setState(() => _index = i);
              _run();
            },
          ),
      ],
    );
  }
}

class _Chip<T> extends StatelessWidget {
  const _Chip({
    required this.keyName,
    required this.label,
    required this.overridden,
    required this.options,
    required this.onPicked,
  });
  final String keyName;
  final String label;
  final bool overridden;
  final List<(T, String)> options;
  final void Function(T) onPicked;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final color = overridden ? p.accent : p.muted;
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: color)),
          if (options.isNotEmpty)
            Icon(Icons.arrow_drop_down, size: 14, color: color),
        ],
      ),
    );
    if (options.isEmpty) {
      return KeyedSubtree(key: ValueKey('launcher-chip-$keyName'), child: chip);
    }
    return PopupMenuButton<T>(
      key: ValueKey('launcher-chip-$keyName'),
      tooltip: '',
      padding: EdgeInsets.zero,
      onSelected: onPicked,
      itemBuilder: (_) => [
        for (final (v, l) in options)
          PopupMenuItem<T>(value: v, child: Text(l)),
      ],
      child: chip,
    );
  }
}

class _LauncherRow extends StatelessWidget {
  const _LauncherRow({
    super.key,
    required this.selected,
    required this.item,
    required this.onTap,
  });
  final bool selected;
  final _Item item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final fg = selected ? p.bg : p.text;
    final sub = selected ? p.bg.withValues(alpha: 0.75) : p.muted;
    return InkWell(
      key: ValueKey('launcher-${item.id}'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        color: selected ? p.accent : null,
        child: Row(
          children: [
            Icon(item.icon, size: 16, color: sub),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: fg),
                  ),
                  if (item.subtitle.isNotEmpty)
                    Text(
                      item.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: sub),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(item.action, style: TextStyle(fontSize: 11, color: sub)),
          ],
        ),
      ),
    );
  }
}
