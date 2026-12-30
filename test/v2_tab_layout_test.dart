// Settings › Tabs › Tab layout (#1006): Horizontal lists the open tabs along
// the top, Vertical in the sidebar, and a window with no sidebar showing keeps
// them on top, or in the phone's bar. Every open tab has one place, counted
// here by its ✕.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/termul/tui_button.dart';
import 'package:sshbox/src/ui/termul/tui_layout_card.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/machine_picker.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'fake_agent_host.dart';

const mine = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
  agentMode: true,
);

const other = HostProfile(
  id: 'other',
  label: 'far box',
  host: '10.0.0.9',
  username: 'me',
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

/// The sidebar's connection: one workspace, whose project `api` has the agent
/// `backend` and one terminal of tmux.
class _Box extends ChangeNotifier {
  final agent = FakeAgentHost()
    ..files['shop'] = {
      'v': 2,
      'id': 'shop',
      'name': 'shop',
      'projects': [
        {
          'id': 'api',
          'name': 'api',
          'path': '/srv/api',
          'tabs': [
            {'id': 'backend', 'name': 'backend'},
          ],
        },
      ],
      'updated': 'u0',
      'by': 'x',
    };

  Future<HomeLink?> connect(BuildContext context, HostProfile host) async =>
      HomeLink(
        run: (command) async => command.contains('list-sessions')
            ? 'ade_shop_api_1/api'
            : await agent.run(command),
        changes: this,
        isConnected: () => true,
        close: () {},
        tmux: true,
      );
}

class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final controller = V2ShellController();
  final box = _Box();
  late final home = HomeStore(connect: box.connect);

  Future<LiveSession> shell([HostProfile host = mine]) async {
    final session = sessions.open(host, transport: (_, _) => _Shell());
    await session.connect(secrets: secrets);
    return session;
  }

  /// A tab of each kind the window can have, and the labels they go by.
  Future<List<String>> everyKind() async {
    final session = await shell();
    sessions.openFile(session.id, '/srv/api/main.go');
    sessions.openDiff(
      session.id,
      GitDiff(
        key: 'd',
        title: 'limiter.go diff',
        subtitle: 'api',
        read: () async => '',
      ),
    );
    sessions.openGit(session.id);
    sessions.openChat(session.id);
    sessions.openWeb(session.id, Uri.parse('https://example.test/docs'));
    sessions.openDb(
      const DbConnection(
        id: 'cache',
        kind: DbKind.redis,
        hostId: 'mine',
        port: 6379,
        name: 'cache',
      ),
      'cache',
    );
    sessions.showTransfers();
    sessions.showPage(AppPage.settings, select: true);
    return [for (final tab in shellTabs(sessions)) tab.label];
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    home.dispose();
    await tester.pump(const Duration(seconds: 6));
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<_Rig> _open(
  WidgetTester tester, {
  TabLayout layout = TabLayout.vertical,
  Size size = const Size(1200, 1000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'sshbox.telemetry.notice': true,
    // A tablet, as a test is by default, keeps its sidebar open.
    V2Shell.dockedKey: true,
  });
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  tabLayout.value = layout;
  addTearDown(() => tabLayout.value = TabLayout.horizontal);
  final rig = _Rig();
  addTearDown(rig.sessions.closeAll);
  for (final host in const [mine, other]) {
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
        home: rig.home,
        onOpenHost: (_) async {},
        onDeleteProfile: (_) async {},
        onOpenFile: (_, _, {line, highlight}) {},
        onOpenDiff: (_, _) {},
        onOpenAgent: (_, _) {},
        child: TabsShell(
          controller: rig.tabs,
          repository: rig.repository,
          secrets: rig.secrets,
          sessions: rig.sessions,
          onOpenHost: (_) async {},
          agentCard: (_) => const SizedBox(),
        ),
      ),
    ),
  );
  rig.controller.showPlace();
  await _settle(tester);
  return rig;
}

/// The labels of the tabs that have a ✕ under [where]: one a place a tab. A
/// chip's is found by its tooltip, a sidebar row's by the row, a desktop
/// building it only once pointed at.
List<String> _closes(WidgetTester tester, Finder where, List<String> labels) {
  final found = <String>[];
  for (final label in labels.toSet()) {
    bool mine(Widget w) =>
        w is SidebarRow &&
        w.close is SidebarAction &&
        (w.close! as SidebarAction).tooltip == 'Close $label';
    final rows = find.descendant(
      of: where,
      matching: find.byWidgetPredicate(mine),
    );
    final chips = find
        .descendant(of: where, matching: find.byTooltip('Close $label'))
        .evaluate()
        .where((e) => e.findAncestorWidgetOfExactType<SidebarRow>() == null);
    found.addAll(List.filled(rows.evaluate().length + chips.length, label));
  }
  return found..sort();
}

