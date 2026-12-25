import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_name.dart';
import '../data/profile_store.dart';
import '../data/host_repository.dart';
import '../data/known_host_store.dart';
import '../data/secret_store.dart';
import '../db/db_session.dart';
import '../db/history/last_used.dart';
import '../db/history/query_history.dart';
import '../models/host_profile.dart';
import '../net/wol.dart';
import '../platform.dart';
import '../session/local_transport.dart';
import '../session/port_forwards.dart';
import '../session/session_log.dart';
import '../session/session_manager.dart';
import 'connect_sheet.dart';
import 'db_editor_page.dart';
import 'host_edit_page.dart';
import 'hosts_cards.dart';
import 'known_hosts_page.dart';
import 'logs_page.dart';
import 'port_forwarding_page.dart';
import 'settings_page.dart';
import 'text_size_control.dart';
import 'toast.dart';
import 'tui.dart';
import 'update_dialog.dart';
import 'v2/shell_scope.dart';

export 'hosts_cards.dart' show HomeRow, sshCommand;

class HostsPage extends StatefulWidget {
  const HostsPage({
    super.key,
    required this.repository,
    required this.secrets,
    required this.sessions,
    required this.onOpenHost,
    this.onOpenHostTerminal,
    this.onOpenLocal,
    this.onOpenLocalAgent,
    this.onOpenWsl,
    this.onResumeLocal,
    this.onResumeWsl,
    this.findWslDistros = wslDistros,
    this.wake = const WakeHooks(),
  });

  final HostRepository repository;
  final SecretStore secrets;
  final SessionManager sessions;

  /// Opens another session on the host, even one that already has some — the
  /// tab strip is how you get back to those.
  final Future<void> Function(String hostId) onOpenHost;

  /// The plain SSH terminal of a host that has Agent mode on, which a tap on
  /// it opens as agents. Null: no second choice is offered.
  final Future<void> Function(String hostId)? onOpenHostTerminal;

  /// Opens a shell on this machine — see `LocalTransport`. Null where there
  /// can be no such thing, which is every build but the desktop ones, and the
  /// card for it is then not drawn.
  final Future<void> Function()? onOpenLocal;

  /// Opens Agent mode on this machine (issue #516): the Local card's
  /// "Agent mode". Null where it cannot be, and the entry is then not drawn.
  final Future<void> Function()? onOpenLocalAgent;

  /// Opens a shell in one of [findWslDistros]'s distros, each of which gets a
  /// card beside the local shell's. Only the Windows build hands one over.
  final Future<void> Function(String distro)? onOpenWsl;

  /// Resume session… on this machine's own shell, and on a WSL distro's: the
  /// tmux sessions already running there, one picked and joined in a tab with
  /// no new session made first. Null leaves the item off.
  final Future<void> Function()? onResumeLocal;
  final Future<void> Function(String distro)? onResumeWsl;

  /// The WSL distros to draw cards for: [wslDistros], which finds none
  /// anywhere but Windows, unless a test brings its own.
  final Future<List<String>> Function() findWslDistros;

  /// Wake-on-LAN's world: a test's stand-in.
  final WakeHooks wake;

  @override
  State<HostsPage> createState() => _HostsPageState();
}

class _HostsPageState extends State<HostsPage> {
  /// Whether this build can open a shell on the machine it runs on, and so
  /// whether Home shows a card for one. Both halves matter: only a desktop
  /// has a shell to open, and only a caller that handed [HostsPage.onOpenLocal]
  /// over can open it.
  bool get _local => isDesktop && widget.onOpenLocal != null;

  List<HostProfile>? _hosts;
  List<DbConnection>? _databases;

  /// When each database was last sent a command, from the local history.
  var _lastUsed = <String, DateTime>{};

  /// Asked for once, as Home first shows: a distro installed while the app
  /// runs shows the next time it starts.
  List<String> _wsl = const [];

  /// How many host keys this profile trusts, for its shortcut.
  var _knownHosts = 0;

