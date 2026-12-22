import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/title_bar.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/files_body.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/git_body.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/update/updater.dart';

const work = 'work';

const mine = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
);

const theirs = HostProfile(
  id: 'theirs',
  label: 'work box',
  host: '10.0.0.9',
  username: 'you',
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

/// A database that never connects: its tab is what is looked at.
Future<DbSession> _never(
  DbConnection db, {
  required Future<bool> Function(HostKeyCheck check) confirmHostKey,
  required void Function(Uri) onSignIn,
}) => Completer<DbSession>().future;

class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final controller = V2ShellController();
  final opened = <String>[];
  final deleted = <String>[];
  final home = HomeStore(connect: (_, _) async => null);

  Finder get field => find.bySemanticsLabel(RegExp('^Search, '));

  String crumbs(WidgetTester tester) =>
      tester.getSemantics(field).label.substring('Search, '.length);

  DbTab database(String id, {String? profile}) {
    sessions.openDb(
      DbConnection(
        id: id,
        kind: DbKind.redis,
        hostId: 'mine',
        port: 6379,
        name: id,
        profileId: profile,
      ),
      id,
    );
    return sessions.dbTabs.last;
  }

  Future<LiveSession> shell(HostProfile host) async {
    final session = sessions.open(host, transport: (_, _) => _Shell());
    await session.connect(secrets: secrets);
    return session;
  }
}

/// Personal with one host, and Work with one, Personal showing.
Future<_Rig> _open(
  WidgetTester tester, {
  Size size = const Size(1200, 800),
  List<HostProfile> hosts = const [mine, theirs],
  Map<String, Object> prefs = const {},
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    ProfileStore.storageKey: jsonEncode({
      'active': defaultProfileId,
      'profiles': [
        Profile.personal.toJson(),
        const Profile(
          id: work,
          name: 'Work',
          colour: ProfileColour.orange,
        ).toJson(),
      ],
    }),
    'sshbox.telemetry.notice': true,
    ...prefs,
  });
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  final rig = _Rig();
  addTearDown(rig.sessions.closeAll);
  addTearDown(rig.home.dispose);
  for (final host in hosts) {
    await rig.repository.upsert(host);
  }
  await tester.pumpWidget(
    MaterialApp(
      home: V2Shell(
        repository: rig.repository,
        secrets: rig.secrets,
        sessions: rig.sessions,
        tabs: rig.tabs,
        controller: rig.controller,
        onOpenHost: (id) async => rig.opened.add(id),
        home: rig.home,
        onOpenFile: (_, _, {line, highlight}) {},
        onOpenDiff: (_, _) {},
        onOpenAgent: (_, _) {},
        onDeleteProfile: (id) async {
          rig.deleted.add(id);
          await profileStore.remove(id);
        },
        child: TabsShell(
          controller: rig.tabs,
          repository: rig.repository,
          secrets: rig.secrets,
          sessions: rig.sessions,
          onOpenHost: (_) async {},
          openDatabase: _never,
        ),
      ),
    ),
  );
  await _settle(tester);
  return rig;
}

/// A database's tab spins for ever while it connects, so pages never settle.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

Finder _named(String label) => find.bySemanticsLabel(label);

/// [text] in the sidebar's Home, the breadcrumb aside.
Finder _inSidebar(String text) =>
    find.descendant(of: find.byType(HomeMode), matching: find.text(text));

