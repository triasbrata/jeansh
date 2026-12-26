import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../db/db_session.dart';
import '../db/safety/safety_settings.dart' show DbEnvironment;
import '../models/host_profile.dart';
import '../models/profile.dart';
import '../session/session_manager.dart';
import '../telemetry/tap_log.dart';
import 'db_editor_page.dart' show DbBadge;
import 'os_icon.dart';
import 'right_click.dart';
import 'tui.dart';
import 'v2/profile_bar.dart' show ProfileColourLook;

/// What the Hosts page says at [hour] of the day.
String greeting(int hour) => hour < 12
    ? 'Good morning'
    : hour < 18
    ? 'Good afternoon'
    : 'Good evening';

/// What `ssh` takes to reach [host] from a terminal, through its jump hosts.
String sshCommand(HostProfile host, List<HostProfile> hosts) {
  String word(String s) => RegExp(r'^[A-Za-z0-9._@:%+=,/-]+$').hasMatch(s)
      ? s
      : "'${s.replaceAll("'", r"'\''")}'";
  String at(HostProfile h) =>
      '${h.username}@${h.host}${h.port == 22 ? '' : ':${h.port}'}';
  final jumps = <String>[];
  final seen = {host.id};
  var next = host.jumpHostId;
  while (next.isNotEmpty && seen.add(next)) {
    final jump = hosts.where((h) => h.id == next).firstOrNull;
    if (jump == null) break;
    jumps.insert(0, at(jump));
    next = jump.jumpHostId;
  }
  return [
    'ssh',
    if (host.port != 22) '-p ${host.port}',
    if (jumps.isNotEmpty) '-J ${word(jumps.join(','))}',
    word('${host.username}@${host.host}'),
  ].join(' ');
}

/// A host card's colour: the one chosen for it, else its environment's from
/// the theme's own.
Color _cardColor(
  ProfileColour? chosen,
  HostEnvironment? env,
  TermulPalette p,
) =>
    chosen?.color ??
    switch (env) {
      HostEnvironment.dev => p.accent,
      HostEnvironment.staging => p.blue,
      HostEnvironment.production => p.red,
      null => p.muted,
    };

/// The search field where ⌘P is there to do the searching.
class HostsSearchField extends StatelessWidget {
  const HostsSearchField({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    final chord = defaultTargetPlatform == TargetPlatform.macOS
        ? '⌘P'
        : 'Ctrl+P';
    return Semantics(
      container: true,
      button: true,
      label: 'Search hosts, sessions and agents',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        key: const ValueKey('hosts-search'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: p.panel,
            border: Border.all(color: p.border),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(Icons.search, size: 18, color: p.dim),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Search hosts, sessions and agents',
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium!.copyWith(color: p.dim),
                ),
              ),
              Text(
                chord,
                style: theme.textTheme.labelSmall!.copyWith(color: p.dim),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A row that leads somewhere: a shortcut, or something opened lately.
class HostsLink extends StatelessWidget {
  const HostsLink({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.trailing,
    this.logName,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? trailing;
  final VoidCallback onTap;

  /// For a title that names a host or a database, which the log never holds.
  final String? logName;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    void tap() {
      logTap(context, logName ?? title, 'row');
      onTap();
    }

    final row = Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: p.surface,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: tap,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(icon, size: 20, color: p.accent),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium!.copyWith(
                          color: p.text,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall!.copyWith(
                          color: p.dim,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (trailing case final trailing?)
                  Text(
                    trailing,
                    style: theme.textTheme.labelSmall!.copyWith(
                      color: trailing == 'Connected' ? p.green : p.dim,
                    ),
                  )
                else
                  Icon(Icons.chevron_right, size: 18, color: p.dim),
              ],
            ),
          ),
        ),
      ),
    );
    // A shortcut is named for where it goes, with nothing of the line under
    // it: the name the header's icons had.
    return logName != null
        ? Semantics(container: true, child: row)
        : TuiTooltip(
            message: title,
            child: Semantics(
              container: true,
              button: true,
              label: title,
              excludeSemantics: true,
              onTap: tap,
              child: row,
            ),
          );
  }
}

/// How a [HomeRow] is drawn.
enum HomeRowStyle { card, line, shell, database }

/// One thing on the Hosts page that opens: a host as a card in its
/// environment's colour (a line with a bar of it on a phone), a database as
/// termul's connection card, or a shell on this machine.
class HomeRow extends StatelessWidget {
  const HomeRow._({
    required this.style,
    required this.title,
    required this.endpoint,
    required this.status,
    required this.verb,
    required this.onOpen,
    this.badge,
    this.live = false,
    this.menu = const [],
    this.connection,
    this.environment,
    this.spaceColour,
    this.onButton,
    this.onAgentMode,
  });

