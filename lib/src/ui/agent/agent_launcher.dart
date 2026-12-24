import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_import.dart';
import '../../agent/agent_search.dart';
import '../../agent/workspace.dart';
import '../../chat/claude_chat.dart' show ChatModel;
import '../composer_chips.dart' show composerModes, confirmBypass, modeIcon;
import '../tui.dart';
import 'agent_composer.dart';
import 'agent_defaults.dart';

/// What the launcher returns.
sealed class LauncherChoice {
  const LauncherChoice();
}

/// A new agent in [projectId], [text] its first message. [model] and
/// [permission] are what applies to this one.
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
///
/// Picking "New agent", or typing what nothing matches, turns the panel into
/// the new agent's composer; Escape there goes back to the list.
///
/// [machine] names the window's host, [current] the agent on show, which is
/// not the row picked to begin with.
Future<LauncherChoice?> showAgentLauncher(
  BuildContext context, {
  required List<AgentProject> projects,
  AgentProject? project,
  required List<LauncherAgent> agents,
  required AgentSearch search,
  required Future<List<ImportSession>> Function() loadSessions,
  AgentDefaults? defaults,
  bool sessionsOnly = false,
  String machine = '',
  (String ws, String tab)? current,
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
    machine: machine,
    current: current,
  ),
);

class _Item {
  const _Item(
    this.id,
    this.icon,
    this.title,
    this.detail,
    this.action,
    this.choice,
  );
  final String id;
  final IconData icon;
  final String title;
  final String detail;
  final String action;

