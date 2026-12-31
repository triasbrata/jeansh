import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_install.dart';
import '../../agent/workspace.dart' show folderName;
import '../../app_name.dart';
import '../../files/file_browser.dart';
import '../../models/host_profile.dart';
import '../../platform.dart' show isDesktop;
import '../../session/local_transport.dart' show localAgentHost, localHostId;
import '../../telemetry/app_log.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_dialog.dart';
import '../termul/tui_field.dart';
import '../termul/tui_progress.dart';
import '../termul/tui_sheet.dart';
import 'home_store.dart';
import 'shell.dart' show V2Shell;

/// What the setup card opens on.
enum SetupPhase {
  /// "Set up X for Agent mode", or "X has no workspace yet".
  entry,
  connecting,

  /// Step 1's question, before anything is installed.
  ask,
  installing,
  failed,
  name,
  project,
  creating,
}

/// The card that makes a host ready for Agent mode and gives it its first
/// workspace and project (S13): a dialog on a desktop, a bottom sheet on a
/// phone. Nothing is installed or made before its last button, and Cancel at
/// any step changes nothing.
///
/// With [onlyIfNone], a host that already has a workspace is left alone, and
/// one known to have the agent is connected to without a question first.
Future<void> showWorkspaceSetup(
  BuildContext context,
  HomeStore store,
  HostProfile host, {
  bool onlyIfNone = false,
  @visibleForTesting bool? sheet,
}) async {
  await store.load();
  if (!context.mounted) return;
  var start = SetupPhase.entry;
  if (store.isLive(host.id)) {
    if (onlyIfNone && store.hasWorkspaces(host.id)) return;
    start = SetupPhase.name;
  } else if (onlyIfNone &&
      agentConsent.installedVersion(host.id) != null &&
      !store.knownEmpty(host.id)) {
    // Known to have the agent, and maybe a workspace: only connecting.
    if (!await store.connectHost(context, host) || !context.mounted) return;
    if (store.hasWorkspaces(host.id)) return;
    start = SetupPhase.name;
  }
  final asSheet =
      sheet ?? MediaQuery.sizeOf(context).width < V2Shell.narrowBelow;
  Widget card(BuildContext _) => SetupCard(
    store: store,
    host: host,
    start: start,
    onlyIfNone: onlyIfNone,
    sheet: asSheet,
  );
  if (asSheet) {
    await showTuiSheet<void>(context, builder: card);
  } else {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => TuiDialogFrame(maxWidth: 520, child: card(ctx)),
    );
  }
}

class SetupCard extends StatefulWidget {
  const SetupCard({
    super.key,
    required this.store,
    required this.host,
    required this.start,
    required this.onlyIfNone,
    required this.sheet,
  });

  final HomeStore store;
  final HostProfile host;
  final SetupPhase start;
  final bool onlyIfNone;
  final bool sheet;

  @override
  State<SetupCard> createState() => _SetupCardState();
}

class _SetupCardState extends State<SetupCard> implements AgentInstallUi {
  late HostProfile _host = widget.host;
  late SetupPhase _phase = widget.start;
  AgentCancel _cancel = AgentCancel();
  Completer<bool>? _answer;
  bool _cancelling = false;
  bool _gone = false;

  // What the question and the install show.
  int? _size;
  bool _local = false;
  String? _windowsDir;
  AgentStep? _step;
  int? _done;
  int? _total;

  /// Whether the install question was said yes to in this attempt.
  bool _installTried = false;
  bool _installedNow = false;

  String? _failure;
  bool _details = false;
  List<String> _log = const [];

  final _name = TextEditingController();
  final _path = TextEditingController();
  final _project = TextEditingController();
  bool _projectTouched = false;
  bool _nameFilled = false;

  // The folder list of step 3.
  List<RemoteEntry> _folders = const [];
  bool _listing = false;
  String? _listError;
  String? _listed;

  @override
  void initState() {
    super.initState();
    if (_phase == SetupPhase.name) _fillName();
  }

  @override
  void dispose() {
    _gone = true;
    _cancel.cancel();
    final pending = _answer;
    if (pending != null && !pending.isCompleted) pending.complete(false);
    _name.dispose();
    _path.dispose();
    _project.dispose();
    super.dispose();
  }