Finder get _sidebar => find.byType(HomeMode);
Finder get _strip => find.byType(TabStrip);

/// The bare strip's name of the tab on screen.
final _name = find.byWidgetPredicate(
  (w) => w is TuiButton && w.logName == 'Tab on screen',
);

String _named(WidgetTester tester) => tester.widget<TuiButton>(_name).label;

/// The sidebar's rows of the tabs no project's row stands for: Settings is
/// one wherever the sidebar lists the tabs.
final _listed = find.descendant(
  of: find.byType(HomeMode),
  matching: find.byWidgetPredicate(
    (w) => w is SidebarRow && w.label == 'Settings',
  ),
);

Finder _row(String label) => find.descendant(
  of: _sidebar,
  matching: find.byWidgetPredicate((w) => w is SidebarRow && w.label == label),
);

Finder _closeIn(String row) => find.descendant(
  of: _row(row),
  matching: find.byWidgetPredicate(
    (w) => w is SidebarAction && w.icon == Icons.close,
  ),
);

/// Each of [labels] has its one ✕ in the sidebar, or in the strip.
void _expectAll(
  WidgetTester tester,
  List<String> labels, {
  required bool inSidebar,
  String? why,
}) {
  final sorted = [...labels]..sort();
  expect(
    _closes(tester, find.byType(V2Shell), labels),
    sorted,
    reason: 'one place a tab $why',
  );
  expect(
    _closes(tester, inSidebar ? _sidebar : _strip, labels),
    sorted,
    reason: 'the place $why',
  );
  expect(
    find.descendant(of: _sidebar, matching: find.text('OPEN')),
    findsNothing,
    reason: 'one list, with no headings $why',
  );
}

void _settingsTab(_Rig rig) =>
    rig.sessions.showPage(AppPage.settings, select: true);

