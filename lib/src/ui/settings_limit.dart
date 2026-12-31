/// Settings › Agents › Continue when the usage limit resets: jeansh-agent's
/// switch on each Agent mode host, on unless turned off. A host is asked only
/// over a connection that is already up.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../agent/agent_cli.dart';
import '../agent/agent_wake_hooks.dart';
import '../data/host_repository.dart';
import '../models/host_profile.dart';
import 'settings_hooks.dart' show agentModeHosts;
import 'settings_rows.dart';
import 'toast.dart';
import 'tui.dart';

const _title = 'Continue when the usage limit resets';

class LimitPerHost extends StatefulWidget {
  const LimitPerHost({super.key});

  @override
  State<LimitPerHost> createState() => _LimitPerHostState();
}

class _LimitPerHostState extends State<LimitPerHost> {
  List<HostProfile> _hosts = const [];

  /// What each host last answered; null where its helper has no such switch.
  final _on = <String, bool?>{};
  final _busy = <String>{};

  /// Asked since the section was last shown, or since they connected.
  final _asked = <String>{};

  /// Whether the page is on screen: a Settings tab stays built behind others.
  bool _shown = false;
  int _reading = 0;

  @override
  void initState() {
    super.initState();
    AgentWakeHooks.changes.addListener(_read);
    HostRepository.saves.addListener(_read);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.valuesOf(context).enabled;
    if (shown == _shown) return;
    _shown = shown;
    if (!shown) return;
    _asked.clear();
    unawaited(_read());
  }

  @override
  void dispose() {
    AgentWakeHooks.changes.removeListener(_read);
    HostRepository.saves.removeListener(_read);
    super.dispose();
  }

  Future<void> _read() async {
    final reading = ++_reading;
    final hosts = await agentModeHosts();
    if (!mounted || reading != _reading) return;
    setState(() => _hosts = hosts);
    for (final host in hosts) {
      final cli = AgentWakeHooks.cliFor(host.id);
      if (cli == null) {
        // Asked again when it is back.
        _asked.remove(host.id);
      } else if (_shown && !_busy.contains(host.id) && _asked.add(host.id)) {
        unawaited(_ask(host, cli.limitDefault));
      }
    }
  }

  /// Asks or sets [host]'s switch with [call].
  Future<void> _ask(HostProfile host, Future<bool?> Function() call) async {
    setState(() => _busy.add(host.id));
    String? why;
    bool? on;
    try {
      on = await call();
    } catch (e) {
      why = e is AgentCliException && !e.message.contains('\n')
          ? e.message
          : 'The host did not answer.';
    }
    if (!mounted) return;
    setState(() {
      _busy.remove(host.id);
      // A change that failed leaves the switch as the host last had it.
      if (why == null) _on[host.id] = on;
    });
    if (why != null && _shown) {
      showToast(
        context,
        '${host.displayName}: $why',
        type: TuiToastType.warning,
        logAs: 'limit setting',
      );
    }
  }

  Widget _row(HostProfile host) {
    final cli = AgentWakeHooks.cliFor(host.id);
    final busy = _busy.contains(host.id);
    final on = _on[host.id];
    return SettingRow(
      key: ValueKey('limit-host:${host.id}'),
      title: host.displayName,
      subtitle: cli == null
          ? 'connect to check'
          : busy
          ? 'checking…'
          : on != null
          ? null
          : _on.containsKey(host.id)
          ? 'needs a newer jeansh-agent'
          : 'not read',
      // No switch where it would do nothing.
      control: cli == null || on == null
          ? null
          : TuiSwitch(
              semanticLabel: '$_title on ${host.displayName}',
              logName: _title,
              value: on,
              onChanged: busy
                  ? null
                  : (v) => unawaited(_ask(host, () => cli.setLimitDefault(v))),
            ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SettingRow(
        title: _title,
        subtitle: 'Agents go on by themselves. Saved on each host',
      ),
      for (final host in _hosts) _row(host),
    ],
  );
}
