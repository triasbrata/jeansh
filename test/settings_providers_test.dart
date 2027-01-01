import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_search.dart';
import 'package:sshbox/src/agent/agent_wake_hooks.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_composer.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/agent/agent_launcher.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/settings_providers.dart';
import 'package:sshbox/src/ui/tui.dart';

const _box = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
  agentMode: true,
);

/// Minimal fake host for `providers list|set|remove` and `backends`.
class _FakeProvidersHost {
  final Map<String, Map<String, dynamic>> profiles = {};
  final Map<String, String> keys = {};
  final List<String> commands = [];
  final List<String> stdinPayloads = [];

  Future<String> run(String command) async {
    commands.add(command);
    if (command.endsWith(' providers list')) {
      final list = [
        for (final p in profiles.values)
          {...p, 'has_key': (keys[p['id']] ?? '').isNotEmpty},
      ];
      return jsonEncode({'providers': list});
    }
    final rem = RegExp(r" providers remove --id '([^']+)'$")
        .firstMatch(command);
    if (rem != null) {
      final id = rem.group(1)!;
      final hadProfile = profiles.remove(id) != null;
      final hadKey = keys.remove(id) != null;
      return jsonEncode({'removed': hadProfile || hadKey, 'id': id});
    }
    if (command.endsWith(' backends')) {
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
        for (final p in profiles.values)
          {
            'id': (p['kind'] == ApiProvider.kindOpenAIHttp)
                ? 'openai-http:${p['id']}'
                : 'claude-api:${p['id']}',
            'name': p['name'],
            'available': true,
            if (p['kind'] != ApiProvider.kindOpenAIHttp) 'path': '/bin/claude',
            'base_url': p['base_url'],
            if ((p['default_model'] as String? ?? '').isNotEmpty)
              'default_model': p['default_model'],
            'kind': p['kind'] ?? 'anthropic',
          },
      ]);
    }
    if (command.endsWith(' limit')) return jsonEncode({'on': true});
    if (command.endsWith(' hook status')) {
      return jsonEncode({'ok': true, 'installed': false});
    }
    return '{}';
  }

  Future<CommandChannel> open(String command) async {
    commands.add(command);
    final out = StreamController<Uint8List>();
    return (
      output: out.stream,
      write: (bytes) {
        final raw = utf8.decode(bytes);
        stdinPayloads.add(raw);
        final req = jsonDecode(raw.trim()) as Map<String, dynamic>;
        final id = req['id'] as String;
        profiles[id] = {
          'id': id,
          'name': req['name'],
          'base_url': req['base_url'],
          'default_model': req['default_model'] ?? '',
          'kind': req['kind'] ?? 'anthropic',
        };
        final apiKey = req['api_key'] as String? ?? '';
        if (req['clear_key'] == true) {
          keys.remove(id);
        } else if (apiKey.isNotEmpty) {
          keys[id] = apiKey;
        }
        final resp = {
          'provider': {
            ...profiles[id]!,
            'has_key': (keys[id] ?? '').isNotEmpty,
          },
        };
        out.add(Uint8List.fromList(utf8.encode('${jsonEncode(resp)}\n')));
        scheduleMicrotask(out.close);
      },
      close: () {
        if (!out.isClosed) out.close();
      },
    );
  }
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
  });

  group('Custom Anthropic API backend model & validation', () {
    test('AgentBackend recognizes claude-api:<id>', () {
      expect(AgentBackend.isClaudeApi('claude-api:myproxy'), isTrue);
      expect(AgentBackend.isClaudeApi('claude-api:'), isFalse);
      expect(AgentBackend.isClaudeApi('claude-api:BAD_ID'), isFalse);
      expect(AgentBackend.isClaudeFamily('claude'), isTrue);
      expect(AgentBackend.isClaudeFamily('claude-api:myproxy'), isTrue);
      expect(AgentBackend.isClaudeFamily('agy'), isFalse);
      expect(
        AgentBackend.normalize('claude-api:myproxy'),
        'claude-api:myproxy',
      );
      expect(
        AgentBackend.maybeParse('claude-api:myproxy'),
        'claude-api:myproxy',
      );
      expect(AgentBackend.label('claude-api:myproxy'), 'myproxy');

      final caps = BackendInfo.defaultsFor('claude-api:myproxy');
      expect(caps.backend, 'claude-api:myproxy');
      expect(caps.supportsBypass, isTrue);
      expect(caps.supportsEffort, isTrue);
    });

    test('AgentBackend recognizes openai-http:<id>', () {
      expect(AgentBackend.isOpenAIHttp('openai-http:ollama'), isTrue);
      expect(AgentBackend.isOpenAIHttp('openai-http:'), isFalse);
      expect(AgentBackend.isOpenAIHttp('openai-http:BAD_ID'), isFalse);
      expect(AgentBackend.isClaudeFamily('openai-http:ollama'), isFalse);
      expect(AgentBackend.isCustomProvider('openai-http:ollama'), isTrue);
      expect(AgentBackend.isCustomProvider('claude-api:myproxy'), isTrue);
      expect(
        AgentBackend.normalize('openai-http:ollama'),
        'openai-http:ollama',
      );
      expect(
        AgentBackend.maybeParse('openai-http:ollama'),
        'openai-http:ollama',
      );
      expect(AgentBackend.label('openai-http:ollama'), 'ollama');

      final caps = BackendInfo.defaultsFor('openai-http:ollama');
      expect(caps.backend, 'openai-http:ollama');
      expect(caps.supportsBypass, isTrue);
      expect(caps.supportsEffort, isFalse);

      const p = ApiProvider(
        id: 'ollama',
        name: 'Local Ollama',
        baseUrl: 'http://127.0.0.1:11434',
        kind: ApiProvider.kindOpenAIHttp,
      );
      expect(p.isOpenAIHttp, isTrue);
      expect(p.backendId, 'openai-http:ollama');
    });

    test(
      'validateProviderUrlInput enforces https and private/loopback http',
      () {
        expect(validateProviderUrlInput('https://api.example.com/v1'), isNull);
        expect(validateProviderUrlInput('http://localhost:4000'), isNull);
        expect(validateProviderUrlInput('http://127.0.0.1:11434/v1'), isNull);
        expect(validateProviderUrlInput('http://10.0.0.5:8080'), isNull);
        expect(validateProviderUrlInput('http://192.168.1.20:8080'), isNull);

        expect(validateProviderUrlInput(''), isNotNull);
        expect(validateProviderUrlInput('http://api.example.com'), isNotNull);
        expect(validateProviderUrlInput('ftp://example.com'), isNotNull);
        expect(
          validateProviderUrlInput('https://user:pass@example.com'),
          isNotNull,
        );
      },
    );

    test(
      'AgentCli sends API key strictly via stdin, never in command argv',
      () async {
        final host = _FakeProvidersHost();
        final cli = AgentCli(host.run, open: host.open);
        const secret = 'sk-ant-never-in-argv-123';

        final saved = await cli.setProvider(
          const ApiProviderInput(
            id: 'myproxy',
            name: 'My Proxy',
            baseUrl: 'https://proxy.example.com',
            apiKey: secret,
            defaultModel: 'claude-sonnet-4-5',
          ),
        );
        expect(saved.id, 'myproxy');
        expect(saved.hasKey, isTrue);

        // Command line must NEVER contain the API key.
        expect(host.commands.any((c) => c.contains(secret)), isFalse);
        expect(host.stdinPayloads.single, contains(secret));

        final backends = await cli.backends();
        expect(
          backends.map((b) => b.id),
          containsAll(['claude', 'agy', 'claude-api:myproxy']),
        );
        final custom = backends.firstWhere((b) => b.id == 'claude-api:myproxy');
        expect(custom.name, 'My Proxy');
        expect(custom.baseUrl, 'https://proxy.example.com');
      },
    );
  });

  group('Settings › Agents › API providers UI', () {
    testWidgets(
      'adds, edits, and removes a custom provider on a connected host',
      (tester) async {
        final fake = _FakeProvidersHost();
        final up = ValueNotifier(true);
        final drop = AgentWakeHooks.register(
          AgentHookLink(
            host: _box,
            cli: AgentCli(fake.run, open: fake.open),
            isConnected: () => up.value,
            changes: up,
          ),
        );
        addTearDown(drop);

        SharedPreferences.setMockInitialValues({
          HostRepository.storageKey: jsonEncode([_box.toJson()]),
        });
        await tester.binding.setSurfaceSize(const Size(1000, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: jeanshTheme(TermulPalette.paper),
            home: const SettingsPage(initialSection: 'agents'),
          ),
        );
        await tester.pumpAndSettle();

        // Host-only 0600 note and Add provider button are visible.
        expect(find.text('API providers'), findsOneWidget);
        expect(find.textContaining('0600'), findsOneWidget);
        final addBtn = find.byKey(const ValueKey('provider-add:box'));
        await tester.ensureVisible(addBtn);
        await tester.tap(addBtn);
        await tester.pumpAndSettle();

        // Fill out Add API provider dialog.
        Future<void> typeInto(String keyName, String value) => tester.enterText(
          find.descendant(
            of: find.byKey(ValueKey(keyName)),
            matching: find.byType(TextFormField),
          ),
          value,
        );
        await typeInto('provider-field-name', 'LiteLLM Proxy');
        await typeInto('provider-field-url', 'http://127.0.0.1:4000');
        await typeInto('provider-field-key', 'sk-ant-ui-secret-999');
        await typeInto('provider-field-model', 'claude-sonnet-4-5');
        await tester.tap(find.byKey(const ValueKey('provider-save')));
        await tester.pumpAndSettle();
        expect(find.byType(TuiDialog), findsNothing);
        expect(fake.profiles.keys, contains('litellm-proxy'));

        // Provider appears in list with Key saved (0600) badge, never the raw key.
        expect(find.text('LiteLLM Proxy'), findsOneWidget);
        expect(find.text('Key saved (0600)'), findsOneWidget);
        expect(find.textContaining('sk-ant-ui-secret-999'), findsNothing);
        expect(
          fake.commands.any((c) => c.contains('sk-ant-ui-secret-999')),
          isFalse,
        );

        // Remove provider.
        final removeBtn = find.byKey(
          const ValueKey('provider-remove:box:litellm-proxy'),
        );
        await tester.ensureVisible(removeBtn);
        await tester.tap(removeBtn);
        await tester.pumpAndSettle();
        // Confirm in TuiDialog.
        await tester.tap(
          find.descendant(
            of: find.byType(TuiDialog),
            matching: find.text('Remove'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('LiteLLM Proxy'), findsNothing);
        expect(fake.profiles, isEmpty);
        expect(fake.keys, isEmpty);
      },
    );

    testWidgets(
      'adds an OpenAI-compatible (Pure HTTP) provider via kind selector',
      (tester) async {
        final fake = _FakeProvidersHost();
        final up = ValueNotifier(true);
        final drop = AgentWakeHooks.register(
          AgentHookLink(
            host: _box,
            cli: AgentCli(fake.run, open: fake.open),
            isConnected: () => up.value,
            changes: up,
          ),
        );
        addTearDown(drop);

        SharedPreferences.setMockInitialValues({
          HostRepository.storageKey: jsonEncode([_box.toJson()]),
        });
        await tester.binding.setSurfaceSize(const Size(1000, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: jeanshTheme(TermulPalette.paper),
            home: const SettingsPage(initialSection: 'agents'),
          ),
        );
        await tester.pumpAndSettle();

        final addBtn = find.byKey(const ValueKey('provider-add:box'));
        await tester.ensureVisible(addBtn);
        await tester.tap(addBtn);
        await tester.pumpAndSettle();

        // Select OpenAI-compatible (Pure HTTP) provider kind.
        await tester.tap(find.text('OpenAI-compatible (Pure HTTP)'));
        await tester.pumpAndSettle();

        Future<void> typeInto(String keyName, String value) => tester.enterText(
          find.descendant(
            of: find.byKey(ValueKey(keyName)),
            matching: find.byType(TextFormField),
          ),
          value,
        );
        await typeInto('provider-field-name', 'Local Ollama');
        await typeInto('provider-field-url', 'http://127.0.0.1:11434');
        await typeInto('provider-field-model', 'llama3.2');
        await tester.tap(find.byKey(const ValueKey('provider-save')));
        await tester.pumpAndSettle();

        expect(find.byType(TuiDialog), findsNothing);
        expect(fake.profiles['local-ollama']?['kind'], 'openai-http');
        expect(find.text('Local Ollama'), findsOneWidget);
        expect(find.text('OpenAI HTTP'), findsOneWidget);
        expect(find.textContaining('openai-http:local-ollama'), findsOneWidget);
      },
    );
  });

  group('Custom backend in switcher and launcher', () {
    const backends = [
      HostBackend(id: 'claude', name: 'Claude', available: true),
      HostBackend(id: 'agy', name: 'Antigravity', available: true),
      HostBackend(
        id: 'claude-api:myproxy',
        name: 'My Proxy',
        available: true,
        baseUrl: 'https://proxy.example.com',
        defaultModel: 'claude-sonnet-4-5',
        kind: 'anthropic',
      ),
      HostBackend(
        id: 'openai-http:ollama',
        name: 'Local Ollama',
        available: true,
        baseUrl: 'http://127.0.0.1:11434',
        defaultModel: 'llama3.2',
        kind: 'openai-http',
      ),
    ];

    testWidgets(
      'AgentBackendChip lists custom claude-api backend and switches to it',
      (tester) async {
        String? switchedTo;
        await tester.pumpWidget(
          MaterialApp(
            theme: jeanshTheme(TermulPalette.paper),
            home: Scaffold(
              body: Center(
                child: AgentBackendChip(
                  backend: 'claude',
                  backends: backends,
                  canSwitch: true,
                  onSwitch: (target) => switchedTo = target,
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('composer-backend')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('choice-backend-claude')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('choice-backend-agy')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('choice-backend-claude-api:myproxy')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('choice-backend-openai-http:ollama')),
          findsOneWidget,
        );
        expect(find.text('My Proxy'), findsOneWidget);
        expect(find.text('Local Ollama'), findsOneWidget);
        expect(find.text('https://proxy.example.com'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('choice-backend-openai-http:ollama')),
        );
        await tester.pumpAndSettle();
        expect(switchedTo, 'openai-http:ollama');
      },
    );

    testWidgets(
      'AgentLauncher backend picker shows custom claude-api backend',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(900, 700));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        const project = AgentProject(id: 'p1', name: 'Demo', path: '/srv/demo');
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
                    projects: const [project],
                    project: project,
                    agents: const [],
                    search: _emptySearch(),
                    loadSessions: () async => const [],
                    defaults: AgentDefaults(),
                    machine: 'dev box',
                    host: 'box',
                    backends: backends,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('open-launcher')));
        await tester.pumpAndSettle();

        // Open composer via "New agent".
        await tester.tap(find.byKey(const ValueKey('launcher-new')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('launcher-chip-backend')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('choice-backend-claude-api:myproxy')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('choice-backend-claude-api:myproxy')),
        );
        await tester.pumpAndSettle();

        // Backend chip now displays the custom profile's name.
        expect(find.text('My Proxy'), findsOneWidget);
      },
    );
  });
}