  // ---- AgentInstallUi -------------------------------------------------------

  @override
  AgentCancel get cancel => _cancel;

  @override
  Future<bool> ask({
    required String hostName,
    required AgentTarget target,
    required int? size,
    bool local = false,
    String? windowsDir,
  }) {
    if (_gone) return Future.value(false);
    final answer = _answer = Completer<bool>();
    setState(() {
      _phase = SetupPhase.ask;
      _size = size;
      _local = local;
      _windowsDir = windowsDir;
    });
    return answer.future;
  }

  @override
  void step(AgentStep step, {int? done, int? total}) {
    if (_gone) return;
    setState(() {
      if (_phase != SetupPhase.installing) _phase = SetupPhase.installing;
      _installTried = true;
      _step = step;
      _done = done;
      _total = total;
      if (step == AgentStep.start) _installedNow = true;
    });
  }

  @override
  void failed(String message) => _failure = message;

  // ---- going ----------------------------------------------------------------

  bool get _recorded => agentConsent.installedVersion(_host.id) != null;

  Future<void> _start() async {
    setState(() {
      _phase = SetupPhase.connecting;
      _failure = null;
      _cancel = AgentCancel();
      _cancelling = false;
      _installTried = false;
      _installedNow = false;
      _step = null;
      _done = null;
      _total = null;
    });
    final ok = await widget.store.connectHost(context, _host, ui: this);
    if (_gone || !mounted) return;
    if (ok && _cancelling) {
      // Stopped too late to stop: what was installed stays, nothing more.
      Navigator.of(context).pop();
      return;
    }
    if (ok) {
      if (widget.onlyIfNone && widget.store.hasWorkspaces(_host.id)) {
        Navigator.of(context).pop();
        return;
      }
      if (_installedNow) {
        await widget.store.installWakeHooks(context, _host);
        if (_gone || !mounted) return;
      }
      setState(() => _phase = SetupPhase.name);
      _fillName();
    } else if (_failure != null) {
      _log = [
        for (final line in appLog.current.split('\n'))
          if (line.contains('agent install:'))
            line.substring(line.indexOf('agent install:')),
      ].reversed.take(6).toList().reversed.toList();
      setState(() => _phase = SetupPhase.failed);
    } else {
      Navigator.of(context).pop();
    }
  }

  void _fillName() {
    if (_nameFilled) return;
    _nameFilled = true;
    _name.text = _host.displayName;
  }

  void _close() {
    if (_phase == SetupPhase.ask) {
      // The question's no ends the install and the connection.
      _answer?.complete(false);
      return;
    }
    if (_phase == SetupPhase.installing) {
      setState(() => _cancelling = true);
      _cancel.cancel();
      return;
    }
    Navigator.of(context).pop();
  }

  /// The plain terminal instead: the card goes, the install question is
  /// answered no, and nothing is installed or made.
  void _toTerminal() {
    final open = widget.store.openTerminal!;
    final host = _host;
    // Set first: what is still coming for this card is dropped, or it would
    // close whatever the terminal opens over it.
    _gone = true;
    final pending = _answer;
    if (pending != null && !pending.isCompleted) pending.complete(false);
    Navigator.of(context).pop();
    open(host);
  }

  Future<void> _create() async {
    final path = _path.text.trim();
    if (path.isEmpty) return;
    final name = _name.text.trim();
    final project = _project.text.trim().isEmpty
        ? folderName(path)
        : _project.text.trim();
    setState(() => _phase = SetupPhase.creating);
    final ws = await widget.store.createFirst(
      context,
      _host,
      name: name,
      path: path,
      projectName: project,
    );
    if (_gone || !mounted) return;
    if (ws == null) {
      setState(() => _phase = SetupPhase.project);
      return;
    }
    Navigator.of(context).pop();
  }

  // ---- the folder list ------------------------------------------------------

  FileBrowser? get _browser => widget.store.browserOf(_host.id);

