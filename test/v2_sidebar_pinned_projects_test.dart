// Pinned Projects section and dynamic overflow edge dividers on the
// scrollable tabs list in HomeMode (#1584).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'fake_agent_host.dart';

const _host = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
  agentMode: true,
);

Map<String, dynamic> _project(String id, int agentCount) => {
  'id': id,
  'name': id,
  'path': '/srv/$id',
  'tabs': [
    for (var i = 0; i < agentCount; i++)
      {'id': '$id-agent-$i', 'name': '$id agent $i'},
  ],
};

class _Box extends ChangeNotifier {
  _Box(List<Map<String, dynamic>> projects) {
    agent.files['shop'] = {
      'v': 2,
      'id': 'shop',
      'name': 'shop',
      'projects': projects,
      'updated': 'u0',
      'by': 'x',
    };
  }

  final agent = FakeAgentHost();

  Future<HomeLink?> connect(BuildContext context, HostProfile host) async =>
      HomeLink(
        run: (command) async {
          if (command.contains('list-sessions')) return '';
          return agent.run(command);
        },
        changes: this,
        isConnected: () => true,
        close: () {},
        tmux: true,
      );
}

class _Rig {
  _Rig(List<Map<String, dynamic>> projects) : box = _Box(projects);

  final _Box box;
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final controller = V2ShellController();
  late final home = HomeStore(connect: box.connect);

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: V2Shell(
          repository: repository,
          secrets: secrets,
          sessions: sessions,
          tabs: tabs,
          controller: controller,
          home: home,
          onOpenHost: (_) async {},
          onDeleteProfile: (_) async {},
          onOpenFile: (_, _, {line, highlight}) {},
          onOpenDiff: (_, _) {},
          onOpenAgent: (_, _) {},
          child: TabsShell(
            controller: tabs,
            repository: repository,
            secrets: secrets,
            sessions: sessions,
            onOpenHost: (_) async {},
            agentCard: (_) => const SizedBox(),
          ),
        ),
      ),
    );
    controller.showPlace();
    await _settle(tester);
  }

  Future<void> connect(WidgetTester tester) async {
    await home.connectHost(tester.element(find.byType(V2Shell)), _host);
    await _settle(tester);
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
  required List<Map<String, dynamic>> projects,
  Size size = const Size(1200, 700),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'sshbox.telemetry.notice': true,
    V2Shell.dockedKey: true,
  });
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  final rig = _Rig(projects);
  addTearDown(rig.sessions.closeAll);
  await rig.repository.upsert(_host);
  await rig.show(tester);
  await rig.connect(tester);
  return rig;
}

Finder get _sidebar => find.byType(HomeMode);

Finder get _topDivider => find.byKey(HomeMode.tabsTopDividerKey);
Finder get _bottomDivider => find.byKey(HomeMode.tabsBottomDividerKey);

Finder _row(String label) => find.descendant(
  of: _sidebar,
  matching: find.byWidgetPredicate((w) => w is SidebarRow && w.label == label),
);

ScrollPosition _tabsPosition(WidgetTester tester) {
  final listView = find.descendant(of: _sidebar, matching: find.byType(ListView));
  final scrollable = find.descendant(
    of: listView,
    matching: find.byType(Scrollable),
  );
  return tester.state<ScrollableState>(scrollable.first).position;
}

Future<void> _jumpTabs(WidgetTester tester, double offset) async {
  _tabsPosition(tester).jumpTo(offset);
  await _settle(tester);
}

