/// Settings › Agents › Host daemon: live daemon status, active transport
/// (`daemon_grpc` vs `legacy`), restart action, and OS service
/// (LaunchAgent / systemd) toggle per Agent mode host.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_cli.dart';
import '../../agent/agent_grpc_client.dart';
import '../../agent/agent_wake_hooks.dart';
import '../../models/host_profile.dart';
import '../settings_hooks.dart' show AskPerHost;
import '../settings_rows.dart';
import '../toast.dart';
import '../tui.dart';

const _title = 'Host daemon';
const _lost = 'The connection was lost.';

/// Per-host persistent daemon status, transport indicator, restart action,
/// and LaunchAgent / systemd toggle inside Wren Settings.
class DaemonPerHost extends StatefulWidget {
  const DaemonPerHost({super.key});

  @override
  State<DaemonPerHost> createState() => _DaemonPerHostState();
}

class _DaemonPerHostState extends State<DaemonPerHost>
    with AskPerHost<DaemonPerHost> {
  final _statuses = <String, DaemonStatus>{};
  final _failed = <String, String>{};
  final _grpcWatchers =
      <String, ({GrpcAgentClient client, VoidCallback listener})>{};

  @override
  void dispose() {
    for (final entry in _grpcWatchers.values) {
      entry.client.connectionStateListenable.removeListener(entry.listener);
    }
    _grpcWatchers.clear();
    super.dispose();
  }

  void _watchGrpc(String hostId, GrpcAgentClient? client) {
    final existing = _grpcWatchers[hostId];
    if (identical(existing?.client, client)) return;
    if (existing != null) {
      existing.client.connectionStateListenable.removeListener(
        existing.listener,
      );
      _grpcWatchers.remove(hostId);
    }
    if (client == null || client.isClosed) return;
    void listener() {
      if (mounted) setState(() {});
    }

    client.connectionStateListenable.addListener(listener);
    _grpcWatchers[hostId] = (client: client, listener: listener);
  }

  @override
  Future<void> ask(HostProfile host, AgentCli cli) => holding(host, () async {
    _watchGrpc(host.id, cli.grpc);
    if (cli.grpc != null && !cli.grpc!.isClosed) {
      try {
        await cli.resolveGrpc();
      } catch (_) {}
    }

    String? why;
    DaemonStatus? status;
    try {
      status = await cli.daemonStatus();
    } catch (e) {
      why = AgentWakeHooks.cliFor(host.id) == null
          ? _lost
          : e is AgentCliException && !e.message.contains('\n')
          ? e.message
          : 'Needs a newer jeansh-agent.';
    }
    if (!mounted) return;
    setState(() {
      if (why == null && status != null) {
        _statuses[host.id] = status;
        _failed.remove(host.id);
      } else if (why != null) {
        _failed[host.id] = why;
      }
    });
  });

  Future<void> _restart(HostProfile host, AgentCli cli) =>
      holding(host, () async {
        setState(() => _failed.remove(host.id));
        try {
          final status = await cli.daemonRestart();
          if (!mounted) return;
          setState(() => _statuses[host.id] = status);
          showToast(
            context,
            'Restarted daemon on ${host.displayName}.',
            type: TuiToastType.success,
            logAs: 'host daemon',
          );
        } catch (e) {
          if (!mounted) return;
          final why = AgentWakeHooks.cliFor(host.id) == null
              ? _lost
              : e is AgentCliException && !e.message.contains('\n')
              ? e.message
              : 'Could not restart daemon on ${host.displayName}.';
          setState(() => _failed[host.id] = why);
          showToast(
            context,
            why,
            type: TuiToastType.warning,
            logAs: 'host daemon',
          );
        }
      });

  Future<void> _toggleService(
    HostProfile host,
    AgentCli cli, {
    required bool install,
  }) => holding(host, () async {
    setState(() => _failed.remove(host.id));
    try {
      final status = install
          ? await cli.daemonInstall()
          : await cli.daemonUninstall();
      if (!mounted) return;
      setState(() => _statuses[host.id] = status);
      final serviceLabel = status.serviceLabel;
      showToast(
        context,
        install
            ? 'Enabled $serviceLabel on ${host.displayName}.'
            : 'Disabled $serviceLabel on ${host.displayName}.',
        type: TuiToastType.success,
        logAs: 'host daemon',
      );
    } catch (e) {
      if (!mounted) return;
      final why = AgentWakeHooks.cliFor(host.id) == null
          ? _lost
          : e is AgentCliException && !e.message.contains('\n')
          ? e.message
          : 'Could not update daemon service on ${host.displayName}.';
      setState(() => _failed[host.id] = why);
      showToast(context, why, type: TuiToastType.warning, logAs: 'host daemon');
    }
  });

  String _serviceToggleLabel(DaemonStatus? status) =>
      switch (status?.serviceManager) {
        'launchd' => 'Install & enable LaunchAgent',
        'systemd' => 'Install & enable systemd service',
        _ => 'Enable background service',
      };

  String _serviceToggleHint(DaemonStatus? status, bool connected) {
    if (!connected) return 'Connect to manage background service';
    if (status == null) return 'Checking service status…';
    if (status.servicePath.isNotEmpty) return status.servicePath;
    if (status.serviceManager == 'detached') {
      return 'Runs a detached background daemon without an OS service manager';
    }
    return 'Starts the persistent daemon automatically at login';
  }

  String _transportLabel(AgentCli? cli) {
    if (cli == null || !cli.usingGrpc) return 'legacy';
    return 'daemon_grpc';
  }

  String? _grpcStateNote(AgentCli? cli) {
    if (cli == null || !cli.usingGrpc) return null;
    final state = cli.grpc?.connectionState;
    return switch (state) {
      GrpcConnectionState.reconnecting => 'reconnecting',
      GrpcConnectionState.connecting => 'connecting',
      GrpcConnectionState.disconnected => 'disconnected',
      _ => null,
    };
  }

  Widget _hostCard(BuildContext context, HostProfile host) {
    final cli = AgentWakeHooks.cliFor(host.id);
    final connected = cli != null;
    final asking = busy.contains(host.id);
    final status = _statuses[host.id];
    final failed = _failed[host.id];
    final usingGrpc = cli?.usingGrpc ?? false;
    final transport = _transportLabel(cli);
    final grpcNote = _grpcStateNote(cli);

    final details = status == null
        ? null
        : [
            if (status.running && status.pid > 0) 'PID ${status.pid}',
            if (status.version.isNotEmpty) 'v${status.version}',
            '${status.tabCount} ${status.tabCount == 1 ? 'tab' : 'tabs'}',
            ?grpcNote,
            if (status.socket.isNotEmpty) status.socket,
          ].join(' · ');

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TuiBox(
        key: ValueKey('daemon-host:${host.id}'),
        expanded: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Row(
              spacing: TermulCards.buttonGap,
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TuiText(host.displayName, bold: true),
                      if (!connected)
                        TuiBadge(
                          key: ValueKey('daemon-state:${host.id}'),
                          label: 'Disconnected',
                          tone: TuiTextTone.dim,
                        )
                      else if (status != null) ...[
                        TuiBadge(
                          key: ValueKey('daemon-state:${host.id}'),
                          label: status.running ? 'Running' : 'Stopped',
                          tone: status.running
                              ? TuiTextTone.green
                              : TuiTextTone.dim,
                        ),
                        TuiBadge(
                          key: ValueKey('daemon-transport:${host.id}'),
                          label: transport,
                          tone: usingGrpc
                              ? TuiTextTone.accent
                              : TuiTextTone.muted,
                        ),
                        if (status.serviceManager.isNotEmpty)
                          TuiBadge(
                            key: ValueKey('daemon-manager:${host.id}'),
                            label: status.serviceLabel,
                            tone: TuiTextTone.muted,
                          ),
                      ] else if (asking)
                        const TuiBadge(
                          label: 'Checking…',
                          tone: TuiTextTone.dim,
                        ),
                    ],
                  ),
                ),
                if (asking)
                  const TuiSpinner(style: TuiSpinnerStyle.ring, size: 14),
                TuiButton(
                  key: ValueKey('daemon-restart:${host.id}'),
                  label: 'Restart daemon',
                  logName: 'Restart daemon',
                  variant: TuiButtonVariant.secondary,
                  size: TuiButtonSize.small,
                  onPressed: connected && !asking && status != null
                      ? () => unawaited(_restart(host, cli))
                      : null,
                ),
              ],
            ),
            if (!connected)
              const TuiText(
                'Connect to check daemon status.',
                tone: TuiTextTone.dim,
                size: 12,
              )
            else if (failed != null)
              TuiText(failed, tone: TuiTextTone.red, size: 12)
            else if (details != null && details.isNotEmpty)
              TuiText(details, tone: TuiTextTone.dim, size: 12),
            TuiSwitch(
              key: ValueKey('daemon-service:${host.id}'),
              label: _serviceToggleLabel(status),
              hint: _serviceToggleHint(status, connected),
              logName: 'Daemon service',
              value: status?.serviceInstalled ?? false,
              onChanged: connected && !asking && status != null
                  ? (want) =>
                        unawaited(_toggleService(host, cli, install: want))
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hosts = this.hosts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SettingRow(
          title: _title,
          subtitle:
              'Persistent host daemon status, active transport and OS service',
        ),
        if (hosts != null && hosts.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: TuiText(
              'No host uses Agent mode yet.',
              tone: TuiTextTone.dim,
              size: 12,
            ),
          ),
        for (final host in hosts ?? const <HostProfile>[])
          _hostCard(context, host),
      ],
    );
  }
}
