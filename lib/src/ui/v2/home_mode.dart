import 'package:flutter/material.dart';

import '../../session/session_manager.dart';
import '../tabs_shell.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_tooltip.dart';
import 'sidebar_row.dart';

/// The sidebar's Home: the hosts dashboard, and the open tabs that are not
/// shells.
class HomeMode extends StatelessWidget {
  const HomeMode({
    super.key,
    required this.sessions,
    required this.tabs,
    required this.noHosts,
    required this.onAddHost,
  });

  final SessionManager sessions;
  final TabsShellController tabs;

  /// The profile showing has no host saved.
  final bool noHosts;
  final VoidCallback onAddHost;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final all = shellTabs(sessions);
    final others = [
      for (final tab in all)
        if (!tab.terminal) tab,
    ];
    return ListView(
      padding: const EdgeInsets.only(top: 8),
      children: [
        if (noHosts)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'No workspace yet',
                  style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  'Add a host, then create a workspace on it.',
                  style: text.bodySmall!.copyWith(color: p.dim),
                ),
                const SizedBox(height: 10),
                TuiButton(
                  label: 'Add host',
                  logName: 'Add host',
                  onPressed: onAddHost,
                ),
              ],
            ),
          ),
        SidebarRow(
          label: 'Hosts',
          icon: Icons.dns_outlined,
          logName: 'Hosts',
          // A plain shell on a host is under Hosts too.
          selected: all.every((tab) => !tab.active || tab.terminal),
          onTap: () => sessions.select(null),
        ),
        if (others.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 14, 8, 4),
            child: Text(
              'Open tabs',
              style: text.bodySmall!.copyWith(
                color: p.muted,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          for (final tab in others)
            Stack(
              key: ValueKey(tab.id),
              alignment: Alignment.centerRight,
              children: [
                SidebarRow(
                  label: tab.label,
                  icon: tab.icon,
                  // Room for the close button, so a long name stops short.
                  mark: '     ',
                  logName: 'Open tab',
                  selected: tab.active,
                  onTap: tab.select,
                ),
                TuiIconButton(
                  icon: '×',
                  data: Icons.close,
                  color: p.dim,
                  iconSize: 13,
                  size: 28,
                  tooltip: 'Close ${tab.label}',
                  onPressed: () => tabs.close(tab.id),
                ),
              ],
            ),
        ],
      ],
    );
  }
}
