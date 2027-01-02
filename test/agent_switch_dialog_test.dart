import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_background.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart' show HostBackend;
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart' show CommandChannel;
import 'package:sshbox/src/ui/agent/agent_switch_dialog.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/tui.dart';

const _host = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
);

class _Wire {
  final out = StreamController<Uint8List>();
  final written = <Map<String, dynamic>>[];

  CommandChannel get channel => (
    output: out.stream,
    write: (data) {
      for (final line in utf8.decode(data).split('\n')) {
        if (line.trim().isNotEmpty) {
          written.add(jsonDecode(line) as Map<String, dynamic>);
        }
      }
    },
    close: () {},
  );

  void say(Map<String, dynamic> envelope) =>
      out.add(utf8.encode('${jsonEncode(envelope)}\n'));

  int _seq = 0;
  void ev(Map<String, dynamic> ev) => say({'seq': ++_seq, 'ev': ev});
  void relay(String kind, [Map<String, dynamic> more = const {}]) => say({
    'seq': 0,
    'ev': {'relay': kind, ...more},
  });
}

Widget _wrap(Widget child) => MaterialApp(
  theme: jeanshTheme(TermulPalette.paper),
  home: Scaffold(body: child),
);

List<BackgroundTask> _sampleSubAgents() => [
  BackgroundTask(
    taskId: 'sub-auth',
    kind: BgKind.agent,
    description: 'Audit authentication middleware',
  )..subagentType = 'research',
  BackgroundTask(
    taskId: 'sub-tests',
    kind: BgKind.agent,
    description: 'Refactor parser unit tests',
  )..subagentType = 'code',
];

