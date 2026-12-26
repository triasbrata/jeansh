/// Settings › Agents › Hooks per host: what Jeansh added to each Agent mode
/// host's ~/.claude/settings.json, and the button that takes it out or puts it
/// in. A host is asked only over a connection that is already up.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../agent/agent_cli.dart';
import '../agent/agent_wake_hooks.dart';
import '../data/host_repository.dart';
import '../data/secret_store.dart';
import '../models/host_profile.dart';
import '../session/local_transport.dart';
import 'agent/wake_hooks.dart';
import 'settings_index.dart';
import 'settings_rows.dart';
import 'toast.dart';
import 'tui.dart';

const _title = 'Hooks per host';
const _lost = 'The connection was lost.';

/// The part of Settings › Agents: the hosts themselves on a wide page, and on
/// a narrow one a row that opens them as a page of their own.
class HooksPerHost extends StatelessWidget {
  const HooksPerHost({super.key});

  @override
  Widget build(BuildContext context) =>
      _Hooks(summary: !(SettingsScope.of(context)?.wide ?? true));
}

class _HooksPage extends StatelessWidget {
  const _HooksPage();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TermulTextAction(
              label: 'Back',
              text: '‹ Agents',
              onTap: () => Navigator.of(context).maybePop(),
            ),
          ),
          Semantics(
            header: true,
            child: const TuiText(_title, bold: true, size: 20),
          ),
          const SizedBox(height: 16),
          const _Hooks(phone: true),
        ],
      ),
    ),
  );
}

class _Hooks extends StatefulWidget {
  const _Hooks({this.summary = false, this.phone = false});

  /// Only how many there are, which asks no host.
  final bool summary;

  /// The list on its own page.
  final bool phone;

  @override
  State<_Hooks> createState() => _HooksState();
}

class _HooksState extends State<_Hooks> {
  /// Null until read.
  List<HostProfile>? _hosts;

  /// Whether each had the hooks when last heard; null when never.
  final _installed = <String, bool?>{};

  /// Being asked or changed.
  final _busy = <String>{};

  /// Asked since the section was last shown, or since they connected.
  final _asked = <String>{};
  final _failed = <String, String>{};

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
  void didUpdateWidget(_Hooks old) {
    super.didUpdateWidget(old);
    // A window made wide turns the count into the list, which asks.
    if (old.summary && !widget.summary) unawaited(_read());
  }

  @override
  void dispose() {
    AgentWakeHooks.changes.removeListener(_read);
    HostRepository.saves.removeListener(_read);
    super.dispose();
  }

  Future<void> _read() async {
    final reading = ++_reading;
    // Only what the list needs, which the secret store has no part in.
    final saved = await HostRepository(InMemorySecretStore()).load();
    final hosts = {
      for (final h in saved)
        if (h.agentMode) h.id: h,
    };
    // This computer is saved nowhere: listed once Agent mode was on it.
    if (await AgentWakeHooks.lastKnown(localHostId) != null) {
      hosts[localHostId] = localAgentHost();
    }
    for (final h in AgentWakeHooks.linked) {
      if (isLocalHostId(h.id)) hosts[h.id] = h;
    }
    final installed = {
      for (final id in hosts.keys) id: await AgentWakeHooks.lastKnown(id),
    };
    if (!mounted || reading != _reading) return;
    setState(() {
      _hosts = hosts.values.toList();
      _installed
        ..clear()
        ..addAll(installed);
    });
    for (final host in hosts.values) {
      final cli = AgentWakeHooks.cliFor(host.id);
      if (cli == null) {
        // Asked again when it is back.
        _asked.remove(host.id);
      } else if (_shown &&
          !widget.summary &&
          !_busy.contains(host.id) &&
          _asked.add(host.id)) {
        unawaited(_ask(host, cli));
      }
    }
  }