  /// A saved host.
  factory HomeRow.host({
    required HostProfile host,
    required bool compact,
    required int sessionCount,
    required int activeCount,
    required VoidCallback onOpen,
    required VoidCallback onEdit,
    required VoidCallback onDuplicate,
    required VoidCallback onCopyCommand,
    required VoidCallback onDelete,
    required VoidCallback onCloseSessions,
    VoidCallback? onShow,
    VoidCallback? onAttach,
    VoidCallback? onWake,
    VoidCallback? onOpenTerminal,
    DateTime? lastUsed,
  }) {
    final auth = switch (host.authMethod) {
      SshAuthMethod.password => 'password',
      SshAuthMethod.privateKey => 'key',
      SshAuthMethod.tailscale => 'tailscale',
    };
    return HomeRow._(
      style: compact ? HomeRowStyle.line : HomeRowStyle.card,
      title: host.displayName,
      endpoint: host.target,
      status: switch (activeCount) {
        0 when lastUsed != null =>
          'Last used ${sinceLabel(DateTime.now(), lastUsed)}',
        0 => [auth, if (host.useTmux) 'tmux'].join(' · '),
        1 => ['Connected', if (host.useTmux) 'tmux'].join(' · '),
        _ => '$activeCount active sessions',
      },
      live: activeCount > 0,
      verb: onShow != null ? 'Open' : 'Connect',
      onOpen: onOpen,
      // With agents, the tap is theirs and this button the plain terminal.
      onButton: onShow ?? onOpenTerminal ?? onOpen,
      onAgentMode: onOpenTerminal == null ? null : onOpen,
      environment: host.environment,
      spaceColour: host.spaceColour,
      // termul's badge, the version under it, and its corner mark while a
      // session is up. Always a line's room for the version, so every name
      // starts as high.
      badge: OsBadge(
        host.os,
        version: host.os?.version ?? '',
        active: activeCount > 0,
      ),
      menu: [
        if (onOpenTerminal != null) ...[
          ('Open agents', onOpen),
          ('Open terminal', onOpenTerminal),
        ],
        if (sessionCount > 0)
          (
            sessionCount == 1
                ? 'Close session'
                : 'Close $sessionCount sessions',
            onCloseSessions,
          ),
        if (onAttach != null) ('Resume session…', onAttach),
        if (onWake != null) ('Wake', onWake),
        ('Edit', onEdit),
        ('Duplicate', onDuplicate),
        ('Copy SSH command', onCopyCommand),
        ('Delete', onDelete),
      ],
    );
  }

  /// A saved database.
  factory HomeRow.database({
    required DbConnection db,
    required HostProfile? host,
    required VoidCallback onOpen,
    required VoidCallback onEdit,
    required VoidCallback onDelete,
    DateTime? lastUsed,
    DateTime? now,
  }) {
    final safety = db.safety;
    final guarded =
        safety.env != DbEnvironment.none || safety.readOnly || safety.level > 1;
    return HomeRow._(
      style: HomeRowStyle.database,
      title: db.displayName(host),
      endpoint: '${db.kind.label} · ${db.summary}',
      status:
          '${db.direct ? 'from $thisMachine' : 'via ${db.hostName(host)}'}'
          '${lastUsed == null ? '' : ' · last used ${sinceLabel(now ?? DateTime.now(), lastUsed)}'}',
      verb: 'open',
      onOpen: onOpen,
      badge: DbBadge(db.kind),
      menu: [('Edit', onEdit), ('Delete', onDelete)],
      connection: (
        envLabel: safety.env == DbEnvironment.none ? null : safety.env.label,
        envColor: safety.env.color,
        safety: guarded
            ? 'safe mode ${safety.level}${safety.readOnly ? ' · read-only' : ''}'
            : null,
      ),
    );
  }

  /// This machine's own shell, or a WSL distro's: no address, no
  /// credentials and nothing to edit. It counts the shells open on it, and a
  /// tap opens another — the tab strip is the way back to the ones up.
  factory HomeRow.local({
    required List<LiveSession> sessions,
    required VoidCallback onOpen,
    String title = 'Local shell',
    String idle = 'A shell on this machine',
    VoidCallback? onResume,
    VoidCallback? onAgent,
  }) => HomeRow._(
    style: HomeRowStyle.shell,
    title: title,
    endpoint: idle,
    status: sessions.isEmpty ? '' : '${sessions.length} open',
    live: sessions.isNotEmpty,
    verb: 'open',
    onOpen: onOpen,
    menu: [
      if (onAgent != null) ('Agent mode', onAgent),
      if (onResume != null) ('Resume session…', onResume),
    ],
  );

  final HomeRowStyle style;
  final String title;
  final String endpoint;
  final String status;
  final String verb;
  final VoidCallback onOpen;
  final Widget? badge;
  final HostEnvironment? environment;
  final ProfileColour? spaceColour;

  /// A host card's first button, and the agents beside it where it has them.
  final VoidCallback? onButton;
  final VoidCallback? onAgentMode;

  /// A database's environment and how it is guarded: drawn as termul's
  /// connection card; null for a host.
  final ({String? envLabel, Color? envColor, String? safety})? connection;

  /// Something of it is running.
  final bool live;
  final List<(String, VoidCallback)> menu;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    final small = theme.textTheme.labelSmall!;

    List<TuiMenuEntry<VoidCallback>> entries() => [
      for (final (label, onTap) in menu)
        menuAction(label, onTap, destructive: label == 'Delete'),
    ];