  /// What the hosts are filtered by, where the page has no ⌘P to search with.
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _reload();
    widget.sessions.addListener(_onSessionsChanged);
    profileStore.addListener(_onSessionsChanged);
    // The sidebar and the palette add and edit too.
    widget.repository.changes.addListener(_onSessionsChanged);
    databasesChanged.addListener(_onSessionsChanged);
    sessionLog.addListener(_redraw);
    portForwards.addListener(_redraw);
    _search.addListener(_redraw);
    if (_local && widget.onOpenWsl != null) {
      unawaited(
        widget.findWslDistros().then((distros) {
          if (mounted) setState(() => _wsl = distros);
        }),
      );
    }
  }

  @override
  void dispose() {
    widget.sessions.removeListener(_onSessionsChanged);
    profileStore.removeListener(_onSessionsChanged);
    widget.repository.changes.removeListener(_onSessionsChanged);
    databasesChanged.removeListener(_onSessionsChanged);
    sessionLog.removeListener(_redraw);
    portForwards.removeListener(_redraw);
    _search.dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  /// Re-read rather than just redrawn: a session can write into a saved host
  /// — the file tree saves its root there — and an Edit opened on the copy
  /// held here would then save the old root straight back.
  void _onSessionsChanged() {
    if (mounted) _reload();
  }

  Future<void> _reload() async {
    final hosts = await widget.repository.inProfile();
    final databases = [
      for (final db in await loadDatabases())
        if (profileStore.shows(db.profileId)) db,
    ];
    final used = databases.isEmpty ? const <String, DateTime>{} : await _used();
    var known = 0;
    try {
      known = (await KnownHostStore(profileStore.activeId).pins()).length;
    } on Object {
      // A store that cannot be read is only a count left at nothing.
    }
    if (!mounted) return;
    setState(() {
      _hosts = hosts;
      _databases = databases;
      _lastUsed = used;
      _knownHosts = known;
    });
  }

  /// The newest command's time for each connection; none where the history
  /// cannot be read.
  Future<Map<String, DateTime>> _used() async {
    try {
      final all = await PrefsQueryHistory().entries(limit: 1000);
      final out = await const DbLastUsed().all();
      for (final e in all) {
        // The later of the last open and the last command.
        final seen = out[e.connectionId];
        if (seen == null || e.at.isAfter(seen)) out[e.connectionId] = e.at;
      }
      return out;
    } on Object {
      return const {};
    }
  }

  Future<void> _openEditor({HostProfile? existing}) async {
    final saved = await Navigator.of(context).push<HostProfile>(
      MaterialPageRoute(
        builder: (_) => HostEditPage(
          repository: widget.repository,
          secrets: widget.secrets,
          existing: existing,
          notifyKeys: widget.sessions.notifyKeys,
        ),
      ),
    );
    // An open tab keeps the profile it was opened with; without this, a new
    // file tree root would wait for the tab to be closed and opened again.
    if (saved != null) widget.sessions.updateHost(saved);
    await _reload();
  }

  /// Copies [host] into a saved host of its own, so a variant of it needs no
  /// retyping. Every field the editor shows comes along — [HostProfile.copyWith]
  /// carries the whole profile, so one added later is not silently dropped —
  /// and so do the password, private key and passphrase, under the new id, for
  /// a copy that connects without the secret being typed again.
  ///
  /// What belongs to the original alone stays there: the copy is a new host,
  /// with no open session, no history of its own in the logs, and no
  /// notification key until it first connects, when it gets one of its own.
  Future<void> _duplicate(HostProfile host) async {
    final copy = host.copyWith(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      label: _copyName(host.displayName),
    );
    // Both lists in the same order, so a secret added to SecretKeys travels
    // with a duplicate too. Read and written, never logged or shown.
    // Not the `jeansh` secret: it is the host's, and a copy makes its own.
    final from = SecretKeys.allFor(host.id)
      ..remove(SecretKeys.openSecret(host.id));
    final to = SecretKeys.allFor(copy.id)
      ..remove(SecretKeys.openSecret(copy.id));
    for (var i = 0; i < from.length; i++) {
      await widget.secrets.write(to[i], await widget.secrets.read(from[i]));
    }
    await widget.repository.upsert(copy);
    await _reload();
  }

  /// `<name> (copy)`, or `(copy 2)` and on while that is taken — compared
  /// against what the cards show, so no two hosts on Home read alike.
  String _copyName(String name) {
    final taken = {
      for (final host in _hosts ?? const <HostProfile>[]) host.displayName,
    };
    for (var n = 1; ; n++) {
      final candidate = n == 1 ? '$name (copy)' : '$name (copy $n)';
      if (!taken.contains(candidate)) return candidate;
    }
  }

  Future<void> _copySshCommand(HostProfile host) async {
    await Clipboard.setData(
      ClipboardData(text: sshCommand(host, _hosts ?? const [])),
    );
    if (!mounted) return;
    showToast(context, 'SSH command copied', type: TuiToastType.success);
  }

  Future<void> _confirmDelete(HostProfile host) async {
    final confirmed = await showTuiConfirmDialog(
      context,
      title: 'delete host',
      message: 'Delete ${host.displayName}?',
      detail:
          'Every open session for this host is closed, its saved password or '
          'private key is removed from the device keystore, and its '
          'notification key is revoked.',
      confirmLabel: 'Delete',
      cancelLabel: 'Cancel',
    );

    if (confirmed != true) return;
    await widget.sessions.closeHost(host.id);
    // Not waited for: the relay may be slow or out of reach. The key goes to
    // no host from now on either way, and waits to be revoked until the
    // relay confirms.
    unawaited(widget.sessions.notifyKeys?.revoke(host.id));
    final remaining = await widget.repository.delete(host.id);
    // Another profile's host at the same address has pins of its own.
    await _offerToForgetKeys(host, [
      for (final other in remaining)
        if (other.profile == host.profile) other,
    ]);
    await _reload();
  }

  /// A deleted host leaves its trusted host keys behind, which would warn
  /// the day a new host takes the address; says so and offers to forget
  /// them. Keys a saved host still uses are not offered.
  Future<void> _offerToForgetKeys(
    HostProfile host,
    List<HostProfile> remaining,
  ) async {
    final store = KnownHostStore(host.profile);
    final pins = [
      for (final pin in await store.pinsFor(host))
        if (!remaining.any(
          (other) =>
              other.port == pin.port && other.addresses.contains(pin.host),
        ))
          pin,
    ];
    if (pins.isEmpty || !mounted) return;
    final addresses = {for (final pin in pins) pin.host}.join(', ');
    final forget = await showTuiConfirmDialog(
      context,
      title: 'known host',
      message: 'Forget its host key too?',
      detail:
          'The key of $addresses is still trusted. Forgetting it makes a '
          'new host at that address ask again; keeping it warns you if '
          'whatever answers there ever shows a different key.',
      confirmLabel: 'Forget',
      cancelLabel: 'Keep',
    );
    if (forget != true) return;
    for (final pin in {for (final pin in pins) (pin.host, pin.port)}) {
      await store.forget(pin.$1, pin.$2);
    }
  }

  /// The database editor, for a new one or [existing].
  Future<void> _editDatabase([DbConnection? existing]) async {
    final changed = await editDatabase(
      context,
      hosts: _hosts ?? const [],
      secrets: widget.secrets,
      existing: existing,
    );
    if (!changed) return;
    // What it connects to may have changed: its open tabs take the new
    // settings, or close where it is gone.
    if (existing != null) {
      final now = (await loadDatabases())
          .where((d) => d.id == existing.id)
          .firstOrNull;
      widget.sessions.databaseChanged(
        existing.id,
        now,
        hostName: now?.hostName(
          _hosts?.where((h) => h.id == now.hostId).firstOrNull,
        ),
      );
    }
    await _afterDatabaseChange();
  }

  Future<void> _deleteDatabase(DbConnection db) async {
    if (await deleteDatabase(context, db, widget.secrets)) {
      widget.sessions.databaseChanged(db.id, null);
      await _afterDatabaseChange();
    }
  }

  /// Re-reads the list, and closes the tab of a database no longer saved:
  /// it would only keep its connection open.
  Future<void> _afterDatabaseChange() async {
    await _reload();
    // Every profile's: one not showing keeps its tabs.
    final saved = {for (final db in await loadDatabases()) db.id};
    for (final tab in widget.sessions.dbTabs) {
      if (!saved.contains(tab.db.id)) widget.sessions.closeDb(tab);
    }
  }

  Future<void> _openPortForwarding() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PortForwardingPage(
          forwards: portForwards,
          repository: widget.repository,
          secrets: widget.secrets,
        ),
      ),
    );
    // A host made there belongs here too.
    await _reload();
  }

  /// Home's Wake: the packet and a word on it, or why not.
  Future<void> _wake(HostProfile host) async {
    final r = await wakeNow(host.displayName, host.wolMac, hooks: widget.wake);
    if (!mounted) return;
    showToast(
      context,
      r.message,
      type: r.sent ? TuiToastType.success : TuiToastType.warning,
    );
  }

  void _openPage(Widget Function(BuildContext) builder) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: builder));

  @override
  Widget build(BuildContext context) {
    final hosts = _hosts;
    final databases = _databases;
    return Scaffold(
      body: SafeArea(
        child: hosts == null || databases == null
            ? const Center(child: TuiSpinner())
            : LayoutBuilder(
                builder: (context, constraints) =>
                    _page(hosts, databases, constraints.maxWidth),
              ),
      ),
    );
  }

  /// The Hosts page: a greeting over how things stand, a search, the hosts as
  /// cards, then what ran last beside the ways to everything else.
  Widget _page(
    List<HostProfile> hosts,
    List<DbConnection> databases,
    double width,
  ) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    // Material's compact breakpoint, as the tab strip uses.
    final compact = width < 600;
    final side = compact ? 20.0 : 48.0;
    final inner = width - side * 2;
    final empty = hosts.isEmpty && databases.isEmpty;
    // ⌘P searches hosts already, so where it is there the field opens it.
    final openPalette = compact ? null : ShellScope.paletteOf(context);
    final query = openPalette != null ? '' : _search.text.trim().toLowerCase();
    final shown = [
      for (final host in hosts)
        if (query.isEmpty ||
            '${host.label} ${host.username}@${host.host}'
                .toLowerCase()
                .contains(query))
          host,
    ];

    Widget heading(String title) => Padding(
      padding: const EdgeInsets.only(top: 28, bottom: 12),
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: theme.textTheme.titleSmall!.copyWith(
            color: p.muted,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );

    // Rows of rows, so every card in a line is as tall as the tallest.
    // [snug] keeps a lone card from stretching across a wide page.
    Widget grid(List<Widget> cards, {required double min, bool snug = true}) {
      final columns = compact ? 1 : ((inner + 20) / (min + 20)).floor();
      final count = columns < 1 ? 1 : columns;
      final each = compact ? inner : (inner - 20 * (count - 1)) / count;
      // Not stretched across the page when there are only a few.
      final cardWidth = compact || !snug || each < min + 40 ? each : min + 40;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var start = 0; start < cards.length; start += count)
            Padding(
              padding: EdgeInsets.only(bottom: compact ? 8 : 20),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = start; i < start + count; i++) ...[
                      if (i > start) const SizedBox(width: 20),
                      SizedBox(
                        width: cardWidth,
                        child: i < cards.length ? cards[i] : null,
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      );
    }

    Widget hostCard(HostProfile host) => _hostRow(host, compact: compact);

    // A phone with many hosts reads them by environment.
    final grouped =
        compact && shown.length > 5 && shown.any((h) => h.environment != null);

    final hostSection = [
      if (shown.isNotEmpty && !compact) heading('Hosts'),
      if (compact) const SizedBox(height: 16),
      if (grouped) ...[
        for (final env in const [
          HostEnvironment.production,
          HostEnvironment.staging,
          HostEnvironment.dev,
          null,
        ])
          if (shown.any((h) => h.environment == env)) ...[
            heading(env?.name.toUpperCase() ?? 'OTHER'),
            grid([
              for (final host in shown)
                if (host.environment == env) hostCard(host),
            ], min: 232),
          ],
      ] else if (shown.isNotEmpty)
        grid([for (final host in shown) hostCard(host)], min: 232),
      if (shown.isEmpty && query.isNotEmpty)
        Text(
          'No host matches "${_search.text.trim()}".',
          style: theme.textTheme.bodyMedium!.copyWith(color: p.dim),
        ),
    ];

    final databaseSection = [
      if (databases.isNotEmpty) ...[
        heading('Databases'),
        // A database's name, environment and verb share a line: all the
        // width there is.
        grid(
          [for (final db in databases) _databaseRow(db, hosts)],
          min: 360,
          snug: false,
        ),
      ],
    ];

    final shortcuts = _shortcuts(empty: empty);
    final recent = _recent(hosts, databases);

    final Widget below;
    final recentColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading('Recent sessions'),
        if (recent.isEmpty)
          Text(
            'Sessions you open show up here.',
            style: theme.textTheme.bodyMedium!.copyWith(color: p.dim),
          )
        else
          ...recent,
      ],
    );
    final shortcutColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [heading('Shortcuts'), ...shortcuts],
    );
    if (inner >= 760) {
      below = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: recentColumn),
          const SizedBox(width: 32),
          SizedBox(width: 340, child: shortcutColumn),
        ],
      );
    } else {
      below = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [recentColumn, shortcutColumn],
      );
    }

    // All of it laid out at once, so a row further down can be scrolled to.
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(side, compact ? 16 : 40, side, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(hosts, databases, compact: compact, empty: empty),
          if (!empty) ...[
            const SizedBox(height: 18),
            Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: openPalette != null
                    ? HostsSearchField(onTap: openPalette)
                    : TuiInput(
                        controller: _search,
                        prompt: '⌕',
                        hint: hosts.length == 1
                            ? 'Search 1 host'
                            : 'Search ${hosts.length} hosts',
                        textInputAction: TextInputAction.search,
                      ),
              ),
            ),
            ...hostSection,
            ...databaseSection,
            below,
          ] else ...[
            const SizedBox(height: 24),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    HostsEmpty(
                      onHost: () => _openEditor(),
                      onDatabase: () => _editDatabase(),
                    ),
                    heading('Start here'),
                    ...shortcuts,
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _header(
    List<HostProfile> hosts,
    List<DbConnection> databases, {
    required bool compact,
    required bool empty,
  }) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    String count(int n, String one) => '$n $one${n == 1 ? '' : 's'}';
    final connected = hosts
        .where(
          (h) => widget.sessions.sessionsFor(h.id).any((s) => s.isConnected),
        )
        .length;
    final title = empty
        ? (compact ? 'Welcome' : 'Welcome to $appName')
        : compact
        ? 'Hosts'
        : greeting(DateTime.now().hour);
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: theme.textTheme.headlineMedium!.copyWith(
              color: p.text,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          empty
              ? 'SSH terminals, files, databases and coding agents on your '
                    'servers.'
              : [
                  count(hosts.length, 'host'),
                  '$connected connected',
                  if (databases.isNotEmpty) count(databases.length, 'database'),
                ].join(' · '),
          style: theme.textTheme.bodyMedium!.copyWith(color: p.muted),
        ),
      ],
    );
    final buttons = Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // While a newer release is out.
        const UpdateChip(),
        if (!empty) ...[
          Semantics(
            container: true,
            child: TuiButton(
              label: 'Add database',
              logName: 'Add database',
              variant: TuiButtonVariant.secondary,
              onPressed: () => _editDatabase(),
            ),
          ),
          Semantics(
            container: true,
            child: TuiButton(
              label: 'Add host',
              logName: 'Add host',
              prefix: '+',
              onPressed: () => _openEditor(),
            ),
          ),
        ],
      ],
    );
    return compact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [words, const SizedBox(height: 14), buttons],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: words),
              const SizedBox(width: 16),
              buttons,
            ],
          );
  }

  Widget _hostRow(HostProfile host, {required bool compact}) {
    final open = widget.sessions.sessionsFor(host.id);
    final connected = [
      for (final s in open)
        if (s.isConnected) s,
    ];
    final terminal = host.agentMode && widget.onOpenHostTerminal != null
        ? () => unawaited(widget.onOpenHostTerminal!(host.id))
        : null;
    return HomeRow.host(
      host: host,
      compact: compact,
      sessionCount: open.length,
      activeCount: connected.length,
      lastUsed: sessionLog.entries
          .where((e) => e.host.id == host.id)
          .firstOrNull
          ?.start,
      onOpen: () => widget.onOpenHost(host.id),
      // Back to the newest one up, where a tap on the card opens another.
      onShow: connected.isEmpty
          ? null
          : () => widget.sessions.select(connected.last.id),
      // A host with Agent mode on opens as agents; its terminal is the
      // other choice, in the menu and as the card's first button.
      onOpenTerminal: terminal,
      onEdit: () => _openEditor(existing: host),
      onDuplicate: () => _duplicate(host),
      onCopyCommand: () => unawaited(_copySshCommand(host)),
      onDelete: () => _confirmDelete(host),
      onCloseSessions: () => widget.sessions.closeHost(host.id),
      // The way back to a session left running with Detach, or started at a
      // terminal, with nothing of the host open: a tap would make a new
      // session first, only to be closed again.
      onAttach: () => openInSheet(
        context,
        widget.sessions,
        host,
        secrets: widget.secrets,
        pickTmux: true,
      ),
      onWake: host.canWake ? () => unawaited(_wake(host)) : null,
    );
  }

  Widget _databaseRow(DbConnection db, List<HostProfile> hosts) {
    final host = hosts.where((host) => host.id == db.hostId).firstOrNull;
    return HomeRow.database(
      db: db,
      host: host,
      onOpen: () => widget.sessions.openDb(db, db.displayName(host)),
      onEdit: () => _editDatabase(db),
      onDelete: () => _deleteDatabase(db),
      lastUsed: _lastUsed[db.id],
    );
  }

  /// The last four things opened, hosts and databases, newest first; a host
  /// or database no longer saved is left out.
  List<Widget> _recent(List<HostProfile> hosts, List<DbConnection> databases) {
    final now = DateTime.now();
    final seen = <String>{};
    final found = <(DateTime, Widget)>[
      for (final entry in sessionLog.entries)
        if (hosts.where((h) => h.id == entry.host.id).firstOrNull
            case final host? when seen.add(host.id))
          (
            entry.start,
            HostsLink(
              icon: Icons.terminal,
              title: host.displayName,
              subtitle: host.useTmux ? 'tmux session' : 'Terminal',
              trailing:
                  widget.sessions.sessionsFor(host.id).any((s) => s.isConnected)
                  ? 'Connected'
                  : sinceLabel(now, entry.start),
              onTap: () => widget.onOpenHost(host.id),
              logName: 'Recent session',
            ),
          ),
      for (final db in databases)
        if (_lastUsed[db.id] case final at?)
          (
            at,
            HostsLink(
              icon: Icons.storage,
              title: db.displayName(
                hosts.where((h) => h.id == db.hostId).firstOrNull,
              ),
              subtitle: db.kind.label,
              trailing: sinceLabel(now, at),
              onTap: () => widget.sessions.openDb(
                db,
                db.displayName(
                  hosts.where((h) => h.id == db.hostId).firstOrNull,
                ),
              ),
              logName: 'Recent database',
            ),
          ),
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final (_, row) in found.take(4)) row];
  }

  /// Every way off the page, this machine's own shells among them.
  List<Widget> _shortcuts({required bool empty}) {
    final running = portForwards.onCount;
    return [
      if (_local) ...[
        HomeRow.local(
          sessions: widget.sessions.sessionsFor(localHostId),
          onOpen: () => widget.onOpenLocal!(),
          onResume: widget.onResumeLocal,
          onAgent: widget.onOpenLocalAgent == null
              ? null
              : () => unawaited(widget.onOpenLocalAgent!()),
        ),
        for (final distro in _wsl)
          HomeRow.local(
            title: distro,
            idle: 'A WSL shell',
            sessions: widget.sessions.sessionsFor(wslHost(distro).id),
            onOpen: () => widget.onOpenWsl!(distro),
            onResume: widget.onResumeWsl == null
                ? null
                : () => widget.onResumeWsl!(distro),
          ),
      ],
      HostsLink(
        icon: Icons.swap_horiz,
        title: 'Port forwarding',
        subtitle: running == 0 ? 'No active tunnels' : '$running active',
        onTap: _openPortForwarding,
      ),
      HostsLink(
        icon: Icons.fingerprint,
        title: 'Known hosts',
        subtitle: _knownHosts == 1 ? '1 entry' : '$_knownHosts entries',
        onTap: () async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => KnownHostsPage(repository: widget.repository),
            ),
          );
          await _reload();
        },
      ),
      HostsLink(
        // The way in when nothing is on its way: the tab joins the strip by
        // itself only as a transfer starts, so without this the history of
        // what was downloaded is out of reach.
        icon: Icons.swap_vert,
        title: 'Transfers',
        subtitle: 'Downloads and uploads',
        onTap: () => widget.sessions.showTransfers(select: true),
      ),
      HostsLink(
        icon: Icons.history,
        title: 'Logs',
        subtitle: 'Sessions that ran',
        onTap: () => _openPage(
          (_) => LogsPage(
            repository: widget.repository,
            onOpenHost: widget.onOpenHost,
          ),
        ),
      ),
      HostsLink(
        icon: Icons.text_fields,
        title: 'Text size',
        subtitle: 'For the app and for terminals',
        onTap: () => showTextSizeControl(context),
      ),
      // Beside the sidebar, Settings is down there.
      if (!ShellScope.besideSidebar(context))
        HostsLink(
          icon: Icons.settings_outlined,
          title: 'Settings',
          subtitle: 'Theme, keyboard, security and more',
          onTap: () => openSettings(
            Navigator.of(context),
            notifyKeys: widget.sessions.notifyKeys,
          ),
        ),
    ];
  }
}
