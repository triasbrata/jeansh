import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_search.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/agent/agent_launcher.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_agent_host.dart';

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

  Future<void> flush() => Future<void>.delayed(Duration.zero);
}

AgentSearch _emptySearch() => AgentSearch((command) async {
  final out = StreamController<Uint8List>();
  scheduleMicrotask(() {
    out.add(utf8.encode('${jsonEncode({'done': true})}\n'));
    out.close();
  });
  return (output: out.stream, write: (_) {}, close: () {});
});

Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 300));
}

Widget _tabView(AgentChat chat, {List<HostBackend>? backends}) {
  final session = SessionManager().create(_host);
  const project = AgentProject(id: 'p', name: 'svc', path: '/srv/svc');
  const tab = AgentTab(id: 'p-main', name: 'main');
  return MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: Scaffold(
      body: AgentTabView(
        tabContext: AgentTabContext(
          session: session,
          workspace: const Workspace(
            id: 'w',
            name: 'w',
            projects: [
              AgentProject(id: 'p', name: 'svc', path: '/srv/svc', tabs: [tab]),
            ],
          ),
          project: project,
          tab: tab,
          chat: chat,
          backends: backends,
        ),
      ),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    forgetModelCatalogs();
  });

  group('Host backend discovery (jeansh-agent backends)', () {
    test(
      'AgentCli.backends parses JSON array and checks switch_backend',
      () async {
        final cli = AgentCli((cmd) async {
          if (cmd.endsWith(' version')) {
            return jsonEncode({
              'version': '2.1.0',
              'features': ['bring', 'backends', 'switch_backend'],
            });
          }
          if (cmd.endsWith(' backends')) {
            return jsonEncode([
              {
                'id': 'claude',
                'name': 'Claude',
                'available': true,
                'path': '/usr/local/bin/claude',
              },
              {
                'id': 'agy',
                'name': 'Antigravity',
                'available': false,
                'path': '',
              },
            ]);
          }
          throw StateError('Unexpected command: $cmd');
        });

        expect(AgentCommands.backends(), endsWith(' backends'));
        expect(await cli.supportsSwitchBackend(), isTrue);

        final found = await cli.backends();
        expect(found, [
          const HostBackend(
            id: 'claude',
            name: 'Claude',
            available: true,
            path: '/usr/local/bin/claude',
          ),
          const HostBackend(
            id: 'agy',
            name: 'Antigravity',
            available: false,
            path: '',
          ),
        ]);
      },
    );

    test('AgentCli.backends falls back gracefully on older helpers', () async {
      // Unknown command error JSON.
      final cliErr = AgentCli((_) async => jsonEncode({'error': 'unknown'}));
      expect(await cliErr.backends(), HostBackend.legacyDefault);

      // Empty stdout.
      final cliEmpty = AgentCli((_) async => '');
      expect(await cliEmpty.backends(), HostBackend.legacyDefault);

      // Command throws.
      final cliThrow = AgentCli((_) async => throw Exception('exec failed'));
      expect(await cliThrow.backends(), HostBackend.legacyDefault);
    });

    test(
      'AgentWorkspaces caches host backends and updates tab backend',
      () async {
        var calls = 0;
        final host = FakeAgentHost();
        final cli = AgentCli((cmd) async {
          if (cmd.endsWith(' backends')) {
            calls++;
            return jsonEncode([
              {
                'id': 'claude',
                'name': 'Claude',
                'available': true,
                'path': '/bin/claude',
              },
              {
                'id': 'agy',
                'name': 'Antigravity',
                'available': true,
                'path': '/bin/agy',
              },
            ]);
          }
          return host.run(cmd);
        });
        final ws = AgentWorkspaces(cli);
        await ws.create(name: 'Dev', path: '/srv/app');

        expect(ws.backendsLoaded, isFalse);
        final first = await ws.ensureBackends();
        expect(first, hasLength(2));
        expect(ws.backendsLoaded, isTrue);
        expect(calls, 1);

        // Cached: ensureBackends does not re-query.
        await ws.ensureBackends();
        expect(calls, 1);

        // refreshBackends re-queries.
        await ws.refreshBackends();
        expect(calls, 2);

        // setTabBackend persists the new backend on the workspace tab.
        final w = ws.workspaces.single;
        final tabId = w.allTabs.single.id;
        expect(await ws.setTabBackend(w.id, tabId, AgentBackend.agy), isTrue);
        expect(ws.workspaces.single.allTabs.single.backend, AgentBackend.agy);
      },
    );
  });

  group('ChatModel.sendable for non-Claude ACP model IDs', () {
    test('accepts safe non-Claude model IDs with /, :, spaces, parentheses while keeping Claude strict', () {
      const validAcp = [
        'opus',
        'claude-opus-4-6[1m]',
        'openai/gpt-5.2:high',
        'Gemini 4 Neon (High)',
        'anthropic/claude-sonnet-4-6:2026',
        'google/gemini-2.5-pro (preview)',
        'Orchestrator (Neon)',
      ];
      for (final id in validAcp) {
        expect(
          ChatModel.sendable(id, backend: AgentBackend.agy),
          id,
          reason: 'should accept $id for agy',
        );
      }

      // Default Claude stays strict (rejects spaces / slashes / colons).
      expect(ChatModel.sendable('a b'), isNull);
      expect(ChatModel.sendable('Gemini 4 Neon (High)'), isNull);
      expect(ChatModel.sendable('claude-opus-4-6[1m]'), 'claude-opus-4-6[1m]');

      // ModelCatalog.parse keeps ACP models for non-Claude backends.
      final catalog = ModelCatalog.parse([
        {'value': 'openai/gpt-5.2:high', 'displayName': 'GPT 5.2 High'},
        {'value': 'Gemini 4 Neon (High)', 'displayName': 'Gemini 4 Neon'},
      ], backend: AgentBackend.agy);
      expect(catalog, isNotNull);
      expect(catalog!.models.map((m) => m.value), [
        'openai/gpt-5.2:high',
        'Gemini 4 Neon (High)',
      ]);
    });

    test('rejects control chars, shell metacharacters, leading spaces, overly long IDs', () {
      final invalid = [
        '',
        ' leading-space',
        'bad\nnewline',
        'bad\rcarriage',
        'bad\ttab',
        'bad\x00null',
        'model;rm -rf /',
        r'model$(whoami)',
        "model'quote",
        'model"quote',
        'model`tick`',
        'model|pipe',
        'model&amp',
        'a' * 129,
      ];
      for (final id in invalid) {
        expect(
          ChatModel.sendable(id, backend: AgentBackend.agy),
          isNull,
          reason: 'should reject $id',
        );
      }
    });
  });

  group('AgentChat mid-conversation backend switching', () {
    test('sends jeansh_switch_backend, handles backend_switched, resets state, emits divider row + notice', () async {
      final wire = _Wire();
      final chat = AgentChat(
        open: (_) async => wire.channel,
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
        hostKey: 'box',
      );
      addTearDown(chat.dispose);
      await chat.connect();

      wire.relay('attached', {'switch_backend': true});
      wire.ev({
        'type': 'system',
        'subtype': 'init',
        'model': 'claude-opus-4-6',
        'permissionMode': 'bypassPermissions',
      });
      wire.ev({'type': 'result', 'subtype': 'success'});
      wire.relay('claude_applied', {
        'effort': 'high',
        'ultracode': true,
        'ultracode_available': true,
      });
      wire.relay('live');
      await wire.flush();

      expect(chat.supportsSwitchBackend, isTrue);
      expect(chat.switchingBackend, isFalse);

      await chat.switchBackend(AgentBackend.agy);
      expect(chat.switchingBackend, isTrue);
      expect(wire.written, hasLength(1));
      final req = wire.written.single;
      expect(req['type'], 'jeansh_switch_backend');
      expect(req['backend'], 'agy');
      expect(req['force'], isFalse);
      final rid = req['request_id'] as String;
      expect(rid, isNotEmpty);

      // Relay confirms switch with new capabilities, model, permission_mode, effort, and downgrade notice.
      wire.ev({
        'relay': 'backend_switched',
        'request_id': rid,
        'from': 'claude',
        'to': 'agy',
        'by': 'mac',
        'capabilities': {
          'backend': 'agy',
          'modes': ['default', 'accept-edits', 'auto', 'plan'],
          'supports_bypass': false,
          'supports_ultracode': false,
          'supports_effort': true,
        },
        'model': 'Gemini 4 Neon (High)',
        'permission_mode': 'default',
        'effort': 'xhigh',
        'notice': 'Permission mode changed from Bypass to Manual.',
      });
      await wire.flush();

      expect(chat.switchingBackend, isFalse);
      expect(chat.backend, AgentBackend.agy);
      expect(chat.backendInfo.supportsBypass, isFalse);
      expect(chat.backendInfo.supportsUltracode, isFalse);
      expect(chat.ultracode, isNull);
      expect(chat.modelId, 'Gemini 4 Neon (High)');
      expect(chat.permission, ChatPermission.manual);
      expect(chat.appliedEffort, 'xhigh');

      final divider = chat.entries.whereType<ChatNotice>().last;
      expect(divider.backendSwitch, isTrue);
      expect(
        divider.text,
        'Switched backend: Claude → Antigravity — '
        'Permission mode changed from Bypass to Manual.',
      );
    });

    test(
      'blocks switchBackend while working, pending permission, or unsupported',
      () async {
        final wire = _Wire();
        final chat = AgentChat(
          open: (_) async => wire.channel,
          ws: 'w',
          tab: 'p-main',
          device: 'mac',
        );
        addTearDown(chat.dispose);
        await chat.connect();

        // Without switch_backend: true on attached, switchBackend is a no-op.
        wire.relay('attached');
        wire.relay('live');
        await wire.flush();
        expect(chat.supportsSwitchBackend, isFalse);
        await chat.switchBackend(AgentBackend.agy);
        expect(wire.written, isEmpty);

        // Re-attach with switch_backend: true.
        wire.relay('attached', {'switch_backend': true});
        wire.relay('live');
        await wire.flush();
        expect(chat.supportsSwitchBackend, isTrue);

        // While working: blocked.
        wire.ev({
          'relay': 'user',
          'message': {'role': 'user', 'content': 'run task'},
        });
        await wire.flush();
        expect(chat.working, isTrue);
        await chat.switchBackend(AgentBackend.agy);
        expect(wire.written, isEmpty);

        // Finish turn.
        wire.ev({'type': 'result', 'subtype': 'success'});
        await wire.flush();
        expect(chat.working, isFalse);

        // Pending permission: blocked.
        wire.ev({
          'type': 'control_request',
          'request_id': 'perm-1',
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': 'Bash',
            'input': {'command': 'ls'},
          },
        });
        await wire.flush();
        expect(chat.hasPendingAsk, isTrue);
        await chat.switchBackend(AgentBackend.agy);
        expect(wire.written, isEmpty);
      },
    );

    test(
      'handles switch_failed and rejected (running subagents -> force prompt)',
      () async {
        final wire = _Wire();
        final chat = AgentChat(
          open: (_) async => wire.channel,
          ws: 'w',
          tab: 'p-main',
          device: 'mac',
        );
        addTearDown(chat.dispose);
        await chat.connect();

        wire.relay('attached', {'switch_backend': true});
        wire.relay('live');
        await wire.flush();

        // 1) switch_failed
        await chat.switchBackend(AgentBackend.agy);
        final rid1 = wire.written.last['request_id'] as String;
        wire.relay('switch_failed', {
          'request_id': rid1,
          'target': 'agy',
          'reason': 'agy binary not found',
        });
        await wire.flush();

        expect(chat.switchingBackend, isFalse);
        expect(chat.switchError, 'agy binary not found');
        final failNotice = chat.entries.whereType<ChatNotice>().last;
        expect(failNotice.failed, isTrue);
        expect(failNotice.text, contains('agy binary not found'));

        // 2) rejected due to running subagents/background jobs
        await chat.switchBackend(AgentBackend.agy);
        final rid2 = wire.written.last['request_id'] as String;
        wire.relay('rejected', {
          'request_id': rid2,
          'reason': 'subagents or background jobs are still running',
        });
        await wire.flush();

        expect(chat.switchingBackend, isFalse);
        final prompt = chat.takeSwitchForcePrompt();
        expect(prompt, isNotNull);
        expect(prompt!.target, AgentBackend.agy);
        expect(prompt.reason, contains('subagents or background jobs'));
        expect(chat.takeSwitchForcePrompt(), isNull);
      },
    );
  });

  group('Widget tests: AgentTabView & AgentLauncher backend switching', () {
    testWidgets(
      'AgentTabView disables backend chip while working or permission pending, enables when idle, switches and renders divider',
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

        wire.relay('attached', {'switch_backend': true});
        wire.ev({
          'relay': 'user',
          'message': {'role': 'user', 'content': 'working now'},
        });
        wire.relay('live');

        await tester.pumpWidget(
          _tabView(
            chat,
            backends: const [
              HostBackend(id: 'claude', name: 'Claude', available: true),
              HostBackend(id: 'agy', name: 'Antigravity', available: true),
            ],
          ),
        );
        await _settle(tester);

        // 1) Disabled while working.
        expect(chat.working, isTrue);
        await tester.tap(find.byKey(const ValueKey('composer-backend')));
        await _settle(tester);
        expect(find.byKey(const ValueKey('choice-backend-agy')), findsNothing);

        // 2) Turn ends, but permission request is pending -> still disabled.
        wire.ev({'type': 'result', 'subtype': 'success'});
        wire.ev({
          'type': 'control_request',
          'request_id': 'perm-1',
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': 'Bash',
            'input': {'command': 'echo hi'},
          },
        });
        await _settle(tester);

        expect(chat.working, isFalse);
        expect(chat.hasPendingAsk, isTrue);
        await tester.tap(find.byKey(const ValueKey('composer-backend')));
        await _settle(tester);
        expect(find.byKey(const ValueKey('choice-backend-agy')), findsNothing);

        // 3) Permission answered -> idle -> chip enabled!
        wire.relay('answered', {'request_id': 'perm-1', 'behavior': 'allow'});
        await _settle(tester);
        expect(chat.hasPendingAsk, isFalse);

        await tester.tap(find.byKey(const ValueKey('composer-backend')));
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('choice-backend-agy')),
          findsOneWidget,
        );

        // Pick Antigravity -> sends jeansh_switch_backend.
        await tester.tap(find.byKey(const ValueKey('choice-backend-agy')));
        await _settle(tester);

        final sent = wire.written.last;
        expect(sent['type'], 'jeansh_switch_backend');
        expect(sent['backend'], 'agy');
        expect(sent['force'], isFalse);

        // Relay confirms switch -> divider row rendered in chat!
        wire.ev({
          'relay': 'backend_switched',
          'request_id': sent['request_id'],
          'from': 'claude',
          'to': 'agy',
          'capabilities': {
            'backend': 'agy',
            'modes': ['default', 'accept-edits', 'auto', 'plan'],
            'supports_bypass': false,
            'supports_ultracode': false,
            'supports_effort': true,
          },
        });
        await _settle(tester);

        expect(
          find.byKey(const ValueKey('backend-switch-divider')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Switched backend: Claude → Antigravity'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'AgentTabView shows TuiDialog confirmation on running subagents/jobs rejection and sends force: true',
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

        wire.relay('attached', {'switch_backend': true});
        wire.relay('live');

        await tester.pumpWidget(_tabView(chat));
        await _settle(tester);

        await tester.tap(find.byKey(const ValueKey('composer-backend')));
        await _settle(tester);
        await tester.tap(find.byKey(const ValueKey('choice-backend-agy')));
        await _settle(tester);

        final first = wire.written.last;
        expect(first['force'], isFalse);

        // Relay rejects because background jobs/subagents are running.
        wire.relay('rejected', {
          'request_id': first['request_id'],
          'reason': 'subagents or background jobs are still running',
        });
        await _settle(tester);

        // Confirmation dialog appears.
        expect(
          find.textContaining(
            'Subagents or background jobs are still running and will stop if you switch now. Switch anyway?',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Switch anyway'));
        await _settle(tester);

        final forced = wire.written.last;
        expect(forced['type'], 'jeansh_switch_backend');
        expect(forced['backend'], 'agy');
        expect(forced['force'], isTrue);
      },
    );

    testWidgets(
      'AgentLauncher shows unavailable backend disabled with install hint',
      (tester) async {
        tester.view
          ..physicalSize = const Size(1000, 800)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final defaults = AgentDefaults();
        const projects = [
          AgentProject(id: 'web', name: 'web', path: '/srv/web'),
        ];
        final search = _emptySearch();
        addTearDown(search.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: jeanshTheme(TermulPalette.paper),
            home: Scaffold(
              body: Builder(
                builder: (context) => TuiButton(
                  key: const ValueKey('open-launcher'),
                  label: 'Open',
                  onPressed: () => unawaited(
                    showAgentLauncher(
                      context,
                      projects: projects,
                      agents: const [],
                      search: search,
                      loadSessions: () async => const [],
                      backends: const [
                        HostBackend(
                          id: 'claude',
                          name: 'Claude',
                          available: true,
                        ),
                        HostBackend(
                          id: 'agy',
                          name: 'Antigravity',
                          available: false,
                        ),
                      ],
                      defaults: defaults,
                      machine: 'devbox',
                      host: 'devbox',
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-launcher')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('launcher-new')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('launcher-chip-backend')));
        await tester.pumpAndSettle();

        expect(find.text('Not installed on this host'), findsOneWidget);
        // Tapping unavailable Antigravity does not switch away from Claude.
        await tester.tap(find.byKey(const ValueKey('choice-backend-agy')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('launcher-chip-backend')),
            matching: find.text('Claude'),
          ),
          findsOneWidget,
        );
      },
    );
  });
}
