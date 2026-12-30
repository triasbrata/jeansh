import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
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
import '../sync/moved_gate.dart';
import '../update/updater.dart';
import 'v2/home_list.dart' show agentStanding;
import 'v2/home_store.dart';
import 'connect_sheet.dart';
import 'db_editor_page.dart';
import 'host_actions.dart';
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
    this.onAddHost,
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

  /// "Add host" and the connect that follows it. Left out, the host is only
  /// saved.
  final Future<void> Function()? onAddHost;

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

  /// What the hosts are filtered by, where the page has no ⌘K to search with.
  final _search = TextEditingController();

  /// The sidebar's store, whose word on each machine the page repeats; null
  /// with no sidebar over the tabs.
  HomeStore? _home;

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
  void didChangeDependencies() {
    super.didChangeDependencies();
    final home = ShellScope.homeOf(context);
    if (home == _home) return;
    // The page alone is drawn again, never the tabs beside it.
    _home?.removeListener(_redraw);
    _home = home?..addListener(_redraw);
  }

  @override
  void dispose() {
    _home?.removeListener(_redraw);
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
    final add = widget.onAddHost;
    if (existing == null && add != null) {
      await add();
    } else {
      await showHostEditor(
        context,
        HostEditPage(
          repository: widget.repository,
          secrets: widget.secrets,
          existing: existing,
          notifyKeys: widget.sessions.notifyKeys,
          // An open tab keeps the profile it was opened with; without this,
          // a new file tree root would wait for the tab to be opened again.
          onSaved: widget.sessions.updateHost,
          onDelete: existing == null
              ? null
              : () => deleteHost(
                  context,
                  repository: widget.repository,
                  sessions: widget.sessions,
                  host: existing,
                ),
        ),
      );
    }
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
    // Ahead of the secrets, so none is ever on the copy without the question.
    await movedGate.copy(host, copy);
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
    final deleted = await deleteHost(
      context,
      repository: widget.repository,
      sessions: widget.sessions,
      host: host,
    );
    if (deleted) await _reload();
  }

  /// The database editor, for a new one or [existing].
  Future<void> _editDatabase([DbConnection? existing]) async {
    final changed = await editDatabase(
      context,
      hosts: _hosts ?? const [],
      secrets: widget.secrets,
      existing: existing,
      style: v2DbEditorStyle(phone: ShellScope.phone(context)),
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
    final bare = _machineWithoutProject();
    return Scaffold(
      body: SafeArea(
        child: bare != null
            ? _noProjects(bare.$1, bare.$2)
            : hosts == null || databases == null
            ? const Center(child: TuiSpinner())
            : LayoutBuilder(
                builder: (context, constraints) =>
                    _page(hosts, databases, constraints.maxWidth),
              ),
      ),
    );
  }

  /// The machine the sidebar is on, where it has no project to show: the
  /// same that makes the sidebar say "No projects yet".
  (HomeStore, HostProfile)? _machineWithoutProject() {
    final home = _home;
    if (home == null || !ShellScope.onMachineOf(context)) return null;
    final host = home.host;
    if (host == null || home.projects.isNotEmpty) return null;
    // Until the host has been asked there may be some.
    return home.known || home.onMachine ? (home, host) : null;
  }

  Widget _noProjects(HomeStore home, HostProfile host) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: SizedBox(
        width: 280,
        child: TuiEmptyCard(
          icon: Icons.folder_outlined,
          title: 'No projects yet',
          detail:
              'Open a folder on ${host.displayName}. Agents and terminals run '
              'inside it.',
          actions: [
            TuiButton(
              label: 'Open folder',
              logName: 'Open folder',
              focusable: true,
              onPressed: () => unawaited(
                home.workspace == null
                    ? home.createWorkspaceFor(context, host, onlyIfNone: true)
                    : home.addProject(context),
              ),
            ),
            TuiButton(
              label: 'Terminal',
              logName: 'Terminal',
              focusable: true,
              variant: TuiButtonVariant.secondary,
              onPressed: () => unawaited(
                (widget.onOpenHostTerminal ?? widget.onOpenHost)(host.id),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  /// How [hostId] stands by the sidebar's own connection to it; null where it
  /// has none, and the card goes by the tabs.
  (String, Color?)? _standing(String hostId) {
    final home = _home;
    if (home == null) return null;
    if (home.connectingTo(hostId)) return ('Connecting…', null);
    final counts = home.countsOf(hostId);
    if (counts == null) return null;
    return agentStanding(TermulThemeData.of(context).palette, counts);
  }

  /// The Home page: its title over how much is saved, a search, the machines
  /// as cards, the databases used lately, the tiles that add one of either,
  /// then what ran last beside the ways to everything else. With nothing saved
  /// it is the welcome instead.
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
    // A workspace on this machine is something saved too.
    final empty =
        hosts.isEmpty &&
        databases.isEmpty &&
        (_home?.workspacesOf(localHostId).isEmpty ?? true);
    // ⌘K searches hosts already, so where it is there the field opens it.
    final openPalette = compact ? null : ShellScope.paletteOf(context);
    final query = openPalette != null ? '' : _search.text.trim().toLowerCase();
    bool matches(String text) => text.toLowerCase().contains(query);
    final shown = [
      for (final host in hosts)
        if (matches('${host.label} ${host.username}@${host.host}')) host,
    ];

    Widget heading(String title) => Padding(
      padding: const EdgeInsets.only(top: 28, bottom: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: TuiSectionLabel(title, caps: true),
      ),
    );

    // Rows of rows, so every card in a line is as tall as the tallest, and
    // none wider than [max]: a lone one is not stretched across the page.
    Widget grid(
      List<Widget> cards, {
      required double min,
      double? max,
      double gap = 16,
      bool centred = false,
    }) {
      var fit = compact ? 1 : ((inner + gap) / (min + gap)).floor();
      // A centred line is no wider than what is in it.
      if (centred && fit > cards.length) fit = cards.length;
      final count = fit < 1 ? 1 : fit;
      final each = compact ? inner : (inner - gap * (count - 1)) / count;
      final cardWidth = compact || max == null || each < max ? each : max;
      return Column(
        crossAxisAlignment: centred
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          for (var start = 0; start < cards.length; start += count)
            Padding(
              padding: EdgeInsets.only(bottom: compact ? 8 : gap),
              child: IntrinsicHeight(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (
                      var i = start;
                      i < cards.length && i < start + count;
                      i++
                    )
                      Padding(
                        padding: EdgeInsets.only(left: i > start ? gap : 0),
                        child: SizedBox(width: cardWidth, child: cards[i]),
                      ),
                  ],
                ),
              ),
            ),
        ],
      );
    }

    Widget hostCard(HostProfile host) => _hostRow(host, compact: compact);

    // This machine's shells are cards among the machines where there is room,
    // and shortcuts on a narrow page and on an empty one.
    final localCards = [
      if (_local && !compact && !empty) ...[
        if (matches(localAgentHost().displayName)) _localRow(card: true),
        for (final distro in _wsl)
          if (matches(distro)) _wslRow(distro, card: true),
      ],
    ];
    final machines = hosts.length + (_local ? 1 + _wsl.length : 0);

    // A phone with many hosts reads them by environment.
    final grouped =
        compact && shown.length > 5 && shown.any((h) => h.environment != null);
    final cards = [...localCards, for (final host in shown) hostCard(host)];

    final hostSection = [
      if (cards.isNotEmpty && !compact) heading('Machines'),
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
      ] else if (cards.isNotEmpty)
        grid(cards, min: 232, max: 254),
      if (cards.isEmpty && query.isNotEmpty)
        Text(
          'No host matches "${_search.text.trim()}".',
          style: theme.textTheme.bodyMedium!.copyWith(color: p.dim),
        ),
    ];

    // The last used first; the never used after them, as saved.
    final lately = [
      ...databases.where((db) => _lastUsed.containsKey(db.id)).toList()
        ..sort((a, b) => _lastUsed[b.id]!.compareTo(_lastUsed[a.id]!)),
      ...databases.where((db) => !_lastUsed.containsKey(db.id)),
    ];
    final databaseSection = [
      if (lately.isNotEmpty) ...[
        heading('Recent databases'),
        grid(
          [for (final db in lately) _databaseRow(db, hosts, compact: compact)],
          min: compact ? 360 : 280,
          max: compact ? null : 340,
          gap: compact ? 20 : 12,
        ),
      ],
    ];

    final tiles = [
      TuiAddTile(
        title: 'Add host',
        logName: 'Add host',
        detail: 'A machine over SSH',
        onTap: () => _openEditor(),
      ),
      TuiAddTile(
        title: 'Add database',
        logName: 'Add database',
        detail: 'PostgreSQL, Redis, MongoDB, SQLite',
        onTap: () => _editDatabase(),
      ),
    ];

    final shortcuts = _shortcuts(local: _local && (compact || empty));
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

    Widget narrow(List<Widget> children) => Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );

    // All of it laid out at once, so a row further down can be scrolled to.
    return SingleChildScrollView(
      // Where it was scrolled to outlasts a machine's own card in its place.
      key: const PageStorageKey('home'),
      padding: EdgeInsets.fromLTRB(side, compact ? 16 : 40, side, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (empty && !compact) ...[
            const Align(alignment: Alignment.centerRight, child: UpdateChip()),
            const SizedBox(height: 32),
            TuiPageHeading(
              title: 'Welcome to $appName',
              detail:
                  'Terminals, files, databases and coding agents'
                  '${_local ? ', here and' : ''} on your servers.',
              centered: true,
            ),
            const SizedBox(height: 32),
            grid(_waysToBegin(), min: 200, max: 280, gap: 24, centred: true),
            narrow([heading('Start here'), ...shortcuts]),
          ] else ...[
            _header(
              machines: machines,
              databases: databases.length,
              compact: compact,
              empty: empty,
            ),
            if (empty) ...[
              const SizedBox(height: 24),
              narrow([
                HostsEmpty(
                  onHost: () => _openEditor(),
                  onDatabase: () => _editDatabase(),
                ),
                heading('Start here'),
                ...shortcuts,
              ]),
            ] else ...[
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
              // A narrow page has these two in its header.
              if (!compact) ...[
                const SizedBox(height: 16),
                grid(tiles, min: 232, max: 254),
              ],
              below,
            ],
          ],
        ],
      ),
    );
  }

  /// The cards of a fresh install: a folder here, where this is a computer, a
  /// host or a database.
  List<Widget> _waysToBegin() {
    final home = _home;
    return [
      if (_local && home != null)
        TuiEmptyCard(
          icon: Icons.folder_outlined,
          title: 'Open a folder',
          detail:
              'Work on a project on This machine with agents and terminals.',
          actions: [
            TuiButton(
              label: 'Open folder',
              logName: 'Open folder',
              focusable: true,
              onPressed: () => unawaited(_openFolderHere(home)),
            ),
          ],
        ),
      TuiEmptyCard(
        icon: Icons.dns_outlined,
        title: 'Add an SSH host',
        detail: 'Connect to a server over SSH.',
        actions: [
          TuiButton(
            label: 'Add host',
            logName: 'Add host',
            focusable: true,
            variant: TuiButtonVariant.secondary,
            onPressed: () => _openEditor(),
          ),
        ],
      ),
      TuiEmptyCard(
        icon: Icons.storage_outlined,
        title: 'Add a database',
        detail: 'PostgreSQL, Redis, MongoDB or SQLite.',
        actions: [
          TuiButton(
            label: 'Add database',
            logName: 'Add database',
            focusable: true,
            variant: TuiButtonVariant.secondary,
            onPressed: () => _editDatabase(),
          ),
        ],
      ),
    ];
  }

  /// Sets this machine's first workspace up, then takes the sidebar to it.
  Future<void> _openFolderHere(HomeStore home) async {
    final openMachine = ShellScope.openMachineOf(context);
    final host = localAgentHost();
    await home.createWorkspaceFor(context, host, onlyIfNone: true);
    if (!mounted || home.workspacesOf(host.id).isEmpty) return;
    openMachine?.call(host);
  }

  Widget _header({
    required int machines,
    required int databases,
    required bool compact,
    required bool empty,
  }) {
    String count(int n, String one) => '$n $one${n == 1 ? '' : 's'}';
    final words = TuiPageHeading(
      title: empty ? 'Welcome' : 'Home',
      detail: empty
          ? 'SSH terminals, files, databases and coding agents on your '
                'servers.'
          : [
              count(machines, 'machine'),
              if (databases > 0) count(databases, 'database'),
            ].join(' · '),
    );
    // Built with the update in hand: a chip that draws nothing would still
    // take a gap in the line, ahead of the first button.
    final buttons = ValueListenableBuilder<Update?>(
      valueListenable: updateAvailable,
      builder: (context, update, _) => Wrap(
        spacing: 10,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          // While a newer release is out.
          if (update != null) const UpdateChip(),
          // A wide page has these two as tiles under its cards.
          if (compact && !empty) ...[
            Semantics(
              container: true,
              child: TuiButton(
                label: 'Add database',
                logName: 'Add database',
                focusable: true,
                variant: TuiButtonVariant.secondary,
                onPressed: () => _editDatabase(),
              ),
            ),
            Semantics(
              container: true,
              child: TuiButton(
                label: 'Add host',
                logName: 'Add host',
                focusable: true,
                prefix: '+',
                onPressed: () => _openEditor(),
              ),
            ),
          ],
        ],
      ),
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

  Widget _localRow({required bool card}) {
    final platform = switch (defaultTargetPlatform) {
      TargetPlatform.macOS => 'macOS',
      TargetPlatform.windows => 'Windows',
      _ => 'Linux',
    };
    return HomeRow.local(
      card: card,
      title: localAgentHost().displayName,
      idle: card ? '$platform · local' : 'A shell on this machine',
      standing: card ? _standing(localHostId) : null,
      sessions: widget.sessions.sessionsFor(localHostId),
      onOpen: () => widget.onOpenLocal!(),
      onResume: widget.onResumeLocal,
      onAgent: widget.onOpenLocalAgent == null
          ? null
          : () => unawaited(widget.onOpenLocalAgent!()),
    );
  }

  Widget _wslRow(String distro, {required bool card}) => HomeRow.local(
    card: card,
    title: distro,
    idle: card ? 'WSL · local' : 'A WSL shell',
    standing: card ? _standing(wslHost(distro).id) : null,
    sessions: widget.sessions.sessionsFor(wslHost(distro).id),
    onOpen: () => widget.onOpenWsl!(distro),
    onResume: widget.onResumeWsl == null
        ? null
        : () => widget.onResumeWsl!(distro),
  );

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
      standing: _standing(host.id),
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

  Widget _databaseRow(
    DbConnection db,
    List<HostProfile> hosts, {
    required bool compact,
  }) {
    final host = hosts.where((host) => host.id == db.hostId).firstOrNull;
    return HomeRow.database(
      db: db,
      host: host,
      compact: compact,
      onOpen: () => widget.sessions.openDb(
        db,
        db.displayName(host),
        hostName: db.hostName(host),
      ),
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
                hostName: db.hostName(
                  hosts.where((h) => h.id == db.hostId).firstOrNull,
                ),
              ),
              logName: 'Recent database',
            ),
          ),
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final (_, row) in found.take(4)) row];
  }

  /// Every way off the page, with [local] this machine's own shells among
  /// them: where they have no card above.
  List<Widget> _shortcuts({required bool local}) {
    final running = portForwards.onCount;
    return [
      if (local) ...[
        _localRow(card: false),
        for (final distro in _wsl) _wslRow(distro, card: false),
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