void main() {
  testWidgets('a wide window has the sidebar beside the tabs, a narrow one the '
      'tabs alone', (tester) async {
    final rig = await _open(tester);
    expect(rig.field, findsOneWidget);
    expect(rig.crumbs(tester), 'Personal › Hosts');
    expect(_named('Hosts'), findsWidgets);
    expect(_named('Home'), findsOneWidget, reason: 'the mode, not a tab');

    tester.view.physicalSize = const Size(400, 800);
    await _settle(tester);
    expect(rig.field, findsNothing);
    expect(_named('Home'), findsOneWidget, reason: 'the strip as it was');
    expect(rig.controller.openPalette(), isFalse);
    expect(rig.controller.searchFiles(), isFalse);
  });

  testWidgets('with no host, Home says so and Add host opens the editor, and '
      'the host saved there takes the message away', (tester) async {
    final rig = await _open(tester, hosts: const []);
    expect(_inSidebar('No workspace yet'), findsOneWidget);
    await _tap(tester, find.text('ADD HOST'));
    expect(find.byType(HostEditPage), findsOneWidget);

    await rig.repository.upsert(mine);
    await tester.pageBack();
    await _settle(tester);
    expect(_inSidebar('No workspace yet'), findsNothing);
  });

  testWidgets('Open tabs lists what is not a shell, a tap shows it, the field '
      'says where that is, and ✕ closes it', (tester) async {
    final rig = await _open(tester);
    expect(_inSidebar('Open tabs'), findsNothing);
    await rig.shell(mine);
    rig.database('orders');
    await _settle(tester);
    expect(_inSidebar('Open tabs'), findsOneWidget);
    expect(_inSidebar('orders'), findsOneWidget);
    expect(
      _inSidebar('my box'),
      findsOneWidget,
      reason: 'the workspace switcher alone: a shell is not listed',
    );
    expect(rig.crumbs(tester), 'Personal › orders');

    // A plain shell is under Hosts.
    await _tap(tester, find.text('my box').last);
    expect(rig.crumbs(tester), 'Personal › Hosts');

    await _tap(tester, _inSidebar('orders'));
    expect(rig.sessions.activeDb?.db.id, 'orders');

    rig.sessions.showTransfers();
    await _settle(tester);
    expect(_inSidebar('Transfers'), findsOneWidget);

    await _tap(tester, _inSidebar('Hosts'));
    expect(rig.sessions.activeDb, isNull);
    expect(rig.sessions.activeId, isNull);

    await _tap(tester, _named('Close orders'));
    // Asked first, as the strip's own ✕ asks.
    final confirm = find.descendant(
      of: find.byType(Dialog),
      matching: find.bySemanticsLabel('Close'),
    );
    if (confirm.evaluate().isNotEmpty) await _tap(tester, confirm);
    expect(rig.sessions.dbTabs, isEmpty);
  });

  testWidgets('each profile keeps its own tabs: switching closes nothing and '
      'comes back to the tab it was on', (tester) async {
    final rig = await _open(tester);
    rig.database('mine-db');
    rig.database('second-db');
    rig.sessions.select(null, db: rig.sessions.dbTabs.first);
    await _settle(tester);

    await _tap(tester, _named('Profile Work'));
    expect(profileStore.activeId, work);
    expect(_inSidebar('mine-db'), findsNothing);
    expect(find.text('mine-db'), findsNothing, reason: 'nor on the strip');
    expect(rig.sessions.activeDb, isNull, reason: 'Work has no tab yet');
    expect(rig.sessions.dbTabs, hasLength(2), reason: 'nothing closed');
    await rig.shell(theirs);
    rig.database('work-db', profile: work);
    await _settle(tester);
    expect(rig.crumbs(tester), 'Work › work-db');

    await _tap(tester, _named('Profile Personal'));
    expect(rig.sessions.activeDb?.db.id, 'mine-db');
    expect(_inSidebar('work-db'), findsNothing);
    expect(rig.crumbs(tester), 'Personal › mine-db');

    await _tap(tester, _named('Profile Work'));
    expect(rig.sessions.activeDb?.db.id, 'work-db');
  });

  testWidgets("opening another profile's tab brings its profile, and closing a "
      "profile's last tab stays in it", (tester) async {
    final rig = await _open(tester);
    rig.database('mine-db');
    await _settle(tester);

    // As a link or a notification does.
    await rig.shell(theirs);
    await _settle(tester);
    expect(profileStore.activeId, work);

    final work1 = rig.database('work-db', profile: work);
    await _settle(tester);
    rig.sessions.closeDb(work1);
    await rig.sessions.close(rig.sessions.sessions.single.id);
    await _settle(tester);
    expect(profileStore.activeId, work, reason: 'closing is not switching');
    expect(rig.sessions.activeDb, isNull);
    expect(rig.sessions.dbTabs, hasLength(1));
  });

  testWidgets('a tab dragged in one profile leaves the other order be', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.database('mine-db');
    rig.database('work-a', profile: work);
    rig.database('work-b', profile: work);
    await _settle(tester);
    expect(profileStore.activeId, work);
    rig.sessions.setTabOrder(['db:work-b', 'db:work-a', 'db:mine-db']);
    await _settle(tester);
    expect(
      [for (final tab in shellTabs(rig.sessions)) tab.label],
      ['work-b', 'work-a'],
    );
    final strip = tester.widget<TabStrip>(find.byType(TabStrip));
    strip.onReorder!([
      for (final tab in rig.sessions.dbTabs.skip(1)) 'database:${tab.id}',
    ]);
    expect(rig.sessions.tabOrder, hasLength(3));
    expect(rig.sessions.tabOrder.last, 'db:mine-db');
  });

  testWidgets('the four modes swap the body; the rail keeps them, and a mode '
      'tapped there opens the sidebar again', (tester) async {
    await _open(tester);
    await _tap(tester, _named('Database'));
    expect(find.text('Database is not in the sidebar yet.'), findsOneWidget);
    expect(_inSidebar('Hosts'), findsNothing);
    await _tap(tester, _named('Git'));
    expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);

    await _tap(tester, _named('Hide sidebar'));
    expect(find.byKey(GitModeBody.bodyKey), findsNothing);
    expect(_named('Show sidebar'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(V2Shell.collapsedKey), isTrue);

    await _tap(tester, _named('Files'));
    expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);
    expect(prefs.getBool(V2Shell.collapsedKey), isFalse);
  });

  testWidgets('a sidebar left collapsed comes back so, with a search and the '
      'profiles down the rail', (tester) async {
    final rig = await _open(tester, prefs: {V2Shell.collapsedKey: true});
    expect(rig.field, findsNothing);
    expect(_named('Profile Work'), findsOneWidget);
    await _tap(tester, _named('Profile Work'));
    expect(profileStore.activeId, work);
    await _tap(tester, _named('Search'));
    expect(find.byType(TuiDialog), findsOneWidget);
  });

  testWidgets('⌘⇧F opens Files, from the rail too', (tester) async {
    final rig = await _open(tester, prefs: {V2Shell.collapsedKey: true});
    expect(rig.controller.searchFiles(), isTrue);
    await _settle(tester);
    expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);
  });

  testWidgets('the palette narrows by every word, moves with the arrows and '
      'goes with Enter', (tester) async {
    final rig = await _open(tester);
    rig.database('orders');
    await _settle(tester);
    rig.sessions.select(null);
    await _settle(tester);

    await _tap(tester, rig.field);
    Finder inPalette(String text) =>
        find.descendant(of: find.byType(Dialog), matching: find.text(text));
    expect(inPalette('orders'), findsOneWidget);
    expect(inPalette('my box'), findsOneWidget);
    expect(inPalette('work box'), findsNothing, reason: "Personal's alone");
    expect(inPalette('New profile'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'box 10.0');
    await _settle(tester);
    expect(inPalette('orders'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(rig.opened, ['mine']);
    expect(find.byType(Dialog), findsNothing);

    // Two modes match: the second down, and back up and round.
    await _tap(tester, rig.field);
    await tester.enterText(find.byType(TextField), 'mode git');
    await tester.enterText(find.byType(TextField), 'mode');
    await _settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);
  });

  testWidgets('the palette shows a tab, switches profile, adds a host and '
      'opens Settings', (tester) async {
    final rig = await _open(tester);
    rig.database('orders');
    await _settle(tester);
    rig.sessions.select(null);
    await _settle(tester);
    Future<void> pick(String text) async {
      expect(rig.controller.openPalette(), isTrue);
      await _settle(tester);
      await tester.enterText(find.byType(TextField), text);
      await _settle(tester);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
    }

    await pick('orders');
    expect(rig.sessions.activeDb?.db.id, 'orders');
    await pick('dashboard');
    expect(rig.sessions.activeDb, isNull);
    await pick('Work profile');
    expect(profileStore.activeId, work);
    await pick('New profile');
    expect(find.text('NAME'), findsOneWidget);
    await _tap(tester, find.bySemanticsLabel('Cancel'));
    await pick('Add host');
    expect(find.byType(HostEditPage), findsOneWidget);
    await tester.pageBack();
    await _settle(tester);
    await pick('Settings');
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('a tap on a line of the palette goes there', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, rig.field);
    await _tap(
      tester,
      find.descendant(of: find.byType(Dialog), matching: find.text('my box')),
    );
    expect(rig.opened, ['mine']);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('with the tabs at the side, their first row is Hosts beside the '
      'sidebar', (tester) async {
    addTearDown(() => tabPosition.value = TabPosition.top);
    tabPosition.value = TabPosition.left;
    await _open(tester);
    expect(_named('Hosts'), findsWidgets);
    expect(
      find.descendant(of: find.byType(TabStrip), matching: find.text('Hosts')),
      findsOneWidget,
    );
  });

  testWidgets("the rail is wide enough to keep the panel clear of the Mac's "
      'window buttons', (tester) async {
    addTearDown(() => titleBar.value = (inset: 78, height: 40));
    final before = titleBar.value;
    await _open(tester, prefs: {V2Shell.collapsedKey: true});
    expect(tester.getTopLeft(find.byType(TabsShell)).dx, V2Shell.railWidth + 0);
    titleBar.value = (inset: 100, height: before.height);
    await _settle(tester);
    expect(tester.getTopLeft(find.byType(TabsShell)).dx, 92);
  });

  testWidgets('every kind of tab is listed and shown from its line', (
    tester,
  ) async {
    final rig = await _open(tester);
    final session = await rig.shell(mine);
    final sessions = rig.sessions;
    session
      ..openFile('/tmp/notes.txt')
      ..openChat()
      ..openGit()
      ..openDiff(
        GitDiff(
          key: 'd',
          title: 'a.dart',
          subtitle: 'staged',
          read: () async => '',
        ),
      )
      ..openWeb(Uri.parse('https://example.com'));
    rig.database('orders');
    sessions.showTransfers();
    // Read without a frame: the pages behind these tabs want a real host.
    final tabs = shellTabs(sessions);
    expect(
      [for (final tab in tabs) tab.icon],
      [
        Icons.terminal,
        Icons.forum_outlined,
        Icons.account_tree_outlined,
        Icons.difference_outlined,
        Icons.description_outlined,
        Icons.public,
        Icons.storage,
        Icons.swap_vert,
      ],
    );
    for (var i = 0; i < tabs.length; i++) {
      tabs[i].select();
      expect(
        [for (final tab in shellTabs(sessions)) tab.active].indexOf(true),
        i,
        reason: tabs[i].label,
      );
    }
    expect(tabs.last.label, 'Transfers');
    // Gone again before a frame draws them.
    await sessions.closeAll();
    sessions.closeTransfers();
    sessions.closeDb(sessions.dbTabs.single);
  });

  testWidgets('the gear opens Settings, and the download icon marks a newer '
      'release', (tester) async {
    await _open(tester);
    const badge = ValueKey('update-badge');
    expect(find.byKey(badge), findsNothing);
    await _tap(tester, _named('Check for updates'));
    expect(find.textContaining('takes no updates'), findsOneWidget);

    updateAvailable.value = const Update(
      version: '9.9.9',
      build: 999,
      path: 'x',
      size: 1,
      sha256: 'x',
    );
    addTearDown(() => updateAvailable.value = null);
    await _settle(tester);
    expect(find.byKey(badge), findsOneWidget);
    // The sidebar's, ahead of the chip on the Home page.
    await _tap(tester, _named('Update 9.9.9').first);
    expect(find.textContaining('9.9.9'), findsWidgets);
    expect(find.byType(Dialog), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await _settle(tester);

    await tester.pump(const Duration(seconds: 10));
    await _tap(tester, _named('Settings'));
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('a new profile is named, coloured and shown; a blank name makes '
      'none', (tester) async {
    await _open(tester);
    await _tap(tester, _named('New profile'));
    await _tap(tester, find.bySemanticsLabel('Create'));
    expect(profileStore.profiles, hasLength(2));
    await tester.enterText(find.byType(TextField), 'Lab');
    await _tap(tester, _named('Pink'));
    await _tap(tester, find.bySemanticsLabel('Create'));
    expect(profileStore.active.name, 'Lab');
    expect(profileStore.active.colour, ProfileColour.pink);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets("a profile's menu renames and recolours it", (tester) async {
    await _open(tester);
    Future<void> menu(String profile, String item) async {
      await tester.longPress(_named('Profile $profile'));
      await _settle(tester);
      await _tap(tester, find.text(item));
    }

    await menu('Work', 'Rename…');
    await tester.enterText(find.byType(TextField), 'Office');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(profileStore.profiles.last.name, 'Office');

    await menu('Office', 'Colour…');
    expect(find.text('Orange ✓'), findsOneWidget);
    await _tap(tester, find.text('Purple'));
    expect(profileStore.profiles.last.colour, ProfileColour.purple);
  });

  testWidgets(
    'a right click deletes a profile once confirmed, never the last',
    (tester) async {
      final rig = await _open(tester);
      Future<void> rightClick(String profile) async {
        await tester.tapAt(
          tester.getCenter(_named('Profile $profile')),
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await _settle(tester);
      }

      await rightClick('Work');
      await _tap(tester, find.text('Delete…'));
      expect(find.textContaining('Removes its 1 host, keys'), findsOneWidget);
      await _tap(tester, find.bySemanticsLabel('Cancel'));
      expect(rig.deleted, isEmpty);

      await rightClick('Work');
      await _tap(tester, find.text('Delete…'));
      await _tap(tester, find.bySemanticsLabel('Delete'));
      expect(rig.deleted, [work]);
      expect(_named('Profile Work'), findsNothing);

      await rightClick('Personal');
      expect(find.text('last profile'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('an icon button still draws a character for its icon', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TuiIconButton(icon: '×', tooltip: 'Close', onPressed: () {}),
        ),
      ),
    );
    expect(find.text('×'), findsOneWidget);
  });

  testWidgets('the field drops the profile before it cuts the place short', (
    tester,
  ) async {
    Future<String> shown(double width, List<String> crumbs) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: Breadcrumb(
                  colour: ProfileColour.blue,
                  crumbs: crumbs,
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      );
      return tester
          .widget<RichText>(
            find.descendant(
              of: find.byType(Breadcrumb),
              matching: find.byType(RichText),
            ),
          )
          .text
          .toPlainText();
    }

    const crumbs = ['Personal', 'edot', 'svc-auth'];
    expect(await shown(600, crumbs), 'Personal  ›  edot  ›  svc-auth');
    final two = await shown(330, crumbs);
    expect(two, 'edot  ›  svc-auth');
    expect(await shown(90, crumbs), 'svc-auth');
  });
}