  Future<void> _toProject() async {
    setState(() => _phase = SetupPhase.project);
    if (_path.text.isNotEmpty) return;
    final browser = _browser;
    if (browser == null) {
      _path.text = '~';
      return;
    }
    try {
      final home = await browser.resolveHome();
      if (_gone) return;
      _path.text = home;
      await _list(home);
    } catch (_) {
      if (!_gone) {
        setState(
          () => _listError = 'The host\'s home folder could not be read.',
        );
      }
    }
  }

  Future<void> _list(String path) async {
    final browser = _browser;
    if (browser == null) return;
    setState(() {
      _listing = true;
      _listError = null;
    });
    try {
      final entries = await browser.list(path);
      if (_gone) return;
      setState(() {
        _folders = [
          for (final e in entries)
            if (!e.name.startsWith('.') &&
                (e.kind == RemoteEntryKind.directory ||
                    (e.kind == RemoteEntryKind.symlink &&
                        e.targetIsDirectory == true)))
              e,
        ];
        _listed = path;
        _listing = false;
      });
      _suggestName(path);
    } catch (e) {
      if (_gone) return;
      setState(() {
        _listing = false;
        _folders = const [];
        _listError = e is FileBrowserException
            ? e.message
            : 'That folder could not be listed.';
      });
    }
  }

  void _suggestName(String path) {
    if (_projectTouched) return;
    _project.text = folderName(path);
  }

  void _into(String path) {
    _path.text = path;
    unawaited(_list(path));
  }

  void _up() {
    final at = _listed ?? _path.text;
    if (at.isEmpty || at == '/') return;
    final cut = at.lastIndexOf('/');
    _into(cut <= 0 ? '/' : at.substring(0, cut));
  }