void main() {
  testWidgets('Vertical lists every kind of tab in the sidebar and none on '
      'top; Horizontal the other way', (tester) async {
    final rig = await _open(tester);
    final labels = await rig.everyKind();
    await _settle(tester);
    expect(labels, hasLength(9), reason: '$labels');

    _expectAll(tester, labels, inSidebar: true, why: 'Vertical');
    // Under New Tab, which is under the projects.
    expect(
      tester.getTopLeft(find.text('PROJECTS')).dy,
      lessThan(tester.getTopLeft(_row('New Tab')).dy),
    );
    expect(
      tester.getTopLeft(_row('New Tab')).dy,
      lessThan(tester.getTopLeft(_listed).dy),
    );
    // The one showing is the row marked, and another is picked by a tap.
    expect(tester.widget<SidebarRow>(_row('Settings')).selected, isTrue);
    await tester.tap(_row('Transfers'));
    await _settle(tester);
    expect(rig.sessions.transfersActive, isTrue);
    expect(tester.widget<SidebarRow>(_row('Transfers')).selected, isTrue);

    tabLayout.value = TabLayout.horizontal;
    await _settle(tester);
    // The strip scrolls, so its own chips are what it is asked for.
    expect(_closes(tester, _sidebar, labels), [
      shellTabs(rig.sessions).first.label,
    ], reason: 'a shell has its row in either layout');
    expect(_listed, findsNothing);
    expect(
      find.descendant(of: _strip, matching: find.text('Settings')),
      findsOneWidget,
    );
    await rig.end(tester);
  });

  // #1139: Vertical is no tabs on top, wherever the sidebar is.
  testWidgets('Vertical has no tab on top with the sidebar shown, hidden, over '
      'the page or in a narrow window, and the bar names the tab', (
    tester,
  ) async {
    final rig = await _open(tester);
    await rig.shell();
    _settingsTab(rig);
    await _settle(tester);
    const labels = ['my box', 'Settings'];
    void bare(String why) {
      expect(
        _closes(tester, _strip, labels),
        isEmpty,
        reason: 'no chip on top, $why',
      );
      expect(
        find.descendant(of: _strip, matching: find.byTooltip('Home')),
        findsNothing,
        reason: 'no Home chip, $why',
      );
    }

    bare('shown');
    expect(_name, findsNothing, reason: 'the sidebar says where the user is');
    _expectAll(tester, labels, inSidebar: true, why: 'wide');

    rig.controller.toggleSidebar();
    await _settle(tester);
    bare('hidden');
    expect(_named(tester), 'Settings');
    rig.sessions.select(rig.sessions.sessions.single.id);
    await _settle(tester);
    expect(_named(tester), 'my box', reason: 'it follows the tab');

    // The name opens the sidebar over the page, which lists the tabs.
    _settingsTab(rig);
    await _settle(tester);
    await tester.tap(_name);
    await _settle(tester);
    bare('over the page');
    _expectAll(tester, labels, inSidebar: true, why: 'over the page');
    await tester.tap(_row('my box'));
    await _settle(tester);
    expect(_named(tester), 'my box');

    // Horizontal and back, while hidden.
    tabLayout.value = TabLayout.horizontal;
    await _settle(tester);
    expect(_name, findsNothing);
    expect(
      find.descendant(of: _strip, matching: find.byTooltip('Close Settings')),
      findsOneWidget,
    );
    tabLayout.value = TabLayout.vertical;
    await _settle(tester);
    bare('Vertical again');
    expect(_named(tester), 'my box');

    for (final width in const [719.0, 599.0]) {
      tester.view.physicalSize = Size(width, 900);
      await _settle(tester);
      bare('$width');
      expect(_named(tester), 'my box', reason: '$width');
      expect(_sidebar.hitTestable(), findsNothing, reason: '$width');

      expect(rig.controller.toggleSidebar(), isTrue, reason: '$width');
      await _settle(tester);
      expect(_listed.hitTestable(), findsOneWidget, reason: '$width');
      // A pick puts it away.
      await tester.tap(_row('Settings'));
      await _settle(tester);
      expect(rig.sessions.activePage, AppPage.settings, reason: '$width');
      expect(_sidebar.hitTestable(), findsNothing, reason: '$width');

      // The pointer at the window's edge shows it too, and past it shuts it.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(400, 400));
      await mouse.moveTo(const Offset(1, 400));
      await _settle(tester);
      expect(_sidebar.hitTestable(), findsOneWidget, reason: '$width');
      await mouse.moveTo(Offset(width - 10, 400));
      await _settle(tester);
      expect(_sidebar.hitTestable(), findsNothing, reason: '$width');
      await mouse.removePointer();

      // The keys that switch with no sidebar: the picker, and closing.
      expect(rig.controller.openPicker(), isTrue, reason: '$width');
      await _settle(tester);
      expect(find.byKey(machinePickerKey), findsOneWidget, reason: '$width');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      rig.sessions.select(rig.sessions.sessions.single.id);
      await _settle(tester);
    }
    rig.sessions.closeSmallest!();
    await _settle(tester);
    expect(rig.sessions.sessions, isEmpty);
    expect(_named(tester), isNot('my box'));
    rig.sessions.select(null);
    await _settle(tester);
    expect(_named(tester), 'Home');
    await rig.end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets(
    'the name opens the sidebar at its tab\'s row, however far down',
    (tester) async {
      final rig = await _open(tester, size: const Size(700, 500));
      for (var i = 0; i < 20; i++) {
        await rig.shell(other);
      }
      _settingsTab(rig);
      await _settle(tester);
      expect(_named(tester), 'Settings');
      await tester.tap(_name);
      await _settle(tester);
      await _settle(tester);
      expect(
        find
            .byWidgetPredicate((w) => w is SidebarRow && w.label == 'Settings')
            .hitTestable(),
        findsOneWidget,
      );
      await rig.end(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets('a row dragged in Open moves its tab, and the strip keeps the '
      'order', (tester) async {
    final rig = await _open(tester);
    await rig.shell();
    rig.sessions.showTransfers();
    _settingsTab(rig);
    await _settle(tester);
    List<String> open() => [
      for (final row in tester.widgetList<SidebarRow>(
        find.descendant(of: _sidebar, matching: find.byType(SidebarRow)),
      ))
        if (row.logName == 'Open tab') row.label,
    ];
    // The host's shell comes first, and stays there.
    expect(open(), ['my box', 'Transfers', 'Settings']);

    final gesture = await tester.startGesture(
      tester.getCenter(_row('Settings')),
      kind: PointerDeviceKind.mouse,
    );
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(0, -8));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await _settle(tester);
    expect(open(), ['my box', 'Settings', 'Transfers']);

    tabLayout.value = TabLayout.horizontal;
    await _settle(tester);
    double at(String label) => tester
        .getTopLeft(find.descendant(of: _strip, matching: find.text(label)))
        .dx;
    expect(at('Settings'), lessThan(at('Transfers')));
    await rig.end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a right-click on a row opens the strip\'s menu', (tester) async {
    final rig = await _open(tester);
    await rig.shell();
    _settingsTab(rig);
    await _settle(tester);
    await tester.tapAt(
      tester.getCenter(_row('Settings')),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await _settle(tester);
    final items = rig.tabs.menuOf('settings');
    expect(items, isNotEmpty);
    for (final (label, _) in items) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await rig.end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a finger\'s long press on a row opens its menu, and a drag '
      'after it moves the row', (tester) async {
    final rig = await _open(tester);
    await rig.shell();
    rig.sessions.showTransfers();
    _settingsTab(rig);
    await _settle(tester);
    await tester.longPress(_row('Settings'));
    await _settle(tester);
    expect(find.text('Rename tab…'), findsOneWidget);
    await tester.tapAt(const Offset(900, 600));
    await _settle(tester);
    expect(find.text('Rename tab…'), findsNothing);

    final gesture = await tester.startGesture(
      tester.getCenter(_row('Settings')),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(0, -10));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await _settle(tester);
    expect(find.text('Rename tab…'), findsNothing);
    expect(
      tester.getTopLeft(_row('Settings')).dy,
      lessThan(tester.getTopLeft(_row('Transfers')).dy),
    );
    await rig.end(tester);
  });

  testWidgets('an agent and a project\'s terminal have their tab on their own '
      'row', (tester) async {
    final rig = await _open(tester);
    await rig.home.connectHost(tester.element(find.byType(V2Shell)), mine);
    await _settle(tester);
    rig.sessions.openAgent(
      mine,
      workspaceId: 'shop',
      agentTabId: 'backend',
      title: 'backend',
    );
    rig.sessions.openAgent(
      mine,
      workspaceId: 'shop',
      agentTabId: 'backend',
      title: 'sub task',
      chain: const ['s1'],
    );
    final shell = rig.sessions.create(
      mine,
      tmuxName: 'ade_shop_api_1',
      transport: (_, _) => _Shell(),
    );
    rig.sessions.add(shell);
    await shell.connect(secrets: rig.secrets);
    await rig.shell(other);
    await _settle(tester);
    // The sidebar stays on my box, whose rows these are.
    await rig.home.connectHost(tester.element(find.byType(V2Shell)), mine);
    rig.sessions.select(shell.id);
    await _settle(tester);

    expect(_closeIn('backend'), findsOneWidget);
    expect(_closeIn('Terminal 1'), findsOneWidget);
    // The shell has that row alone, and the other host's terminal one at the
    // list's end. A sub-agent shown has none: it is in its agent's tab.
    expect(_row('my box'), findsNothing);
    expect(_row('sub task'), findsNothing);
    expect(_row('far box'), findsOneWidget);
    // The one ✕ for the shell is the terminal row's, which ends the terminal.
    expect(find.byTooltip('Close my box'), findsNothing);
    expect(find.byTooltip('Close Terminal 1'), findsOneWidget);

    // The row is the agent: its ✕ closes it, and its sub-agent's view.
    await tester.tap(_closeIn('backend'));
    await _settle(tester);
    expect(rig.sessions.agentTabs, isEmpty);
    expect(_row('backend'), findsNothing);
    await tester.pump(const Duration(seconds: 7));
    await rig.end(tester);
  });

  testWidgets('with Ask before closing on, a row\'s ✕ asks', (tester) async {
    askBeforeClosing.value = true;
    addTearDown(() => askBeforeClosing.value = false);
    final rig = await _open(tester);
    await rig.shell();
    await _settle(tester);
    await tester.tap(_closeIn('my box'));
    await _settle(tester);
    expect(find.text('Close this tab?'), findsOneWidget);
    expect(rig.sessions.sessions, hasLength(1));
    await rig.end(tester);
  });

  testWidgets('Settings › Tabs picks the layout by the segments and by the '
      'cards, and saves it', (tester) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    tabLayout.value = TabLayout.horizontal;
    addTearDown(() => tabLayout.value = TabLayout.horizontal);
    await tester.pumpWidget(
      const MaterialApp(home: SettingsPage(initialSection: 'tabs')),
    );
    await tester.pumpAndSettle();
    TuiLayoutCard card(String title) => tester.widget(
      find.byWidgetPredicate((w) => w is TuiLayoutCard && w.title == title),
    );
    expect(find.text('Tab layout'), findsOneWidget);
    expect(card('Horizontal').selected, isTrue);

    Future<String?> saved() async => (await SharedPreferences.getInstance())
        .getString('sshbox.tabs.position');
    // A card.
    await tester.tap(find.text('Tabs listed in the sidebar, no top strip'));
    await tester.pumpAndSettle();
    expect(tabLayout.value, TabLayout.vertical);
    expect(card('Vertical').selected, isTrue);
    expect(await saved(), 'vertical');
    // A segment: the first Horizontal, over the card of the same name.
    await tester.tap(find.text('Horizontal').first);
    await tester.pumpAndSettle();
    expect(tabLayout.value, TabLayout.horizontal);
    expect(card('Horizontal').selected, isTrue);
    expect(await saved(), 'horizontal');
  });
}
