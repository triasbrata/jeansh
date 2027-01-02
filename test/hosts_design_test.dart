import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/history/last_used.dart';
import 'package:sshbox/src/db/safety/safety_settings.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/models/profile.dart';
import 'package:sshbox/src/session/session_log.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/host_actions.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/hosts_cards.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/known_hosts_page.dart';
import 'package:sshbox/src/ui/logs_page.dart';
import 'package:sshbox/src/ui/port_forwarding_page.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/profile_bar.dart' show ProfileColourLook;
import 'package:sshbox/src/ui/v2/shell_scope.dart';
import 'package:sshbox/src/ui/termul/tui_fill.dart';

import 'tui_finders.dart';

/// A shell that is up the moment it is asked for.
class _Shell implements SessionTransport, TerminalSession {
  @override
  final status = ValueNotifier(SessionStatus.connected);

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async => this;

  @override
  Stream<String> get output => const Stream.empty();

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

HostProfile _host(
  String id, {
  HostEnvironment? env,
  ProfileColour? colour,
  int port = 22,
  String jump = '',
}) => HostProfile(
  id: id,
  label: id,
  host: '$id.example',
  username: 'me',
  port: port,
  jumpHostId: jump,
  environment: env,
  spaceColour: colour,
);

Future<(SessionManager, List<String>)> _pump(
  WidgetTester tester,
  List<HostProfile> hosts, {
  Size size = const Size(1200, 900),
  SessionManager? sessions,
  VoidCallback? palette,
  List<DbConnection> databases = const [],
  Map<String, DateTime> used = const {},
  bool connects = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    if (databases.isNotEmpty)
      'sshbox.databases.v1': jsonEncode([
        for (final d in databases) d.toJson(),
      ]),
    if (used.isNotEmpty)
      DbLastUsed.key: jsonEncode({
        for (final e in used.entries) e.key: e.value.toIso8601String(),
      }),
  });
  final secrets = InMemorySecretStore();
  final repository = HostRepository(secrets);
  for (final host in hosts) {
    await repository.upsert(host);
  }
  final manager = sessions ?? SessionManager();
  final opened = <String>[];
  final page = HostsPage(
    repository: repository,
    secrets: secrets,
    sessions: manager,
    onOpenHost: (id) async => opened.add(id),
    // Add host as the app wires it, for a test that asks.
    onAddHost: connects
        ? () => addHostAndConnect(
            tester.element(find.byType(HostsPage)),
            repository: repository,
            secrets: secrets,
            sessions: manager,
            open: (id) async => opened.add(id),
          )
        : null,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: palette == null
          ? page
          : ShellScope(beside: true, openPalette: palette, child: page),
    ),
  );
  await tester.pumpAndSettle();
  return (manager, opened);
}

Finder _card(String name) =>
    find.ancestor(of: find.text(name), matching: find.byType(HomeRow)).first;

/// The host editor, when it is in a dialog.
Finder _dialog() =>
    find.ancestor(of: find.byType(HostEditPage), matching: find.byType(Dialog));

/// The one card's menu, then Edit.
Future<void> _edit(WidgetTester tester) async {
  await tester.tap(find.byType(TuiMenuButton<VoidCallback>));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Edit'));
  await tester.pumpAndSettle();
}

/// What the dialog's field captioned [label] holds.
String _field(WidgetTester tester, String label) =>
    tester.widget<TextField>(findTuiField(label)).controller!.text;

Future<List<String>> _saved() async => [
  for (final host in await HostRepository(InMemorySecretStore()).load())
    '${host.label}@${host.host}',
];

/// The colour of a wide card's header.
Color _headerColour(WidgetTester tester, String name) {
  final header = tester
      .widgetList<Container>(
        find.descendant(of: _card(name), matching: find.byType(Container)),
      )
      .map((c) => c.decoration)
      .whereType<TuiFillDecoration>()
      .first;
  return header.gradient!.colors.first;
}

