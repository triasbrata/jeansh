/// Settings › Agents › Hooks per host: what Jeansh added to each Agent mode
/// host's ~/.claude/settings.json, and the button that takes it out or puts it
/// in. A host is asked only over a connection that is already up.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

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

/// The hosts Agent mode is on for: the saved ones, and this computer once it
/// was used there. No secret is read and no connection made.
Future<List<HostProfile>> agentModeHosts() async {
  // Only what a list needs, which the secret store has no part in.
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
  return hosts.values.toList();
}

/// A part of Settings that asks each Agent mode host one thing: once, and only
/// while it is on screen, over a connection that is already up.
mixin AskPerHost<T extends StatefulWidget> on State<T> {
  /// Null until read.
  List<HostProfile>? hosts;

  /// Being asked or changed.
  final busy = <String>{};

  /// Asked since the section was last shown, or since they connected.
  final _asked = <String>{};

  /// Whether the page is on screen: a Settings tab stays built behind others.
  bool shown = false;
  int _reading = 0;
  ScrollPosition? _scroll;

  /// False where the part only counts, which asks no host.
  bool get asks => true;

  /// What is known of [hosts] with no host asked.
  Future<void> readKnown(List<HostProfile> hosts) async {}

  /// Asks [host], inside [holding].
  Future<void> ask(HostProfile host, AgentCli cli);

  @override
  void initState() {
    super.initState();
    AgentWakeHooks.changes.addListener(read);
    HostRepository.saves.addListener(read);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A window that changes size can bring the part into view.
    MediaQuery.sizeOf(context);
    final scroll = Scrollable.maybeOf(context)?.position;
    if (scroll != _scroll) {
      _scroll?.removeListener(_askShown);
      _scroll = scroll?..addListener(_askShown);
    }
    final now = TickerMode.valuesOf(context).enabled;
    final came = now && !shown;
    shown = now;
    if (came) {
      _asked.clear();
      unawaited(read());
    } else {
      askLater();
    }
  }

  @override
  void dispose() {
    _scroll?.removeListener(_askShown);
    AgentWakeHooks.changes.removeListener(read);
    HostRepository.saves.removeListener(read);
    super.dispose();
  }

  Future<void> read() async {
    final reading = ++_reading;
    final found = await agentModeHosts();
    await readKnown(found);
    if (!mounted || reading != _reading) return;
    setState(() => hosts = found);
    for (final host in found) {
      // Asked again when it is back.
      if (AgentWakeHooks.cliFor(host.id) == null) _asked.remove(host.id);
    }
    askLater();
  }

  /// Asks what is due once the part is laid out.
  void askLater() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _askShown())
      ..ensureVisualUpdate();
  }

  bool get _inView {
    final box = context.findRenderObject();
    final scroll = _scroll;
    if (box is! RenderBox || !box.hasSize || scroll == null) return true;
    final port = RenderAbstractViewport.maybeOf(box);
    if (port == null) return true;
    final top = port.getOffsetToReveal(box, 0).offset - scroll.pixels;
    return top < scroll.viewportDimension && top + box.size.height > 0;
  }

  void _askShown() {
    if (!mounted || !shown || !asks || !_inView) return;
    for (final host in hosts ?? const <HostProfile>[]) {
      final cli = AgentWakeHooks.cliFor(host.id);
      if (cli != null && !busy.contains(host.id) && _asked.add(host.id)) {
        unawaited(ask(host, cli));
      }
    }
  }

  /// Runs [work] with [host] busy. One that reconnected meanwhile was skipped
  /// as busy and is asked again after: the old answer is not its own.
  Future<void> holding(HostProfile host, Future<void> Function() work) async {
    setState(() => busy.add(host.id));
    try {
      await work();
    } finally {
      if (mounted) {
        setState(() => busy.remove(host.id));
        if (!_asked.contains(host.id)) askLater();
      }
    }
  }
}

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

class _HooksState extends State<_Hooks> with AskPerHost<_Hooks> {
  /// Whether each had the hooks when last heard; null when never.
  final _installed = <String, bool?>{};
  final _failed = <String, String>{};

  @override
  bool get asks => !widget.summary;

  @override
  void didUpdateWidget(_Hooks old) {
    super.didUpdateWidget(old);
    // A window made wide turns the count into the list, which asks.
    if (old.summary && !widget.summary) askLater();
  }

  @override
  Future<void> readKnown(List<HostProfile> hosts) async {
    final installed = {
      for (final h in hosts) h.id: await AgentWakeHooks.lastKnown(h.id),
    };
    _installed
      ..clear()
      ..addAll(installed);
  }

  @override
  Future<void> ask(HostProfile host, AgentCli cli) => holding(host, () async {
    setState(() => _failed.remove(host.id));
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
      if (why != null) _failed[host.id] = why;
    });
    // Behind another tab it waits on the row.
    if (why != null && shown) {
      showToast(
        context,
        '${host.displayName}: $why',
        type: TuiToastType.warning,
        logAs: 'wake hooks',
      );
    }
  });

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
    await holding(host, () async {
      setState(() => _failed.remove(host.id));
      final why = await changeWakeHooks(
        context,
        cli,
        host.id,
        install: install,
      );
      if (!mounted) return;
      setState(() {
        if (why != null) _failed[host.id] = why;
      });
    });
  }

  Widget _row(BuildContext context, HostProfile host) {
    final p = TermulThemeData.of(context).palette;
    final installed = _installed[host.id];
    final connected = AgentWakeHooks.cliFor(host.id) != null;
    final asking = busy.contains(host.id);
    final failed = _failed[host.id];
    final said = [
      if (installed != null) installed ? 'hook installed' : 'not installed',
      if (!connected) 'connect to check' else if (asking) 'checking…',
    ].join(' · ');
    final remove = installed ?? false;
    final label = remove ? 'Remove' : 'Install';
    return TuiHostRow(
      key: ValueKey('hook-host:${host.id}'),
      name: host.displayName,
      status: said,
      statusTone: installed == true && connected
          ? TuiTextTone.green
          : TuiTextTone.dim,
      error: failed,
      busy: asking,
      stacked: widget.phone,
      control: TermulTextAction(
        key: ValueKey('hook-button:${host.id}'),
        label: label,
        text: label,
        color: remove ? p.red : p.accent,
        onTap: connected && !asking && installed != null
            ? () => _change(host, install: !remove)
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final hosts = this.hosts;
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
