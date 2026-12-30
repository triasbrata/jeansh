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
import 'settings_page.dart' show nerdFontFamily;
import 'right_click.dart';
import 'tui.dart';
import 'v2/profile_bar.dart' show ProfileColourLook;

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

/// The search field where ⌘K is there to do the searching.
class HostsSearchField extends StatelessWidget {
  const HostsSearchField({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    final chord = defaultTargetPlatform == TargetPlatform.macOS
        ? '⌘K'
        : 'Ctrl+K';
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
    this.live = false,
    this.menu,
    this.onLongPress,
    this.onSecondaryTapUp,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? trailing;
  final VoidCallback onTap;

  /// For a title that names a host or a database, which the log never holds.
  final String? logName;

  /// Something of it is running: [trailing] in the green of a session up.
  final bool live;

  /// Its ⋮, before the chevron, and what else opens it.
  final Widget? menu;
  final VoidCallback? onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;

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
          onLongPress: onLongPress,
          onSecondaryTapUp: onSecondaryTapUp,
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
                ?menu,
                if (trailing case final trailing?)
                  Text(
                    trailing,
                    style: theme.textTheme.labelSmall!.copyWith(
                      color: live || trailing == 'Connected' ? p.green : p.dim,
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
enum HomeRowStyle { card, line, shell, database, open }

/// One thing on the Home page that opens: a machine as a card in its
/// colour (a line with a bar of it on a phone), a database as a short row
/// (termul's connection card on a phone), or a shell on this machine.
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
    this.statusColor,
    this.running = false,
    this.dimmed = false,
    this.environmentBadge,
    this.glyph,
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
    (String, Color?)? standing,
  }) {
    // What the sidebar knows of the machine goes before what the tabs do.
    final (status, color) =
        standing ??
        switch (activeCount) {
          0 when lastUsed != null => (
            'Last used ${sinceLabel(DateTime.now(), lastUsed)}',
            null,
          ),
          0 => ('Not connected', null),
          1 => (['Connected', if (host.useTmux) 'tmux'].join(' · '), null),
          _ => ('$activeCount active sessions', null),
        };
    final live = activeCount > 0 || color != null;
    final system = host.os?.family;
    return HomeRow._(
      style: compact ? HomeRowStyle.line : HomeRowStyle.card,
      title: host.displayName,
      endpoint: compact || system == null
          ? host.target
          : '$system · ${host.target}',
      status: status,
      statusColor: color,
      running: standing == null && activeCount > 0,
      live: live,
      dimmed: standing == null && activeCount == 0 && lastUsed == null,
      environmentBadge: switch (host.environment) {
        HostEnvironment.production => 'PROD',
        final env? => env.name.toUpperCase(),
        null => null,
      },
      glyph: osLogo(host.os)?.glyph,
      verb: onShow != null || color != null ? 'Open' : 'Connect',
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
    bool compact = false,
  }) {
    final safety = db.safety;
    final guarded =
        safety.env != DbEnvironment.none || safety.readOnly || safety.level > 1;
    final from = db.direct ? 'from $thisMachine' : 'via ${db.hostName(host)}';
    return HomeRow._(
      style: compact ? HomeRowStyle.database : HomeRowStyle.open,
      title: db.displayName(host),
      // A database file is on its host; the rest are reached through one.
      endpoint: compact
          ? '${db.kind.label} · ${db.summary}'
          : db.kind == DbKind.sqlite
          ? '${db.kind.label} · on ${db.hostName(host)}'
          : '${db.kind.label} · $from',
      status:
          '$from'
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
    String title = 'This machine',
    String idle = 'A shell on this machine',
    VoidCallback? onResume,
    VoidCallback? onAgent,
    bool card = false,
    (String, Color?)? standing,
  }) {
    final open = sessions.isEmpty ? '' : '${sessions.length} open';
    return HomeRow._(
      style: card ? HomeRowStyle.card : HomeRowStyle.shell,
      title: title,
      endpoint: idle,
      status: standing?.$1 ?? open,
      statusColor: standing?.$2,
      running: standing == null && sessions.isNotEmpty,
      live: card || sessions.isNotEmpty,
      verb: card ? 'Open' : 'open',
      onOpen: onOpen,
      onButton: onOpen,
      onAgentMode: onAgent,
      environment: card ? HostEnvironment.dev : null,
      environmentBadge: card ? 'LOCAL' : null,
      menu: [
        if (onAgent != null) ('Agent mode', onAgent),
        if (onResume != null) ('Resume session…', onResume),
      ],
    );
  }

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

  /// A machine card's own: the status's ink, its faded band, its badge and
  /// its mark.
  final Color? statusColor;

  /// With no [statusColor], the status is in the green of a session up.
  final bool running;
  final bool dimmed;
  final String? environmentBadge;
  final int? glyph;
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
    final ink = statusColor ?? (running ? p.green : null);
    final how = Row(
      children: [
        if (ink != null) ...[
          Icon(Icons.circle, size: 8, color: ink),
          const SizedBox(width: 6),
        ],
        Expanded(
          child: Text(
            status,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: small.copyWith(color: ink ?? p.dim),
          ),
        ),
      ],
    );

    final env = _cardColor(spaceColour, environment, p);
    // A phone's way to the same menu as the ⋮'s, and a right-click's.
    final longPress = menu.isEmpty
        ? null
        : () {
            final box = context.findRenderObject() as RenderBox;
            showActionsAt(
              context,
              box.localToGlobal(box.size.center(Offset.zero)),
              entries(),
            );
          };
    // The ⋮'s menu, which a right-click opens too, at the pointer.
    final secondary = menu.isEmpty
        ? null
        : rightClick((at) => showActionsAt(context, at, entries()));

    if (style == HomeRowStyle.card) {
      return TuiMachineCard(
        name: title,
        detail: endpoint,
        status: status,
        statusColor: ink,
        band: env,
        dimmed: dimmed,
        badge: environmentBadge,
        live: live,
        glyph: glyph,
        glyphFont: nerdFontFamily,
        verb: verb,
        onVerb: onButton,
        onAgentMode: onAgentMode,
        menu: entries(),
        onTap: onOpen,
        onLongPress: longPress,
        onSecondaryTapUp: secondary,
      );
    }
    if (style == HomeRowStyle.open) {
      final card = connection!;
      return TuiOpenRow(
        icon: Icons.storage_outlined,
        title: title,
        detail: endpoint,
        mark: card.envLabel?.toUpperCase(),
        markColor: card.envColor,
        note: card.safety,
        menu: more,
        onTap: onOpen,
        onLongPress: longPress,
        onSecondaryTapUp: secondary,
      );
    }

    if (style == HomeRowStyle.shell) {
      return HostsLink(
        icon: Icons.terminal,
        title: title,
        subtitle: endpoint,
        trailing: status.isEmpty ? null : status,
        live: running,
        // Not its title: a distro's name is the user's.
        logName: 'row',
        menu: more,
        onTap: onOpen,
        onLongPress: longPress,
        onSecondaryTapUp: secondary,
      );
    }

    final Widget body = switch (style) {
      HomeRowStyle.card ||
      HomeRowStyle.open ||
      HomeRowStyle.shell => const SizedBox.shrink(),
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
    };

    final radius = BorderRadius.circular(10);
    // A node of its own: an InkWell makes none, so its label and tap merged
    // into the grid line's node, a tablet's whole width, and a tap at that
    // node's centre, where Maestro and a screen reader tap, landed beside
    // the card and opened nothing.
    return Semantics(
      container: true,
      child: Material(
        color: p.surface,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          onLongPress: longPress,
          onSecondaryTapUp: secondary,
          child: body,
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
