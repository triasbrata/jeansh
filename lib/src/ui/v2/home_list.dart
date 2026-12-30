import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../data/profile_store.dart';
import '../../models/host_profile.dart';
import '../../session/local_transport.dart' show isLocalHostId, wslDistroOf;
import '../../session/session_manager.dart';
import '../right_click.dart';
import '../tabs_shell.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_menu.dart';
import 'home_mode.dart';
import 'home_store.dart';
import 'open_tabs.dart';
import 'sidebar_row.dart';

/// The sidebar on Home: the machines, each with how it stands, then the
/// databases. With nothing of a kind saved, the row that adds one.
class HomeList extends StatelessWidget {
  const HomeList({
    super.key,
    required this.store,
    required this.sessions,
    required this.noHosts,
    required this.onAddHost,
    required this.onOpenMachine,
    required this.machineMenu,
    required this.databases,
    required this.changes,
    this.tabs,
  });

  final HomeStore store;
  final SessionManager sessions;

  /// The profile showing has no host saved.
  final bool noHosts;
  final VoidCallback onAddHost;

  /// Moves the sidebar to the machine.
  final void Function(HostProfile host) onOpenMachine;
  final List<TuiMenuEntry<VoidCallback>> Function(HostProfile host) machineMenu;

  /// The Databases section, its caption with it.
  final Widget Function(BuildContext context, SidebarTabs? open) databases;

  /// What [databases] is built again for.
  final Listenable changes;

  /// Set where the sidebar lists the window's tabs, the strip showing none.
  final TabsShellController? tabs;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, sessions, profileStore, changes]),
    builder: (context, _) {
      final open = tabs == null ? null : SidebarTabs(sessions, tabs!);
      // Before Open, which lists the tabs these rows do not stand for.
      final databaseRows = databases(context, open);
      return ListView(
        key: const PageStorageKey('home-rows'),
        padding: const EdgeInsets.only(top: 8),
        // Every row built: the strip's name scrolls to the tab's own.
        scrollCacheExtent: const ScrollCacheExtent.pixels(10000),
        children: [
          ?open?.section(),
          SidebarSection(
            'Machines',
            add: noHosts ? null : 'Add host',
            onAdd: onAddHost,
          ),
          for (final host in store.machines) _machine(context, host),
          if (noHosts)
            SidebarRow(
              label: 'Add host',
              icon: Icons.add,
              logName: 'Add host',
              onTap: onAddHost,
            ),
          databaseRows,
        ],
      );
    },
  );

  Widget _machine(BuildContext context, HostProfile host) {
    final (text, dot) = _standing(TermulThemeData.of(context).palette, host);
    void menu(Offset at) => unawaited(
      showActionsAt(context, at, [
        TuiMenuItem(
          value: () => onOpenMachine(host),
          label: 'Open',
          logName: 'Open machine',
        ),
        ...machineMenu(host),
      ]),
    );
    return GestureDetector(
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      onLongPressStart: (d) => menu(d.globalPosition),
      child: SidebarRow(
        key: ValueKey('machine:${host.id}'),
        label: host.displayName,
        icon: isLocalHostId(host.id)
            ? Icons.desktop_windows_outlined
            : Icons.dns_outlined,
        bold: true,
        subtitle: SidebarStatus(text, dot: dot),
        logName: 'Machine',
        onTap: () => onOpenMachine(host),
      ),
    );
  }

  /// The machine's status line and its dot, by what the app has open to it:
  /// nothing is asked of the host for it.
  (String, Color) _standing(TermulPalette p, HostProfile host) {
    if (store.connectingTo(host.id)) return ('Connecting…', p.dim);
    if (store.countsOf(host.id) case final counts?) {
      return agentStanding(p, counts);
    }
    if (isLocalHostId(host.id)) {
      final system = wslDistroOf(host.id) != null
          ? 'WSL'
          : switch (defaultTargetPlatform) {
              TargetPlatform.macOS => 'macOS',
              TargetPlatform.windows => 'Windows',
              _ => 'Linux',
            };
      return ('$system · local', p.green);
    }
    return sessions.sessionsFor(host.id).any((s) => s.isConnected)
        ? ('Connected', p.green)
        : ('Not connected', p.dim);
  }
}

/// How a connected machine's agents stand, as the sidebar and the Home page
/// both say it.
(String, Color) agentStanding(
  TermulPalette p,
  ({int agents, int working, int needsYou}) counts,
) {
  final (:agents, :working, :needsYou) = counts;
  String count(int n) => '$n agent${n == 1 ? '' : 's'}';
  if (needsYou > 0) {
    final need = needsYou == 1 ? 'needs' : 'need';
    return ('${count(agents)} · $needsYou $need you', p.yellow);
  }
  if (working > 0) return ('${count(working)} working', p.green);
  return (agents == 0 ? 'Connected' : count(agents), p.green);
}
