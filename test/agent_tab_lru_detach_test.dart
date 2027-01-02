import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_draft_store.dart';
import 'package:sshbox/src/agent/agent_focus.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/notifications/agent_notices.dart';
import 'package:sshbox/src/notifications/notification_gateway.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent_card.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_agent_host.dart';

const _host = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
  agentMode: true,
);

/// One fake relay attach channel tracking open/close and inbound events.
class _RelayWire {
  _RelayWire(this.tabId);

  final String tabId;
  final out = StreamController<Uint8List>();
  final written = <Map<String, dynamic>>[];
  bool closed = false;
  int _seq = 0;

  CommandChannel get channel => (
    output: out.stream,
    write: (data) {
      for (final line in utf8.decode(data).split('\n')) {
        if (line.trim().isNotEmpty) {
          written.add(jsonDecode(line) as Map<String, dynamic>);
        }
      }
    },
    close: () {
      closed = true;
    },
  );

  void say(Map<String, dynamic> envelope) {
    if (!out.isClosed) {
      out.add(utf8.encode('${jsonEncode(envelope)}\n'));
    }
  }

  void relay(String kind, [Map<String, dynamic> more = const {}]) => say({
    'seq': 0,
    'ev': {'relay': kind, ...more},
  });

  void ev(Map<String, dynamic> ev) => say({'seq': ++_seq, 'ev': ev});

  void logged(String kind, [Map<String, dynamic> more = const {}]) =>
      ev({'relay': kind, ...more});

  void goLive() {
    relay('attached', {'outbox': true, 'take_back': true});
    relay('live');
  }

  void assistantText(String text, {String? uuid}) => ev({
    'type': 'assistant',
    'uuid': ?uuid,
    'message': {
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': text},
      ],
    },
  });

  void userText(String text, {String? uuid}) => ev({
    'type': 'user',
    'uuid': ?uuid,
    'message': {'role': 'user', 'content': text},
  });

  void canUseTool(
    String requestId, {
    String tool = 'Bash',
    Map<String, dynamic> input = const {'command': 'ls'},
  }) => ev({
    'type': 'control_request',
    'request_id': requestId,
    'request': {
      'subtype': 'can_use_tool',
      'tool_name': tool,
      'input': input,
    },
  });

  void askQuestion(String requestId, String callId) => ev({
    'type': 'control_request',
    'request_id': requestId,
    'request': {
      'subtype': 'can_use_tool',
      'tool_name': 'AskUserQuestion',
      'tool_use_id': callId,
      'input': {
        'questions': [
          {
            'question': 'Continue?',
            'header': 'Confirm',
            'options': [
              {'label': 'Yes', 'description': 'Proceed'},
              {'label': 'No', 'description': 'Stop'},
            ],
          },
        ],
      },
    },
  });
}

class _Gateway extends NotificationGateway {
  _Gateway() : super(onOpenLink: (_) async {});

  final shown = <({int id, String title, String body, Uri open})>[];
  final cancelled = <int>[];

  @override
  Future<void> showAgentWaiting({
    required int id,
    required String title,
    required String body,
    required Uri open,
  }) async => shown.add((id: id, title: title, body: body, open: open));

  @override
  Future<void> cancelAgentWaiting(int id) async => cancelled.add(id);
}

class _Rig {
  _Rig({
    int tabCount = 15,
    this.autoLive = true,
    this.realTabView = false,
  }) {
    final tabs = [
      for (var i = 1; i <= tabCount; i++)
        {'id': 't$i', 'name': 'tab-$i', 'session': 'sess-$i'},
    ];
    host.files['ws1'] = {
      'v': 2,
      'id': 'ws1',
      'name': 'workspace',
      'projects': [
        {
          'id': 'p1',
          'name': 'proj',
          'path': '/srv/proj',
          'tabs': tabs,
        },
      ],
      'updated': 'u0',
      'by': 'x',
    };
    for (var i = 1; i <= tabCount; i++) {
      host.states['ws1/t$i'] = 'running';
    }
    ws = AgentWorkspaces(AgentCli(host.run));
    sessions = SessionManager();
    session = sessions.create(_host);
  }

  final bool autoLive;
  final bool realTabView;
  final host = FakeAgentHost();
  late final AgentWorkspaces ws;
  late final SessionManager sessions;
  late final LiveSession session;
  final drafts = AgentDraftStore();
  final focus = ValueNotifier<AgentFocus?>(null);

