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
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_composer.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/agent/agent_launcher.dart';
import 'package:sshbox/src/ui/agent/permission_card.dart';
import 'package:sshbox/src/ui/composer_chips.dart';
import 'package:sshbox/src/ui/model_menu.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_agent_host.dart';

class _Attach {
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

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    forgetModelCatalogs();
  });

  group('Workspace backend serialization', () {
    test(
      'AgentTab defaults to claude, omits default in JSON, round-trips agy',
      () {
        const legacy = {'id': 'tab-1', 'name': 'Main', 'session': 's1'};
        final parsedLegacy = AgentTab.fromJson(legacy)!;
        expect(parsedLegacy.backend, AgentBackend.claude);
        expect(parsedLegacy.toJson().containsKey('backend'), isFalse);

        final agyTab = AgentTab(
          id: 'tab-2',
          name: 'Agy',
          session: 's2',
          backend: AgentBackend.agy,
        );
        final encoded = agyTab.toJson();
        expect(encoded['backend'], 'agy');
        expect(AgentTab.fromJson(encoded)!.backend, 'agy');

        final unknown = AgentTab.fromJson({
          'id': 'tab-3',
          'name': 'Unknown',
          'backend': 'other',
        })!;
        expect(unknown.backend, AgentBackend.claude);
      },
    );

    test('AgentProject round-trips defaultBackend and strips cleanly', () {
      const project = AgentProject(
        id: 'proj',
        name: 'Proj',
        path: '/srv/proj',
        defaultBackend: AgentBackend.agy,
        tabs: [
          AgentTab(id: 'proj-a', name: 'A', backend: AgentBackend.agy),
          AgentTab(id: 'proj-c', name: 'C'),
        ],
      );
      final json = project.toJson();
      expect(json['default_backend'], 'agy');
      final decoded = AgentProject.fromJson(json)!;
      expect(decoded.defaultBackend, AgentBackend.agy);
      expect(decoded.tabs.first.backend, AgentBackend.agy);
      expect(decoded.tabs.last.backend, AgentBackend.claude);

      final stripped = decoded.withoutBackends();
      expect(stripped.defaultBackend, isNull);
      expect(stripped.toJson().containsKey('default_backend'), isFalse);
      expect(
        stripped.tabs.every((t) => t.backend == AgentBackend.claude),
        isTrue,
      );

      const legacyProject = AgentProject(
        id: 'old',
        name: 'Old',
        path: '/srv/old',
      );
      expect(legacyProject.toJson().containsKey('default_backend'), isFalse);
      expect(
        AgentProject.fromJson(legacyProject.toJson())!.defaultBackend,
        isNull,
      );
    });

    test('AgentBackend labels match expected display names', () {
      expect(AgentBackend.label(AgentBackend.claude), 'Claude');
      expect(AgentBackend.label(AgentBackend.agy), 'Antigravity');
    });
  });

  group('CLI backend plumbing and backwards compatibility', () {
    test('AgentCommands.start omits --backend for default claude, includes for agy', () {
      final defaultCmd = AgentCommands.start(
        ws: 'w',
        tab: 't',
        cwd: '/srv/app',
        name: 'App',
      );
      expect(defaultCmd, isNot(contains('--backend')));

      final explicitClaude = AgentCommands.start(
        ws: 'w',
        tab: 't',
        cwd: '/srv/app',
        name: 'App',
        backend: AgentBackend.claude,
      );
      expect(explicitClaude, isNot(contains('--backend')));

      final agyCmd = AgentCommands.start(
        ws: 'w',
        tab: 't',
        cwd: '/srv/app',
        name: 'App',
        backend: AgentBackend.agy,
        model: 'gemini-4-neon',
        permissionMode: 'accept-edits',
      );
      expect(agyCmd, contains("--backend 'agy'"));
      expect(agyCmd, contains("--model 'gemini-4-neon'"));
      expect(agyCmd, contains("--permission-mode 'accept-edits'"));
    });

    test(
      'AgentCli parses backend from list and checks version backends feature',
      () async {
        final cli = AgentCli((cmd) async {
          if (cmd.endsWith(' version')) {
            return jsonEncode({
              'version': '2.0.0',
              'features': ['bring', 'backends'],
            });
          }
          return jsonEncode({
            'agents': [
              {'ws': 'w', 'tab': 't1', 'state': 'running'},
              {'ws': 'w', 'tab': 't2', 'state': 'running', 'backend': 'agy'},
            ],
          });
        });

        expect(await cli.supportsBackends(), isTrue);
        final agents = await cli.agents();
        expect(agents[0].backend, AgentBackend.claude);
        expect(agents[1].backend, AgentBackend.agy);
      },
    );

    test('AgentCli.put strips backend fields when older host refuses unknown field', () async {
      final sentBodies = <String>[];
      final cli = AgentCli((cmd) async {
        final match = RegExp(
          r"^printf %s '(.*)' \|",
          dotAll: true,
        ).firstMatch(cmd);
        final body = match!.group(1)!;
        sentBodies.add(body);
        if (body.contains('"backend"') || body.contains('"default_backend"')) {
          return jsonEncode({'error': 'json: unknown field "backend"'});
        }
        final doc = jsonDecode(body) as Map<String, dynamic>;
        doc['updated'] = 'u1';
        return jsonEncode(doc);
      });

      const ws = Workspace(
        id: 'dev',
        name: 'Dev',
        projects: [
          AgentProject(
            id: 'app',
            name: 'App',
            path: '/srv/app',
            defaultBackend: AgentBackend.agy,
            tabs: [
              AgentTab(id: 'app-1', name: 'One', backend: AgentBackend.agy),
            ],
          ),
        ],
      );

      final stored = await cli.put(ws, ifUpdated: 'new');
      expect(cli.backendsRefused, isTrue);
      expect(sentBodies, hasLength(2));
      expect(sentBodies.first, contains('"backend":"agy"'));
      expect(sentBodies.last, isNot(contains('"backend"')));
      expect(sentBodies.last, isNot(contains('"default_backend"')));
      expect(stored.projects.single.defaultBackend, isNull);
    });

    test('AgentWorkspaces maps acceptEdits -> accept-edits and passes bypassPermissions on agy', () async {
      final host = FakeAgentHost();
      final cli = AgentCli(host.run);
      final ws = AgentWorkspaces(cli);
      await ws.create(name: 'Dev', path: '/srv/app', firstAgent: false);
      final wsId = ws.workspaces.single.id;
      final projId = ws.workspaces.single.projects.single.id;

      await ws.setProjectDefaultBackend(wsId, projId, AgentBackend.agy);
      expect(ws.workspaces.single.projects.single.defaultBackend, 'agy');

      await ws.addTab(
        wsId,
        projId,
        name: 'Edit Agent',
        model: 'gemini-4-neon',
        permissionMode: ChatPermission.acceptEdits.flag,
      );
      final startEdit = host.commands.lastWhere((c) => c.contains(' start '));
      expect(startEdit, contains("--backend 'agy'"));
      expect(startEdit, contains("--permission-mode 'accept-edits'"));

      await ws.addTab(
        wsId,
        projId,
        name: 'Bypass Agent',
        backend: AgentBackend.agy,
        permissionMode: ChatPermission.bypass.flag,
      );
      final startBypass = host.commands.lastWhere((c) => c.contains(' start '));
      expect(startBypass, contains("--backend 'agy'"));
      expect(startBypass, contains("--permission-mode 'bypassPermissions'"));
    });
  });

  group('Per-backend model catalog and non-Claude models', () {
    test(
      'hostModelCatalog isolates claude and agy catalogs on the same host',
      () {
        final claudeCatalog = ModelCatalog.parse([
          {
            'value': 'default',
            'resolvedModel': 'claude-opus-5-6',
            'displayName': 'Default',
          },
          {
            'value': 'opus',
            'resolvedModel': 'claude-opus-5-6',
            'displayName': 'Opus',
            'effortLevels': ['low', 'medium', 'high', 'max'],
          },
        ])!;
        final agyCatalog = ModelCatalog.parse([
          {
            'value': 'default',
            'resolvedModel': 'gemini-4-neon',
            'displayName': 'Default',
          },
          {
            'value': 'gemini-4-neon',
            'displayName': 'Gemini 4 Neon',
            'effortLevels': ['low', 'medium', 'high', 'xhigh'],
          },
          {
            'value': 'orchestrator-neon',
            'displayName': 'Orchestrator Neon',
            'effortLevels': ['low', 'medium', 'high'],
          },
        ])!;

        expect(hostModelCatalog('box'), same(ModelCatalog.fallback));
        expect(
          hostModelCatalog('box', backend: AgentBackend.agy),
          same(ModelCatalog.empty),
        );

        reportModelCatalog(
          claudeCatalog,
          host: 'box',
          backend: AgentBackend.claude,
        );
        reportModelCatalog(agyCatalog, host: 'box', backend: AgentBackend.agy);

        expect(
          hostModelCatalog('box', backend: AgentBackend.claude),
          same(claudeCatalog),
        );
        expect(
          hostModelCatalog('box', backend: AgentBackend.agy),
          same(agyCatalog),
        );
        // Reporting agy models must not overwrite Claude's global Settings catalog.
        expect(lastModelCatalog.value, same(claudeCatalog));

        expect(agyCatalog.defaultValue, 'gemini-4-neon');
        expect(agyCatalog.of('gemini-4-neon')?.name, 'Gemini 4 Neon');
        expect(agyCatalog.of('gemini-4-neon')?.effortLevels, [
          'low',
          'medium',
          'high',
          'xhigh',
        ]);
        expect(ChatModel.sendable('gemini-4-neon'), 'gemini-4-neon');
        expect(ChatModel.sendable('orchestrator-neon'), 'orchestrator-neon');

        final info = ComposerInfo(
          catalog: agyCatalog,
          modelId: 'gemini-4-neon',
        );
        expect(info.shownName, 'Gemini 4 Neon');
      },
    );
  });

  group('AgentChat backend_info and capability handling', () {
    test('parses backend_info, maps accept-edits, blocks bypass/ultracode, isolates catalog', () async {
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'mac',
        hostKey: 'box',
      );
      addTearDown(chat.dispose);
      await chat.connect();

      // Defaults to Claude before any banner.
      expect(chat.backend, AgentBackend.claude);
      expect(chat.backendInfo.supportsBypass, isTrue);
      expect(chat.backendInfo.supportsUltracode, isTrue);

      attach.relay('attached');
      attach.relay('backend_info', {
        'backend': 'agy',
        'modes': ['default', 'accept-edits', 'auto', 'plan'],
        'supports_bypass': false,
        'supports_ultracode': false,
        'supports_effort': true,
      });
      attach.relay('claude_models', {
        'models': [
          {
            'value': 'gemini-4-neon',
            'displayName': 'Gemini 4 Neon',
            'effortLevels': ['low', 'medium', 'high', 'xhigh'],
          },
        ],
      });
      attach.relay('claude_applied', {
        'effort': 'xhigh',
        'ultracode': true,
        'ultracode_available': true,
      });
      attach.ev({
        'type': 'system',
        'subtype': 'init',
        'model': 'gemini-4-neon',
        'permissionMode': 'accept-edits',
      });
      attach.relay('live');
      await attach.flush();

      expect(chat.backend, AgentBackend.agy);
      expect(chat.backendInfo.modes, [
        ChatPermission.manual,
        ChatPermission.acceptEdits,
        ChatPermission.plan,
        ChatPermission.auto,
      ]);
      expect(chat.backendInfo.supportsBypass, isFalse);
      expect(chat.backendInfo.supportsUltracode, isFalse);
      expect(chat.permission, ChatPermission.acceptEdits);
      expect(chat.ultracode, isNull);
      expect(chat.setUltracode(true), isFalse);
      expect(chat.setPermission(ChatPermission.bypass), isFalse);

      // Sending Accept edits uses agy's hyphenated wire format.
      expect(chat.setPermission(ChatPermission.acceptEdits), isTrue);
      expect(attach.written.last['request']['mode'], 'accept-edits');

      // Catalog is keyed under (box, agy) without overwriting (box, claude).
      expect(
        hostModelCatalog('box', backend: AgentBackend.agy),
        same(chat.catalog),
      );
      expect(
        hostModelCatalog('box', backend: AgentBackend.claude),
        same(ModelCatalog.fallback),
      );
    });

    test(
      'handles backend_switched by resetting backend-specific state',
      () async {
        final attach = _Attach();
        final chat = AgentChat(
          open: (_) async => attach.channel,
          ws: 'w',
          tab: 't',
          device: 'mac',
          hostKey: 'box',
        );
        addTearDown(chat.dispose);
        await chat.connect();

        attach.relay('attached');
        attach.ev({
          'type': 'system',
          'subtype': 'init',
          'model': 'claude-opus-5-6',
          'permissionMode': 'bypassPermissions',
        });
        attach.relay('claude_applied', {
          'effort': 'high',
          'ultracode': true,
          'ultracode_available': true,
        });
        attach.relay('live');
        await attach.flush();

        expect(chat.permission, ChatPermission.bypass);
        expect(chat.ultracode, isTrue);
        expect(chat.modelId, 'claude-opus-5-6');

        attach.relay('backend_switched', {
          'backend': 'agy',
          'modes': ['default', 'accept-edits', 'auto', 'plan'],
          'supports_bypass': false,
          'supports_ultracode': false,
          'supports_effort': true,
          'session_id': 'agy-sess-2',
        });
        await attach.flush();

        expect(chat.backend, AgentBackend.agy);
        expect(chat.sessionId, 'agy-sess-2');
        expect(chat.modelId, isNull);
        expect(chat.ultracode, isNull);
        expect(chat.appliedEffort, isNull);
        expect(chat.permission, ChatPermission.manual);
      },
    );
  });

  group('Capability-driven composer widgets', () {
    testWidgets(
      'ModeChip hides Bypass when supportsBypass is false and selects acceptEdits',
      (tester) async {
        ChatPermission? picked;
        const noBypass = BackendInfo(
          backend: AgentBackend.agy,
          rawModes: ['default', 'accept-edits', 'auto', 'plan'],
          supportsBypass: false,
          supportsUltracode: false,
          supportsEffort: true,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: jeanshTheme(TermulPalette.paper),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomLeft,
                child: ModeChip(
                  mode: ChatPermission.manual,
                  modes: noBypass.modes,
                  onPick: (m) => picked = m,
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('mode-chip')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('choice-manual')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('choice-acceptEdits')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('choice-plan')), findsOneWidget);
        expect(find.byKey(const ValueKey('choice-auto')), findsOneWidget);
        expect(find.byKey(const ValueKey('choice-bypass')), findsNothing);
        expect(find.textContaining('Bypass asks to confirm'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('choice-acceptEdits')));
        await tester.pumpAndSettle();
        expect(picked, ChatPermission.acceptEdits);
      },
    );

    testWidgets(
      'showModelMenu renders agy models with xhigh effort and no Ultracode',
      (tester) async {
        final agyCatalog = ModelCatalog.parse([
          {
            'value': 'default',
            'resolvedModel': 'gemini-4-neon',
            'displayName': 'Default',
          },
          {
            'value': 'gemini-4-neon',
            'displayName': 'Gemini 4 Neon',
            'effortLevels': ['low', 'medium', 'high', 'xhigh'],
          },
          {
            'value': 'gemini-4-carbon',
            'displayName': 'Gemini 4 Carbon',
            'effortLevels': ['low', 'medium', 'high'],
          },
        ])!;
        ModelPick? result;
        await tester.pumpWidget(
          MaterialApp(
            theme: jeanshTheme(TermulPalette.paper),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomRight,
                child: Builder(
                  builder: (anchor) => TuiButton(
                    key: const ValueKey('open-models'),
                    label: 'Open',
                    onPressed: () async {
                      result = await showModelMenu(
                        anchor,
                        anchor: anchor,
                        listenable: ValueNotifier(0),
                        info: () => ComposerInfo(
                          catalog: agyCatalog,
                          modelId: 'gemini-4-neon',
                          canPickModel: true,
                          canPickEffort: true,
                          ultracode: null,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-models')));
        await tester.pumpAndSettle();

        expect(find.text('Gemini 4 Neon'), findsOneWidget);
        expect(find.text('Gemini 4 Carbon'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('menu-effort')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('effort-xhigh')), findsOneWidget);
        expect(find.byKey(const ValueKey('effort-max')), findsNothing);
        expect(find.byKey(const ValueKey('ultracode-switch')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('effort-xhigh')));
        await tester.pumpAndSettle();
        expect(result, (effort: true, value: 'xhigh'));
      },
    );

    testWidgets('AgentBackendChip switches when idle and disables when busy', (
      tester,
    ) async {
      String? switched;
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomLeft,
              child: AgentBackendChip(
                backend: AgentBackend.claude,
                canSwitch: true,
                onSwitch: (b) => switched = b,
              ),
            ),
          ),
        ),
      );

      expect(find.text('Claude'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('composer-backend')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('choice-backend-agy')));
      await tester.pumpAndSettle();
      expect(switched, AgentBackend.agy);

      // Disabled while agent is working / waiting on permission.
      switched = null;
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomLeft,
              child: AgentBackendChip(
                backend: AgentBackend.agy,
                canSwitch: false,
                disabledHint: 'Wait for turn to finish.',
                onSwitch: (b) => switched = b,
              ),
            ),
          ),
        ),
      );

      expect(find.text('Antigravity'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('composer-backend')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('choice-backend-claude')), findsNothing);
      expect(switched, isNull);
    });
  });

  group('New-agent launcher backend picker', () {
    testWidgets(
      'switches backend, scopes models and modes, passes backend in LaunchNew',
      (tester) async {
        tester.view
          ..physicalSize = const Size(1000, 800)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final defaults = AgentDefaults();
        await defaults.setModel('sonnet');
        await defaults.setPermission('bypassPermissions');

        reportModelCatalog(
          ModelCatalog.parse([
            {
              'value': 'gemini-4-neon',
              'displayName': 'Gemini 4 Neon',
              'effortLevels': ['low', 'medium', 'high', 'xhigh'],
            },
          ])!,
          host: 'devbox',
          backend: AgentBackend.agy,
        );

        const projects = [
          AgentProject(id: 'web', name: 'web', path: '/srv/web'),
          AgentProject(
            id: 'ai',
            name: 'ai',
            path: '/srv/ai',
            defaultBackend: AgentBackend.agy,
          ),
        ];

        LauncherChoice? got;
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
                  onPressed: () async {
                    got = await showAgentLauncher(
                      context,
                      projects: projects,
                      agents: const [],
                      search: search,
                      loadSessions: () async => const [],
                      defaults: defaults,
                      machine: 'devbox',
                      host: 'devbox',
                    );
                  },
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-launcher')));
        await tester.pumpAndSettle();

        // Open composer via "New agent".
        await tester.tap(find.byKey(const ValueKey('launcher-new')));
        await tester.pumpAndSettle();

        // Starts on Claude for project `web` (no defaultBackend).
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('launcher-chip-backend')),
            matching: find.text('Claude'),
          ),
          findsOneWidget,
        );

        // Switch backend to Antigravity via the backend chip menu.
        await tester.tap(find.byKey(const ValueKey('launcher-chip-backend')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Antigravity').last);
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(const ValueKey('launcher-chip-backend')),
            matching: find.text('Antigravity'),
          ),
          findsOneWidget,
        );

        // Bypass mode is supported on agy too, and appears in the mode menu.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('launcher-chip-permission')),
            matching: find.text('Bypass'),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('launcher-chip-permission')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Bypass'), findsWidgets);
        await tester.tap(find.text('Accept edits').last);
        await tester.pumpAndSettle();

        // Model menu offers the (devbox, agy) catalog!
        await tester.tap(find.byKey(const ValueKey('launcher-chip-model')));
        await tester.pumpAndSettle();
        expect(find.text('Gemini 4 Neon'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('choice-gemini-4-neon')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('launcher-field')),
          'build feature',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('launcher-send')));
        await tester.pumpAndSettle();

        expect(got, isA<LaunchNew>());
        final launch = got! as LaunchNew;
        expect(launch.backend, AgentBackend.agy);
        expect(launch.model, 'gemini-4-neon');
        expect(launch.permission, 'acceptEdits');
        expect(launch.projectId, 'web');
      },
    );

    testWidgets('defaults backend to selected project defaultBackend', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1000, 800)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final defaults = AgentDefaults();
      const projects = [
        AgentProject(
          id: 'ai',
          name: 'ai',
          path: '/srv/ai',
          defaultBackend: AgentBackend.agy,
        ),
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
                onPressed: () => showAgentLauncher(
                  context,
                  projects: projects,
                  agents: const [],
                  search: search,
                  loadSessions: () async => const [],
                  defaults: defaults,
                  machine: 'devbox',
                  host: 'devbox',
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

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('launcher-chip-backend')),
          matching: find.text('Antigravity'),
        ),
        findsOneWidget,
      );
    });
  });

  group('Antigravity Bypass mode and PermissionCard backend labels', () {
    test(
      'agy supports Bypass and uses jeansh_restart both into and out of Bypass',
      () async {
        final attach = _Attach();
        final chat = AgentChat(
          open: (_) async => attach.channel,
          ws: 'w',
          tab: 't',
          device: 'mac',
          hostKey: 'box',
        );
        addTearDown(chat.dispose);
        await chat.connect();

        attach.relay('attached');
        attach.relay('backend_info', {
          'backend': 'agy',
          'modes': [
            'default',
            'accept-edits',
            'auto',
            'plan',
            'bypassPermissions',
          ],
          'supports_bypass': true,
          'supports_ultracode': false,
          'supports_effort': true,
        });
        attach.ev({
          'type': 'system',
          'subtype': 'init',
          'model': 'gemini-4-neon',
          'permissionMode': 'default',
        });
        attach.relay('live');
        await attach.flush();

        expect(chat.backendInfo.supportsBypass, isTrue);
        expect(chat.backendInfo.modes, contains(ChatPermission.bypass));

        // Entering Bypass on agy uses jeansh_restart.
        expect(chat.setPermission(ChatPermission.bypass), isTrue);
        expect(attach.written.last, {
          'type': 'jeansh_restart',
          'permission_mode': 'bypassPermissions',
        });

        // Relay reports agy is now in bypassPermissions.
        attach.ev({
          'type': 'system',
          'subtype': 'status',
          'permissionMode': 'bypassPermissions',
        });
        await attach.flush();
        expect(chat.permission, ChatPermission.bypass);

        // Leaving Bypass on agy also uses jeansh_restart (process-level flag).
        expect(chat.setPermission(ChatPermission.acceptEdits), isTrue);
        expect(attach.written.last, {
          'type': 'jeansh_restart',
          'permission_mode': 'accept-edits',
        });
      },
    );

    testWidgets('ModeChip shows Bypass on agy when supportsBypass is true', (
      tester,
    ) async {
      final box = FocusNode();
      addTearDown(box.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: Center(
              child: ModeChip(
                box: box,
                compact: false,
                mode: ChatPermission.manual,
                modes: BackendInfo.agyDefaults.modes,
                enabled: true,
                onPick: (_) {},
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Manual'));
      await tester.pumpAndSettle();
      expect(find.text('Bypass'), findsOneWidget);
    });

    testWidgets(
      'PermissionCard shows Tell Antigravity on agy and Tell Claude on claude',
      (tester) async {
        final reqAgy = ChatPermissionRequest(
          requestId: 'req-agy',
          tool: 'Bash',
          input: const {'command': 'git status'},
        );
        final reqClaude = ChatPermissionRequest(
          requestId: 'req-claude',
          tool: 'Bash',
          input: const {'command': 'git status'},
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: jeanshTheme(TermulPalette.paper),
            home: Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [
                    PermissionCard(
                      request: reqAgy,
                      backend: AgentBackend.agy,
                      onAllow: () {},
                      onDeny: () {},
                      onTell: (_) => true,
                    ),
                    PermissionCard(
                      request: reqClaude,
                      backend: AgentBackend.claude,
                      onAllow: () {},
                      onDeny: () {},
                      onTell: (_) => true,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        expect(find.text('Tell Antigravity…'), findsOneWidget);
        expect(find.text('Tell Claude…'), findsOneWidget);

        await tester.tap(find.text('Tell Antigravity…'));
        await tester.pumpAndSettle();
        expect(
          find.text('Tell Antigravity what to do instead'),
          findsOneWidget,
        );

        await tester.tap(find.text('Tell Claude…'));
        await tester.pumpAndSettle();
        expect(find.text('Tell Claude what to do instead'), findsOneWidget);
      },
    );
  });
}
