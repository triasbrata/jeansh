// The phone's tabs (S8): the bar under the tab showing, and Open tabs.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/key_bar.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/termul/tui_button.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/phone_chrome.dart';
import 'package:sshbox/src/ui/v2/phone_tabs.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/shell_scope.dart';
import 'package:sshbox/src/ui/title_bar.dart';
import 'package:sshbox/src/ui/termul/tui_sheet.dart';

import 'fake_file_browser.dart';

const mine = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
);
const other = HostProfile(
  id: 'other',
  label: 'db box',
  host: '10.0.0.6',
  username: 'me',
);
const third = HostProfile(
  id: 'third',
  label: '',
  host: '10.0.0.7',
  username: 'me',
);

class _Shell implements SessionTransport, TerminalSession, ChannelCapable {
  /// The transcript a chat reads of the session it watches: one turn, open.
  @override
  Future<CommandChannel> open(String command) async {
    final history = !command.contains(' -f ') && command.contains('.jsonl');
    final line =
        '${jsonEncode({
          'type': 'user',
          'sessionId': _asking.sessionId,
          'message': {'role': 'user', 'content': 'why is it slow?'},
        })}\n';
    return (
      // As the host answers: the transcript's size, then its last bytes.
      output: history
          ? Stream.value(
              Uint8List.fromList(
                utf8.encode('${utf8.encode(line).length}\n$line'),
              ),
            )
          // The follow goes on; anything else says nothing and ends.
          : command.contains(' -f ')
          ? StreamController<Uint8List>(onCancel: () async {}).stream
          : const Stream<Uint8List>.empty(),
      write: (Uint8List data) {},
      close: () {},
    );
  }

  @override
  final ValueNotifier<SessionStatus> status = ValueNotifier(
    SessionStatus.connected,
  );

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async {
    status.value = SessionStatus.connected;
    return this;
  }

  @override
  // Cancelled when the tab reconnects: the future has to be the test's own,
  // or the reconnect waits for ever.
  Stream<String> get output =>
      StreamController<String>(onCancel: () async {}).stream;

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// A shell on a host with files: one picture, which the tab draws.
class _Files extends _Shell implements FileBrowseCapable {
  @override
  FileBrowser openFileBrowser() =>
      FakeFileBrowser()..putBinary('/srv/shot.png', _png);
}

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGBgAAAABQAB'
  'h6FO1AAAAABJRU5ErkJggg==',
);

/// A watched session stopped at a permission prompt.
const _asking = ClaudeAgent(
  sessionId: '3cae97ea-5874-4a0b-b8bd-6ad88edf0e2f',
  name: 'nginx look',
  cwd: '/srv/app',
  kind: 'background',
  id: '3cae97ea',
  status: 'idle',
  waitingFor: 'permission prompt',
  pid: 1241689,
);

