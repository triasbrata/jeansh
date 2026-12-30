// The right panel follows the tab on screen (#1138): which kinds of tab have
// it, what a tab without it does to the window, and the project Files is on.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/termul/tui_tabs.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/right_panel.dart';
import 'package:sshbox/src/ui/v2/shell.dart';

import 'fake_agent_host.dart';
import 'fake_file_browser.dart';

const mine = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
  agentMode: true,
);

/// The sidebar's connection: one workspace of two projects, each with an
/// agent.
class _Box extends ChangeNotifier {
  final agent = FakeAgentHost()
    ..files['shop'] = {
      'v': 2,
      'id': 'shop',
      'name': 'shop',
      'projects': [
        for (final (id, tab) in [('api', 'backend'), ('web', 'frontend')])
          {
            'id': id,
            'name': id,
            'path': '/srv/$id',
            'tabs': [
              {'id': tab, 'name': tab},
            ],
          },
      ],
      'updated': 'u0',
      'by': 'x',
    };

  Future<HomeLink?> connect(BuildContext context, HostProfile host) async =>
      HomeLink(
        run: agent.run,
        changes: this,
        isConnected: () => true,
        close: () {},
        browser: FakeFileBrowser(),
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

  void agent(String id) =>
      sessions.openAgent(mine, workspaceId: 'shop', agentTabId: id, title: id);

  void settings() => sessions.showPage(AppPage.settings, select: true);

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    home.dispose();
    await tester.pump(const Duration(seconds: 6));
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The window on the agent `backend`, its panel shut.
Future<_Rig> _open(
  WidgetTester tester, {
  Size size = const Size(1200, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({'sshbox.telemetry.notice': true});
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  final rig = _Rig();
  addTearDown(rig.sessions.closeAll);
  await rig.repository.upsert(mine);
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
  await rig.home.connectHost(tester.element(find.byType(V2Shell)), mine);
  await _settle(tester);
  rig.agent('backend');
  await _settle(tester);
  return rig;
}

final _panel = find.byKey(RightPanel.panelKey);
final _show = find.byTooltip(RightPanelButton.open);
final _hide = find.byTooltip(RightPanelButton.shut);

int _tab(WidgetTester tester) =>
    tester.widget<TuiPanelTabs>(find.byType(TuiPanelTabs)).index;

/// The folder Files' head names: the project it is on.
String _root(WidgetTester tester) => tester
    .widgetList<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('files-root')),
        matching: find.byType(Text),
      ),
    )
    .map((text) => text.data)
    .join()
    .toLowerCase();

Future<bool?> _savedOpen() async => (await SharedPreferences.getInstance())
    .getBool(RightPanelController.openKey);

void main() {
  test('each kind of tab has chosen', () {
    for (final page in AppPage.values) {
      expect(panelOffer(page: page), PanelOffer.none, reason: '$page');
    }
    expect(panelOffer(), PanelOffer.none, reason: 'Hosts, with no tab');
    expect(
      {for (final kind in TabKind.values) kind: panelOffer(kind: kind)},
      {
        TabKind.terminal: PanelOffer.filesAndGit,
        TabKind.chat: PanelOffer.filesAndGit,
        TabKind.git: PanelOffer.filesAndGit,
        TabKind.diff: PanelOffer.filesAndGit,
        TabKind.file: PanelOffer.filesAndGit,
        // Opened from no host's file.
        TabKind.web: PanelOffer.none,
      },
    );
    final sessions = SessionManager();
    addTearDown(sessions.closeAll);
    final session = sessions.open(mine);
    sessions.openWeb(session.id, Uri.parse('https://example.test/'));
    expect(panelShowing(sessions), PanelOffer.none);
    sessions.openHtml(session.id, '/srv/api/index.html');
    expect(panelShowing(sessions), PanelOffer.filesAndGit);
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
    expect(panelShowing(sessions), PanelOffer.none);
    sessions.openAgent(mine, workspaceId: 'w', agentTabId: 'a', title: 'a');
    expect(panelShowing(sessions), PanelOffer.agent);
  });

  testWidgets('a tab with no panel has none and no button, and the choice is '
      'there again on the agent', (tester) async {
    final rig = await _open(tester);
    await tester.tap(_show);
    await _settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(TuiPanelTabs),
        matching: find.text('Git'),
      ),
    );
    await _settle(tester);
    final width = tester.getSize(_panel).width;

    for (final away in [
      rig.settings,
      () => rig.sessions.openDb(
        const DbConnection(
          id: 'cache',
          kind: DbKind.redis,
          hostId: 'mine',
          port: 6379,
          name: 'cache',
        ),
        'cache',
      ),
      rig.sessions.showTransfers,
    ]) {
      away();
      await _settle(tester);
      expect(_panel, findsNothing);
      expect(_show, findsNothing);
      expect(_hide, findsNothing);
      // What ⌘B's and the button's toggle would do: nothing is written.
      expect(await _savedOpen(), isTrue);
    }
    rig.settings();
    await _settle(tester);
    expect(
      tester.getBottomRight(find.byType(SettingsPage)).dx,
      greaterThan(1180),
    );

    rig.agent('backend');
    await _settle(tester);
    expect(_hide, findsOneWidget);
    expect(tester.getSize(_panel).width, width);
    expect(_tab(tester), RightPanelTab.git.index);
    await rig.end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('the panel\'s shortcut and a search in files go to the last tab '
      'that has it, or say there is none', (tester) async {
    final rig = await _open(tester);
    expect(rig.controller.askPanel(), isFalse, reason: 'the tab has its own');
    rig.settings();
    await _settle(tester);
    expect(rig.controller.askPanel(), isTrue);
    await _settle(tester);
    expect(rig.sessions.activeAgent?.agentTabId, 'backend');
    expect(_panel, findsOneWidget);

    await tester.tap(_hide);
    rig.settings();
    await _settle(tester);
    expect(rig.controller.searchFiles(), isTrue);
    await _settle(tester);
    expect(rig.sessions.activeAgent?.agentTabId, 'backend');
    expect(_tab(tester), RightPanelTab.files.index);

    rig.settings();
    await _settle(tester);
    rig.sessions.closeAgent(rig.sessions.agentTabs.single);
    await _settle(tester);
    shownToasts.clear();
    expect(rig.controller.searchFiles(), isTrue);
    await _settle(tester);
    expect(shownToasts, ['No open tab has Files or Git']);
    expect(rig.sessions.activePage, AppPage.settings);
    expect(_panel, findsNothing);
    await rig.end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('Files is on the tab\'s project, on All projects too, and a pick '
      'by hand holds until another tab is shown', (tester) async {
    final rig = await _open(tester);
    await tester.tap(_show);
    await _settle(tester);
    expect(_root(tester), 'api');
    rig.agent('frontend');
    await _settle(tester);
    expect(_root(tester), 'web');

    rig.home.pickAllProjects();
    await _settle(tester);
    expect(rig.home.panelAll, isTrue, reason: 'picked by hand');
    rig.agent('backend');
    await _settle(tester);
    expect(rig.home.allProjects, isTrue, reason: 'the sidebar stays');
    expect(rig.home.panelAll, isFalse);
    expect(_root(tester), 'api');
    // Not the first project, which is what All projects alone would say.
    rig.agent('frontend');
    await _settle(tester);
    expect(rig.home.allProjects, isTrue);
    expect(_root(tester), 'web');
    rig.agent('backend');
    await _settle(tester);

    rig.home.openProject('web');
    await _settle(tester);
    expect(_root(tester), 'web', reason: 'picked by hand');
    // News of the same tab is no other tab.
    rig.sessions.renameAgent(rig.sessions.activeAgent!, 'renamed');
    await _settle(tester);
    expect(_root(tester), 'web');
    rig.settings();
    await _settle(tester);
    rig.agent('backend');
    await _settle(tester);
    expect(_root(tester), 'api');
    await rig.end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a narrow window\'s panel over the card goes with a tab that has '
      'none, and the saved choice stays', (tester) async {
    final rig = await _open(tester, size: const Size(740, 900));
    await tester.tap(_show);
    await _settle(tester);
    expect(_panel, findsOneWidget);
    final saved = await _savedOpen();
    rig.settings();
    await _settle(tester);
    expect(_panel, findsNothing);
    expect(_show, findsNothing);
    rig.agent('backend');
    await _settle(tester);
    expect(_panel, findsNothing, reason: 'over the card, gone with its tab');
    expect(_show, findsOneWidget);
    expect(await _savedOpen(), saved);
    await rig.end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
