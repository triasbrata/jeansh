import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../agent/agent_cli.dart';
import '../agent/agent_ensure.dart';
import '../agent/agent_focus.dart';
import '../agent/agent_install.dart';
import '../agent/workspace.dart' show AgentTab;
import '../app_name.dart';
import '../data/secret_store.dart';
import '../db/ai/ade_databases.dart';
import '../db/ai/db_bridge.dart' show dbTapGate;
import '../db/db_session.dart';
import '../db/history/query_history.dart';
import '../models/host_profile.dart';
import '../session/local_transport.dart' show localHostId;
import '../session/session_manager.dart';
import 'agent/ade_db_card.dart' show OpenInDatabase;
import 'agent/agent_shell.dart';
import 'v2/phone_tabs.dart';
import 'connect_sheet.dart';
import 'db_safety_dialogs.dart';
import 'terminal_page.dart' show openUrl;
import 'tui.dart';

/// Opens the session an Agent mode window runs on: one connection, made in
/// the connect sheet, that every channel of the window goes over.
typedef AgentConnect = Future<LiveSession?> Function(
  BuildContext context,
  SessionManager sessions,
  HostProfile host,
);

/// Makes sure jeansh-agent is on the host, asking first when it must.
typedef AgentEnsure = Future<AgentInstall> Function(
  LiveSession session,
  BuildContext context,
);

/// An Agent mode window: one SSH connection to [host] with Claude Code agents
/// kept alive on it by jeansh-agent. First the connection, then the consent
/// to install the helper (declining explains and closes the window, with
/// nothing installed), then the workspaces.
class AgentWindowPage extends StatefulWidget {
  const AgentWindowPage({
    super.key,
    required this.host,
    required this.sessions,
    required this.secrets,
    required this.onClose,
    this.transport,
    this.onOpenTerminal,
    this.onOpenGit,
    this.onOpenDatabase,
    this.phoneBar,
    this.focus,
    this.chrome = AgentChrome.window,
    this.active = true,
    this.onShowAgent,
    this.onAgentRemoved,
    this.subTabs,
    this.onOpenSubTab,
    this.onOpenFile,
    @visibleForTesting this.connect,
    this.ensure,
    @visibleForTesting this.body,
  });

  final HostProfile host;

  /// The window's own tab manager, which makes the session but never shows
  /// it as a tab: this window is not a tab strip.
  final SessionManager sessions;
  final SecretStore secrets;

  /// Closes the window (or, where there is one window only, the page).
  final VoidCallback onClose;
  final TransportMaker? transport;

  /// Opens a plain terminal on this host, from the window's top bar.
  final VoidCallback? onOpenTerminal;

  /// "Open in Git": Git mode on a project of this host.
  final void Function(String workspaceId, String projectId, String? file)?
  onOpenGit;

  /// A database card's "Open in Database tab".
  final OpenInDatabase? onOpenDatabase;

  /// The shell's tab bar under the screen on a phone, [pill] on it.
  final Widget? Function(PhoneTab pill)? phoneBar;

  /// What the sidebar asks this window to show.
  final ValueListenable<AgentFocus?>? focus;

  /// [AgentChrome.card] where the page is a tab of a window, not one itself.
  final AgentChrome chrome;
  final bool active;
  final void Function(String workspaceId, AgentTab tab)? onShowAgent;
  final void Function(String workspaceId, String tabId)? onAgentRemoved;

  /// The card's: see [AgentWorkspaceView].
  final AgentSubTabs? subTabs;
  final OpenSubTab? onOpenSubTab;
  final void Function(String path, int? line)? onOpenFile;
  final AgentConnect? connect;
  final AgentEnsure? ensure;

  /// What fills the window once the helper is there; the workspaces.
  final Widget Function(BuildContext context, LiveSession session)? body;

  @override
  State<AgentWindowPage> createState() => _AgentWindowPageState();
}

enum _Phase { connecting, installing, ready, declined, failed }

class _AgentWindowPageState extends State<AgentWindowPage> {
  _Phase _phase = _Phase.connecting;
  LiveSession? _session;
  String? _message;
  bool _closing = false;

  /// The databases the agents here may ask for, while the window is open.
  AdeDatabases? _databases;

