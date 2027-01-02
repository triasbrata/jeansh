import 'package:flutter/material.dart';

import '../../agent/agent_import.dart';
import '../../agent/agent_search.dart' show agentAgo;
import '../../agent/agent_workspaces.dart';
import '../../agent/workspace.dart' show AgentBackend;
import '../tui.dart';
import 'agent_composer.dart' show agentBackendIcon;

/// "Import Claude sessions" (issue #538): pick sessions the host's Claude Code
/// knows, pick the workspace they go into, and a project is made for each
/// folder. A dialog on a wide window, a full screen on a phone. The work is
/// [AgentWorkspaces.importSessions]; this is its three steps and the summary.
Future<void> showImportSessions(
  BuildContext context, {
  required AgentWorkspaces ws,
}) => showDialog<void>(
  context: context,
  builder: (ctx) => ImportSessionsDialog(ws: ws),
);

enum _Step { pick, target, running, done }

class ImportSessionsDialog extends StatefulWidget {
  const ImportSessionsDialog({super.key, required this.ws});
  final AgentWorkspaces ws;

  @override
  State<ImportSessionsDialog> createState() => _ImportSessionsDialogState();
}

class _ImportSessionsDialogState extends State<ImportSessionsDialog> {
  final _filter = TextEditingController();
  final _filterFocus = FocusNode();
  final _newName = TextEditingController();
  List<ImportGroup>? _groups;
  String? _error;
  final _picked = <String>{};
  _Step _step = _Step.pick;

  /// The workspace id picked; [_newWs] for a new one.
  String _target = _newWs;
  static const _newWs = '';
  ImportOutcome? _outcome;

  @override
  void initState() {
    super.initState();
    _target = widget.ws.selectedId ?? _newWs;
    _load();
  }

