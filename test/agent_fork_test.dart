import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/right_click.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_menu.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';

class _FakeForkCli extends AgentCli {
  _FakeForkCli(this.store) : super((_) async => '');

  final Map<String, Map<String, dynamic>> store;
  final List<
    ({
      String tab,
      String? resume,
      bool fork,
      String? model,
      String? perm,
      String? effort,
    })
  >
  starts = [];

  @override
  Future<({List<Workspace> workspaces, WorkspacePrefs prefs})>
  workspaces() async => (
    workspaces: [for (final raw in store.values) Workspace.fromJson(raw)!],
    prefs: const WorkspacePrefs(),
  );

  @override
  Future<Workspace> put(Workspace doc, {required String ifUpdated}) async {
    final json = jsonDecode(doc.encode()) as Map<String, dynamic>;
    json['updated'] = 't-${DateTime.now().microsecondsSinceEpoch}';
    store[doc.id] = json;
    return Workspace.fromJson(json)!;
  }

  @override
  Future<List<AgentInfo>> agents([String? ws]) async => const [];

  @override
  Future<String> start({
    required String ws,
    required String tab,
    required String cwd,
    required String name,
    String? model,
    String? permissionMode,
    String? effort,
    String? resume,
    bool fork = false,
    String? via,
    String? backend,
  }) async {
    starts.add((
      tab: tab,
      resume: resume,
      fork: fork,
      model: model,
      perm: permissionMode,
      effort: effort,
    ));
    // Simulate Go backend keeping fork_of until init arrives.
    if (fork) return '';
    return 'sess-$tab';
  }
}