  // ---- drawing --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final (title, body, actions) = switch (_phase) {
      SetupPhase.entry => _entry(p, text),
      SetupPhase.connecting => _connecting(p, text),
      SetupPhase.ask => _ask(p, text),
      SetupPhase.installing => _installing(p, text),
      SetupPhase.failed => _failed(p, text),
      SetupPhase.name => _namePhase(p, text),
      SetupPhase.project || SetupPhase.creating => _projectPhase(p, text),
    };
    final stepper = _stepper(p, text);
    final card = Padding(
      // A dialog's card pads it; a sheet's does not.
      padding: widget.sheet
          ? const EdgeInsets.fromLTRB(16, 8, 16, 16)
          : EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              style: text.titleMedium!.copyWith(
                fontWeight: FontWeight.w700,
                color: p.text,
              ),
            ),
          ),
          if (stepper != null) ...[const SizedBox(height: 10), stepper],
          const SizedBox(height: 12),
          if (widget.sheet)
            body
          else
            Flexible(child: TuiDialogScroll(child: body)),
          const SizedBox(height: 16),
          _buttons(actions),
        ],
      ),
    );
    // A sheet scrolls as a whole, so with the keyboard up the buttons can
    // still be reached.
    return widget.sheet
        ? Flexible(child: SingleChildScrollView(child: card))
        : card;
  }

  Widget _buttons(List<TuiButton> actions) {
    if (actions.isEmpty) return const SizedBox.shrink();
    final terminal = _terminalButton;
    if (!widget.sheet) {
      // Cancel, the terminal, the main button; a narrow card wraps them.
      return Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: 8,
        children: [actions.first, ?terminal, ...actions.skip(1)],
      );
    }
    // A phone: the main button full width, Cancel under it. The terminal
    // shares Cancel's row, so the sheet grows no taller and a swipe down on it
    // still closes it.
    final ordered = <Widget>[...actions.reversed];
    if (terminal != null) {
      ordered.last = Row(
        children: [
          Expanded(child: ordered.last),
          const SizedBox(width: 8),
          Expanded(child: terminal),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, a) in ordered.indexed) ...[
          if (i > 0) const SizedBox(height: 8),
          a,
        ],
      ],
    );
  }

  TuiButton _cancelButton({String label = 'Cancel'}) => TuiButton(
    label: label,
    variant: TuiButtonVariant.secondary,
    logName: 'Setup cancel',
    centered: widget.sheet,
    onPressed: _cancelling ? null : _close,
  );

  /// The way to a shell from the screens that stand before Agent mode.
  TuiButton? get _terminalButton =>
      widget.store.openTerminal == null ||
          !const {
            SetupPhase.entry,
            SetupPhase.ask,
            SetupPhase.failed,
          }.contains(_phase)
      ? null
      : TuiButton(
          label: 'Open terminal',
          variant: TuiButtonVariant.secondary,
          logName: 'Setup terminal',
          centered: widget.sheet,
          onPressed: _toTerminal,
        );

  TuiButton _primary(String label, VoidCallback? onPressed, String log) =>
      TuiButton(
        label: label,
        logName: log,
        centered: widget.sheet,
        onPressed: onPressed,
      );

  Widget? _stepper(TermulPalette p, TextTheme text) {
    final (one, two, three) = switch (_phase) {
      SetupPhase.entry || SetupPhase.connecting => (null, null, null),
      SetupPhase.ask ||
      SetupPhase.installing => (_Mark.current, _Mark.later, _Mark.later),
      SetupPhase.failed => (
        _installTried ? _Mark.failed : _Mark.current,
        _Mark.later,
        _Mark.later,
      ),
      SetupPhase.name => (_Mark.done, _Mark.current, _Mark.later),
      SetupPhase.project ||
      SetupPhase.creating => (_Mark.done, _Mark.done, _Mark.current),
    };
    if (one == null) return null;
    return Row(
      children: [
        Expanded(child: _StepMark(1, 'Install', one)),
        Expanded(child: _StepMark(2, 'Workspace', two!)),
        Expanded(child: _StepMark(3, 'Project', three!)),
      ],
    );
  }

  String get _where => _local ? 'this computer' : _host.displayName;

  (String, Widget, List<TuiButton>) _entry(TermulPalette p, TextTheme text) {
    final name = _host.id == localHostId ? 'This machine' : _host.displayName;
    if (_recorded) {
      return (
        // A phone's sheet names the host after the fact, as S13p draws it.
        widget.sheet ? 'No workspace on $name' : '$name has no workspace yet',
        Text(
          _host.id == localHostId
              ? 'jeansh-agent is already installed on this computer. You only '
                    'need to create your first workspace and project.'
              : 'jeansh-agent is already installed. You only need to create '
                    'your first workspace and project.',
          style: text.bodyMedium!.copyWith(color: p.text),
        ),
        [
          _cancelButton(),
          _primary('Continue', () => unawaited(_start()), 'Setup continue'),
        ],
      );
    }
    final store = widget.store;
    final others = <HostProfile>[
      for (final h in store.hosts)
        if (h.id != _host.id) h,
      if (isDesktop && _host.id != localHostId) localAgentHost(),
    ];
    return (
      'Set up $name for Agent mode',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Agent mode runs Claude Code agents on this machine. $appName needs '
            'to install jeansh-agent once, then create your first workspace '
            'and project.',
            style: text.bodyMedium!.copyWith(color: p.text),
          ),
          if (others.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text(
              'Or use another machine',
              style: text.bodySmall!.copyWith(color: p.muted),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final h in others)
                  _Chip(
                    label: h.id == localHostId
                        ? 'This machine'
                        : '${h.displayName}'
                              '${agentConsent.installedVersion(h.id) != null ? ' · agent installed' : ''}',
                    onTap: () => setState(() => _host = h),
                  ),
              ],
            ),
          ],
        ],
      ),
      [
        _cancelButton(),
        _primary('Set up', () => unawaited(_start()), 'Setup start'),
      ],
    );
  }

  (String, Widget, List<TuiButton>) _connecting(
    TermulPalette p,
    TextTheme text,
  ) => (
    'Connecting to ${_host.id == localHostId ? 'this machine' : _host.displayName}…',
    const TuiProgressBar(),
    [_cancelButton()],
  );

  (String, Widget, List<TuiButton>) _ask(TermulPalette p, TextTheme text) {
    final size = _size == null ? 'a few MB' : 'about ${formatBytes(_size!)}';
    final rows = <(String, String)>[
      ('Location', _windowsDir ?? '~/.local/share/jeansh/ in your home folder'),
      ('Size', size),
      ('Source', 'github.com/triasbrata/sshbox/releases'),
      (
        'Verification',
        'SHA-256 checked in the app and on ${_local ? 'this computer' : 'the server'}',
      ),
      ('Permission', '0700 · no sudo · your account only'),
      (
        'Hook',
        'Adds a small hook to ~/.claude/settings.json for permission '
            'requests and status. Remove it with the alarm button in the '
            'agent window.',
      ),
    ];
    return (
      'Install jeansh-agent on $_where?',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'A small program that keeps Claude Code agents alive on '
            '${_local ? 'this computer' : 'the server'} and stores your '
            'workspaces, search index and pictures.',
            style: text.bodyMedium!.copyWith(color: p.text),
          ),
          const SizedBox(height: 12),
          for (final (k, v) in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 96,
                    child: Text(
                      k,
                      style: text.bodySmall!.copyWith(color: p.muted),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      v,
                      style: text.bodySmall!.copyWith(color: p.text),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
      [
        _cancelButton(),
        _primary('Install', () {
          _answer?.complete(true);
          setState(() => _phase = SetupPhase.installing);
        }, 'Setup install'),
      ],
    );
  }

  (String, Widget, List<TuiButton>) _installing(
    TermulPalette p,
    TextTheme text,
  ) {
    final order = AgentStep.values;
    final at = _step == null ? 0 : order.indexOf(_step!);
    final frac = _total != null && _total! > 0 && _done != null
        ? (_done! / _total!).clamp(0.0, 1.0)
        : 0.0;
    String mb(int n) => (n / (1024 * 1024)).toStringAsFixed(1);
    final download = _total != null && _done != null
        ? 'Downloading jeansh-agent · ${mb(_done!)} / ${mb(_total!)} MB'
        : _size != null
        ? 'Downloading jeansh-agent · about ${mb(_size!)} MB'
        : 'Downloading jeansh-agent';
    final rows = <(AgentStep, String, String)>[
      (AgentStep.download, download, download),
      (
        AgentStep.verify,
        'SHA-256 matches · app and server',
        'Checking SHA-256 · app and server',
      ),
      (
        AgentStep.install,
        'Installed to ${_windowsDir ?? '~/.local/share/jeansh/'}',
        'Installing to ${_windowsDir ?? '~/.local/share/jeansh/'}...',
      ),
      (AgentStep.start, 'jeansh-agent started', 'Starting jeansh-agent'),
    ];
    return (
      'Installing jeansh-agent on $_where...',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TuiProgressBar(value: ((at + frac) / order.length).clamp(0.0, 1.0)),
          const SizedBox(height: 14),
          for (final (s, done, doing) in rows)
            _InstallRow(
              state: order.indexOf(s) < at
                  ? _Mark.done
                  : order.indexOf(s) == at
                  ? _Mark.current
                  : _Mark.later,
              text: order.indexOf(s) < at ? done : doing,
            ),
        ],
      ),
      [_cancelButton(label: _cancelling ? 'Cancelling…' : 'Cancel')],
    );
  }

  (String, Widget, List<TuiButton>) _failed(TermulPalette p, TextTheme text) =>
      (
        _installTried
            ? 'Couldn\'t install jeansh-agent'
            : 'Couldn\'t set up ${_host.displayName}',
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _failure ?? 'Something went wrong.',
              style: text.bodyMedium!.copyWith(color: p.text),
            ),
            if (_installTried) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                color: p.surface,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Other causes',
                      style: text.bodySmall!.copyWith(color: p.muted),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Unsupported system · disk full · ~/.local not writable',
                      style: text.bodySmall!.copyWith(color: p.text),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              InkWell(
                onTap: () => setState(() => _details = !_details),
                child: Text(
                  _details ? 'Hide details ‹' : 'Show details ›',
                  style: text.bodySmall!.copyWith(
                    color: p.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (_details)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SelectableText(
                    _log.isEmpty ? 'Nothing more was noted.' : _log.join('\n'),
                    style: text.bodySmall!.copyWith(
                      color: p.muted,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
            ],
          ],
        ),
        [
          _cancelButton(),
          _primary('Retry', () => unawaited(_start()), 'Setup retry'),
        ],
      );

  (String, Widget, List<TuiButton>) _namePhase(
    TermulPalette p,
    TextTheme text,
  ) => (
    'Name your workspace',
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'A workspace groups projects and agents. Usually one per team or '
          'organisation.',
          style: text.bodyMedium!.copyWith(color: p.text),
        ),
        const SizedBox(height: 12),
        TuiField(
          label: 'Workspace name',
          controller: _name,
          // A phone's keyboard would cover the sheet before it is read.
          autofocus: !widget.sheet,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) {
            if (_name.text.trim().isNotEmpty) unawaited(_toProject());
          },
        ),
      ],
    ),
    [
      _cancelButton(),
      _primary(
        'Continue',
        _name.text.trim().isEmpty ? null : () => unawaited(_toProject()),
        'Setup name',
      ),
    ],
  );

  (String, Widget, List<TuiButton>) _projectPhase(
    TermulPalette p,
    TextTheme text,
  ) {
    final creating = _phase == SetupPhase.creating;
    final browser = _browser;
    return (
      'Create your first project',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'A project is a folder on ${_host.id == localHostId ? 'this computer' : _host.displayName} your agents work in.',
            style: text.bodyMedium!.copyWith(color: p.text),
          ),
          const SizedBox(height: 12),
          TuiField(
            label: 'Folder on the host',
            controller: _path,
            enabled: !creating,
            onChanged: (_) => setState(() {}),
            onSubmitted: (v) => _into(v.trim()),
            errorText: _listError,
          ),
          if (browser != null) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: widget.sheet ? 150 : 180,
              child: DecoratedBox(
                decoration: BoxDecoration(border: Border.all(color: p.border)),
                child: _listing
                    ? const Center(child: TuiSpinner())
                    : ListView(
                        children: [
                          _FolderRow(
                            name: '.. up',
                            icon: Icons.arrow_upward,
                            onTap: creating ? null : _up,
                          ),
                          for (final f in _folders)
                            _FolderRow(
                              name: f.name,
                              icon: Icons.folder_outlined,
                              onTap: creating ? null : () => _into(f.path),
                            ),
                        ],
                      ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          TuiField(
            label: 'Project name',
            controller: _project,
            enabled: !creating,
            onChanged: (_) => _projectTouched = true,
          ),
        ],
      ),
      [
        _cancelButton(),
        _primary(
          'Create project',
          creating || _path.text.trim().isEmpty
              ? null
              : () => unawaited(_create()),
          'Setup create',
        ),
      ],
    );
  }
}