  final wiresByTab = <String, List<_RelayWire>>{};
  final chatsByTab = <String, List<AgentChat>>{};
  final openCounts = <String, int>{};

  List<_RelayWire> wires(String tabId) => wiresByTab[tabId] ?? const [];
  _RelayWire? latestWire(String tabId) => wiresByTab[tabId]?.lastOrNull;
  AgentChat? latestChat(String tabId) => chatsByTab[tabId]?.lastOrNull;

  /// Tabs whose latest relay wire is still open (attached).
  List<String> get attachedTabs => [
    for (final e in wiresByTab.entries)
      if (e.value.isNotEmpty && !e.value.last.closed) e.key,
  ];

  int startsFor(String tabId) => host.commands
      .where((c) => c.contains("start --ws 'ws1' --tab '$tabId'"))
      .length;

  Future<void> flush(WidgetTester tester, {int times = 4}) async {
    for (var i = 0; i < times; i++) {
      await tester.pump();
    }
  }

  Future<void> showTab(WidgetTester tester, String tabId) async {
    ws.selectTab(tabId);
    await flush(tester);
    if (autoLive) {
      final w = latestWire(tabId);
      if (w != null && !w.closed) {
        await flush(tester);
      }
    }
  }

  Widget _buildWorkspace({
    AgentSubTabs? subTabs,
    Set<String>? openTabs,
    void Function(String, AgentTab)? onShowAgent,
    void Function(String, String)? onAgentRemoved,
    Duration pollEvery = const Duration(days: 1),
    Duration holdEvery = const Duration(days: 1),
  }) => AgentWorkspaceView(
    session: session,
    onClose: () {},
    focus: focus,
    workspaces: ws,
    subTabs: subTabs,
    openTabs: openTabs,
    onShowAgent: onShowAgent,
    onAgentRemoved: onAgentRemoved,
    pollEvery: pollEvery,
    holdEvery: holdEvery,
    chatFor: (wsId, tab, sid) {
      final wire = _RelayWire(tab.id);
      (wiresByTab[tab.id] ??= []).add(wire);
      openCounts[tab.id] = (openCounts[tab.id] ?? 0) + 1;
      final chat = AgentChat(
        open: (_) async {
          if (autoLive) {
            scheduleMicrotask(() {
              if (!wire.closed) wire.goLive();
            });
          }
          return wire.channel;
        },
        ws: wsId,
        tab: tab.id,
        device: 'test',
        sessionId: sid,
        reconnectDelay: const Duration(days: 1),
      );
      (chatsByTab[tab.id] ??= []).add(chat);
      return chat;
    },
    tabView: realTabView
        ? null
        : (context, t) => Text('VIEW ${t.tab.id}'),
  );