  /// Null: the row that opens the new agent's composer.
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
    this.machine = '',
    this.current,
  });

  final String machine;
  final (String ws, String tab)? current;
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

  /// The row picked with the arrows; null is the one to begin with.
  int? _index;
  List<ImportSession>? _sessions;
  late bool _sessionsOnly = widget.sessionsOnly;

  /// The panel is the new agent's composer rather than the list.
  bool _writing = false;

  /// What was written when Escape left the composer: nothing matching it does
  /// not open the composer again until it changes.
  String? _backFrom;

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
        if (!mounted) return;
        setState(() => _sessions = s);
        _maybeWrite();
      },
      onError: (_) {
        if (!mounted) return;
        setState(() => _sessions = const []);
        _maybeWrite();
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
    if (!mounted) return;
    setState(() {});
    _maybeWrite();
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
      if (q.isNotEmpty) {
        items.add(
          _Item(
            'new',
            Icons.add,
            'New agent · ${q.replaceAll(RegExp(r'\s+'), ' ')}',
            'in ${_projectName()}',
            'Write prompt',
            null,
          ),
        );
      }
      final seen = <String>{};
      void agent(LauncherAgent a, [String said = '']) {
        if (!seen.add('${a.ws}/${a.tab}')) return;
        items.add(
          _Item(
            'agent-${a.ws}-${a.tab}',
            Icons.auto_awesome_outlined,
            a.name,
            // What was said that matched, else where the agent is.
            said.isNotEmpty
                ? said
                : [a.where, if (a.status.isNotEmpty) a.status].join(' · '),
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
    return items;
  }

  String _projectName() =>
      widget.projects.firstWhere((p) => p.id == _projectId).name;

  /// The row Enter runs: the one moved to, else the first that is not the
  /// agent already on show.
  int _at(List<_Item> items) {
    if (items.isEmpty) return 0;
    if (_index case final i?) return i.clamp(0, items.length - 1);
    if (_typed.isNotEmpty) return 0;
    final shown = switch (widget.current) {
      (final ws, final tab) => 'agent-$ws-$tab',
      null => null,
    };
    final i = items.indexWhere((it) => it.id != shown);
    return i < 0 ? 0 : i;
  }

  void _move(int by) {
    final items = _items();
    if (items.isEmpty) return;
    setState(() => _index = (_at(items) + by).clamp(0, items.length - 1));
  }

  void _run([int? row]) {
    final items = _items();
    if (items.isEmpty) return;
    final c = items[row ?? _at(items)].choice;
    if (c == null) return _write();
    Navigator.pop(context, c);
  }

  /// Nothing to switch to or import for what is written, and the search has
  /// said so: it is a new agent's first message.
  void _maybeWrite() {
    final q = _typed;
    final s = widget.search.state;
    if (_writing || _sessionsOnly || q.isEmpty || q == _backFrom) return;
    if (_sessions == null || s.searching || s.query != q || s.error != null) {
      return;
    }
    if (_items().every((i) => i.id == 'new')) _write();
  }

  void _write() {
    setState(() => _writing = true);
    _refocus();
  }

  void _back() {
    setState(() {
      _writing = false;
      _backFrom = _typed;
      _index = null;
    });
    widget.search.query(_text.text);
    _refocus();
  }

  /// The field is another widget in the list and in the composer: it takes the
  /// focus again once it is there, the caret after what is written.
  void _refocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.requestFocus();
      _text.selection = TextSelection.collapsed(offset: _text.text.length);
    });
  }

  void _send() {
    if (_typed.isEmpty) return;
    Navigator.pop(
      context,
      LaunchNew(
        projectId: _projectId,
        text: _typed,
        model: _modelAlias,
        permission: _permissionFlag,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final body = _writing ? _composer(context, narrow) : _palette(context);
    // Back, and a tap outside, leave the composer before they close the panel.
    final guarded = PopScope(
      canPop: !_writing,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: body,
    );
    if (narrow) {
      return Dialog.fullscreen(
        backgroundColor: p.panel,
        child: SafeArea(child: guarded),
      );
    }
    return Dialog(
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.fromLTRB(16, 72, 16, 16),
      backgroundColor: p.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: p.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800, maxHeight: 560),
        child: guarded,
      ),
    );
  }

  Widget _palette(BuildContext context) {
    final items = _items();
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return CallbackShortcuts(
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
              decoration: InputDecoration(
                hintText: 'Start a new agent or find a session…',
                // The panel is its frame, whatever the theme draws round a
                // field.
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                isDense: true,
                prefixIcon: Icon(
                  _typed.isEmpty || _sessionsOnly ? Icons.search : Icons.add,
                  size: 20,
                ),
              ),
              onChanged: (v) {
                if (v.trim() != _backFrom) _backFrom = null;
                widget.search.query(v);
                setState(() => _index = null);
                _maybeWrite();
              },
            ),
          ),
          // On a phone the bar stays at the foot, over the keyboard.
          if (narrow)
            Expanded(child: _list(context, items))
          else
            Flexible(child: _list(context, items)),
          _bar(context, items),
        ],
      ),
    );
  }

  /// The new agent, before it exists: where it works, then the box.
  Widget _composer(BuildContext context, bool narrow) {
    final p = TermulThemeData.of(context).palette;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _back},
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: narrow ? MainAxisSize.max : MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const SizedBox(width: 6),
                Icon(Icons.add, size: 16, color: p.accent),
                const SizedBox(width: 8),
                const Expanded(child: TuiText('New agent', bold: true)),
                InkWell(
                  key: const ValueKey('launcher-back'),
                  onTap: _back,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: TuiText(
                      narrow ? '‹ Back' : 'Esc back',
                      size: 12,
                      tone: narrow ? TuiTextTone.accent : TuiTextTone.dim,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Flexible(
              child: SingleChildScrollView(
                child: AgentComposer(
                  places: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _projectChip(),
                      _Chip<String>(
                        keyName: 'machine',
                        icon: Icons.dns_outlined,
                        label: widget.machine,
                        tip: 'This window works on one machine',
                      ),
                    ],
                  ),
                  attachments: const SizedBox.shrink(),
                  focus: _focus,
                  field: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _onWriteKey,
                    child: TuiInput(
                      key: const ValueKey('launcher-field'),
                      framed: false,
                      prompt: '',
                      hint: 'Message the new agent…',
                      controller: _text,
                      focusNode: _focus,
                      autofocus: true,
                      minLines: 2,
                      maxLines: 8,
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  lead: [
                    const IconButton(
                      key: ValueKey('launcher-attach'),
                      tooltip: 'Attach files once the agent has started',
                      visualDensity: VisualDensity.compact,
                      iconSize: 18,
                      onPressed: null,
                      icon: Icon(Icons.add),
                    ),
                    const SizedBox(width: 4),
                  ],
                  mode: _modeChip(),
                  model: _modelChip(),
                  end: [
                    const SizedBox(width: 8),
                    ListenableBuilder(
                      listenable: _text,
                      builder: (context, _) => TuiButton(
                        key: const ValueKey('launcher-send'),
                        label: 'Send',
                        logName: 'Launcher send',
                        icon: Icons.arrow_upward,
                        variant: _typed.isEmpty
                            ? TuiButtonVariant.ghost
                            : TuiButtonVariant.primary,
                        onPressed: _typed.isEmpty ? null : _send,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Enter sends and Shift+Enter is a new line, as in a running agent's box.
  KeyEventResult _onWriteKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent ||
        (key != LogicalKeyboardKey.enter &&
            key != LogicalKeyboardKey.numpadEnter)) {
      return KeyEventResult.ignored;
    }
    // A word being composed (an IME) is finished by Enter, not sent.
    final composing = _text.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      final at = _text.selection.isValid
          ? _text.selection
          : TextSelection.collapsed(offset: _text.text.length);
      _text.value = TextEditingValue(
        text: _text.text.replaceRange(at.start, at.end, '\n'),
        selection: TextSelection.collapsed(offset: at.start + 1),
      );
    } else if (event is KeyDownEvent) {
      _send();
    }
    return KeyEventResult.handled;
  }

  Widget _projectChip() => _Chip<String>(
    keyName: 'project',
    icon: Icons.folder_outlined,
    label: _projectName(),
    overridden: _project != null,
    options: widget.projects.length > 1
        ? [for (final p in widget.projects) (p.id, p.name)]
        : const [],
    onPicked: (v) {
      setState(() => _project = v);
      _focus.requestFocus();
    },
  );

  Widget _modelChip() {
    final label = ChatModel.choices
        .firstWhere(
          (m) => m.alias == _modelAlias,
          orElse: () => ChatModel.choices.first,
        )
        .label;
    return _Chip<String>(
      keyName: 'model',
      icon: Icons.auto_awesome_outlined,
      // The icon says what it is where there is no room for the word.
      label: MediaQuery.sizeOf(context).width < 600 ? label : '$label model',
      overridden: _model != null,
      options: [for (final m in ChatModel.choices) (m.alias, m.label)],
      onPicked: (v) {
        setState(() => _model = v);
        _focus.requestFocus();
      },
    );
  }

  Widget _modeChip() {
    final mode = composerModes.firstWhere(
      (m) => m.flag == _permissionFlag,
      orElse: () => composerModes.first,
    );
    return _Chip<String>(
      keyName: 'permission',
      icon: modeIcon(mode),
      label: mode.label,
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
    );
  }

  /// Under the list: import, the sessions filter and Go. What a new agent
  /// gets is chosen in its composer.
  Widget _bar(BuildContext context, List<_Item> items) {
    final importable =
        _sessionsOnly || items.any((i) => i.choice is LaunchImport);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (importable)
                  _Chip<String>(
                    keyName: 'import',
                    key: const ValueKey('launcher-import-several'),
                    label: MediaQuery.sizeOf(context).width < 600
                        ? 'Import'
                        : 'Import several…',
                    onTap: () =>
                        Navigator.pop(context, const LaunchImportSeveral()),
                  ),
                _Chip<String>(
                  keyName: 'sessions',
                  key: const ValueKey('launcher-filter-sessions'),
                  icon: Icons.history,
                  label: 'Sessions',
                  overridden: _sessionsOnly,
                  onTap: () => setState(() {
                    _sessionsOnly = !_sessionsOnly;
                    _index = null;
                  }),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TuiButton(
            key: const ValueKey('launcher-go'),
            label: 'Go',
            logName: 'Launcher go',
            onPressed: items.isEmpty ? null : () => _run(),
          ),
        ],
      ),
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
    final at = _at(items);
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      children: [
        for (final (i, it) in items.indexed)
          _LauncherRow(
            key: ValueKey('launcher-row-$i'),
            selected: i == at,
            item: it,
            onTap: () => _run(i),
            twoLines: MediaQuery.sizeOf(context).width < 600,
          ),
      ],
    );
  }
}

/// A chip of the palette: a choice with [options], a button with [onTap], or
/// only a label.
class _Chip<T> extends StatelessWidget {
  const _Chip({
    super.key,
    required this.keyName,
    required this.label,
    this.icon,
    this.tip,
    this.overridden = false,
    this.options = const [],
    this.onPicked,
    this.onTap,
  });
  final String keyName;
  final String label;
  final IconData? icon;
  final String? tip;

  /// Set for this agent, or on: drawn in the accent.
  final bool overridden;
  final List<(T, String)> options;
  final void Function(T)? onPicked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final color = overridden ? p.accent : p.text;
    Widget chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: overridden ? p.accent : p.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: color),
            ),
          ),
          if (options.isNotEmpty) ...[
            const SizedBox(width: 4),
            Icon(Icons.expand_more, size: 14, color: p.muted),
          ],
        ],
      ),
    );
    if (tip != null) chip = TuiTooltip(message: tip!, child: chip);
    if (onTap != null) {
      return Semantics(
        button: true,
        toggled: keyName == 'sessions' ? overridden : null,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: chip,
        ),
      );
    }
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
    this.twoLines = false,
  });
  final bool selected;
  final _Item item;
  final VoidCallback onTap;

  /// A phone: what the row does and where it is go under its title.
  final bool twoLines;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final radius = BorderRadius.circular(10);
    Widget line(
      String text, {
      Color? color,
      double size = 13,
      bool bold = false,
    }) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: color ?? p.text,
        fontSize: size,
        fontWeight: bold ? FontWeight.w600 : null,
      ),
    );
    return InkWell(
      key: ValueKey('launcher-${item.id}'),
      onTap: onTap,
      borderRadius: radius,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? p.selection : null,
          borderRadius: radius,
        ),
        child: Row(
          children: [
            Icon(item.icon, size: 16, color: selected ? p.accent : p.muted),
            const SizedBox(width: 10),
            if (twoLines)
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    line(item.title, bold: true),
                    line(
                      '${item.action} · ${item.detail}',
                      color: p.muted,
                      size: 11,
                    ),
                  ],
                ),
              )
            else ...[
              Expanded(
                flex: 3,
                child: Row(
                  children: [
                    Flexible(flex: 2, child: line(item.title, bold: true)),
                    line(' — ', color: p.muted),
                    Flexible(child: line(item.action, color: p.muted)),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: line(item.detail, color: p.muted, size: 11),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