  String get _closeLabel =>
      widget.chrome == AgentChrome.card ? 'Close tab' : 'Close window';

  AdeDatabases _databasesOf(LiveSession session) {
    final databases = AdeDatabases(
      host: widget.host,
      open: session.openChannel,
      cli: AgentCli(LiveAgentRemote(session).exec, device: agentDeviceName()),
      secrets: widget.secrets,
      label: agentDeviceName(),
      connected: () => session.isConnected,
      dial: (db) => DbSession.open(
        db,
        secrets: widget.secrets,
        confirmHostKey: (check) async =>
            mounted && await confirmHostKey(context, check),
        onSignIn: (url) {
          if (mounted) unawaited(openUrl(context, url));
        },
      ),
      confirm: (db, statement) => dbTapGate(
        db,
        label: '${db.kind.label} database',
        statement: statement,
        prompter: DialogGatePrompter(() => context),
        audit: PrefsQueryHistory(),
      ),
    );
    unawaited(databases.start());
    return databases;
  }

  @override
  void initState() {
    super.initState();
    // After the first frame: the sheet needs the window's navigator.
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_start()));
  }

  Future<void> _start() async {
    if (!mounted) return;
    setState(() => _phase = _Phase.connecting);
    final LiveSession? session;
    final connect = widget.connect ?? _connect;
    _message = null;
    session = await connect(context, widget.sessions, widget.host);
    if (!mounted) {
      session?.dispose();
      return;
    }
    if (session == null) {
      // This machine's own shell could not start: say why, with a retry.
      if (_message != null) {
        setState(() => _phase = _Phase.failed);
        return;
      }
      // The sheet was closed before it connected: nothing to show.
      return _close();
    }
    _session = session;
    setState(() => _phase = _Phase.installing);
    final ensure = widget.ensure ?? ((s, c) => ensureAgent(s, ctx: c));
    final result = await ensure(session, context);
    if (!mounted) return;
    switch (result.status) {
      case AgentStatus.installed:
        setState(() => _phase = _Phase.ready);
      case AgentStatus.declined:
        setState(() => _phase = _Phase.declined);
      case AgentStatus.failed:
        setState(() {
          _phase = _Phase.failed;
          _message = result.message;
        });
    }
  }

  Future<LiveSession?> _connect(
    BuildContext context,
    SessionManager sessions,
    HostProfile host,
  ) async {
    // A session of its own, never added to the strip: its shell is only the
    // connection's anchor.
    final session = sessions.create(
      host,
      transport: widget.transport,
      agentWindow: true,
    );
    if (host.id == localHostId) {
      // This machine: no address to reach, no host key, no sign-in.
      await session.connect(secrets: widget.secrets);
      if (session.isConnected) return session;
      _message = session.error ?? 'A shell on this machine could not start.';
      session.dispose();
      return null;
    }
    final kept = await connectInSheet(
      context,
      session,
      secrets: widget.secrets,
      inTab: (_) {},
    );
    if (!kept) {
      session.dispose();
      return null;
    }
    return session;
  }

  void _close() {
    if (_closing) return;
    _closing = true;
    widget.onClose();
  }

  @override
  void dispose() {
    _databases?.dispose();
    _session?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    if (_phase == _Phase.ready && session != null) {
      final view =
          widget.body?.call(context, session) ??
          AgentWorkspaceView(
            session: session,
            databases: _databases ??= _databasesOf(session),
            onOpenDatabase: widget.onOpenDatabase,
            onClose: _close,
            onOpenTerminal: widget.onOpenTerminal,
            onOpenGit: widget.onOpenGit,
            phoneBar: widget.phoneBar,
            focus: widget.focus,
            chrome: widget.chrome,
            active: widget.active,
            onShowAgent: widget.onShowAgent,
            subTabs: widget.subTabs,
            onOpenSubTab: widget.onOpenSubTab,
            onOpenFile: widget.onOpenFile,
            onAgentRemoved: widget.onAgentRemoved,
            onReconnect: () => connectInSheet(
              context,
              session,
              secrets: widget.secrets,
              inTab: (_) {},
            ),
          );
      // What tells the helper which device is being used.
      return Listener(
        onPointerDown: (_) => _databases?.bridge?.active(),
        child: view,
      );
    }
    final notice = switch (_phase) {
      _Phase.declined => _Notice(
        title: 'Agent mode needs jeansh-agent',
        text: widget.host.id == localHostId
            ? 'Agent mode keeps Claude Code running on this machine with a '
                  'small helper, jeansh-agent. Nothing was installed on '
                  '${widget.host.displayName}. Open Agent mode again from the '
                  'Local card to install the helper.'
            : 'Agent mode keeps Claude Code running on the server with a small '
                  'helper, jeansh-agent. Nothing was installed on '
                  '${widget.host.displayName}. Turn Agent mode off in the host\'s '
                  'settings to open it as a plain terminal, or open it again to '
                  'install the helper.',
        onClose: _close,
        closeLabel: _closeLabel,
      ),
      _Phase.failed => _Notice(
        title: 'Agent mode could not start',
        text: _message ?? 'jeansh-agent could not be set up on this host.',
        onClose: _close,
        closeLabel: _closeLabel,
        onRetry: () => unawaited(_retry()),
      ),
      _ => _Notice(
        title: widget.host.displayName,
        text: _phase == _Phase.connecting
            ? 'Connecting…'
            : 'Checking jeansh-agent on the host…',
        onClose: _close,
        closeLabel: 'Cancel',
      ),
    };
    // On a phone the tabs' bar is under every state of the page.
    final bar = agentPhone(context)
        ? widget.phoneBar?.call(agentPill(widget.host.displayName, _close))
        : null;
    if (bar == null) return notice;
    final p = TermulThemeData.of(context).palette;
    return Material(
      color: p.bg,
      child: Column(
        children: [
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeBottom: true,
              child: notice,
            ),
          ),
          bar,
        ],
      ),
    );
  }

  Future<void> _retry() async {
    final session = _session;
    if (session == null) return _start();
    setState(() => _phase = _Phase.installing);
    final ensure = widget.ensure ?? ((s, c) => ensureAgent(s, ctx: c));
    final result = await ensure(session, context);
    if (!mounted) return;
    setState(() {
      _phase = result.status == AgentStatus.installed
          ? _Phase.ready
          : result.status == AgentStatus.declined
          ? _Phase.declined
          : _Phase.failed;
      _message = result.message;
    });
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.title,
    required this.text,
    required this.onClose,
    this.closeLabel = 'Close',
    this.onRetry,
  });

  final String title;
  final String text;
  final VoidCallback onClose;
  final String closeLabel;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TuiText(title, bold: true, size: 15),
                  const SizedBox(height: 12),
                  Text(text, style: Theme.of(context).textTheme.bodyMedium),
                  const SizedBox(height: 20),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (onRetry != null)
                        TuiButton(
                          label: 'Try again',
                          logName: 'Agent window retry',
                          onPressed: onRetry,
                        ),
                      TuiButton(
                        label: closeLabel,
                        variant: TuiButtonVariant.secondary,
                        logName: 'Agent window close',
                        onPressed: onClose,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What this machine's Agent window tells about reaching its workspaces from
/// a phone or another computer, as an ⓘ beside the status chip: they live where
/// a server's do, so an ordinary SSH host with Agent mode opens them live.
/// Jeansh turns none of it on. Hover or a tap shows the steps.
class OtherDevicesInfo extends StatelessWidget {
  const OtherDevicesInfo({super.key});

  static const steps = [
    'Turn on Remote Login (macOS), sshd (Linux) or OpenSSH Server (Windows).',
    'Add this machine as a host, with Agent mode on.',
    'Open it from the other device.',
  ];

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final style = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: p.text);
    return Tooltip(
      key: const ValueKey('other-devices-info'),
      triggerMode: TooltipTriggerMode.tap,
      showDuration: const Duration(seconds: 12),
      waitDuration: const Duration(milliseconds: 200),
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border.all(color: p.border),
      ),
      richMessage: TextSpan(
        style: style,
        children: [
          const TextSpan(
            text: 'Open from other devices\n',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          for (var i = 0; i < steps.length; i++)
            TextSpan(text: '${i + 1}. ${steps[i]}\n'),
          const TextSpan(text: '$appName does not turn it on.'),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(Icons.info_outline, size: 16, color: p.muted),
      ),
    );
  }
}