  @override
  void dispose() {
    _filter.dispose();
    _filterFocus.dispose();
    _newName.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final groups = await widget.ws.cli.importList();
      if (mounted) setState(() => _groups = groups);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  bool _matches(ImportSession s, String q) =>
      q.isEmpty ||
      s.title.toLowerCase().contains(q) ||
      s.cwd.toLowerCase().contains(q) ||
      s.backend.toLowerCase().contains(q) ||
      s.backendLabel.toLowerCase().contains(q);

  bool get _hasMultiBackend =>
      _all.any((s) => s.backend != AgentBackend.defaultId);

  List<ImportSession> get _all => [
    for (final g in _groups ?? const <ImportGroup>[]) ...g.sessions,
  ];

  List<ImportSession> get _chosen => [
    for (final s in _all)
      if (_picked.contains(s.sessionId)) s,
  ];

  Future<void> _run() async {
    final newWorkspace = _target == _newWs;
    if (newWorkspace && _newName.text.trim().isEmpty) return;
    setState(() => _step = _Step.running);
    final outcome = await widget.ws.importSessions(
      _chosen,
      wsId: newWorkspace ? null : _target,
      newName: newWorkspace ? _newName.text.trim() : null,
    );
    if (mounted) {
      setState(() {
        _outcome = outcome;
        _step = _Step.done;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return TuiDialog(
      fullscreen: narrow,
      maxWidth: 640,
      title: switch (_step) {
        _Step.pick =>
          _hasMultiBackend
              ? 'Import agent sessions · 1 of 2 · Pick sessions'
              : 'Import Claude sessions · 1 of 2 · Pick sessions',
        _Step.target =>
          _hasMultiBackend
              ? 'Import agent sessions · 2 of 2 · Into'
              : 'Import Claude sessions · 2 of 2 · Into',
        _Step.running => 'Importing…',
        _Step.done => 'Import',
      },
      actions: _actions(context),
      // One height for every step, so the card does not jump between them or
      // as the list is filtered.
      bodyHeight: 420,
      child: switch (_step) {
        _Step.pick => _pick(context),
        _Step.target => _targetStep(context),
        _Step.running => const Center(
          child: TuiText('Resuming the sessions…', tone: TuiTextTone.muted),
        ),
        _Step.done => _summary(context),
      },
    );
  }

  List<Widget> _actions(BuildContext context) {
    switch (_step) {
      case _Step.pick:
        return [
          TuiButton(
            key: const ValueKey('import-cancel'),
            label: 'Cancel',
            variant: TuiButtonVariant.secondary,
            onPressed: () => Navigator.pop(context),
          ),
          TuiButton(
            key: const ValueKey('import-next'),
            label: _picked.isEmpty ? 'Next' : 'Next (${_picked.length} picked)',
            logName: 'Agent import next',
            onPressed: _picked.isEmpty
                ? null
                : () => setState(() => _step = _Step.target),
          ),
        ];
      case _Step.target:
        final ok = _target != _newWs || _newName.text.trim().isNotEmpty;
        return [
          TuiButton(
            key: const ValueKey('import-back'),
            label: 'Back',
            variant: TuiButtonVariant.secondary,
            onPressed: () => setState(() => _step = _Step.pick),
          ),
          TuiButton(
            key: const ValueKey('import-run'),
            label: 'Import ${_picked.length}',
            logName: 'Agent import run',
            onPressed: ok ? _run : null,
          ),
        ];
      case _Step.running:
        return const [];
      case _Step.done:
        return [
          TuiButton(
            key: const ValueKey('import-done'),
            label: 'Done',
            logName: 'Agent import done',
            onPressed: () => Navigator.pop(context),
          ),
        ];
    }
  }

  Widget _pick(BuildContext context) {
    if (_error != null) {
      return Align(
        alignment: Alignment.topLeft,
        child: TuiText(_error!, tone: TuiTextTone.red),
      );
    }
    final groups = _groups;
    if (groups == null) {
      return const Center(
        child: TuiText('Looking for sessions…', tone: TuiTextTone.muted),
      );
    }
    if (groups.isEmpty) {
      return const Align(
        alignment: Alignment.topLeft,
        child: TuiText(
          'This host has no sessions to import.',
          tone: TuiTextTone.muted,
        ),
      );
    }
    final q = _filter.text.trim().toLowerCase();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TuiSearchBox(
          fieldKey: const ValueKey('import-filter'),
          controller: _filter,
          focusNode: _filterFocus,
          touch: TermulCards.phone(context),
          hint: 'Filter by name or folder',
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: ListView(
            children: [
              for (final g in groups)
                if (g.sessions.any((s) => _matches(s, q))) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 4),
                    child: TuiText(
                      g.cwd,
                      tone: TuiTextTone.muted,
                      size: 11,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  for (final s in g.sessions.where((s) => _matches(s, q)))
                    _row(s),
                ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _row(ImportSession s) {
    final into = importedInto(s.sessionId, widget.ws.workspaces);
    final started = s.started;
    final line = [
      s.stateLabel,
      if (started != null) agentAgo(started),
    ].join(' · ');
    final more = into != null
        ? 'Already in $into'
        : s.busy
        ? 'Working now: it keeps running; opening it later resumes it once '
              'it is idle.'
        : s.live
        ? 'Running: it keeps running.'
        : null;
    void toggle() => setState(() {
      _picked.contains(s.sessionId)
          ? _picked.remove(s.sessionId)
          : _picked.add(s.sessionId);
    });
    return TuiCheckboxRow(
      key: ValueKey('import-session-${s.sessionId}'),
      value: into != null || _picked.contains(s.sessionId),
      onChanged: into != null ? null : (_) => toggle(),
      label: [s.title, s.backendLabel, line, ?more].join(', '),
      touch: TermulCards.phone(context),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TuiRowWords(
              title: s.title,
              titleLines: 2,
              note: line,
              more: more,
              muted: into != null,
            ),
          ),
          const SizedBox(width: 8),
          TuiBadge(
            key: ValueKey('import-backend-${s.sessionId}'),
            label: s.backendLabel,
            icon: agentBackendIcon(s.backend),
            tone: s.backend == AgentBackend.agy
                ? TuiTextTone.accent
                : TuiTextTone.muted,
          ),
        ],
      ),
    );
  }

  Widget _targetStep(BuildContext context) {
    final touch = TermulCards.phone(context);
    return ListView(
      children: [
        TuiText(
          'A project is made for each folder of the ${_picked.length} '
          'session${_picked.length == 1 ? '' : 's'}; a project with the same '
          'folder is reused.',
          tone: TuiTextTone.muted,
          size: 12,
        ),
        const SizedBox(height: 10),
        for (final w in widget.ws.workspaces)
          TuiRadioRow(
            key: ValueKey('import-target-${w.id}'),
            selected: _target == w.id,
            onSelected: () => setState(() => _target = w.id),
            label: w.name,
            touch: touch,
          ),
        TuiRadioRow(
          key: const ValueKey('import-target-new'),
          selected: _target == _newWs,
          onSelected: () => setState(() => _target = _newWs),
          label: 'New workspace…',
          touch: touch,
        ),
        if (_target == _newWs)
          Padding(
            padding: const EdgeInsets.only(left: 24, top: 6),
            child: TuiField(
              key: const ValueKey('import-new-name'),
              label: 'Workspace name',
              controller: _newName,
              autofocus: true,
              onChanged: (_) => setState(() {}),
            ),
          ),
      ],
    );
  }

  Widget _summary(BuildContext context) {
    final o = _outcome!;
    return ListView(
      key: const ValueKey('import-summary'),
      children: [
        if (o.error != null)
          TuiText(o.error!, tone: TuiTextTone.red)
        else ...[
          TuiText(
            o.imported == 0 ? 'Nothing was imported.' : o.summary,
            tone: o.imported == 0 ? TuiTextTone.red : TuiTextTone.green,
          ),
          if (o.workspaceName.isNotEmpty && o.imported > 0)
            TuiText(
              'In "${o.workspaceName}".',
              tone: TuiTextTone.muted,
              size: 12,
            ),
          if (o.keptRunning > 0)
            TuiText(
              '${o.keptRunning} still running elsewhere: not stopped.',
              tone: TuiTextTone.muted,
              size: 12,
            ),
          if (o.failures.isNotEmpty) ...[
            const SizedBox(height: 12),
            TuiText(
              '${o.failures.length} did not come in:',
              tone: TuiTextTone.red,
            ),
            for (final f in o.failures)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: TuiText('${f.title}: ${f.reason}'),
              ),
          ],
        ],
      ],
    );
  }
}
