import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../agent/agent_cli.dart';
import '../agent/agent_ensure.dart';
import '../agent/agent_focus.dart';
import '../agent/agent_install.dart';
import '../agent/workspace.dart' show AgentTab;
import '../data/secret_store.dart';
import '../db/ai/ade_databases.dart';
import '../db/ai/db_bridge.dart' show dbTapGate;
import '../db/db_session.dart';
import '../db/history/query_history.dart';
import '../git/git_diff.dart';
import '../models/host_profile.dart';
import '../session/local_transport.dart' show localHostId;
import '../session/session_manager.dart';
import 'agent/ade_db_card.dart' show OpenInDatabase;
import 'agent/agent_launcher.dart' show LauncherChoice;
import 'agent/agent_shell.dart';
import 'v2/agent_tab.dart' show AgentPanelAsk;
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

/// The Agent mode page, a tab of a window or a phone's screen: one SSH connection to [host] with Claude Code agents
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
    this.onOpenTerminalTab,
    this.onLaunch,
    this.onOpenGit,
    this.onOpenDatabase,
    this.phoneBar,
    this.onOpenPanel,
    this.focus,
    this.active = true,
    this.onShowAgent,
    this.onAgentRemoved,
    this.subTabs,
    this.openTabs,
    this.onOpenSubTab,
    this.onOpenFile,
    this.onOpenDiff,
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

  /// See [AgentWorkspaceView.onOpenTerminalTab].
  final void Function(String session)? onOpenTerminalTab;

  /// See [AgentWorkspaceView.onLaunch].
  final void Function(String workspaceId, LauncherChoice choice)? onLaunch;

  /// "Open in Git": Git mode on a project of this host.
  final void Function(String workspaceId, String projectId, String? file)?
  onOpenGit;

  /// A database card's "Open in Database tab".
  final OpenInDatabase? onOpenDatabase;

  /// The shell's tab bar under the screen on a phone, [pill] on it.
  final Widget? Function(PhoneTab pill)? phoneBar;

  /// See [AgentWorkspaceView.onOpenPanel].
  final Future<void> Function(AgentPanelAsk ask)? onOpenPanel;

  /// What the sidebar asks this window to show.
  final ValueListenable<AgentFocus?>? focus;

  final bool active;
  final void Function(String workspaceId, AgentTab tab)? onShowAgent;
  final void Function(String workspaceId, String tabId)? onAgentRemoved;

  /// The card's: see [AgentWorkspaceView].
  final AgentSubTabs? subTabs;
  final Set<String>? openTabs;
  final OpenSubTab? onOpenSubTab;
  final void Function(String path, int? line)? onOpenFile;
  final void Function(GitDiff diff)? onOpenDiff;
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

  String get _closeLabel => agentPhone(context) ? 'Close window' : 'Close tab';

  AdeDatabases _databasesOf(LiveSession session) {
    final databases = AdeDatabases(
      host: widget.host,
      open: session.openChannel,
      cli: AgentCli(
        LiveAgentRemote(session).exec,
        device: agentDeviceName(),
        open: session.openChannel,
      ),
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
            onOpenTerminalTab: widget.onOpenTerminalTab,
            onLaunch: widget.onLaunch,
            onOpenGit: widget.onOpenGit,
            phoneBar: widget.phoneBar,
            onOpenPanel: widget.onOpenPanel,
            focus: widget.focus,
            active: widget.active,
            onShowAgent: widget.onShowAgent,
            subTabs: widget.subTabs,
            openTabs: widget.openTabs,
            onOpenSubTab: widget.onOpenSubTab,
            onOpenFile: widget.onOpenFile,
            onOpenDiff: widget.onOpenDiff,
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
    // Offered once the host answered: a shell needs no helper.
    final terminal = session == null ? null : widget.onOpenTerminal;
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
                  '${widget.host.displayName}. Open a terminal, or open it '
                  'again to install the helper. To have it open as a terminal, '
                  'turn Agent mode off in the host\'s settings.',
        onClose: _close,
        closeLabel: _closeLabel,
        onTerminal: terminal,
      ),
      _Phase.failed => _Notice(
        title: 'Agent mode could not start',
        text: _message ?? 'jeansh-agent could not be set up on this host.',
        onClose: _close,
        closeLabel: _closeLabel,
        onRetry: () => unawaited(_retry()),
        onTerminal: terminal,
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
    this.onTerminal,
  });

  final String title;
  final String text;
  final VoidCallback onClose;
  final String closeLabel;
  final VoidCallback? onRetry;

  /// The host's plain terminal, where one can be opened.
  final VoidCallback? onTerminal;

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
                      if (onTerminal != null)
                        TuiButton(
                          label: 'Open terminal',
                          variant: TuiButtonVariant.secondary,
                          logName: 'Agent window terminal',
                          onPressed: onTerminal,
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
