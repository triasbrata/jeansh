import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/models/forward_setting.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/port_forwards.dart';
import 'package:sshbox/src/session/session_log.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/db_editor_page.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/known_hosts_page.dart';
import 'package:sshbox/src/ui/logs_page.dart';
import 'package:sshbox/src/ui/port_forwarding_page.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:xterm2/xterm.dart';

import 'tui_finders.dart';

const work = 'work';

const mine = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
  authMethod: SshAuthMethod.privateKey,
);

const theirs = HostProfile(
  id: 'theirs',
  label: 'work box',
  host: '10.0.0.5',
  username: 'me',
  authMethod: SshAuthMethod.privateKey,
  profileId: work,
);

const myDb = DbConnection(
  id: 'my-db',
  kind: DbKind.redis,
  hostId: 'mine',
  port: 6379,
  name: 'my cache',
);

const workDb = DbConnection(
  id: 'work-db',
  kind: DbKind.redis,
  hostId: 'theirs',
  port: 6379,
  name: 'work cache',
  profileId: work,
);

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

  /// send, resize and failure: nothing to do, nothing to say.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Seeds pins through the preferences: the store's write queue is one for the
/// whole run, and a write made in one widget test never completes a later one.
Map<String, Object> pins() => {
  'sshbox.knownhosts.v2': jsonEncode({
    '10.0.0.5:22': {'ssh-ed25519': 'SHA256:MINE'},
  }),
  'sshbox.knownhosts.v2.work': jsonEncode({
    '10.0.0.5:22': {'ssh-ed25519': 'SHA256:WORK'},
  }),
};