void main() {
  testWidgets(
    'quota available lists all active subagents and offers drain + zero-token harvest',
    (tester) async {
      AgentSwitchChoice? picked;
      final subs = _sampleSubAgents();

      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TuiButton(
              label: 'Open',
              onPressed: () async {
                picked = await showAgentSwitchDialog(
                  context,
                  fromBackend: 'claude',
                  toBackend: 'agy',
                  runningSubAgents: subs,
                  limitWaiting: false,
                );
              },
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Active subagents listed clearly.
      expect(
        find.textContaining('Active in-process subagents (2)'),
        findsOneWidget,
      );
      expect(find.text('Audit authentication middleware'), findsOneWidget);
      expect(find.text('Refactor parser unit tests'), findsOneWidget);
      expect(find.text('research'), findsOneWidget);
      expect(find.text('code'), findsOneWidget);

      // Both options are enabled when quota is available.
      final drainBtn = tester.widget<TuiButton>(
        find.byKey(const ValueKey('switch-drain-option')),
      );
      final harvestBtn = tester.widget<TuiButton>(
        find.byKey(const ValueKey('switch-harvest-option')),
      );
      expect(drainBtn.onPressed, isNotNull);
      expect(harvestBtn.onPressed, isNotNull);
      expect(find.text(AgentSwitchDialog.drainLabel), findsOneWidget);
      expect(find.text(AgentSwitchDialog.harvestLabel), findsOneWidget);

      // Choosing drain returns AgentSwitchChoice.drain.
      await tester.tap(find.byKey(const ValueKey('switch-drain-option')));
      await tester.pumpAndSettle();
      expect(picked, AgentSwitchChoice.drain);
    },
  );

  testWidgets(
    'rate-limited outgoing backend disables LLM wrap-up with reason and defaults to zero-token harvest',
    (tester) async {
      AgentSwitchChoice? picked;
      final subs = _sampleSubAgents();

      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TuiButton(
              label: 'Open',
              onPressed: () async {
                picked = await showAgentSwitchDialog(
                  context,
                  fromBackend: 'claude',
                  toBackend: 'agy',
                  runningSubAgents: subs,
                  limitWaiting: true,
                  limitReason: 'Rate limit active (five_hour) — outgoing backend cannot spend tokens.',
                );
              },
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('LLM wrap-up disabled'), findsOneWidget);
      expect(find.byKey(const ValueKey('switch-limit-reason')), findsOneWidget);
      expect(
        find.textContaining('Rate limit active (five_hour)'),
        findsOneWidget,
      );

      final drainBtn = tester.widget<TuiButton>(
        find.byKey(const ValueKey('switch-drain-option')),
      );
      final harvestBtn = tester.widget<TuiButton>(
        find.byKey(const ValueKey('switch-harvest-option')),
      );
      expect(drainBtn.onPressed, isNull);
      expect(harvestBtn.onPressed, isNotNull);
      expect(harvestBtn.variant, TuiButtonVariant.primary);
      expect(harvestBtn.autofocus, isTrue);

      await tester.tap(find.byKey(const ValueKey('switch-harvest-option')));
      await tester.pumpAndSettle();
      expect(picked, AgentSwitchChoice.harvest);
    },
  );

  testWidgets(
    'AgentTabView triggers hands-off popup for active subagents, sends drain, displays draining countdown, and allows harvest cancel',
    (tester) async {
      tester.view
        ..physicalSize = const Size(1000, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final wire = _Wire();
      final chat = AgentChat(
        open: (_) async => wire.channel,
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
      );
      addTearDown(chat.dispose);
      await chat.connect();

      wire.relay('attached', {'switch_backend': true, 'limit': true});
      wire.relay('background', {
        'tasks': [
          {
            'task_id': 'sub-live-1',
            'task_type': 'local_agent',
            'subagent_type': 'research',
            'description': 'Inspect relay state',
          },
        ],
      });
      wire.relay('live');

      final session = SessionManager().create(_host);
      const project = AgentProject(id: 'p', name: 'svc', path: '/srv/svc');
      const tab = AgentTab(id: 'p-main', name: 'main');
      await tester.pumpWidget(
        _wrap(
          AgentTabView(
            tabContext: AgentTabContext(
              session: session,
              workspace: const Workspace(
                id: 'w',
                name: 'Dev',
                projects: [project],
              ),
              project: project,
              tab: tab,
              chat: chat,
              backends: const [
                HostBackend(id: 'claude', name: 'Claude', available: true),
                HostBackend(id: 'agy', name: 'Antigravity', available: true),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(chat.runningSubAgents, hasLength(1));

      await tester.tap(find.byKey(const ValueKey('composer-backend')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const ValueKey('choice-backend-agy')));
      await tester.pump(const Duration(milliseconds: 200));

      // Hands-off dialog opened with active subagent listed.
      expect(find.text('Inspect relay state'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('switch-drain-option')));
      await tester.pump(const Duration(milliseconds: 100));

      // Sends mode: 'drain'.
      final drainReq = wire.written.last;
      expect(drainReq['type'], 'jeansh_switch_backend');
      expect(drainReq['backend'], 'agy');
      expect(drainReq['mode'], 'drain');

      // Relay enters draining_for_switch with 45s bounded countdown.
      wire.relay('draining_for_switch', {
        'request_id': drainReq['request_id'],
        'from': 'claude',
        'to': 'agy',
        'timeout_seconds': 45,
        'deadline_ms': DateTime.now()
            .add(const Duration(seconds: 45))
            .millisecondsSinceEpoch,
        'subagents': [
          {'task_id': 'sub-live-1', 'description': 'Inspect relay state'},
        ],
        'count': 1,
      });
      await tester.pump(const Duration(milliseconds: 100));

      expect(chat.drainingForSwitch, isTrue);
      expect(find.text('draining_for_switch'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('switch-drain-countdown')),
        findsOneWidget,
      );

      // User clicks zero-token harvest mid-drain -> sends mode: 'harvest' and closes dialog.
      await tester.tap(find.byKey(const ValueKey('switch-harvest-option')));
      await tester.pump(const Duration(milliseconds: 100));

      final harvestReq = wire.written.last;
      expect(harvestReq['type'], 'jeansh_switch_backend');
      expect(harvestReq['backend'], 'agy');
      expect(harvestReq['mode'], 'harvest');

      // Relay completes switch -> clears draining state.
      wire.ev({
        'relay': 'backend_switched',
        'request_id': drainReq['request_id'],
        'from': 'claude',
        'to': 'agy',
        'handover_mode': 'harvested',
        'handover_tokens': 0,
        'capabilities': {
          'backend': 'agy',
          'modes': ['default', 'accept-edits', 'auto', 'plan'],
        },
      });
      await tester.pump(const Duration(milliseconds: 100));
      expect(chat.drainingForSwitch, isFalse);
      expect(chat.switchingBackend, isFalse);
    },
  );
}