    final more = menu.isEmpty
        ? null
        : MenuButton<VoidCallback>(
            // Material's word for it, which an e2e flow taps.
            tooltip: 'Show menu',
            onSelected: (onTap) => onTap(),
            entries: entries(),
          );

    final name = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleMedium!.copyWith(
        color: p.text,
        fontWeight: FontWeight.w700,
      ),
    );
    // Not in capitals: it carries the login, and a username is
    // case-sensitive.
    final where = Text(
      endpoint,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small.copyWith(color: p.dim),
    );
    final how = Row(
      children: [
        if (live) ...[
          Icon(Icons.circle, size: 8, color: p.green),
          const SizedBox(width: 6),
        ],
        Expanded(
          child: Text(
            status,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: small.copyWith(color: live ? p.green : p.dim),
          ),
        ),
      ],
    );

    final env = _cardColor(spaceColour, environment, p);
    final Widget body = switch (style) {
      HomeRowStyle.database => Padding(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            badge!,
            const SizedBox(width: 16),
            Expanded(
              child: TuiConnectionCard(
                title: title,
                endpoint: endpoint,
                status: status,
                verb: verb,
                envLabel: connection!.envLabel,
                envColor: connection!.envColor,
                safety: connection!.safety,
                live: live,
              ),
            ),
            ?more,
          ],
        ),
      ),
      HomeRowStyle.card => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [env, Color.lerp(env, p.panel, 0.55)!],
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                badge!,
                const Spacer(),
                if (environment case final environment?)
                  Container(
                    margin: const EdgeInsets.only(top: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: p.panel,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      environment.name.toUpperCase(),
                      style: small.copyWith(
                        color: p.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ?more,
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                name,
                const SizedBox(height: 2),
                where,
                const SizedBox(height: 8),
                how,
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        container: true,
                        child: TuiButton(
                          key: const ValueKey('host-connect'),
                          label: verb,
                          logName: verb,
                          centered: true,
                          onPressed: onButton,
                        ),
                      ),
                    ),
                    if (onAgentMode != null) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: Semantics(
                          container: true,
                          child: TuiButton(
                            key: const ValueKey('host-agent'),
                            label: 'Agent mode',
                            logName: 'Agent mode',
                            variant: TuiButtonVariant.secondary,
                            centered: true,
                            onPressed: onAgentMode,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      HomeRowStyle.line => DecoratedBox(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: env, width: 4)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              badge!,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    name,
                    where,
                    const SizedBox(height: 4),
                    how,
                    if (environment case final environment?)
                      Text(
                        environment.name.toUpperCase(),
                        style: small.copyWith(
                          color: env,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ),
              ?more,
            ],
          ),
        ),
      ),
      HomeRowStyle.shell => Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        child: Row(
          children: [
            Icon(Icons.terminal, size: 20, color: p.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [name, where, if (status.isNotEmpty) how],
              ),
            ),
            ?more,
          ],
        ),
      ),
    };

    final radius = BorderRadius.circular(10);
    // A node of its own: an InkWell makes none, so its label and tap merged
    // into the grid line's node, a tablet's whole width, and a tap at that
    // node's centre, where Maestro and a screen reader tap, landed beside
    // the card and opened nothing.
    return Padding(
      padding: EdgeInsets.only(bottom: style == HomeRowStyle.shell ? 8 : 0),
      child: Semantics(
        container: true,
        child: Material(
          color: p.surface,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onOpen,
            // A phone's way to the same menu as the ⋮'s, and a right-click's.
            onLongPress: menu.isEmpty
                ? null
                : () {
                    final box = context.findRenderObject() as RenderBox;
                    showActionsAt(
                      context,
                      box.localToGlobal(box.size.center(Offset.zero)),
                      entries(),
                    );
                  },
            // The ⋮'s menu, which a right-click opens too, at the pointer.
            onSecondaryTapUp: menu.isEmpty
                ? null
                : rightClick((at) => showActionsAt(context, at, entries())),
            child: body,
          ),
        ),
      ),
    );
  }
}

/// A fresh install's page: nothing yet, and the two ways to have something.
class HostsEmpty extends StatelessWidget {
  const HostsEmpty({super.key, required this.onHost, required this.onDatabase});

  final VoidCallback onHost;
  final VoidCallback onDatabase;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: p.surface,
        border: Border.all(color: p.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Icon(Icons.dns_outlined, size: 32, color: p.accent),
          const SizedBox(height: 10),
          Text(
            'No hosts yet',
            style: theme.textTheme.titleMedium!.copyWith(
              color: p.text,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Add a server to connect over SSH with a password, a private key '
            'or Tailscale.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium!.copyWith(
              color: p.muted,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              Semantics(
                container: true,
                child: TuiButton(
                  label: 'Add host',
                  logName: 'Add host',
                  onPressed: onHost,
                ),
              ),
              Semantics(
                container: true,
                child: TuiButton(
                  label: 'Add database',
                  logName: 'Add database',
                  variant: TuiButtonVariant.secondary,
                  onPressed: onDatabase,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