enum _Mark { done, current, later, failed }

class _StepMark extends StatelessWidget {
  const _StepMark(this.n, this.label, this.mark);

  final int n;
  final String label;
  final _Mark mark;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final fill = switch (mark) {
      _Mark.done || _Mark.current => p.accent,
      _Mark.failed => p.red,
      _Mark.later => p.surface,
    };
    final state = switch (mark) {
      _Mark.done => 'done',
      _Mark.current => 'current step',
      _Mark.failed => 'failed',
      _Mark.later => 'not yet',
    };
    // One node for a screen reader: its words are not the button's own.
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: 'Step $n of 3, $label, $state',
      child: Row(
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
            child: mark == _Mark.done
                ? Icon(Icons.check, size: 14, color: p.panel)
                : Text(
                    '$n',
                    style: Theme.of(context).textTheme.labelSmall!.copyWith(
                      color: mark == _Mark.later ? p.muted : p.panel,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(
                color: mark == _Mark.current || mark == _Mark.failed
                    ? p.text
                    : p.muted,
                fontWeight: mark == _Mark.current ? FontWeight.w700 : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InstallRow extends StatelessWidget {
  const _InstallRow({required this.state, required this.text});

  final _Mark state;
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 18,
            child: switch (state) {
              _Mark.done => Icon(Icons.check, size: 15, color: p.green),
              _Mark.current => const TuiSpinner(size: 14),
              _ => Icon(Icons.schedule, size: 14, color: p.dim),
            },
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall!
                  .copyWith(color: state == _Mark.later ? p.muted : p.text),
            ),
          ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: p.surface,
          border: Border.all(color: p.border),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.bodySmall!
              .copyWith(color: p.text, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

class _FolderRow extends StatelessWidget {
  const _FolderRow({required this.name, required this.icon, this.onTap});

  final String name;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 15, color: p.muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                name,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall!
                    .copyWith(color: p.text),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