void main() {
  late InMemorySecretStore secrets;
  late HostRepository repository;

  /// Personal and Work, a host and a database each, at one address, with
  /// Personal showing.
  Future<void> seed(
    WidgetTester tester, {
    Map<String, Object> prefs = const {},
  }) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      ProfileStore.storageKey: jsonEncode({
        'active': defaultProfileId,
        'profiles': [
          Profile.personal.toJson(),
          const Profile(id: work, name: 'Work').toJson(),
        ],
      }),
      ...prefs,
    });
    profileStore.reset();
    await profileStore.load();
    addTearDown(profileStore.reset);
    secrets = InMemorySecretStore();
    repository = HostRepository(secrets);
    await repository.upsert(mine);
    await repository.upsert(theirs);
    await saveDatabases([myDb, workDb]);
  }

  testWidgets("Home lists the profile showing's hosts and databases, and a "
      "deleted database closes no other profile's tab", (tester) async {
    await seed(tester);
    final sessions = SessionManager();
    addTearDown(sessions.closeAll);
    sessions.openDb(workDb, 'work cache');
    await tester.pumpWidget(
      MaterialApp(
        home: HostsPage(
          repository: repository,
          secrets: secrets,
          sessions: sessions,
          onOpenHost: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('my box'), findsOneWidget);
    expect(find.text('my cache'), findsOneWidget);
    expect(find.text('work box'), findsNothing);
    expect(find.text('work cache'), findsNothing);

    // The database's card is the last with a menu.
    await tester.tap(find.byType(TuiMenuButton<VoidCallback>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Delete'));
    await tester.pumpAndSettle();
    expect([for (final db in await loadDatabases()) db.id], ['work-db']);
    expect([for (final tab in sessions.dbTabs) tab.db.id], ['work-db']);

    await profileStore.select(work);
    await tester.pumpAndSettle();
    expect(find.text('work box'), findsOneWidget);
    expect(find.text('work cache'), findsOneWidget);
    expect(find.text('my box'), findsNothing);
  });

  // One test for both profiles: see [pins] on writing from more than one.
  testWidgets("deleting a host offers to forget its own profile's key, "
      'though another profile has a host at that address', (tester) async {
    await seed(tester, prefs: pins());
    await saveDatabases([]);
    await tester.pumpWidget(
      MaterialApp(
        home: HostsPage(
          repository: repository,
          secrets: secrets,
          sessions: SessionManager(),
          onOpenHost: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> deleteAndForget() async {
      await tester.tap(find.byType(TuiMenuButton<VoidCallback>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Forget'));
      await tester.pumpAndSettle();
    }

    await deleteAndForget();
    expect(await KnownHostStore().pins(), isEmpty);
    expect(await KnownHostStore(work).pins(), hasLength(1));

    await profileStore.select(work);
    await tester.pumpAndSettle();
    await deleteAndForget();
    expect(await KnownHostStore(work).pins(), isEmpty);
  });

  testWidgets("Known hosts is the profile showing's", (tester) async {
    await seed(tester, prefs: pins());
    await profileStore.select(work);
    await tester.pumpWidget(
      MaterialApp(home: KnownHostsPage(repository: repository)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('work box'), findsOneWidget);
    expect(find.textContaining('my box'), findsNothing);
    expect(find.textContaining('MINE'), findsNothing);
  });

  testWidgets("Logs are the profile showing's", (tester) async {
    await seed(tester);
    addTearDown(sessionLog.entries.clear);
    sessionLog.start(mine);
    sessionLog.start(theirs);
    await profileStore.select(work);
    await tester.pumpWidget(
      MaterialApp(
        home: LogsPage(repository: repository, onOpenHost: (_) async {}),
      ),
    );
    // An open session's row ticks, so the page never settles.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('work box'), findsOneWidget);
    expect(find.text('my box'), findsNothing);
  });

  testWidgets("port forwards are the profile showing's, and a new one joins "
      'it', (tester) async {
    await seed(tester);
    final forwards = PortForwards(secrets: secrets);
    await forwards.load();
    await forwards.save(
      const ForwardSetting(id: 'f1', hostId: 'mine', name: 'my tunnel'),
    );
    await profileStore.select(work);
    await tester.pumpWidget(
      MaterialApp(
        home: PortForwardingPage(
          forwards: forwards,
          repository: repository,
          secrets: secrets,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('my tunnel'), findsNothing);
    expect(find.text('No port forwards yet'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Add port forward'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TuiDropdown<String>));
    await tester.pumpAndSettle();
    expect(find.text('my box'), findsNothing);
    await tester.tap(find.text('work box').last);
    await tester.pumpAndSettle();
    Finder field(String label) => find.descendant(
      of: find.widgetWithText(TuiField, label),
      matching: find.byType(TextField),
    );
    await tester.enterText(field('Tablet port'), '5432');
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(forwards.runs.last.setting.profileId, work);
    expect(find.text('work box'), findsOneWidget);
    expect(find.text('my tunnel'), findsNothing);

    // Edited, it stays in its own.
    await tester.tap(find.text('work box'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(forwards.runs.last.setting.profileId, work);
  });

  testWidgets("a pane's New tab offers the profile showing's hosts", (
    tester,
  ) async {
    await seed(tester);
    await profileStore.select(work);
    final sessions = SessionManager();
    addTearDown(sessions.closeAll);
    await sessions
        .open(theirs, transport: (_, _) => _Shell())
        .connect(secrets: secrets);
    await tester.pumpWidget(
      MaterialApp(
        home: TabsShell(
          repository: repository,
          secrets: secrets,
          sessions: sessions,
          onOpenHost: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getCenter(find.byType(TerminalView)),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('New tab…'));
    await tester.pumpAndSettle();
    expect(find.text('work box'), findsWidgets);
    expect(find.text('my box'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  group('a database', () {
    Future<DbConnection> save(
      WidgetTester tester, {
      DbConnection? existing,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => editDatabase(
                context,
                hosts: const [theirs],
                secrets: secrets,
                existing: existing,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SAVE'));
      await tester.pumpAndSettle();
      return (await loadDatabases()).last;
    }

    testWidgets('added joins the profile showing', (tester) async {
      await seed(tester);
      await saveDatabases([]);
      await profileStore.select(work);
      expect((await save(tester)).profileId, work);
    });

    testWidgets('edited stays in its own', (tester) async {
      await seed(tester);
      await saveDatabases([workDb]);
      expect((await save(tester, existing: workDb)).profileId, work);
    });
  });

  testWidgets('a host takes keys and jump hosts from its own profile only', (
    tester,
  ) async {
    await seed(tester);
    await secrets.write(SecretKeys.privateKey('theirs'), 'PEM');
    await tester.pumpWidget(
      MaterialApp(
        home: HostEditPage(
          repository: repository,
          secrets: secrets,
          existing: mine,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openHostTab(tester, 'Connection');
    await tester.tap(find.text('None, connect directly'));
    await tester.pumpAndSettle();
    expect(find.text('work box'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await openHostTab(tester, 'Sign-in');

    final useOther = find.bySemanticsLabel("Use another host's key");
    await tester.ensureVisible(useOther);
    await tester.tap(useOther);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('No other host has a key saved'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });
}