void main() {
  setUp(sessionLog.entries.clear);

  testWidgets('the header says Home, counts, and adds a host', (tester) async {
    await _pump(tester, [_host('a'), _host('b')]);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('2 machines'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Add host'));
    await tester.pumpAndSettle();
    expect(find.byType(HostEditPage), findsOneWidget);
  });

  testWidgets('a card wears its own colour, else its environment\'s, and its '
      'badge', (tester) async {
    await _pump(tester, [
      _host('dev-box', env: HostEnvironment.dev),
      _host('stage-box', env: HostEnvironment.staging),
      _host('prod-box', env: HostEnvironment.production),
      _host(
        'pink-box',
        env: HostEnvironment.production,
        colour: ProfileColour.pink,
      ),
      _host('plain-box'),
    ]);
    final p = TermulThemeData.of(tester.element(find.byType(HostsPage)))
        .palette;
    expect(_headerColour(tester, 'dev-box'), p.accent);
    expect(_headerColour(tester, 'stage-box'), p.blue);
    expect(_headerColour(tester, 'prod-box'), p.red);
    expect(_headerColour(tester, 'pink-box'), ProfileColour.pink.color);
    expect(_headerColour(tester, 'plain-box'), p.muted);
    expect(find.text('DEV'), findsOneWidget);
    expect(find.text('STAGING'), findsOneWidget);
    expect(find.text('PROD'), findsNWidgets(2));
  });

  testWidgets('a connected host offers Open, which shows its session, while a '
      'tap on the card opens another', (tester) async {
    final sessions = SessionManager();
    final host = _host('up');
    final live = sessions.open(host, transport: (_, _) => _Shell());
    await live.connect(secrets: InMemorySecretStore());
    sessions.select(null);
    final (_, opened) = await _pump(tester, [host], sessions: sessions);

    expect(find.text('Connected'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('host-connect')));
    await tester.pump();
    expect(sessions.active?.id, live.id);
    expect(opened, isEmpty);

    await tester.tap(find.text('up').first);
    await tester.pump();
    expect(opened, ['up']);
  });

  testWidgets('a phone with many hosts reads them by environment, and its '
      'search narrows them', (tester) async {
    await _pump(tester, [
      for (var i = 0; i < 2; i++) ...[
        _host('dev$i', env: HostEnvironment.dev),
        _host('stage$i', env: HostEnvironment.staging),
        _host('prod$i', env: HostEnvironment.production),
      ],
      _host('loose'),
    ], size: const Size(400, 900));

    expect(find.text('Home'), findsOneWidget);
    double top(String text) => tester.getTopLeft(find.text(text).first).dy;
    expect(top('PRODUCTION'), lessThan(top('prod0')));
    expect(top('prod1'), lessThan(top('STAGING')));
    expect(top('stage1'), lessThan(top('DEV')));
    expect(top('dev1'), lessThan(top('OTHER')));
    expect(top('OTHER'), lessThan(top('loose')));

    await tester.enterText(find.byType(TextField), 'STAGE1');
    await tester.pumpAndSettle();
    expect(find.byType(HomeRow), findsOneWidget);
    expect(_card('stage1'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'nothing like it');
    await tester.pumpAndSettle();
    expect(find.text('No host matches "nothing like it".'), findsOneWidget);
  });

  testWidgets('beside the sidebar the search field opens the palette', (
    tester,
  ) async {
    var palettes = 0;
    await _pump(tester, [_host('a')], palette: () => palettes++);
    expect(find.byType(TextField), findsNothing);
    final trigger = find.byType(TuiSearchButton);
    expect(trigger, findsOneWidget);
    expect(tester.getSize(trigger).height, TermulInputs.height);
    final icon = tester.widget<Icon>(
      find.descendant(of: trigger, matching: find.byIcon(Icons.search)),
    );
    expect(icon.size, 15);
    await tester.tap(find.byKey(const ValueKey('hosts-search')));
    await tester.pump();
    expect(palettes, 1);
    // Settings is in the sidebar, so not among the shortcuts.
    expect(find.byTooltip('Settings'), findsNothing);
    expect(find.byTooltip('Logs'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byTooltip('Logs'),
        matching: find.byType(TuiButton),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Recent sessions lists each host once, newest first, and a tap '
      'opens it', (tester) async {
    final (_, opened) = await _pump(tester, [_host('old'), _host('new')]);
    expect(find.text('Sessions you open show up here.'), findsOneWidget);

    sessionLog
      ..start(_host('old'))
      ..start(_host('new'))
      ..start(_host('new'))
      ..start(_host('deleted'));
    await tester.pumpAndSettle();

    expect(find.text('Sessions you open show up here.'), findsNothing);
    expect(find.text('deleted'), findsNothing);
    // The card, and one row.
    expect(find.text('new'), findsNWidgets(2));
    final rows = find.byWidgetPredicate(
      (w) => w is HostsLink && w.logName == 'Recent session',
    );
    expect(tester.widgetList<HostsLink>(rows).map((r) => r.title), [
      'new',
      'old',
    ]);
    expect(find.textContaining('Last used'), findsNWidgets(2));

    await tester.tap(rows.first);
    await tester.pump();
    expect(opened, ['new']);
  });

  testWidgets("the card's menu copies the ssh command, its port and jump "
      'hosts with it', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    await _pump(tester, [
      _host('gate'),
      _host('box', port: 2222, jump: 'gate'),
    ]);

    await tester.tap(
      find.descendant(
        of: _card('box'),
        matching: find.byType(TuiMenuButton<VoidCallback>),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy SSH command'));
    await tester.pumpAndSettle();

    expect(copied, ['ssh -p 2222 -J me@gate.example me@box.example']);
    await tester.pump(const Duration(seconds: 10));
  });

  test('the ssh command quotes what a shell would read, and stops at a jump '
      'host that is gone or goes round', () {
    const odd = HostProfile(
      id: 'o',
      label: 'o',
      host: 'h; rm -rf ~',
      username: "o'me",
      jumpHostId: 'gone',
    );
    expect(sshCommand(odd, [odd]), r"""ssh 'o'\''me@h; rm -rf ~'""");

    final a = _host('a', jump: 'b');
    final b = _host('b', jump: 'c', port: 2200);
    final c = _host('c', jump: 'a');
    expect(
      sshCommand(a, [a, b, c]),
      'ssh -J me@c.example,me@b.example:2200 me@a.example',
    );
  });

  testWidgets('a fresh install is welcomed, with the ways to begin and the '
      'shortcuts', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await _pump(tester, const []);
    expect(find.text('Welcome to Wren'), findsOneWidget);
    expect(find.text('Add an SSH host'), findsOneWidget);
    expect(find.text('Add a database'), findsOneWidget);
    // A phone's platform has no machine of its own to open a folder on.
    expect(find.text('Open a folder'), findsNothing);
    expect(find.text('START HERE'), findsOneWidget);
    // Nothing to search yet.
    expect(find.byType(TextField), findsNothing);
    for (final shortcut in [
      'Port forwarding',
      'Known hosts',
      'Transfers',
      'Logs',
      'Text size',
      'Settings',
    ]) {
      expect(find.byTooltip(shortcut), findsOneWidget, reason: shortcut);
    }
    expect(find.text('No active tunnels'), findsOneWidget);
    expect(find.text('0 entries'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Add host'));
    await tester.pumpAndSettle();
    expect(find.byType(HostEditPage), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Add host opens the dialog, not a page', (tester) async {
    // The header's button, then the empty state's.
    for (final hosts in [
      [_host('a')],
      <HostProfile>[],
    ]) {
      await _pump(tester, hosts, connects: true);
      await tester.tap(find.bySemanticsLabel('Add host'));
      await tester.pumpAndSettle();
      expect(_dialog(), findsOneWidget);
      // Still on screen behind it: a pushed page would have hidden it.
      expect(find.byType(HostsPage), findsOneWidget);
      // The app's add, which connects.
      expect(find.bySemanticsLabel('Add & connect'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Edit opens it filled in', (tester) async {
    final sessions = SessionManager();
    final host = _host('up', port: 2222);
    final live = sessions.open(host, transport: (_, _) => _Shell());
    await live.connect(secrets: InMemorySecretStore());
    await _pump(tester, [host], sessions: sessions);

    await _edit(tester);
    expect(_dialog(), findsOneWidget);
    expect(find.text('Edit host · up'), findsOneWidget);
    expect(_field(tester, 'Name'), 'up');
    expect(_field(tester, 'Host'), 'up.example');

    await tester.enterText(findTuiField('Name'), 'renamed');
    await tester.tap(find.bySemanticsLabel('Save'));
    await tester.pumpAndSettle();
    expect(_dialog(), findsNothing);
    expect(_card('renamed'), findsOneWidget);
    // What the open tab is titled by, the session still up.
    expect(live.host.displayName, 'renamed');
    expect(sessions.sessionsFor('up'), [live]);
    expect(live.isConnected, isTrue);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('Cancel saves nothing', (tester) async {
    await _pump(tester, [_host('a')], connects: true);
    Future<void> closed() async {
      await tester.pumpAndSettle();
      expect(find.byType(HostEditPage), findsNothing);
      expect(await _saved(), ['a@a.example']);
    }

    Future<void> add() async {
      await tester.tap(find.bySemanticsLabel('Add host'));
      await tester.pumpAndSettle();
      await tester.enterText(findTuiField('Host'), 'me@new.example');
    }

    await add();
    await tester.tap(find.bySemanticsLabel('Cancel'));
    await closed();

    // Esc is Cancel, from a field being typed in.
    await add();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await closed();

    await _edit(tester);
    await tester.enterText(findTuiField('Name'), 'changed');
    await tester.tap(find.bySemanticsLabel('Cancel'));
    await closed();

    // And with no field focused: as Edit opens, and after a tab is picked.
    await _edit(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await closed();
    await _edit(tester);
    await openHostTab(tester, 'Sign-in');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await closed();

    // An open list takes Esc first, and the dialog stays.
    await add();
    await tester.tap(
      find.descendant(of: _dialog(), matching: find.text('Dev')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Staging'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Staging'), findsNothing);
    expect(_dialog(), findsOneWidget);

    // A tap beside the dialog still keeps what was typed.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(_dialog(), findsOneWidget);
  });

  testWidgets('each shortcut goes where it says', (tester) async {
    final (sessions, _) = await _pump(tester, const []);
    Future<void> open(String shortcut, Type page) async {
      await tester.ensureVisible(find.byTooltip(shortcut));
      await tester.tap(find.byTooltip(shortcut));
      await tester.pumpAndSettle();
      expect(find.byType(page), findsOneWidget, reason: shortcut);
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pumpAndSettle();
    }

    await open('Port forwarding', PortForwardingPage);
    await open('Logs', LogsPage);
    await open('Known hosts', KnownHostsPage);
    await open('Settings', SettingsPage);
    await tester.ensureVisible(find.byTooltip('Text size'));
    await tester.tap(find.byTooltip('Text size'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Done'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('Transfers'));
    await tester.tap(find.byTooltip('Transfers'));
    await tester.pumpAndSettle();
    expect(sessions.transfersActive, isTrue);
  });

  testWidgets("the card's menu edits its host and closes its sessions", (
    tester,
  ) async {
    final sessions = SessionManager();
    final host = _host('up');
    final live = sessions.open(host, transport: (_, _) => _Shell());
    await live.connect(secrets: InMemorySecretStore());
    await _pump(tester, [host], sessions: sessions);

    Future<void> pick(String entry) async {
      await tester.tap(find.byType(TuiMenuButton<VoidCallback>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
    }

    await pick('Close session');
    expect(sessions.sessionsFor('up'), isEmpty);
    await pick('Edit');
    expect(find.byType(HostEditPage), findsOneWidget);
  });

  testWidgets('a database is added from the header and the empty state, and '
      'one opened lately is under Recent sessions', (tester) async {
    await _pump(tester, const []);
    await tester.tap(find.bySemanticsLabel('Add database'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Import URI'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    const db = DbConnection(
      id: 'd',
      kind: DbKind.redis,
      hostId: 'box',
      port: 6379,
      name: 'cache',
    );
    final (sessions, _) = await _pump(
      tester,
      [_host('box')],
      databases: const [db],
      used: {'d': DateTime.now()},
    );
    final row = find.byWidgetPredicate(
      (w) => w is HostsLink && w.logName == 'Recent database',
    );
    expect(tester.widget<HostsLink>(row).title, 'cache');
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pump();
    expect(sessions.activeDb?.db.id, 'd');
  });

  testWidgets('a host never used says it is not connected, and a guarded '
      'database how it is guarded', (tester) async {
    const tail = HostProfile(
      id: 't',
      label: 't',
      host: 't',
      username: 'me',
      authMethod: SshAuthMethod.tailscale,
      useTmux: true,
    );
    const db = DbConnection(
      id: 'd',
      kind: DbKind.redis,
      hostId: 't',
      port: 6379,
      name: 'cache',
      safety: DbSafety(env: DbEnvironment.production, readOnly: true),
    );
    await _pump(tester, const [tail], databases: const [db]);
    expect(find.text('Not connected'), findsOneWidget);
    expect(find.textContaining('read-only'), findsOneWidget);
    expect(find.text('PRODUCTION'), findsOneWidget);
  });

  testWidgets('HostsEmpty uses TuiEmptyCard with the two buttons', (
    tester,
  ) async {
    var hosts = 0;
    var databases = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HostsEmpty(
            onHost: () => hosts++,
            onDatabase: () => databases++,
          ),
        ),
      ),
    );
    final card = find.byType(TuiEmptyCard);
    expect(card, findsOneWidget);
    expect(find.text('No hosts yet'), findsOneWidget);
    expect(
      find.text(
        'Add a server to connect over SSH with a password, a private key '
        'or Tailscale.',
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.byType(TuiButton)),
      findsNWidgets(2),
    );
    await tester.tap(find.bySemanticsLabel('Add host'));
    await tester.tap(find.bySemanticsLabel('Add database'));
    expect((hosts, databases), (1, 1));
  });
}
