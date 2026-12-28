// The Home page beside the sidebar (#1071): the machines as cards, this one
// among them, the databases used lately and the two tiles that add either; and
// with nothing saved, the welcome's three cards. What it shows of the sidebar's
// machines is in v2_home_test.dart.

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/history/last_used.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_log.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/tui.dart';

const _box = HostProfile(
  id: 'box',
  label: 'dev-box',
  host: 'dev-box',
  username: 'deploy',
  environment: HostEnvironment.dev,
  agentMode: true,
);

const _api = HostProfile(
  id: 'api',
  label: 'prod-api',
  host: 'prod-api',
  username: 'deploy',
  environment: HostEnvironment.production,
);

const _databases = [
  DbConnection(
    id: 'pg',
    kind: DbKind.postgres,
    hostId: 'box',
    port: 5432,
    name: 'pg-main',
  ),
  DbConnection(
    id: 'red',
    kind: DbKind.redis,
    hostId: 'api',
    port: 6379,
    name: 'redis-cache',
  ),
];

final _desktop = TargetPlatformVariant.only(TargetPlatform.linux);

/// The page alone; what each control asked for is in the list given back.
Future<(List<String>, SessionManager)> _pump(
  WidgetTester tester, {
  List<HostProfile> hosts = const [_box, _api],
  List<DbConnection> databases = _databases,
  Size size = const Size(1200, 1000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'sshbox.databases.v1': jsonEncode([for (final d in databases) d.toJson()]),
    // The second saved was used last.
    DbLastUsed.key: jsonEncode({'red': DateTime.now().toIso8601String()}),
  });
  final secrets = InMemorySecretStore();
  final repository = HostRepository(secrets);
  for (final host in hosts) {
    await repository.upsert(host);
  }
  final sessions = SessionManager();
  addTearDown(sessions.closeAll);
  final did = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      home: HostsPage(
        repository: repository,
        secrets: secrets,
        sessions: sessions,
        onOpenHost: (id) async => did.add('open $id'),
        onOpenHostTerminal: (id) async => did.add('terminal $id'),
        onAddHost: () async => did.add('add host'),
        onOpenLocal: () async => did.add('local'),
        onOpenLocalAgent: () async => did.add('local agent'),
        onResumeLocal: () async => did.add('resume'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (did, sessions);
}

Finder _card(String name) =>
    find.ancestor(of: find.text(name), matching: find.byType(TuiMachineCard));

Finder _in(String card, String key) =>
    find.descendant(of: _card(card), matching: find.byKey(ValueKey(key)));

Finder _menuOf(String card) => find.descendant(
  of: _card(card),
  matching: find.byType(TuiMenuButton<VoidCallback>),
);

double _menuOpacity(WidgetTester tester, String card) => tester
    .widget<Opacity>(
      find.ancestor(of: _menuOf(card), matching: find.byType(Opacity)).first,
    )
    .opacity;

/// Tabs on until the focus is inside [target].
Future<void> _tabTo(WidgetTester tester, Finder target) async {
  final wanted = tester.element(target);
  for (var i = 0; i < 60; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) continue;
    var inside = context == wanted;
    context.visitAncestorElements((e) {
      if (e == wanted) inside = true;
      return !inside;
    });
    if (inside) return;
  }
  fail('Tab never reached $target');
}

void main() {
  setUp(sessionLog.entries.clear);

  testWidgets(
    'Home counts the machines and databases, shows this machine first among '
    'the cards, the databases lately first, and the tiles that add either',
    (tester) async {
      await _pump(tester);

      expect(find.text('3 machines · 2 databases'), findsOneWidget);
      expect(find.text('MACHINES'), findsOneWidget);
      expect(find.text('RECENT DATABASES'), findsOneWidget);
      expect(find.byType(TuiMachineCard), findsNWidgets(3));
      expect(
        tester.getTopLeft(_card('This machine')).dx,
        lessThan(tester.getTopLeft(_card('dev-box')).dx),
      );
      expect(find.text('Linux · local'), findsOneWidget);
      expect(find.text('LOCAL'), findsOneWidget);
      expect(find.text('DEV'), findsOneWidget);
      expect(find.text('PROD'), findsOneWidget);
      expect(find.text('Not connected'), findsNWidgets(2));

      expect(find.text('Redis · via prod-api'), findsOneWidget);
      expect(find.text('PostgreSQL · via dev-box'), findsOneWidget);
      double left(String name) =>
          tester.getTopLeft(find.widgetWithText(TuiOpenRow, name)).dx;
      expect(left('redis-cache'), lessThan(left('pg-main')));
      expect(find.byType(TuiAddTile), findsNWidgets(2));
      // The tiles are the way to add here, not buttons in the header.
      expect(find.byType(TuiEmptyCard), findsNothing);
      expect(find.bySemanticsLabel('Add host'), findsOneWidget);
      // This machine is a card, so not a shortcut too.
      expect(find.text('This machine'), findsOneWidget);
    },
    variant: _desktop,
  );

  testWidgets("each machine card's buttons, tap and menu do what they say", (
    tester,
  ) async {
    final (did, _) = await _pump(tester);
    Future<void> tap(Finder finder) async {
      did.clear();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(_in('This machine', 'host-connect'));
    expect(did, ['local']);
    await tap(_in('This machine', 'host-agent'));
    expect(did, ['local agent']);
    await tap(find.text('This machine'));
    expect(did, ['local']);
    await tap(_menuOf('This machine'));
    await tap(find.text('Resume session…'));
    expect(did, ['resume']);

    // With Agent mode on, the card and that button are the agents', and
    // Connect the plain terminal.
    await tap(_in('dev-box', 'host-connect'));
    expect(did, ['terminal box']);
    await tap(_in('dev-box', 'host-agent'));
    expect(did, ['open box']);
    await tap(find.text('dev-box'));
    expect(did, ['open box']);
    expect(_in('prod-api', 'host-agent'), findsNothing);
    await tap(_in('prod-api', 'host-connect'));
    expect(did, ['open api']);

    await tap(_menuOf('prod-api'));
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit host · prod-api'), findsOneWidget);
  }, variant: _desktop);

  testWidgets(
    'a database row opens its database, and each tile adds its kind',
    (tester) async {
      final (did, sessions) = await _pump(tester);

      await tester.tap(find.widgetWithText(TuiOpenRow, 'pg-main'));
      await tester.pump();
      expect(sessions.activeDb?.db.id, 'pg');

      await tester.tap(find.bySemanticsLabel('Add host'));
      await tester.pumpAndSettle();
      expect(did, ['add host']);

      await tester.tap(find.bySemanticsLabel('Add database'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Import URI'), findsOneWidget);
    },
    variant: _desktop,
  );

  testWidgets(
    'the keyboard reaches a card, its ⋯ shows with the focus, and Enter works '
    'a button and a tile',
    (tester) async {
      final (did, _) = await _pump(tester);
      expect(_menuOpacity(tester, 'prod-api'), 0);

      await _tabTo(tester, _in('prod-api', 'host-connect'));
      expect(_menuOpacity(tester, 'prod-api'), 1);
      expect(_menuOpacity(tester, 'dev-box'), 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(did, ['open api']);

      did.clear();
      await _tabTo(tester, find.widgetWithText(TuiAddTile, 'Add host'));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(did, ['add host']);
    },
    variant: _desktop,
  );

  testWidgets('a pointer over a card shows its ⋯', (tester) async {
    await _pump(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('dev-box')));
    await tester.pumpAndSettle();
    expect(_menuOpacity(tester, 'dev-box'), 1);
    expect(_menuOpacity(tester, 'prod-api'), 0);
  }, variant: _desktop);

  testWidgets(
    'a screen reader hears the heading, each card and its buttons, and the '
    'tiles as buttons',
    (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester);

      expect(
        tester.getSemantics(find.text('Home')),
        isSemantics(isHeader: true, label: 'Home'),
      );
      final card = tester.getSemantics(find.text('prod-api'));
      expect(card.label, contains('prod-api'));
      expect(card.label, contains('deploy@prod-api'));
      expect(card.label, contains('Not connected'));
      expect(card.label, contains('PROD'));
      expect(card, isSemantics(hasTapAction: true));
      // dev-box's and prod-api's; this machine's is Open.
      expect(find.bySemanticsLabel('Connect'), findsNWidgets(2));
      expect(find.bySemanticsLabel('Open'), findsOneWidget);
      // Both this machine's and dev-box's.
      expect(find.bySemanticsLabel('Agent mode'), findsNWidgets(2));
      // Its ⋯ is there to be read even while the pointer is elsewhere.
      expect(find.bySemanticsLabel('Show menu'), findsNWidgets(5));
      for (final (title, hint) in [
        ('Add host', 'A machine over SSH'),
        ('Add database', 'PostgreSQL, Redis, MongoDB, SQLite'),
      ]) {
        expect(
          tester.getSemantics(find.bySemanticsLabel(title)),
          isSemantics(
            isButton: true,
            label: title,
            hint: hint,
            hasTapAction: true,
          ),
        );
      }
      handle.dispose();
    },
    variant: _desktop,
  );

  testWidgets(
    'with nothing saved the welcome has its cards and no machine cards or '
    'tiles',
    (tester) async {
      final (did, _) = await _pump(
        tester,
        hosts: const [],
        databases: const [],
      );

      expect(find.text('Welcome to Wren'), findsOneWidget);
      expect(
        find.text(
          'Terminals, files, databases and coding agents, here and on your '
          'servers.',
        ),
        findsOneWidget,
      );
      expect(find.text('Add an SSH host'), findsOneWidget);
      expect(find.text('Add a database'), findsOneWidget);
      // No sidebar here, so no folder to open: v2_home_test has that card.
      expect(find.text('Open a folder'), findsNothing);
      expect(find.byType(TuiMachineCard), findsNothing);
      expect(find.byType(TuiAddTile), findsNothing);
      // This machine's shell is a shortcut while there are no cards.
      expect(find.text('This machine'), findsOneWidget);
      // In a shortcut's own row, so its name is the size of the others'.
      expect(
        tester.widget<Text>(find.text('This machine')).style,
        tester.widget<Text>(find.text('Port forwarding')).style,
      );
      await tester.ensureVisible(find.text('This machine'));
      await tester.tap(find.text('This machine'));
      expect(did, ['local']);

      await tester.ensureVisible(find.bySemanticsLabel('Add host'));
      await tester.tap(find.bySemanticsLabel('Add host'));
      await tester.pumpAndSettle();
      expect(did, ['local', 'add host']);
      await tester.tap(find.bySemanticsLabel('Add database'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Import URI'), findsOneWidget);
    },
    variant: _desktop,
  );

  testWidgets('a phone has the same names, its adds in the header', (
    tester,
  ) async {
    await _pump(tester, size: const Size(400, 900));
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('2 machines · 2 databases'), findsOneWidget);
    expect(find.text('RECENT DATABASES'), findsOneWidget);
    expect(find.byType(TuiAddTile), findsNothing);
    expect(find.bySemanticsLabel('Add host'), findsOneWidget);
    expect(find.bySemanticsLabel('Add database'), findsOneWidget);
    expect(find.byType(HostEditPage), findsNothing);
    // Nothing sits ahead of the first button.
    expect(
      tester.getTopLeft(find.bySemanticsLabel('Add database')).dx,
      tester.getTopLeft(find.text('Home')).dx,
    );
  });
}
