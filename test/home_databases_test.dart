import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_links.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/wire.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';

/// A database with one table, that answers any SQL with two rows and fails
/// on `boom`.
class _FakeSession extends DbSession {
  var closed = false;

  @override
  String get hint => 'SQL';

  @override
  Future<Map<String, List<DbObject>>> objects(
    String filter, {
    String? type,
  }) async => {
    if ('users'.contains(filter))
      'public': [(name: 'users', type: 'BASE TABLE')],
  };

  @override
  Future<String> queryFor(String group, String name) async =>
      'SELECT * FROM $group.$name;';

  @override
  Future<DbResult> run(String query) async {
    if (query.contains('boom')) throw const DbException('ERROR: boom');
    return const DbResult(
      columns: ['id', 'name'],
      rows: [
        ['1', 'ann'],
        ['2', null],
      ],
      note: 'SELECT 2',
    );
  }

  @override
  Future<void> close() async {
    closed = true;
    await super.close();
  }
}

void main() {
  test('a database opened twice has one tab, and closing the one showing '
      'lands on its left-hand neighbour, then on the host list', () {
    final sessions = SessionManager();
    const a = DbConnection(
      id: 'a',
      kind: DbKind.redis,
      hostId: 'box',
      port: 6379,
    );
    const b = DbConnection(
      id: 'b',
      kind: DbKind.mongo,
      hostId: 'box',
      port: 27017,
    );
    sessions
      ..openDb(a, 'A')
      ..openDb(b, 'B')
      ..openDb(a, 'A again');
    expect([for (final tab in sessions.dbTabs) tab.title], ['A', 'B']);
    expect(sessions.activeDb?.title, 'A');

    sessions
      ..select(null, db: sessions.dbTabs.last)
      ..closeDb(sessions.dbTabs.last);
    expect(sessions.activeDb?.title, 'A');
    sessions.closeDb(sessions.dbTabs.single);
    expect(sessions.activeDb, isNull);
    expect(sessions.activeId, isNull);
  });

  // On Home, not the tab chip that shares its name.
  final card = find.descendant(
    of: find.byType(HomeRow),
    matching: find.text('PostgreSQL on db box'),
  );
  final closeTab = find.byTooltip('Close PostgreSQL on db box');

  // A phone in portrait, and a tablet.
  for (final width in [400.0, 1200.0]) {
    testWidgets('at $width dp: Add offers Host and Database above it, a '
        'saved database is on Home and opens in a tab, and is deleted from '
        'its card', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final secrets = InMemorySecretStore();
      final repository = HostRepository(secrets);
      await repository.upsert(
        const HostProfile(
          id: 'box',
          label: 'db box',
          host: 'db.example',
          username: 'me',
        ),
      );
      final sessions = SessionManager();
      final session = _FakeSession();
      var opens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: TabsShell(
            repository: repository,
            secrets: secrets,
            sessions: sessions,
            onOpenHost: (_) async {},
            openDatabase:
                (
                  db, {
                  required confirmHostKey,
                  required onSignIn,
                  required askSecret,
                }) async {
                  opens++;
                  return session;
                },
          ),
        ),
      );
      await tester.pumpAndSettle();
      // No databases, so no heading for them.
      expect(find.text('RECENT DATABASES'), findsNothing);

      // The header has a button for each thing to add, and no menu.
      expect(find.bySemanticsLabel('Add'), findsNothing);
      expect(find.bySemanticsLabel('Add host'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Add database'));
      await tester.pumpAndSettle();
      // Filled from a URI, its password too. One the app cannot read says
      // why, and stays open.
      await tester.tap(find.bySemanticsLabel('Import URI'));
      await tester.pumpAndSettle();
      final uriField = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.hintText?.startsWith('postgresql://') == true,
      );
      await tester.enterText(uriField, 'oracle://db.example/shop');
      await tester.tap(find.bySemanticsLabel('Import'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Not a database URI'), findsOneWidget);
      await tester.enterText(
        uriField,
        'postgresql://ann:s3cret@localhost:5432/shop',
      );
      await tester.tap(find.bySemanticsLabel('Import'));
      await tester.pumpAndSettle();
      expect(uriField, findsNothing);
      // Host starts empty; this one goes through the saved host.
      await tester.tap(find.byType(TuiDropdown<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('db box').last);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Save'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(HostsPage),
          matching: find.text('Home'),
        ),
        findsOneWidget,
      );
      expect(find.text('RECENT DATABASES'), findsOneWidget);
      expect(card, findsOneWidget);
      // A phone's card names the login, a wide row how it is reached.
      expect(
        find.text(
          width < 600
              ? 'PostgreSQL · ann@localhost:5432/shop'
              : 'PostgreSQL · via db box',
        ),
        findsOneWidget,
      );
      final saved = (await loadDatabases()).single;
      expect(await secrets.read(DbConnection.passwordKey(saved.id)), 's3cret');

      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(closeTab, findsOneWidget);
      expect(sessions.activeDb?.db.id, saved.id);
      // Home and back: the same tab, on the same connection, as it was left.
      await tester.tap(find.byTooltip('Home'));
      await tester.pumpAndSettle();
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(closeTab, findsOneWidget);
      expect(opens, 1);

      // Its close button lets the connection go, and lands on Home.
      await tester.tap(closeTab);
      await tester.pumpAndSettle();
      expect(session.closed, isTrue);
      expect(closeTab, findsNothing);
      expect(card, findsOneWidget);

      // The sidebar's tree holds a connection of its own, on the old
      // settings: an edit from the card lets it go, and so does a delete.
      DbLinkState link() => sessions.dbLinks.of(saved.id).state;
      Future<void> connect() async {
        await sessions.dbLinks.connect(saved.id, (_) async => _FakeSession());
        await tester.pump();
        expect(link(), DbLinkState.on);
      }

      // With no v2 shell around it Home opens the editor as a dialog, which
      // the app draws from 720 dp up. A phone's page is v2_database_test's.
      tester.view.physicalSize = const Size(1200, 900);
      await tester.pumpAndSettle();

      await connect();
      await tester.tap(find.byType(TuiMenuButton<VoidCallback>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Edit'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Save'));
      await tester.pumpAndSettle();
      expect(link(), DbLinkState.off);

      await connect();
      await tester.tap(find.byType(TuiMenuButton<VoidCallback>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('RECENT DATABASES'), findsNothing);
      expect(await loadDatabases(), isEmpty);
      expect(await secrets.read(DbConnection.passwordKey(saved.id)), isNull);
      expect(link(), DbLinkState.off);

      // Added elsewhere, as the sidebar and the palette do: Hosts shows it.
      await repository.upsert(
        const HostProfile(
          id: 'new',
          label: 'added box',
          host: 'new.example',
          username: 'me',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('added box'), findsOneWidget);
      await saveDatabases([saved]);
      await tester.pumpAndSettle();
      expect(card, findsOneWidget);
    });
  }
}
