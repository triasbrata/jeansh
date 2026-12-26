import 'package:flutter/material.dart';

import '../../agent/agent_import.dart';
import '../../agent/agent_search.dart' show agentAgo;
import '../../agent/agent_workspaces.dart';
import '../tui.dart';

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
      s.cwd.toLowerCase().contains(q);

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
    final p = TermulThemeData.of(context).palette;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: TuiText(
            switch (_step) {
              _Step.pick => 'IMPORT CLAUDE SESSIONS · 1 OF 2 · PICK SESSIONS',
              _Step.target => 'IMPORT CLAUDE SESSIONS · 2 OF 2 · INTO',
              _Step.running => 'IMPORTING…',
              _Step.done => 'IMPORT',
            },
            tone: TuiTextTone.accent,
            size: 12,
          ),
        ),
        Divider(height: 1, color: p.border),
        Expanded(
          child: switch (_step) {
            _Step.pick => _pick(context),
            _Step.target => _targetStep(context),
            _Step.running => const Center(
              child: TuiText('Resuming the sessions…', tone: TuiTextTone.muted),
            ),
            _Step.done => _summary(context),
          },
        ),
        Divider(height: 1, color: p.border),
        Padding(padding: const EdgeInsets.all(12), child: _actions(context)),
      ],
    );
    if (narrow) return Dialog.fullscreen(backgroundColor: p.panel, child: body);
    return Dialog(
      backgroundColor: p.panel,
      shape: RoundedRectangleBorder(side: BorderSide(color: p.border)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 600),
        child: body,
      ),
    );
  }

  Widget _actions(BuildContext context) {
    switch (_step) {
      case _Step.pick:
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TuiButton(
              key: const ValueKey('import-cancel'),
              label: 'Cancel',
              variant: TuiButtonVariant.secondary,
              onPressed: () => Navigator.pop(context),
            ),
            const SizedBox(width: 8),
            TuiButton(
              key: const ValueKey('import-next'),
              label: _picked.isEmpty
                  ? 'Next'
                  : 'Next (${_picked.length} picked)',
              logName: 'Agent import next',
              onPressed: _picked.isEmpty
                  ? null
                  : () => setState(() => _step = _Step.target),
            ),
          ],
        );
      case _Step.target:
        final ok = _target != _newWs || _newName.text.trim().isNotEmpty;
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TuiButton(
              key: const ValueKey('import-back'),
              label: 'Back',
              variant: TuiButtonVariant.secondary,
              onPressed: () => setState(() => _step = _Step.pick),
            ),
            const SizedBox(width: 8),
            TuiButton(
              key: const ValueKey('import-run'),
              label: 'Import ${_picked.length}',
              logName: 'Agent import run',
              onPressed: ok ? _run : null,
            ),
          ],
        );
      case _Step.running:
        return const SizedBox(height: 32);
      case _Step.done:
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TuiButton(
              key: const ValueKey('import-done'),
              label: 'Done',
              logName: 'Agent import done',
              onPressed: () => Navigator.pop(context),
            ),
          ],
        );
    }
  }

  Widget _pick(BuildContext context) {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: TuiText(_error!, tone: TuiTextTone.red),
      );
    }
    final groups = _groups;
    if (groups == null) {
      return const Center(
        child: TuiText('Looking for Claude sessions…', tone: TuiTextTone.muted),
      );
    }
    if (groups.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: TuiText(
          'Claude Code has no sessions on this host.',
          tone: TuiTextTone.muted,
        ),
      );
    }
    final q = _filter.text.trim().toLowerCase();
    final p = TermulThemeData.of(context).palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: TextField(
            key: const ValueKey('import-filter'),
            controller: _filter,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'Filter by name or folder',
              isDense: true,
              prefixIcon: Icon(Icons.search, size: 18),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            children: [
              for (final g in groups)
                if (g.sessions.any((s) => _matches(s, q))) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                    child: TuiText(
                      g.cwd,
                      tone: TuiTextTone.muted,
                      size: 11,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  for (final s in g.sessions.where((s) => _matches(s, q)))
                    _row(s, p),
                ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _row(ImportSession s, dynamic p) {
    final into = importedInto(s.sessionId, widget.ws.workspaces);
    final started = s.started;
    final line = [
      s.stateLabel,
      if (started != null) agentAgo(started),
    ].join(' · ');
    void toggle() => setState(() {
      _picked.contains(s.sessionId)
          ? _picked.remove(s.sessionId)
          : _picked.add(s.sessionId);
    });
    return Opacity(
      opacity: into == null ? 1 : 0.5,
      child: InkWell(
        key: ValueKey('import-session-${s.sessionId}'),
        onTap: into != null ? null : toggle,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeFocus(
                child: IgnorePointer(
                  child: TuiCheckbox(
                    value: into != null || _picked.contains(s.sessionId),
                    onChanged: (_) {},
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    TuiText(line, tone: TuiTextTone.muted, size: 11),
                    if (into != null)
                      TuiText(
                        'Already in $into',
                        tone: TuiTextTone.muted,
                        size: 11,
                      )
                    else if (s.busy)
                      const TuiText(
                        'Working now: it keeps running; opening it later '
                        'resumes it once it is idle.',
                        tone: TuiTextTone.muted,
                        size: 11,
                      )
                    else if (s.live)
                      const TuiText(
                        'Running: it keeps running.',
                        tone: TuiTextTone.muted,
                        size: 11,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _targetStep(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TuiText(
          'A project is made for each folder of the ${_picked.length} '
          'session${_picked.length == 1 ? '' : 's'}; a project with the same '
          'folder is reused.',
          tone: TuiTextTone.muted,
          size: 12,
        ),
        const SizedBox(height: 10),
        RadioGroup<String>(
          groupValue: _target,
          onChanged: (v) => setState(() => _target = v ?? _newWs),
          child: Column(
            children: [
              for (final w in widget.ws.workspaces)
                RadioListTile<String>(
                  key: ValueKey('import-target-${w.id}'),
                  dense: true,
                  value: w.id,
                  title: Text(w.name),
                ),
              const RadioListTile<String>(
                key: ValueKey('import-target-new'),
                dense: true,
                value: _newWs,
                title: Text('New workspace…'),
              ),
            ],
          ),
        ),
        if (_target == _newWs)
          Padding(
            padding: const EdgeInsets.only(left: 16, top: 6),
            child: TextField(
              key: const ValueKey('import-new-name'),
              controller: _newName,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'Workspace name',
                isDense: true,
              ),
            ),
          ),
      ],
    );
  }

  Widget _summary(BuildContext context) {
    final o = _outcome!;
    return ListView(
      key: const ValueKey('import-summary'),
      padding: const EdgeInsets.all(16),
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
                child: Text('${f.title}: ${f.reason}'),
              ),
          ],
        ],
      ],
    );
  }
}