void main() {
  testWidgets(
    'projects stay pinned while tabs list scrolls, and overflow dividers '
    'reflect top/middle/bottom scroll positions',
    (tester) async {
      final rig = await _open(
        tester,
        projects: [_project('api', 30), _project('web', 2)],
        size: const Size(1200, 700),
      );
      await tester.tap(_row('api'));
      await _settle(tester);

      final pos = _tabsPosition(tester);
      expect(pos.maxScrollExtent, greaterThan(100));

      final projectsHeader = find.descendant(
        of: _sidebar,
        matching: find.text('PROJECTS'),
      );
      final initialHeaderY = tester.getTopLeft(projectsHeader).dy;
      final initialApiY = tester.getTopLeft(_row('api')).dy;
      final initialWebY = tester.getTopLeft(_row('web')).dy;
      final initialAllY = tester.getTopLeft(_row('All projects')).dy;
      final initialNewTabY = tester.getTopLeft(_row('New Tab')).dy;

      // At the top: top divider hidden, bottom divider visible.
      expect(pos.extentBefore, 0);
      expect(pos.extentAfter, greaterThan(0.5));
      expect(_topDivider, findsNothing);
      expect(_bottomDivider, findsOneWidget);

      // Scroll to the middle: both dividers visible, projects unmoved.
      final mid = pos.maxScrollExtent / 2;
      await _jumpTabs(tester, mid);
      expect(pos.extentBefore, greaterThan(0.5));
      expect(pos.extentAfter, greaterThan(0.5));
      expect(_topDivider, findsOneWidget);
      expect(_bottomDivider, findsOneWidget);
      expect(tester.getTopLeft(projectsHeader).dy, initialHeaderY);
      expect(tester.getTopLeft(_row('All projects')).dy, initialAllY);
      expect(tester.getTopLeft(_row('api')).dy, initialApiY);
      expect(tester.getTopLeft(_row('web')).dy, initialWebY);
      // Tabs list itself DID scroll (New Tab moved off the top).
      expect(_row('New Tab'), findsNothing);
      expect(
        tester
            .getTopLeft(
              find.descendant(
                of: _sidebar,
                matching: find.byWidgetPredicate(
                  (w) => w is SidebarRow && w.label == 'New Tab',
                  skipOffstage: false,
                ),
                skipOffstage: false,
              ),
            )
            .dy,
        closeTo(initialNewTabY - mid, 0.5),
      );

      // Scroll to the bottom: top divider visible, bottom divider hidden.
      await _jumpTabs(tester, pos.maxScrollExtent);
      expect(pos.extentBefore, greaterThan(0.5));
      expect(pos.extentAfter, lessThanOrEqualTo(0.5));
      expect(_topDivider, findsOneWidget);
      expect(_bottomDivider, findsNothing);
      expect(tester.getTopLeft(projectsHeader).dy, initialHeaderY);
      expect(tester.getTopLeft(_row('api')).dy, initialApiY);
      expect(tester.getTopLeft(_row('web')).dy, initialWebY);

      // Return to the top: top divider hidden again, bottom divider visible.
      await _jumpTabs(tester, 0);
      expect(_topDivider, findsNothing);
      expect(_bottomDivider, findsOneWidget);
      expect(tester.getTopLeft(_row('New Tab')).dy, initialNewTabY);

      await rig.end(tester);
    },
  );

  testWidgets('when tabs fit without scrolling neither overflow divider shows', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      projects: [_project('api', 2), _project('web', 1)],
      size: const Size(1200, 900),
    );
    await tester.tap(_row('api'));
    await _settle(tester);

    final pos = _tabsPosition(tester);
    expect(pos.maxScrollExtent, 0);
    expect(_topDivider, findsNothing);
    expect(_bottomDivider, findsNothing);

    await rig.end(tester);
  });

  testWidgets('resizing sidebar height updates overflow dividers dynamically', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      projects: [_project('api', 12), _project('web', 1)],
      size: const Size(1200, 1200),
    );
    await tester.tap(_row('api'));
    await _settle(tester);

    // Tall window: everything fits, no dividers.
    expect(_tabsPosition(tester).maxScrollExtent, 0);
    expect(_topDivider, findsNothing);
    expect(_bottomDivider, findsNothing);

    // Shrink window: bottom divider appears immediately after layout.
    tester.view.physicalSize = const Size(1200, 500);
    await _settle(tester);
    expect(_tabsPosition(tester).maxScrollExtent, greaterThan(0.5));
    expect(_topDivider, findsNothing);
    expect(_bottomDivider, findsOneWidget);

    // Grow window back: both dividers disappear.
    tester.view.physicalSize = const Size(1200, 1200);
    await _settle(tester);
    expect(_tabsPosition(tester).maxScrollExtent, 0);
    expect(_topDivider, findsNothing);
    expect(_bottomDivider, findsNothing);

    await rig.end(tester);
  });

  testWidgets(
    'many projects on a short window cap projects height and keep tabs usable',
    (tester) async {
      final many = [for (var i = 0; i < 20; i++) _project('proj$i', 15)];
      final rig = await _open(
        tester,
        projects: many,
        size: const Size(1200, 520),
      );
      await tester.tap(_row('proj0'));
      await _settle(tester);

      final sidebarHeight = tester.getSize(_sidebar).height;
      final tabsViewportHeight = _tabsPosition(tester).viewportDimension;
      expect(tabsViewportHeight, greaterThan(sidebarHeight * 0.45));
      expect(_tabsPosition(tester).maxScrollExtent, greaterThan(0));
      expect(_topDivider, findsNothing);
      expect(_bottomDivider, findsOneWidget);

      await _jumpTabs(tester, 80);
      expect(_topDivider, findsOneWidget);
      expect(_bottomDivider, findsOneWidget);

      await rig.end(tester);
    },
  );
}