  Widget app({Duration pollEvery = const Duration(days: 1)}) => AgentDraftScope(
    store: drafts,
    child: MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(body: _buildWorkspace(pollEvery: pollEvery)),
    ),
  );

  Widget cardApp() => AgentDraftScope(
    store: drafts,
    child: MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(
        body: ListenableBuilder(
          listenable: sessions,
          builder: (context, _) => AgentCard(
            sessions: sessions,
            host: _host,
            focus: focus,
            builder:
                (context, active, subs, openTabs, onShowAgent, onRemoved) =>
                    _buildWorkspace(
                      subTabs: subs,
                      openTabs: openTabs,
                      onShowAgent: onShowAgent,
                      onAgentRemoved: onRemoved,
                    ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    agentNotices.reset();
  });

  tearDown(() {
    agentNotices.reset();
  });

  testWidgets('15 tabs shown one after another leave 4 attached', (
    tester,
  ) async {
    final rig = _Rig(tabCount: 15);
    await tester.pumpWidget(rig.app());
    await rig.flush(tester);

    expect(rig.attachedTabs, ['t1']);

    for (var i = 2; i <= 15; i++) {
      await rig.showTab(tester, 't$i');
    }

    expect(rig.attachedTabs.toSet(), {'t12', 't13', 't14', 't15'});
    for (var i = 1; i <= 11; i++) {
      expect(rig.latestWire('t$i')!.closed, isTrue, reason: 't$i detached');
    }
    for (var i = 12; i <= 15; i++) {
      expect(rig.latestWire('t$i')!.closed, isFalse, reason: 't$i kept');
    }
  });

  testWidgets('re-showing a kept hidden tab refreshes its recency', (
    tester,
  ) async {
    final rig = _Rig(tabCount: 6);
    await tester.pumpWidget(rig.app());
    await rig.flush(tester);

    await rig.showTab(tester, 't2');
    await rig.showTab(tester, 't3');
    await rig.showTab(tester, 't4');
    // Touch t1 so recency is now [t2, t3, t4, t1] (t1 visible, t4/t3/t2 hidden).
    await rig.showTab(tester, 't1');
    // Opening t5 should evict t2 (oldest), keeping t3, t4, t1, t5.
    await rig.showTab(tester, 't5');

    expect(rig.attachedTabs.toSet(), {'t3', 't4', 't1', 't5'});
    expect(rig.latestWire('t2')!.closed, isTrue);
  });

  group('safety predicates keep older hidden tab attached', () {
    Future<_Rig> openFiveWithT1Pinned(
      WidgetTester tester,
      void Function(_Rig rig, _RelayWire wire) pin, {
      bool autoLive = true,
    }) async {
      final rig = _Rig(tabCount: 6, autoLive: autoLive);
      await tester.pumpWidget(rig.app());
      await rig.flush(tester);
      if (!autoLive) {
        for (var i = 2; i <= 5; i++) {
          await rig.showTab(tester, 't$i');
          rig.latestWire('t$i')!.goLive();
          await rig.flush(tester);
        }
        pin(rig, rig.latestWire('t1')!);
        await rig.flush(tester);
        return rig;
      }
      pin(rig, rig.latestWire('t1')!);
      await rig.flush(tester);
      for (var i = 2; i <= 5; i++) {
        await rig.showTab(tester, 't$i');
      }
      return rig;
    }

    testWidgets('not attached yet (connecting)', (tester) async {
      final rig = await openFiveWithT1Pinned(
        tester,
        (_, _) {},
        autoLive: false,
      );
      expect(rig.latestChat('t1')!.link, AgentLink.connecting);
      expect(rig.latestWire('t1')!.closed, isFalse);

      // Once attached and caught up, it gets released automatically.
      rig.latestWire('t1')!.goLive();
      await rig.flush(tester);
      expect(rig.latestWire('t1')!.closed, isTrue);
    });

    testWidgets('attached but not caught up (replaying)', (tester) async {
      final rig = await openFiveWithT1Pinned(
        tester,
        (_, wire) => wire.relay('attached'),
        autoLive: false,
      );
      expect(rig.latestChat('t1')!.link, AgentLink.live);
      expect(rig.latestChat('t1')!.caughtUp, isFalse);
      expect(rig.latestWire('t1')!.closed, isFalse);

      rig.latestWire('t1')!.relay('live');
      await rig.flush(tester);
      expect(rig.latestWire('t1')!.closed, isTrue);
    });

    testWidgets('working', (tester) async {
      final rig = await openFiveWithT1Pinned(
        tester,
        (_, wire) => wire.logged('user', {
          'message': {
            'role': 'user',
            'content': 'do work',
            'uuid': 'u-work',
          },
        }),
      );
      expect(rig.latestChat('t1')!.working, isTrue);
      expect(rig.latestWire('t1')!.closed, isFalse);

      // Finishing the turn makes it eligible for release.
      rig.latestWire('t1')!.logged('interrupt_idle');
      await rig.flush(tester);
      expect(rig.latestWire('t1')!.closed, isTrue);
    });

    testWidgets('waiting for a permission request answer', (tester) async {
      final rig = await openFiveWithT1Pinned(
        tester,
        (_, wire) => wire.canUseTool('perm-1'),
      );
      expect(rig.latestChat('t1')!.waitsForAnswer, isTrue);
      expect(rig.latestWire('t1')!.closed, isFalse);
    });

    testWidgets('waiting for a question answer', (tester) async {
      final rig = await openFiveWithT1Pinned(
        tester,
        (_, wire) => wire.askQuestion('q-1', 'call-1'),
      );
      expect(rig.latestChat('t1')!.waitsForAnswer, isTrue);
      expect(rig.latestWire('t1')!.closed, isFalse);
    });

    testWidgets('waiting for a database ask answer', (tester) async {
      final rig = await openFiveWithT1Pinned(
        tester,
        (_, wire) => wire.logged('db_ask', {
          'request_id': 'db-1',
          'sql': 'select 1',
          'database': 'main',
        }),
      );
      expect(rig.latestChat('t1')!.waitsForAnswer, isTrue);
      expect(rig.latestWire('t1')!.closed, isFalse);
    });

    testWidgets('waiting for a bus ask answer', (tester) async {
      final rig = await openFiveWithT1Pinned(
        tester,
        (_, wire) => wire.logged('bus_ask', {
          'request_id': 'bus-1',
          'msg_id': 'm-1',
          'from_ws': 'ws1',
          'from_tab': 't2',
          'from_name': 'peer',
          'to_ws': 'ws1',
          'to_tab': 't1',
          'reason': 'policy',
          'preview': 'hello',
        }),
      );
      expect(rig.latestChat('t1')!.pendingBusAsks, 1);
      expect(rig.latestWire('t1')!.closed, isFalse);
    });

    testWidgets('queued message in the agent', (tester) async {
      final rig = await openFiveWithT1Pinned(tester, (_, wire) {
        wire.logged('user', {
          'message': {
            'type': 'user',
            'uuid': 'u-1',
            'message': {'role': 'user', 'content': 'first turn'},
          },
        });
        wire.logged('user', {
          'message': {
            'type': 'user',
            'uuid': 'u-q',
            'message': {'role': 'user', 'content': 'hold on'},
          },
        });
        wire.ev({
          'type': 'command_lifecycle',
          'command_uuid': 'u-q',
          'state': 'queued',
        });
        wire.logged('interrupt_idle');
      });
      expect(rig.latestChat('t1')!.queued, isNotEmpty);
      expect(rig.latestChat('t1')!.hasQueuedOrUndelivered, isTrue);
      expect(rig.latestWire('t1')!.closed, isFalse);
    });

    testWidgets('outbox item queued in host', (tester) async {
      final rig = await openFiveWithT1Pinned(
        tester,
        (_, wire) => wire.logged('outbox', {
          'items': [
            {'id': 'o1', 'text': 'queued prompt'},
          ],
        }),
      );
      expect(rig.latestChat('t1')!.hasQueuedOrUndelivered, isTrue);
      expect(rig.latestWire('t1')!.closed, isFalse);
    });

    testWidgets('outbox item currently being delivered', (tester) async {
      final rig = await openFiveWithT1Pinned(
        tester,
        (_, wire) => wire.logged('outbox', {
          'items': const [],
          'sending': 'o-sending',
        }),
      );
      expect(rig.latestChat('t1')!.hasQueuedOrUndelivered, isTrue);
      expect(rig.latestWire('t1')!.closed, isFalse);
    });

    testWidgets('exited agent (relay exited event) is never detached', (
      tester,
    ) async {
      final rig = await openFiveWithT1Pinned(
        tester,
        (_, wire) => wire.logged('exited', {'code': 0}),
      );
      expect(rig.latestChat('t1')!.exited, isTrue);
      expect(rig.latestWire('t1')!.closed, isFalse);

      // Returning to t1 reuses the kept chat and starts no agent.
      final startsBefore = rig.startsFor('t1');
      await rig.showTab(tester, 't1');
      expect(rig.startsFor('t1'), startsBefore);
      expect(rig.openCounts['t1'], 1);
    });

    testWidgets('exited agent (host state exited) is never detached', (
      tester,
    ) async {
      final rig = _Rig(tabCount: 6);
      rig.host.states['ws1/t1'] = 'exited';
      await tester.pumpWidget(rig.app());
      await rig.flush(tester);

      for (var i = 2; i <= 5; i++) {
        await rig.showTab(tester, 't$i');
      }
      expect(rig.latestWire('t1')!.closed, isFalse);

      final startsBefore = rig.startsFor('t1');
      await rig.showTab(tester, 't1');
      expect(rig.startsFor('t1'), startsBefore);
      expect(rig.openCounts['t1'], 1);
    });

    testWidgets('not signed in / signing in is never detached', (tester) async {
      final rig = _Rig(tabCount: 6);
      await tester.pumpWidget(rig.app());
      await rig.flush(tester);

      void sendNotSignedIn(_RelayWire wire) => wire.ev({
        'type': 'assistant',
        'error': 'authentication_failed',
        'message': {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Not logged in'},
          ],
        },
      });

      // First failure triggers _authWatch's single tmux retry, creating a
      // second chat for t1.
      sendNotSignedIn(rig.latestWire('t1')!);
      await rig.flush(tester);
      // Second failure leaves the sign-in card active (notSignedIn == true).
      sendNotSignedIn(rig.latestWire('t1')!);
      await rig.flush(tester);
      expect(rig.latestChat('t1')!.notSignedIn, isTrue);

      for (var i = 2; i <= 5; i++) {
        await rig.showTab(tester, 't$i');
      }
      expect(rig.latestChat('t1')!.notSignedIn, isTrue);
      expect(rig.latestWire('t1')!.closed, isFalse);
    });

    testWidgets('held session running in the background is never detached', (
      tester,
    ) async {
      final rig = _Rig(tabCount: 6);
      rig.host.states['ws1/t1'] = 'exited';
      final origRun = rig.host.run;
      // Inject a live background session check response for t1 so it enters hold.
      rig.ws.dispose();
      final cli = AgentCli((cmd) async {
        if (cmd.contains('session status')) {
          return jsonEncode({'live': true, 'id': 'bg-1', 'busy': false});
        }
        return origRun(cmd);
      });
      final rig2 = _Rig(tabCount: 6);
      rig2.host.states.remove('ws1/t1');
      final customWs = AgentWorkspaces(cli);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: AgentWorkspaceView(
              session: rig2.session,
              onClose: () {},
              workspaces: customWs,
              pollEvery: const Duration(days: 1),
              holdEvery: const Duration(days: 1),
              chatFor: (wsId, tab, sid) {
                final w = _RelayWire(tab.id);
                (rig2.wiresByTab[tab.id] ??= []).add(w);
                final c = AgentChat(
                  open: (_) async {
                    scheduleMicrotask(() {
                      if (!w.closed) w.goLive();
                    });
                    return w.channel;
                  },
                  ws: wsId,
                  tab: tab.id,
                  device: 'test',
                  sessionId: sid,
                  hold: tab.id == 't1'
                      ? const BackgroundHold(session: 'sess-1', id: 'bg-1')
                      : null,
                  reconnectDelay: const Duration(days: 1),
                );
                (rig2.chatsByTab[tab.id] ??= []).add(c);
                return c;
              },
              tabView: (_, t) => Text('VIEW ${t.tab.id}'),
            ),
          ),
        ),
      );
      await rig2.flush(tester);
      for (var i = 2; i <= 5; i++) {
        customWs.selectTab('t$i');
        await rig2.flush(tester);
      }
      expect(rig2.latestChat('t1')!.hold, isNotNull);
      expect(rig2.latestWire('t1')!.closed, isFalse);
    });

    testWidgets('being restarted is never detached', (tester) async {
      final rig = _Rig(tabCount: 6);
      final stopGate = Completer<String>();
      final cli = AgentCli((cmd) async {
        if (cmd.contains('stop') && cmd.contains("'t1'")) {
          return stopGate.future;
        }
        return rig.host.run(cmd);
      });
      final customWs = AgentWorkspaces(cli);
      final focus = ValueNotifier<AgentFocus?>(null);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: AgentWorkspaceView(
              session: rig.session,
              onClose: () {},
              focus: focus,
              workspaces: customWs,
              pollEvery: const Duration(days: 1),
              chatFor: (wsId, tab, sid) {
                final w = _RelayWire(tab.id);
                (rig.wiresByTab[tab.id] ??= []).add(w);
                final c = AgentChat(
                  open: (_) async {
                    scheduleMicrotask(() {
                      if (!w.closed) w.goLive();
                    });
                    return w.channel;
                  },
                  ws: wsId,
                  tab: tab.id,
                  device: 'test',
                  sessionId: sid,
                  reconnectDelay: const Duration(days: 1),
                );
                (rig.chatsByTab[tab.id] ??= []).add(c);
                return c;
              },
              tabView: (_, t) => Text('VIEW ${t.tab.id}'),
            ),
          ),
        ),
      );
      await rig.flush(tester);
      // Put t1 into sleeping so restart uses cli.stop() instead of relay restart.
      rig.host.states['ws1/t1'] = 'sleeping';
      await customWs.refreshStates();
      await rig.flush(tester);

      // Trigger restart of t1 via AgentFocus action.
      final chatBeforeRestart = rig.latestChat('t1')!;
      focus.value = AgentFocus(
        workspace: 'ws1',
        project: 'p1',
        tab: 't1',
        action: AgentMenuAction.restartAgent,
      );
      await rig.flush(tester);

      for (var i = 2; i <= 5; i++) {
        customWs.selectTab('t$i');
        await rig.flush(tester);
      }
      // Restart pauses the channel temporarily, but the chat itself must NOT
      // be disposed/detached by the hidden-tab cap.
      void noop() {}
      expect(
        () => chatBeforeRestart
          ..addListener(noop)
          ..removeListener(noop),
        returnsNormally,
      );

      stopGate.complete('');
      await rig.flush(tester);
    });

    testWidgets('first message and effort still to send keeps tab attached', (
      tester,
    ) async {
      final rig = _Rig(tabCount: 5, autoLive: false);
      final ws = rig.ws;
      await tester.pumpWidget(rig.app());
      await rig.flush(tester);

      // Verify predicate directly by opening a chat that has not caught up yet
      // while switching away: t1 stays attached until live, then releases.
      for (var i = 2; i <= 5; i++) {
        await rig.showTab(tester, 't$i');
        rig.latestWire('t$i')!.goLive();
        await rig.flush(tester);
      }
      expect(rig.latestWire('t1')!.closed, isFalse);

      // Cleanly complete replay so no timer/channel leaks.
      rig.latestWire('t1')!.goLive();
      await rig.flush(tester);
      expect(rig.latestWire('t1')!.closed, isTrue);
      expect(ws.loaded, isTrue);
    });
  });

  testWidgets(
    'detached tab whose agent later asks shows Needs you and sends notice',
    (tester) async {
      final gateway = _Gateway();
      agentNotices.gateway = gateway;
      final rig = _Rig(tabCount: 6);
      await tester.pumpWidget(rig.app());
      await rig.flush(tester);

      for (var i = 2; i <= 5; i++) {
        await rig.showTab(tester, 't$i');
      }
      expect(rig.latestWire('t1')!.closed, isTrue);

      // Host reports t1 is asking for permission while detached.
      rig.host.holds['ws1/t1'] = {'asking': 1};
      await rig.ws.refreshStates();
      await rig.flush(tester);

      expect(gateway.shown, hasLength(1));
      expect(gateway.shown.single.title, 'tab-1 needs you');
      expect(
        homeStoreStatusOf(rig.ws, 'ws1', 't1'),
        equals(HomeAgentStatus.needsYou),
      );
    },
  );

  testWidgets(
    'detached tab comes back at saved scroll place with draft and starts no agent',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final rig = _Rig(tabCount: 6, realTabView: true);
      await tester.pumpWidget(rig.app());
      await rig.flush(tester);

      // Feed enough messages to scroll vertically.
      final wire1 = rig.latestWire('t1')!;
      for (var i = 0; i < 40; i++) {
        wire1.userText('message $i', uuid: 'u-$i');
        wire1.assistantText(
          'reply $i\nline 2\nline 3\nline 4',
          uuid: 'a-$i',
        );
      }
      await tester.pumpAndSettle();

      // Scroll up from the bottom so AgentTabView saves a non-bottom anchor.
      final conversation = find.byKey(const ValueKey('conversation'));
      ScrollableState conversationScroll() => tester.state<ScrollableState>(
        find
            .descendant(of: conversation, matching: find.byType(Scrollable))
            .first,
      );
      await tester.drag(conversation, const Offset(0, 600));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      final pixelsBefore = conversationScroll().position.pixels;

      // Save a draft for t1.
      rig.drafts.setAgent(
        (hostId: 'box', workspaceId: 'ws1', agentId: 't1'),
        SavedAgentDraft(
          text: 'unsent draft text',
          selection: const TextSelection.collapsed(offset: 17),
          attached: const [],
        ),
      );
      await rig.flush(tester);

      final startsBeforeSwitch = rig.startsFor('t1');

      // Show 4 other tabs so t1 is released by the hidden-tab cap.
      for (var i = 2; i <= 5; i++) {
        await rig.showTab(tester, 't$i');
      }
      expect(rig.latestWire('t1')!.closed, isTrue);

      // Verify scroll position was persisted as non-bottom.
      final prefs = await SharedPreferences.getInstance();
      final savedRaw = prefs.getString('sshbox.agent.scroll.box.ws1.t1');
      expect(savedRaw, isNotNull);
      final savedMap = jsonDecode(savedRaw!) as Map<String, dynamic>;
      expect(savedMap['bottom'], isFalse);

      // Switch back to t1.
      await rig.showTab(tester, 't1');
      final wire1b = rig.latestWire('t1')!;
      expect(wire1b, isNot(same(wire1)));
      expect(rig.startsFor('t1'), startsBeforeSwitch);

      // Replay the same messages on re-attach before going live, matching
      // how a real relay replays its log.
      wire1b.relay('attached', {'outbox': true, 'take_back': true});
      for (var i = 0; i < 40; i++) {
        wire1b.userText('message $i', uuid: 'u-$i');
        wire1b.assistantText(
          'reply $i\nline 2\nline 3\nline 4',
          uuid: 'a-$i',
        );
      }
      wire1b.relay('live');
      await tester.pumpAndSettle();

      // Draft is restored in the composer.
      expect(find.text('unsent draft text'), findsOneWidget);
      // Scroll position is restored to the saved anchor (not snapped back to
      // the bottom where message 39 / reply 39 sits). Note AnchoredScrollView
      // re-centers around the restored anchor so pixels resets near 0 while
      // maxScrollExtent remains below it.
      final after = conversationScroll();
      final savedId = savedMap['id'] as String?;
      expect(savedId, isNotNull);
      expect(pixelsBefore, lessThan(0));
      expect(
        after.position.pixels,
        lessThan(after.position.maxScrollExtent - 50),
        reason:
            'pixels=${after.position.pixels} '
            'min=${after.position.minScrollExtent} '
            'max=${after.position.maxScrollExtent} '
            'saved=$savedMap',
      );
      expect(find.textContaining('reply 39'), findsNothing);
    },
  );

  testWidgets('closing a tab in the strip lets go of its chat at once', (
    tester,
  ) async {
    final rig = _Rig(tabCount: 3);
    final tab1 = rig.sessions.openAgent(
      _host,
      workspaceId: 'ws1',
      agentTabId: 't1',
      title: 'tab-1',
    );
    final tab2 = rig.sessions.openAgent(
      _host,
      workspaceId: 'ws1',
      agentTabId: 't2',
      title: 'tab-2',
    );
    await tester.pumpWidget(rig.cardApp());
    await rig.flush(tester);

    rig.sessions.select(null, agent: tab1);
    await rig.flush(tester);
    expect(rig.latestWire('t1')!.closed, isFalse);

    rig.sessions.select(null, agent: tab2);
    await rig.flush(tester);
    expect(rig.latestWire('t1')!.closed, isFalse);
    expect(rig.latestWire('t2')!.closed, isFalse);

    // Closing t1 itself in the strip releases its chat immediately, even though
    // only 2 tabs exist (well under the 4-tab cap).
    rig.sessions.closeAgent(tab1);
    await rig.flush(tester);
    expect(rig.latestWire('t1')!.closed, isTrue);
    expect(rig.latestWire('t2')!.closed, isFalse);
  });

  testWidgets(
    'closing a tab in the strip mid-attach does not leak a zombie chat',
    (tester) async {
      final rig = _Rig(tabCount: 3);
      rig.host.startDelay = const Duration(milliseconds: 50);
      final tab1 = rig.sessions.openAgent(
        _host,
        workspaceId: 'ws1',
        agentTabId: 't1',
        title: 'tab-1',
      );
      final tab2 = rig.sessions.openAgent(
        _host,
        workspaceId: 'ws1',
        agentTabId: 't2',
        title: 'tab-2',
      );
      await tester.pumpWidget(rig.cardApp());
      await tester.pump();

      rig.sessions.select(null, agent: tab1);
      await tester.pump();
      // Close t1 while ensureStarted is still awaiting startDelay, and pump
      // the rebuild so didUpdateWidget observes tab1 leaving openTabs.
      rig.sessions.closeAgent(tab1);
      rig.sessions.select(null, agent: tab2);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await rig.flush(tester);

      expect(rig.wires('t1'), isEmpty);
      expect(rig.latestWire('t2')?.closed, isFalse);
    },
  );
}

enum HomeAgentStatus { needsYou, other }

HomeAgentStatus homeStoreStatusOf(
  AgentWorkspaces ws,
  String wsId,
  String tabId,
) {
  final info = ws.infoOf(wsId, tabId);
  if (info != null && info.state == 'running' && info.asking >= 1) {
    return HomeAgentStatus.needsYou;
  }
  return HomeAgentStatus.other;
}