  Future<void> _ask(HostProfile host, AgentCli cli) async {
    setState(() {
      _busy.add(host.id);
      _failed.remove(host.id);
    });
    String? why;
    try {
      await AgentWakeHooks.report(host.id, await cli.hookState());
    } catch (e) {
      why = AgentWakeHooks.cliFor(host.id) == null
          ? _lost
          : e is! AgentCliException
          ? 'The host did not answer.'
          // A helper's whole usage text is not for a row.
          : e.message.contains('\n')
          ? noWakeHooks
          : '$noWakeHooks (${e.message})';
    }
    if (!mounted) return;
    setState(() {
      _busy.remove(host.id);
      if (why != null) _failed[host.id] = why;
    });
    // Behind another tab it waits on the row.
    if (why != null && _shown) {
      showToast(
        context,
        '${host.displayName}: $why',
        type: TuiToastType.warning,
        logAs: 'wake hooks',
      );
    }
  }

  Future<void> _change(HostProfile host, {required bool install}) async {
    final sure = await confirmWakeHooks(
      context,
      hostName: host.displayName,
      installed: !install,
    );
    if (!sure || !mounted) return;
    final cli = AgentWakeHooks.cliFor(host.id);
    if (cli == null) {
      setState(() => _failed[host.id] = _lost);
      showToast(context, _lost, type: TuiToastType.warning);
      return;
    }
    setState(() {
      _busy.add(host.id);
      _failed.remove(host.id);
    });
    final why = await changeWakeHooks(context, cli, host.id, install: install);
    if (!mounted) return;
    setState(() {
      _busy.remove(host.id);
      if (why != null) _failed[host.id] = why;
    });
  }

  Widget _row(BuildContext context, HostProfile host) {
    final p = TermulThemeData.of(context).palette;
    final installed = _installed[host.id];
    final connected = AgentWakeHooks.cliFor(host.id) != null;
    final busy = _busy.contains(host.id);
    final failed = _failed[host.id];
    final said = [
      if (installed != null) installed ? 'hook installed' : 'not installed',
      if (!connected) 'connect to check' else if (busy) 'checking…',
    ].join(' · ');
    final remove = installed ?? false;
    final label = remove ? 'Remove' : 'Install';
    final name = Text(
      host.displayName,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: p.text,
        fontSize: widget.phone ? 15 : 13,
        fontWeight: FontWeight.w600,
        fontFamily: TermulFonts.mono,
      ),
    );
    final state = TuiText(
      said,
      tone: installed == true && connected
          ? TuiTextTone.green
          : TuiTextTone.dim,
      size: 12,
    );
    return Container(
      key: ValueKey('hook-host:${host.id}'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (widget.phone)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [name, const SizedBox(height: 4), state],
                  ),
                )
              else ...[
                Icon(Icons.dns_outlined, size: 14, color: p.dim),
                const SizedBox(width: 10),
                Expanded(flex: 2, child: name),
                const SizedBox(width: 10),
                Expanded(flex: 4, child: state),
              ],
              if (busy) ...[
                const TuiSpinner(style: TuiSpinnerStyle.ring, size: 14),
                const SizedBox(width: 10),
              ],
              TermulTextAction(
                key: ValueKey('hook-button:${host.id}'),
                label: label,
                text: label,
                color: remove ? p.red : p.accent,
                onTap: connected && !busy && installed != null
                    ? () => _change(host, install: !remove)
                    : null,
              ),
            ],
          ),
          if (failed != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: TuiText(failed, tone: TuiTextTone.red, size: 12),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final hosts = _hosts;
    const none = 'No host uses Agent mode yet';
    if (widget.summary) {
      final installed = _installed.values.where((v) => v == true).length;
      return Semantics(
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => const _HooksPage())),
          child: SettingRow(
            title: _title,
            subtitle: hosts == null
                ? null
                : hosts.isEmpty
                ? none
                : '${hosts.length} ${hosts.length == 1 ? 'host' : 'hosts'} · '
                      '$installed installed',
          ),
        ),
      );
    }
    final small = Theme.of(context).textTheme.labelSmall!
        .copyWith(color: p.muted, height: 1.4);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.phone)
          const Padding(
            padding: EdgeInsets.only(top: 28, bottom: 6),
            child: TuiSectionLabel(_title),
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            'Hooks are saved in Claude Code\'s settings file on each host, not '
            'on this device.',
            style: small,
          ),
        ),
        if (hosts != null && hosts.isEmpty) Text(none, style: small),
        for (final host in hosts ?? const <HostProfile>[]) _row(context, host),
      ],
    );
  }
}