void main() {
  group('nextForkName', () {
    test('uses (fork), (fork 2), (fork 3)', () {
      expect(nextForkName('Alpha', const ['Alpha']), 'Alpha (fork)');
      expect(
        nextForkName('Alpha', const ['Alpha', 'Alpha (fork)']),
        'Alpha (fork 2)',
      );
      expect(
        nextForkName('Alpha', const ['Alpha', 'Alpha (fork)', 'Alpha (fork 2)']),
        'Alpha (fork 3)',
      );
      expect(
        nextForkName('Alpha', const ['Alpha', 'Alpha (fork 2)']),
        'Alpha (fork)',
      );
    });
  });

  group('AgentTab fork metadata', () {
    test('round-trips effort, fork_of, and fork_notice', () {
      const tab = AgentTab(
        id: 'alpha-fork',
        name: 'Alpha (fork)',
        session: null,
        model: 'opus',
        permission: 'acceptEdits',
        effort: 'high',
        forkOf: '11111111-1111-4111-8111-111111111111',
        forkNotice: forkMidTurnNotice,
      );
      final encoded = tab.toJson();
      expect(encoded['session'], isNull);
      expect(encoded['effort'], 'high');
      expect(encoded['fork_of'], '11111111-1111-4111-8111-111111111111');
      expect(encoded['fork_notice'], forkMidTurnNotice);

      final decoded = AgentTab.fromJson(encoded)!;
      expect(decoded.session, isNull);
      expect(decoded.effort, 'high');
      expect(decoded.forkOf, '11111111-1111-4111-8111-111111111111');
      expect(decoded.forkNotice, forkMidTurnNotice);

      final cleared = decoded.copyWith(
        session: '22222222-2222-4222-8222-222222222222',
        clearForkOf: true,
        clearForkNotice: true,
      );
      expect(cleared.session, '22222222-2222-4222-8222-222222222222');
      expect(cleared.forkOf, isNull);
      expect(cleared.forkNotice, isNull);

      final stripped = decoded.withoutForkFields();
      expect(stripped.effort, isNull);
      expect(stripped.forkOf, isNull);
      expect(stripped.forkNotice, isNull);
    });
  });

  group('AgentCommands.start and AgentCli.start', () {
    test('includes --effort and -- --fork-session', () {
      final cmd = AgentCommands.start(
        ws: 'w1',
        tab: 't2',
        cwd: '/repo',
        name: 'Alpha (fork)',
        model: 'opus',
        permissionMode: 'plan',
        effort: 'max',
        resume: 'src-sid',
        fork: true,
      );
      expect(cmd, contains("--effort 'max'"));
      expect(cmd, contains("--resume 'src-sid'"));
      expect(cmd, contains(' -- --fork-session'));
    });

    test('CLI start allows empty session_id while fork waits for init', () async {
      final cli = AgentCli(
        (_) async => jsonEncode({
          'session_id': '',
          'fork_of': '11111111-1111-4111-8111-111111111111',
          'agent': 'w1/t2',
          'was_running': false,
        }),
      );
      final sid = await cli.start(
        ws: 'w1',
        tab: 't2',
        cwd: '/repo',
        name: 'Alpha (fork)',
        resume: '11111111-1111-4111-8111-111111111111',
        fork: true,
      );
      expect(sid, '');
    });
  });

  group('AgentWorkspaces.forkTab', () {
    test(
      'inserts sibling right after source, inherits settings, preserves forkOf until init',
      () async {
        final wsJson = <String, dynamic>{
          'v': 2,
          'id': 'ws1',
          'name': 'Work',
          'updated': 't0',
          'by': 'test',
          'projects': [
            {
              'id': 'p1',
              'name': 'Proj',
              'path': '/repo',
              'tabs': [
                {
                  'id': 't1',
                  'name': 'Alpha',
                  'session': '11111111-1111-4111-8111-111111111111',
                  'model': 'sonnet',
                  'permission': 'acceptEdits',
                  'effort': 'high',
                },
                {'id': 't-empty', 'name': 'Empty', 'session': null},
                {
                  'id': 't-other',
                  'name': 'Other',
                  'session': '99999999-9999-4999-8999-999999999999',
                },
              ],
            },
          ],
        };
        final cli = _FakeForkCli({'ws1': wsJson});
        final model = AgentWorkspaces(cli);
        await model.load();

        // Empty agent cannot be forked.
        expect(await model.forkTab('ws1', 't-empty'), isNull);

        // Fork Alpha while mid-turn.
        final f1 = await model.forkTab(
          'ws1',
          't1',
          model: 'opus',
          permissionMode: 'plan',
          effort: 'max',
          midTurn: true,
        );
        expect(f1, isNotNull);
        expect(f1!.name, 'Alpha (fork)');
        expect(f1.autoName, isFalse);
        expect(f1.session, isNull);
        expect(f1.forkOf, '11111111-1111-4111-8111-111111111111');
        expect(f1.forkNotice, forkMidTurnNotice);
        expect(f1.model, 'opus');
        expect(f1.permission, 'plan');
        expect(f1.effort, 'max');
        expect(model.selectedTab?.tab.id, f1.id);

        // Placed right after source Alpha, before Empty and Other.
        var tabs = model.workspaces.single.projects.single.tabs;
        expect(tabs.map((t) => t.name).toList(), [
          'Alpha',
          'Alpha (fork)',
          'Empty',
          'Other',
        ]);

        // Source untouched.
        expect(tabs[0].session, '11111111-1111-4111-8111-111111111111');
        expect(tabs[0].forkOf, isNull);

        // Start command passed --fork-session and inherited effort.
        expect(cli.starts.single.tab, f1.id);
        expect(cli.starts.single.resume, '11111111-1111-4111-8111-111111111111');
        expect(cli.starts.single.fork, isTrue);
        expect(cli.starts.single.effort, 'max');

        // Second fork is named (fork 2) and sits right after Alpha.
        final f2 = await model.forkTab('ws1', 't1');
        expect(f2, isNotNull);
        expect(f2!.name, 'Alpha (fork 2)');
        expect(f2.forkNotice, isNull);
        tabs = model.workspaces.single.projects.single.tabs;
        expect(tabs.map((t) => t.name).toList(), [
          'Alpha',
          'Alpha (fork 2)',
          'Alpha (fork)',
          'Empty',
          'Other',
        ]);

        // Once init reports the fork's own id, setTabSession clears forkOf.
        await model.setTabSession(
          'ws1',
          f1.id,
          'f0f0f0f0-0000-4000-8000-111111111111',
        );
        final updatedF1 = model.workspaces.single.allTabs.firstWhere(
          (t) => t.id == f1.id,
        );
        expect(updatedF1.session, 'f0f0f0f0-0000-4000-8000-111111111111');
        expect(updatedF1.forkOf, isNull);

        // Dismissing fork notice clears it.
        await model.dismissForkNotice('ws1', f1.id);
        final dismissed = model.workspaces.single.allTabs.firstWhere(
          (t) => t.id == f1.id,
        );
        expect(dismissed.forkNotice, isNull);
      },
    );
  });

  group('tabMenuEntries Fork disabled tooltip', () {
    test('disabled Fork carries tooltip and line explaining why', () {
      final entries = tabMenuEntries([('Fork', disabledAction)]);
      final item = entries.single as TuiMenuItem<VoidCallback>;
      expect(item.label, 'Fork');
      expect(item.enabled, isFalse);
      expect(item.tooltip, forkDisabledEmptyReason);
      expect(item.line, forkDisabledEmptyReason);
    });
  });

  group('TabStrip Fork menu visibility', () {
    final host = HostProfile(
      id: 'h1',
      label: 'Box',
      host: 'box.local',
      username: 'me',
    );

    testWidgets('shows Fork on agent tab, hides Fork on sub-agent tab', (
      tester,
    ) async {
      final sessions = SessionManager();
      final agent = sessions.openAgent(
        host,
        workspaceId: 'ws1',
        agentTabId: 't1',
        title: 'Alpha',
      );
      final sub = sessions.openAgent(
        host,
        workspaceId: 'ws1',
        agentTabId: 't2',
        title: 'Sub',
        chain: const ['tool-1'],
      );

      var forkedId = '';
      await tester.pumpWidget(
        MaterialApp(
          theme: TermulTheme.dark(),
          home: Scaffold(
            body: TabStrip(
              tabs: const [],
              activeIndex: -1,
              agents: [agent, sub],
              agentOn: (tab) => (
                name: tab.title,
                status: HomeAgentStatus.done,
                lost: false,
                canFork: true,
              ),
              onForkAgent: (tab) => forkedId = tab.agentTabId,
              onSelect: (_, {kind = TabKind.terminal, path, web}) {},
              onClose: (_) {},
              onReconnect: (_) {},
              onDuplicate: (_) {},
            ),
          ),
        ),
      );
      final stripState = tester.state(find.byType(TabStrip)) as dynamic;
      final agentMenu =
          stripState.menus['agent:${agent.id}'] as List<(String, VoidCallback)>;
      final subMenu =
          stripState.menus['agent:${sub.id}'] as List<(String, VoidCallback)>;

      expect(agentMenu.any((e) => e.$1 == 'Fork'), isTrue);
      expect(subMenu.any((e) => e.$1 == 'Fork'), isFalse);

      // Invoking Fork calls onForkAgent with the source tab.
      agentMenu.firstWhere((e) => e.$1 == 'Fork').$2();
      expect(forkedId, 't1');
    });

    testWidgets('Fork is disabled on agent tab when nothing said yet', (
      tester,
    ) async {
      final sessions = SessionManager();
      final agent = sessions.openAgent(
        host,
        workspaceId: 'ws1',
        agentTabId: 't1',
        title: 'Empty',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TermulTheme.dark(),
          home: Scaffold(
            body: TabStrip(
              tabs: const [],
              activeIndex: -1,
              agents: [agent],
              agentOn: (tab) => (
                name: tab.title,
                status: HomeAgentStatus.notStarted,
                lost: false,
                canFork: false,
              ),
              onForkAgent: (_) {},
              onSelect: (_, {kind = TabKind.terminal, path, web}) {},
              onClose: (_) {},
              onReconnect: (_) {},
              onDuplicate: (_) {},
            ),
          ),
        ),
      );
      final stripState = tester.state(find.byType(TabStrip)) as dynamic;
      final menu =
          stripState.menus['agent:${agent.id}'] as List<(String, VoidCallback)>;
      final fork = menu.firstWhere((e) => e.$1 == 'Fork');
      expect(identical(fork.$2, disabledAction), isTrue);
    });
  });

  group('AgentTabView fork notice', () {
    testWidgets('shows one-line notice and dismiss button', (tester) async {
      var dismissed = false;
      final chat = AgentChat(
        open: (_) async => throw UnimplementedError(),
        ws: 'ws1',
        tab: 't2',
        device: 'test',
      );
      addTearDown(chat.dispose);
      final live = LiveSession(
        host: HostProfile(
          id: 'h1',
          label: 'Box',
          host: 'box.local',
          username: 'me',
        ),
      );
      const ws = Workspace(
        id: 'ws1',
        name: 'Work',
        projects: [
          AgentProject(
            id: 'p1',
            name: 'Proj',
            path: '/repo',
            tabs: [
              AgentTab(
                id: 't2',
                name: 'Alpha (fork)',
                forkOf: '11111111-1111-4111-8111-111111111111',
                forkNotice: forkMidTurnNotice,
              ),
            ],
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TermulTheme.dark(),
          home: Scaffold(
            body: AgentTabView(
              tabContext: AgentTabContext(
                session: live,
                workspace: ws,
                project: ws.projects.single,
                tab: ws.projects.single.tabs.single,
                chat: chat,
                onDismissForkNotice: () => dismissed = true,
              ),
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('fork-notice')), findsOneWidget);
      expect(find.text(forkMidTurnNotice), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('fork-notice-dismiss')));
      expect(dismissed, isTrue);
    });
  });
}
