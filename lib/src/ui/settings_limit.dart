/// Settings › Agents › Continue when the usage limit resets: jeansh-agent's
/// switch on each Agent mode host, on unless turned off. A host is asked only
/// over a connection that is already up.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../agent/agent_cli.dart';
import '../agent/agent_wake_hooks.dart';
import '../models/host_profile.dart';
import 'settings_hooks.dart' show AskPerHost;
import 'settings_rows.dart';
import 'toast.dart';
import 'tui.dart';

const _title = 'Continue when the usage limit resets';

class LimitPerHost extends StatefulWidget {
  const LimitPerHost({super.key});

  @override
  State<LimitPerHost> createState() => _LimitPerHostState();
}

class _LimitPerHostState extends State<LimitPerHost>
    with AskPerHost<LimitPerHost> {
  /// What each host last answered; null where its helper has no such switch.
  final _on = <String, bool?>{};

  @override
  Future<void> ask(HostProfile host, AgentCli cli) =>
      _ask(host, cli.limitDefault);

  /// Asks or sets [host]'s switch with [call].
  Future<void> _ask(HostProfile host, Future<bool?> Function() call) =>
      holding(host, () async {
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
          // A change that failed leaves the switch as the host last had it.
          if (why == null) _on[host.id] = on;
        });
        if (why != null && shown) {
          showToast(
            context,
            '${host.displayName}: $why',
            type: TuiToastType.warning,
            logAs: 'limit setting',
          );
        }
      });

  Widget _row(HostProfile host) {
    final cli = AgentWakeHooks.cliFor(host.id);
    final asking = busy.contains(host.id);
    final on = _on[host.id];
    return SettingRow(
      key: ValueKey('limit-host:${host.id}'),
      title: host.displayName,
      subtitle: cli == null
          ? 'connect to check'
          : asking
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
              onChanged: asking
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
      for (final host in hosts ?? const <HostProfile>[]) _row(host),
    ],
  );
}