class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final home = HomeStore(connect: (_, _) async => null);
  final opened = <String>[];
  final shells = <String, _Shell>{};

  Future<LiveSession> shell(HostProfile host) async {
    final transport = shells[host.id] = _Shell();
    final session = sessions.open(host, transport: (_, _) => transport);
    await session.connect(secrets: secrets);
    return session;
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<_Rig> _open(
  WidgetTester tester, {
  Size size = const Size(400, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    ProfileStore.storageKey: jsonEncode({
      'active': defaultProfileId,
      'profiles': [Profile.personal.toJson()],
    }),
    'sshbox.telemetry.notice': true,
  });
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  final rig = _Rig();
  addTearDown(rig.sessions.closeAll);
  addTearDown(rig.home.dispose);
  for (final host in [mine, other, third]) {
    await rig.repository.upsert(host);
  }
  await tester.pumpWidget(
    MaterialApp(
      home: V2Shell(
        repository: rig.repository,
        secrets: rig.secrets,
        sessions: rig.sessions,
        tabs: rig.tabs,
        controller: V2ShellController(),
        onOpenHost: (id) async => rig.opened.add(id),
        home: rig.home,
        onOpenFile: (_, _, {line, highlight}) {},
        onOpenDiff: (_, _) {},
        onOpenAgent: (_, _) {},
        onDeleteProfile: (_) async {},
        child: TabsShell(
          controller: rig.tabs,
          repository: rig.repository,
          secrets: rig.secrets,
          sessions: rig.sessions,
          onOpenHost: (id) async => rig.opened.add(id),
          openDatabase: (db, {required confirmHostKey, required onSignIn}) =>
              Completer<DbSession>().future,
        ),
      ),
    ),
  );
  await _settle(tester);
  return rig;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

Finder _named(String label) => find.bySemanticsLabel(label);

final _bar = find.byType(PhoneTabBar);
final _page = find.byType(PhoneOpenTabs);

Finder _inBar(String text) =>
    find.descendant(of: _bar, matching: find.text(text));
Finder _inPage(String text) =>
    find.descendant(of: _page, matching: find.text(text));

/// The rows of Open tabs, by their titles, top to bottom.
List<String> _rows(WidgetTester tester) => [
  for (final row in tester.widgetList<PhoneTabRow>(find.byType(PhoneTabRow)))
    row.tab.title,
];

Future<void> _openTabs(WidgetTester tester) async {
  await _tap(tester, find.bySemanticsLabel(RegExp(r'^Open tabs, \d')));
  expect(_page, findsOneWidget);
}

/// A press held and lifted: the tab's menu.
Future<void> _hold(WidgetTester tester, Finder finder) async {
  await tester.longPress(finder);
  await _settle(tester);
}

/// A press held, moved and lifted: a drag.
Future<void> _drag(WidgetTester tester, Finder from, Offset to) async {
  final gesture = await tester.startGesture(tester.getCenter(from));
  await tester.pump(const Duration(seconds: 1));
  await gesture.moveTo(to);
  await tester.pump();
  await tester.pump();
  await gesture.up();
  await _settle(tester);
}

/// Just inside the top of the row titled [text]: ahead of it, not onto it.
Offset _ahead(WidgetTester tester, String text) =>
    tester
        .getRect(
          find.ancestor(of: _inPage(text), matching: find.byType(PhoneTabRow)),
        )
        .topCenter +
    const Offset(0, 4);

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await _settle(tester);
}

void main() {
  testWidgets('a tab fills a phone over its bar, which the keyboard hides and '
      'whose arrow goes back to the modes', (tester) async {
    final rig = await _open(tester);
    expect(_bar, findsNothing, reason: 'Hosts has no bar');
    await rig.shell(mine);
    await rig.shell(other);
    await _settle(tester);

    expect(find.byType(PhoneHeader), findsNothing);
    expect(_inBar('db box'), findsOneWidget);
    expect(_named('Open tabs, 2'), findsOneWidget);
    expect(tester.getRect(_bar).bottom, 800);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _settle(tester);
    expect(_bar, findsNothing);
    tester.view.viewInsets = FakeViewPadding.zero;
    await _settle(tester);
    expect(_bar, findsOneWidget);

    await _tap(tester, _named('Back to modes'));
    expect(find.byType(PhoneHeader), findsOneWidget);
    expect(_bar, findsNothing);
    expect(rig.sessions.sessions, hasLength(2), reason: 'nothing closed');

    // The header's count lists the tabs; Done comes back to where it was.
    await _tap(tester, _named('Tabs, 2 open'));
    expect(_page, findsOneWidget);
    expect(_rows(tester), ['my box', 'db box']);
    await _tap(tester, _named('Done'));
    expect(_page, findsNothing);
    expect(find.byType(PhoneHeader), findsOneWidget);

    // The tab already showing comes over the mode screen again.
    await _tap(tester, _named('Tabs, 2 open'));
    await _tap(tester, _inPage('db box'));
    expect(_page, findsNothing);
    expect(_inBar('db box'), findsOneWidget);
    expect(find.byType(PhoneHeader), findsNothing);
  });

  testWidgets('a window of 600 or more with the tabs chosen down a side has '
      'them there, not in a bar', (tester) async {
    tabPosition.value = TabPosition.left;
    addTearDown(() => tabPosition.value = TabPosition.top);
    final rig = await _open(tester, size: const Size(650, 800));
    await rig.shell(mine);
    await _settle(tester);
    expect(_bar, findsNothing);
    final strip = tester.getRect(find.byType(TabStrip));
    expect((strip.left, strip.width < 325), (0, true));

    // Under 600 the bar is back, and on top chosen it is there from the start.
    tester.view.physicalSize = const Size(590, 800);
    await _settle(tester);
    expect(_bar, findsOneWidget);
    tester.view.physicalSize = const Size(650, 800);
    tabPosition.value = TabPosition.top;
    await _settle(tester);
    expect(_bar, findsOneWidget);
  });

  testWidgets('the tabs go down the right side from 600 to 719 wide, as the '
      'note in Settings says', (tester) async {
    tabPosition.value = TabPosition.right;
    addTearDown(() => tabPosition.value = TabPosition.top);
    final rig = await _open(tester, size: const Size(600, 800));
    await rig.shell(mine);
    await _settle(tester);
    for (final width in const [600.0, 719.0]) {
      tester.view.physicalSize = Size(width, 800);
      await _settle(tester);
      expect(_bar, findsNothing, reason: '$width');
      final strip = tester.getRect(find.byType(TabStrip));
      expect(
        (strip.right, strip.width < width / 2),
        (width, true),
        reason: '$width',
      );
    }
    tester.view.physicalSize = const Size(599, 800);
    await _settle(tester);
    expect(_bar, findsOneWidget);

    tester.view.physicalSize = const Size(650, 800);
    await tester.pumpWidget(
      const MaterialApp(home: SettingsPage(initialSection: 'tabs')),
    );
    await _settle(tester);
    for (final said in const [
      'In a narrower window, Left and Right list the tabs down the side',
      'under 600 wide they stay on top, or in a phone’s bar',
    ]) {
      expect(find.textContaining(said), findsOneWidget, reason: said);
    }
  });

  testWidgets('Open tabs filters, switches, closes a tab and makes a new one', (
    tester,
  ) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await rig.shell(other);
    await rig.shell(third);
    await _settle(tester);
    await _openTabs(tester);

    expect(_inPage('Open tabs'), findsOneWidget);
    expect(_inPage('Filter 3 tabs'), findsOneWidget);
    expect(_inPage('me@10.0.0.5'), findsOneWidget);
    expect(_inPage('Shell'), findsOneWidget, reason: 'the host has no label');

    await tester.enterText(find.byType(TextField), 'DB B');
    await _settle(tester);
    expect(_rows(tester), ['db box']);
    await tester.enterText(find.byType(TextField), 'nothing here');
    await _settle(tester);
    expect(_inPage('No tab matches'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');
    await _settle(tester);

    await _tap(tester, _inPage('my box'));
    expect(_page, findsNothing);
    expect(_inBar('my box'), findsOneWidget);

    await _openTabs(tester);
    await _tap(tester, find.byTooltip('Close db box'));
    expect(_page, findsOneWidget);
    expect(_rows(tester), ['my box', 'me@10.0.0.7']);
    expect(rig.sessions.sessions, hasLength(2));

    await _back(tester);
    expect(_page, findsNothing);
    expect(_inBar('my box'), findsOneWidget, reason: 'back took the page only');

    await _openTabs(tester);
    await _tap(tester, find.bySemanticsLabel('New tab').last);
    expect(_page, findsNothing);
    expect(find.byType(HostsPage), findsOneWidget);
    expect(_bar, findsNothing);

    // The bar's own + and ✕.
    await _tap(tester, _named('Tabs, 2 open'));
    await _tap(tester, _inPage('my box'));
    await _tap(tester, _named('New tab'));
    expect(find.byType(HostsPage), findsOneWidget);
    await _tap(tester, _named('Tabs, 2 open'));
    await _tap(tester, _inPage('my box'));
    await _tap(tester, _named('Close my box'));
    expect(rig.sessions.sessions, hasLength(1));

    // With the last one closed, the list goes too.
    await _openTabs(tester);
    await _tap(tester, find.byTooltip('Close me@10.0.0.7'));
    expect(_page, findsNothing);
    await _tap(tester, _named('Tabs, 0 open'));
    expect(_page, findsNothing, reason: 'none to list: Home, as before');
    expect(find.byType(HomeMode), findsOneWidget);
  });

  testWidgets('a swipe along the bar goes to the neighbouring tab', (
    tester,
  ) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await rig.shell(other);
    await _settle(tester);
    final dots = find.byKey(const ValueKey('phone-tab-dots'));
    final height = tester.getSize(_bar).height;
    expect(dots, findsNothing);

    await tester.drag(_inBar('db box'), const Offset(120, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_inBar('my box'), findsOneWidget);
    expect(dots, findsOneWidget);
    expect(tester.getSize(_bar).height, height);
    await tester.pump(PhoneTabBar.dotsFor);
    expect(dots, findsNothing);

    // Nothing before the first one.
    await tester.drag(_inBar('my box'), const Offset(120, 0));
    await _settle(tester);
    expect(_inBar('my box'), findsOneWidget);
    await tester.fling(_inBar('my box'), const Offset(-60, 0), 900);
    await _settle(tester);
    expect(_inBar('db box'), findsOneWidget);
    // Too small a move goes nowhere.
    await tester.drag(_inBar('db box'), const Offset(30, 0));
    await _settle(tester);
    expect(_inBar('db box'), findsOneWidget);
    await tester.pump(PhoneTabBar.dotsFor);
  });

  testWidgets('tags: made and emptied from the sheet, folded from their line, '
      'their menu kept', (tester) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await rig.shell(other);
    await _settle(tester);

    await _hold(tester, _inBar('db box'));
    await _tap(tester, find.text('Add to tag…'));
    expect(find.text('Add to tag'), findsOneWidget);
    expect(find.text('Remove from tag'), findsNothing);
    await _tap(tester, find.text('New tag…'));
    await tester.enterText(find.byType(TextField), 'api');
    await _tap(tester, _named('Create'));
    expect(find.byKey(const ValueKey('phone-tab-tag')), findsOneWidget);

    // The other one joins it.
    await _openTabs(tester);
    await _hold(tester, _inPage('my box'));
    await _tap(tester, find.text('Add to tag…'));
    await _tap(tester, find.text('api').last);
    expect(_named('Tag api, open'), findsOneWidget);
    expect(_rows(tester), hasLength(2));

    await _tap(tester, _named('Tag api, open'));
    expect(_named('Tag api, folded, 2 tabs'), findsOneWidget);
    // The one showing stays in sight.
    expect(_rows(tester), ['db box']);
    // A filter looks into a folded tag.
    await tester.enterText(find.byType(TextField), 'my');
    await _settle(tester);
    expect(_rows(tester), ['my box']);
    expect(_named('Tag api, folded, 2 tabs'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');
    await _settle(tester);
    await _tap(tester, _named('Tag api, folded, 2 tabs'));
    expect(_rows(tester), hasLength(2));

    await _hold(tester, _named('Tag api, open'));
    expect(find.text('Rename tag…'), findsOneWidget);
    expect(find.text('Close all tabs in tag'), findsOneWidget);
    await _back(tester);
    // A screen reader holds the same line.
    final semantics = tester.ensureSemantics();
    await _settle(tester);
    tester.semantics.longPress(find.semantics.byLabel('Tag api, open'));
    await _settle(tester);
    expect(find.text('Rename tag…'), findsOneWidget);
    await _back(tester);
    semantics.dispose();

    await _hold(tester, _inPage('my box'));
    await _tap(tester, find.text('Add to tag…'));
    expect(find.text('Current'), findsOneWidget);
    await _tap(tester, find.text('Remove from tag').last);
    expect(rig.sessions.tabTags, hasLength(1));

    // Rename from the menu names the row.
    await _hold(tester, _inPage('my box'));
    await _tap(tester, find.text('Rename tab…'));
    await tester.enterText(find.byType(TextField).last, 'deploy');
    await _tap(tester, _named('Rename'));
    expect(_rows(tester), contains('deploy'));
  });

  testWidgets('a row held and moved goes where it is dropped, into a tag and '
      'out of it', (tester) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await rig.shell(other);
    await rig.shell(third);
    await _settle(tester);
    await _openTabs(tester);
    await _drag(tester, _inPage('me@10.0.0.7'), _ahead(tester, 'my box'));
    expect(_rows(tester), ['me@10.0.0.7', 'my box', 'db box']);
    expect(find.text('Rename tab…'), findsNothing, reason: 'moved: no menu');

    await _hold(tester, _inPage('db box'));
    await _tap(tester, find.text('Add to tag…'));
    await _tap(tester, find.text('New tag…'));
    await tester.enterText(find.byType(TextField).last, 'api');
    await _tap(tester, _named('Create'));
    // Dropped inside the tag, ahead of what it holds.
    await _drag(tester, _inPage('my box'), _ahead(tester, 'db box'));
    expect(rig.sessions.tabTags, hasLength(2));
    await _drag(tester, _inPage('my box'), _ahead(tester, 'me@10.0.0.7'));
    expect(rig.sessions.tabTags, hasLength(1));
    expect(_rows(tester).first, 'my box');
  });

  testWidgets('a split is one row, a database and Settings say where they are, '
      'and a lost connection offers Reconnect', (tester) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await rig.shell(other);
    await _settle(tester);
    await _hold(tester, _inBar('db box'));
    await _tap(tester, find.text('Split with…'));
    await _tap(tester, find.text('my box').last);
    await _openTabs(tester);
    expect(_rows(tester), ['my box | db box']);
    expect(_inPage('Split · 2 panes'), findsOneWidget);
    await _tap(tester, _inPage('my box | db box'));
    await _hold(tester, _inBar('my box | db box'));
    expect(find.text('Ungroup'), findsOneWidget);
    await _back(tester);
    // A split that is not the one showing is still one row.
    await rig.shell(third);
    await _settle(tester);
    await _openTabs(tester);
    expect(_rows(tester), ['my box | db box', 'me@10.0.0.7']);
    await _tap(tester, find.byTooltip('Close me@10.0.0.7'));
    await _tap(tester, find.byTooltip('Close my box | db box'));
    // Asked once for the split.
    if (_named('Close').evaluate().isNotEmpty) {
      await _tap(tester, _named('Close'));
    }
    expect(rig.sessions.sessions, isEmpty);
    expect(_page, findsNothing);

    final session = await rig.shell(mine);
    rig.sessions.openDb(
      const DbConnection(
        id: 'orders',
        kind: DbKind.redis,
        hostId: 'mine',
        port: 6379,
        name: 'orders',
      ),
      'orders',
    );
    rig.sessions.showPage(AppPage.settings, select: true);
    await _settle(tester);
    await _openTabs(tester);
    expect(_rows(tester), ['my box', 'orders', 'Settings']);
    expect(_inPage('Database'), findsOneWidget);
    expect(_inPage('This device'), findsOneWidget);
    await _tap(tester, find.byTooltip('Close Settings'));
    if (_named('Close').evaluate().isNotEmpty) {
      await _tap(tester, _named('Close'));
    }
    expect(rig.sessions.appPages, isEmpty);

    await _tap(tester, _inPage('my box'));
    expect(session.ended, isFalse);
    rig.shells['mine']!.status.value = SessionStatus.closed;
    await _settle(tester);
    expect(session.ended, isTrue);
    expect(
      find.descendant(of: _bar, matching: find.byType(TuiButton)),
      findsOneWidget,
    );
    expect(_named('Close my box'), findsNothing);
    await _openTabs(tester);
    expect(_inPage('my box · disconnected'), findsOneWidget);
    expect(
      find.descendant(
        of: _page,
        matching: find.byKey(const ValueKey('phone-dot-disconnected')),
      ),
      findsOneWidget,
    );
    await _tap(tester, _named('Done'));
    await _tap(
      tester,
      find.descendant(of: _bar, matching: find.byType(TuiButton)),
    );
    await _settle(tester);
    expect(
      find.descendant(of: _bar, matching: find.byType(TuiButton)),
      findsNothing,
    );
  });

  testWidgets('a lost connection keeps the bar, and its Reconnect, over the '
      'keyboard of a chat or a shell', (tester) async {
    final rig = await _open(tester);
    final session = await rig.shell(mine);
    final reconnect = find.descendant(
      of: _bar,
      matching: find.byType(TuiButton),
    );
    for (final kind in [TabKind.terminal, TabKind.chat]) {
      if (kind == TabKind.chat) rig.sessions.openChat(session.id);
      await _settle(tester);
      expect(rig.sessions.activeKind, kind);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await _settle(tester);
      expect(_bar, findsNothing);
      rig.shells['mine']!.status.value = SessionStatus.closed;
      await _settle(tester);
      // Over the keyboard, not under it.
      expect(tester.getBottomLeft(_bar).dy, lessThanOrEqualTo(500));
      await _tap(tester, reconnect);
      expect(session.ended, isFalse);
      expect(_bar, findsNothing, reason: 'connected, the rows are back');
      tester.view.viewInsets = FakeViewPadding.zero;
      await _settle(tester);
    }
  });

  testWidgets('Back closes an image file tab, and one still asking to '
      'connect, and neither from the mode screen', (tester) async {
    final rig = await _open(tester);
    // Never connected: the tab is the way to.
    final waiting = rig.sessions.open(mine, transport: (_, _) => _Shell());
    rig.sessions.openFile(waiting.id, '/srv/notes.txt');
    await _settle(tester);
    expect(find.text('Connect'), findsOneWidget);
    // Over the mode screen back is not the tab's.
    await _tap(tester, _named('Back to modes'));
    await _back(tester);
    expect(waiting.openFiles, ['/srv/notes.txt']);
    rig.sessions.select(waiting.id, kind: TabKind.file, path: '/srv/notes.txt');
    await _settle(tester);
    await _back(tester);
    expect(waiting.openFiles, isEmpty);

    final session = rig.sessions.open(other, transport: (_, _) => _Files());
    await session.connect(secrets: rig.secrets);
    rig.sessions.openFile(session.id, '/srv/shot.png');
    await _settle(tester);
    expect(session.openFiles, ['/srv/shot.png']);
    await _back(tester);
    expect(session.openFiles, isEmpty);
    expect(rig.sessions.activeKind, TabKind.terminal);
  });

  testWidgets('a duplicate from Open tabs comes to the front, and a window '
      'made wide has its strip back', (tester) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await _settle(tester);
    await _openTabs(tester);
    await _hold(tester, _inPage('my box'));
    await _tap(tester, find.text('Duplicate session'));
    expect(rig.opened, ['mine']);
    await rig.shell(other);
    await _settle(tester);
    expect(_page, findsNothing, reason: 'the new tab took its place');

    await _openTabs(tester);
    tester.view.physicalSize = const Size(1200, 800);
    await _settle(tester);
    expect(_page, findsNothing);
    expect(_bar, findsNothing);
    expect(find.byType(TabStrip), findsOneWidget);
    expect(find.text('db box'), findsWidgets);
    expect(rig.tabs.openTabs(), isFalse);
  });

  testWidgets('a row says what its tab is, and a screen reader can hold it '
      'for the menu', (tester) async {
    final rig = await _open(tester);
    final session = await rig.shell(mine);
    final semantics = tester.ensureSemantics();
    session
      ..openChat()
      ..openGit()
      ..openDiff(
        GitDiff(
          key: 'k',
          title: 'main.dart · diff',
          subtitle: '',
          read: () async => '',
        ),
      )
      ..openFile('/srv/nginx.conf')
      ..openWeb(Uri.parse('http://10.0.0.5:3000/'));
    // Back on the shell before the page is built: there is no web view here.
    rig.sessions.select(session.id);
    await _settle(tester);
    await _openTabs(tester);
    expect(_rows(tester), [
      'my box',
      'Claude',
      'Git',
      'main.dart · diff',
      'nginx.conf',
      '10.0.0.5',
    ]);
    for (final line in [
      'my box · Git',
      'my box · Diff',
      'my box · File',
      'my box · Web',
    ]) {
      expect(_inPage(line), findsOneWidget);
    }

    tester.semantics.longPress(find.semantics.byLabel(RegExp('nginx.conf')));
    await _settle(tester);
    expect(find.text('Rename tab…'), findsOneWidget);
    semantics.dispose();
  });

  test('a chat\'s line says when it works and when it asks', () {
    final started = DateTime.utc(2026);
    expect(chatAbout('box', null), ('box · Agent', TabState.none));
    expect(chatAbout('box', ChatProgress(started: started, tokens: 0)), (
      'Agent · working',
      TabState.working,
    ));
    expect(
      chatAbout(
        'box',
        ChatProgress(started: started, tokens: 0, waitingFor: 'input needed'),
      ),
      ('Agent · needs you', TabState.needsYou),
    );
    // A folded tag or a split says the most pressing of what it holds.
    expect(pressing([]), TabState.none);
    expect(
      pressing([TabState.working, TabState.needsYou, TabState.disconnected]),
      TabState.needsYou,
    );
    expect(
      pressing([TabState.disconnected, TabState.working]),
      TabState.disconnected,
    );
  });

  test('a tab\'s sheet says the design\'s entries first, then v1\'s', () {
    final ran = <String>[];
    (String, VoidCallback) entry(String label) => (label, () => ran.add(label));
    final menu = phoneMenu([
      for (final label in [
        'Duplicate session',
        'Edit session…',
        'Attach to a session…',
        'Detach',
        'Close and keep running',
        'Split right',
        'Pane record',
        'Group with…',
        'Ungroup',
        'Add to tag…',
        'Remove from tag',
        'Rename tab…',
        'Move to window…',
      ])
        entry(label),
    ], () => ran.add('closed'));
    expect(
      [for (final (label, _) in menu) label],
      [
        'Rename tab…',
        'Duplicate session',
        'Add to tag…',
        'Split with…',
        'Attach tmux session…',
        'Pane record',
        'Detach · keep running',
        'Edit session…',
        'Split right',
        'Ungroup',
        'Move to window…',
        'Close tab',
      ],
    );
    for (final (_, run) in menu) {
      run();
    }
    // The design's words run what v1's ran.
    expect(ran, containsAll(['Group with…', 'Detach', 'closed']));
    // A tab that offers its own Close tab keeps that one.
    ran.clear();
    phoneMenu([entry('Close tab')], () => ran.add('closed')).single.$2();
    expect(ran, ['Close tab']);
  });

  testWidgets('an agent asking in another tab dots the count, and its row and '
      'folded tag say so', (tester) async {
    final rig = await _open(tester);
    final session = await rig.shell(mine);
    session.openChat();
    await rig.shell(other);
    await _settle(tester);
    Finder dot(Finder within, TabState state) => find.descendant(
      of: within,
      matching: find.byKey(ValueKey('phone-dot-${state.name}')),
    );
    expect(_named('Open tabs, 3'), findsOneWidget);
    expect(dot(_bar, TabState.needsYou), findsNothing);

    await session.chat.continueFrom(_asking);
    await _settle(tester);
    expect(session.chat.progress?.waitingFor, 'permission prompt');
    expect(_named('Open tabs, 3, one needs you'), findsOneWidget);
    expect(dot(_bar, TabState.needsYou), findsOneWidget);

    await _openTabs(tester);
    expect(_rows(tester), ['my box', 'nginx look', 'db box']);
    expect(_inPage('Agent · needs you'), findsOneWidget);
    expect(dot(_page, TabState.needsYou), findsOneWidget);

    // Folded away, its tag says it still.
    await _hold(tester, _inPage('nginx look'));
    await _tap(tester, find.text('Add to tag…'));
    await _tap(tester, find.text('New tag…'));
    await tester.enterText(find.byType(TextField).last, 'api');
    await _tap(tester, _named('Create'));
    expect(dot(_page, TabState.needsYou), findsOneWidget);
    await _tap(tester, _named('Tag api, open'));
    expect(_rows(tester), ['my box', 'db box']);
    expect(dot(find.byType(PhoneTagRow), TabState.needsYou), findsOneWidget);
    await _tap(tester, _named('Tag api, folded, 1 tab'));

    // The header's count says it from any mode screen.
    await _tap(tester, _named('Done'));
    await _tap(tester, _named('Back to modes'));
    expect(_named('Tabs, 3 open, one needs you'), findsOneWidget);

    // On its own tab there is no other to point at.
    await _tap(tester, _named('Tabs, 3 open, one needs you'));
    await _tap(tester, _inPage('nginx look'));
    expect(_inBar('nginx look'), findsOneWidget);
    expect(_named('Close Claude, nginx look'), findsOneWidget);
    expect(_named('Open tabs, 3'), findsOneWidget);
    rig.sessions.closeAll();
    await _settle(tester);
  });

  testWidgets('the tab sheet closes a tab, and the tag sheet renames the tag', (
    tester,
  ) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await rig.shell(other);
    await _settle(tester);
    await _hold(tester, _inBar('db box'));
    expect(
      find.descendant(
        of: find.byType(TuiSheet),
        matching: find.text('db box'),
      ),
      findsOneWidget,
      reason: 'named by its tab',
    );
    double top(String label) => tester.getTopLeft(find.text(label)).dy;
    expect(top('Rename tab…'), lessThan(top('Duplicate session')));
    expect(top('Duplicate session'), lessThan(top('Add to tag…')));
    expect(top('Add to tag…'), lessThan(top('Split with…')));
    await _tap(tester, find.text('Add to tag…'));
    expect(find.textContaining('Rename or recolour'), findsNothing);
    await _tap(tester, find.text('New tag…'));
    await tester.enterText(find.byType(TextField), 'api');
    await _tap(tester, _named('Create'));

    await _hold(tester, _inBar('db box'));
    await _tap(tester, find.text('Add to tag…'));
    await _tap(tester, find.text('Rename or recolour api…'));
    await tester.enterText(find.byType(TextField), 'web');
    await _tap(tester, _named('Save'));
    await _openTabs(tester);
    expect(_named('Tag web, open'), findsOneWidget);

    await _hold(tester, _inPage('my box'));
    await _tap(tester, find.text('Close tab'));
    expect(rig.sessions.sessions, hasLength(1));
    expect(_rows(tester), ['db box']);
  });

  testWidgets('a tab held over another splits the two, and over a tag joins '
      'it', (tester) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await rig.shell(other);
    await rig.shell(third);
    await _settle(tester);
    await _openTabs(tester);
    await _hold(tester, _inPage('db box'));
    await _tap(tester, find.text('Add to tag…'));
    await _tap(tester, find.text('New tag…'));
    await tester.enterText(find.byType(TextField).last, 'api');
    await _tap(tester, _named('Create'));

    Future<TestGesture> hold(String from, Finder over) async {
      final gesture = await tester.startGesture(
        tester.getCenter(_inPage(from)),
      );
      await tester.pump(const Duration(seconds: 1));
      await gesture.moveTo(tester.getCenter(over));
      await tester.pump();
      await tester.pump();
      return gesture;
    }

    // Held over the middle of a tab: the two split, one above the other.
    var gesture = await hold('me@10.0.0.7', _inPage('my box'));
    expect(find.text('Drop to split'), findsOneWidget);
    await gesture.up();
    await _settle(tester);
    expect(find.text('Drop to split'), findsNothing);
    expect(_rows(tester), ['my box | me@10.0.0.7', 'db box']);

    // Held over a tag's line, a split goes into the tag, both its tabs.
    gesture = await hold('my box | me@10.0.0.7', find.byType(PhoneTagRow));
    expect(find.text('Drop to add'), findsOneWidget);
    await gesture.up();
    await _settle(tester);
    expect(find.text('Drop to add'), findsNothing);
    expect(rig.sessions.tabTags, hasLength(3));

    await _hold(tester, _inPage('my box | me@10.0.0.7'));
    expect(find.text('Side by side'), findsOneWidget);
  });

  testWidgets('over the keyboard the key bar is two rows, the session\'s '
      'buttons ahead and a key that puts it away', (tester) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await _settle(tester);
    final bar = find.byType(TerminalKeyBar);
    double left(String tooltip) =>
        tester.getTopLeft(find.byTooltip(tooltip)).dx;
    double top(Finder finder) => tester.getCenter(finder).dy;
    Finder key(String label) =>
        find.descendant(of: bar, matching: find.text(label));

    final one = tester.getSize(bar).height;
    expect(left('Browse files'), lessThan(left('Upload a file to /tmp')));
    expect(left('Upload a file to /tmp'), lessThan(left('Git')));
    expect(left('Git'), lessThan(left('Chat with Claude')));
    expect(find.byTooltip('Hide the keyboard'), findsNothing);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _settle(tester);
    expect(tester.getSize(bar).height, one * 2);
    // Esc, Tab and Ctrl stay beside the buttons; the rest go under them.
    for (final label in ['ESC', 'TAB', 'CTRL']) {
      expect(top(key(label)), top(find.byTooltip('Browse files')));
    }
    expect(top(key('ALT')), top(find.byTooltip('Hide the keyboard')));
    expect(top(key('ALT')), greaterThan(top(key('ESC'))));
    expect(find.byTooltip('Show the keyboard'), findsNothing);

    final asked = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        asked.add(call.method);
        return null;
      },
    );
    await _tap(tester, find.byTooltip('Hide the keyboard'));
    expect(asked, contains('TextInput.hide'));
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      null,
    );

    tester.view.viewInsets = FakeViewPadding.zero;
    await _settle(tester);
    expect(tester.getSize(bar).height, one);
    expect(find.byTooltip('Show the keyboard'), findsOneWidget);
  });

  testWidgets('a narrow desktop window is moved by its header, over a mode '
      'screen too, and the strip below leaves the buttons no room', (
    tester,
  ) async {
    final asked = <String>[];
    const window = MethodChannel('sshbox/window');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(window, (call) async {
      asked.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(window, null));
    titleBar.value = (inset: 78, height: 40);
    addTearDown(() => titleBar.value = (inset: 0, height: 0));
    // The band the window's buttons sit in, over the header.
    tester.view.padding = const FakeViewPadding(top: 40);
    final rig = await _open(tester);

    double first() => tester
        .getTopLeft(
          find.descendant(
            of: find.byType(TabsShell),
            matching: find.byTooltip('Hosts'),
          ),
        )
        .dx;
    final headed = first();
    expect(headed, lessThan(78), reason: 'the header is above the strip');

    // The band, at the header's top: nothing is drawn there to take it. Far
    // apart, or two presses are a double-click.
    Future<void> press(double x) async {
      asked.clear();
      await tester.tapAt(Offset(x, 20), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(seconds: 1));
    }

    await press(80);
    expect(asked, ['drag'], reason: 'over Hosts');
    await rig.shell(mine);
    await _settle(tester);
    expect(first(), greaterThan(headed), reason: 'the strip is the top again');
    ShellScope.showModes(tester.element(find.byType(TabsShell)));
    await _settle(tester);
    expect(find.byType(PhoneHeader), findsOneWidget);
    await press(300);
    expect(asked, ['drag'], reason: 'over a mode screen');
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'on Windows and Linux too the header is the title bar, and the strip under '
    'it keeps no room for the window’s buttons',
    (tester) async {
      final asked = <String>[];
      const window = MethodChannel('sshbox/window');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(window, (call) async {
        asked.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(window, null));
      // The band the window's buttons sit in, over the header.
      tester.view.padding = const FakeViewPadding(top: windowButtonsHeight);
      final rig = await _open(tester);
      double newTabEnd() => tester.getRect(find.byTooltip('New tab')).right;
      const buttons = 400 - WindowButtons.width;

      expect(newTabEnd(), greaterThan(buttons), reason: 'under the header');
      for (final method in const ['drag', 'maximize']) {
        asked.clear();
        await tester.tapAt(
          const Offset(120, 20),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump(const Duration(seconds: 1));
        expect(asked, [method], reason: 'twice at one place is a double-click');
      }

      await rig.shell(mine);
      await _settle(tester);
      expect(
        newTabEnd(),
        lessThanOrEqualTo(buttons),
        reason: 'the strip is the top again, the buttons over its end',
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.windows,
    }),
  );

  testWidgets('a narrow desktop window keeps its strip', (tester) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await _settle(tester);
    expect(_bar, findsNothing);
    expect(find.byType(TabStrip), findsOneWidget);
    expect(rig.tabs.openTabs(), isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
