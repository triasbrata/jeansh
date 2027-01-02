import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_wake_hooks.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/ui/settings_index.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_agent_host.dart';

const _box = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
  agentMode: true,
);

/// A saved host with Agent mode off: it is not listed.
const _plain = HostProfile(
  id: 'plain',
  label: 'plain box',
  host: 'plain.example',
  username: 'me',
);

/// The host's jeansh-agent, lent to Settings as the sidebar lends it.
class _Link {
  _Link({bool up = true, bool? installed = false, HostProfile host = _box})
    : up = ValueNotifier(up) {
    agent.hooksInstalled = installed;
    drop = AgentWakeHooks.register(
      AgentHookLink(
        host: host,
        cli: AgentCli(agent.run),
        isConnected: () => this.up.value,
        changes: this.up,
      ),
    );
    addTearDown(drop);
  }

  final agent = FakeAgentHost();
  final ValueNotifier<bool> up;
  late final VoidCallback drop;

  /// What was asked about hooks: the page asks the host of other things too.
  List<String> get asks => [
    for (final c in agent.commands)
      if (c.contains(' hook ')) c,
  ];

  List<String> get changes => [
    for (final c in agent.commands)
      if (c.endsWith('hook install') || c.endsWith('hook uninstall')) c,
  ];
}

Future<void> _open(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
  List<HostProfile> hosts = const [_box, _plain],
  Size size = const Size(1000, 1400),
  // False while a host is slow to answer: its spinner never settles.
  bool settle = true,
}) async {
  SharedPreferences.setMockInitialValues({
    HostRepository.storageKey: jsonEncode([for (final h in hosts) h.toJson()]),
    ...prefs,
  });
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: const SettingsPage(initialSection: 'agents'),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await _turns(tester);
  }
}

/// A few frames, where one that never stops turning is on the page.
Future<void> _turns(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final _row = find.byKey(const ValueKey('hook-host:box'));
final _button = find.byKey(const ValueKey('hook-button:box'));

TermulTextAction _action(WidgetTester tester) => tester.widget(_button);

/// The row says [text] somewhere.
Finder _says(String text) =>
    find.descendant(of: _row, matching: find.textContaining(text));

Finder _inDialog(String text) =>
    find.descendant(of: find.byType(TuiDialog), matching: find.text(text));

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

/// Lets the toasts go.
Future<void> _end(WidgetTester tester) =>
    tester.pumpAndSettle(const Duration(seconds: 10));

void main() {
  setUp(shownToasts.clear);

  testWidgets('a connected host shows its real state', (tester) async {
    final link = _Link(installed: true);
    await _open(tester, prefs: {AgentWakeHooks.key('box'): 'declined'});
    expect(find.text('Hooks per host'), findsOneWidget);
    expect(
      find.descendant(of: _row, matching: find.text('dev box')),
      findsOneWidget,
    );
    expect(find.text('plain box'), findsNothing);
    expect(
      find.textContaining('saved in Claude Code\'s settings file on each host'),
      findsOneWidget,
    );
    expect(_says('hook installed'), findsOneWidget);
    expect(_action(tester).text, 'Remove');
    expect(_action(tester).onTap, isNotNull);
    expect(link.asks.single, endsWith('hook status'));
    expect(link.changes, isEmpty, reason: 'asking changes nothing');
    expect(await AgentWakeHooks.lastKnown('box'), isTrue);
    // What the person answered is theirs, not the host's.
    expect(await AgentWakeHooks.answer('box'), 'declined');
  });

  testWidgets('Install asks first and names the file on the host', (
    tester,
  ) async {
    final link = _Link();
    await _open(tester);
    expect(_says('not installed'), findsOneWidget);
    await _tap(tester, _button);
    expect(
      find.textContaining('~/.claude/settings.json on dev box'),
      findsOneWidget,
    );
    expect(find.textContaining('settings.json.jeansh-bak'), findsOneWidget);
    expect(link.changes, isEmpty, reason: 'nothing before the answer');

    await _tap(tester, _inDialog('Not now'));
    expect(link.changes, isEmpty);
    expect(_says('not installed'), findsOneWidget);
    expect(
      await AgentWakeHooks.answer('box'),
      isNull,
      reason: 'the first-run question is still to be asked',
    );

    await _tap(tester, _button);
    await _tap(tester, _inDialog('Install'));
    expect(link.agent.hooksInstalled, isTrue);
    expect(_says('hook installed'), findsOneWidget);
    expect(_action(tester).text, 'Remove');
    expect(await AgentWakeHooks.answer('box'), 'installed');
    await _end(tester);
  });

  testWidgets('Remove turns the row to not installed', (tester) async {
    final link = _Link(installed: true);
    await _open(tester, prefs: {AgentWakeHooks.key('box'): 'installed'});
    await _tap(tester, _button);
    expect(
      find.textContaining('~/.claude/settings.json on dev box'),
      findsOneWidget,
    );
    await _tap(tester, _inDialog('Keep it'));
    expect(link.changes, isEmpty);
    await _tap(tester, _button);
    await _tap(tester, _inDialog('Remove'));
    expect(link.changes.single, endsWith('hook uninstall'));
    expect(_says('not installed'), findsOneWidget);
    expect(_action(tester).text, 'Install');
    expect(await AgentWakeHooks.answer('box'), 'declined');
    await _end(tester);
  });

  testWidgets('a host that is not connected cannot be changed', (tester) async {
    final link = _Link(up: false);
    await _open(tester, prefs: {AgentWakeHooks.key('box'): 'installed'});
    expect(_says('hook installed · connect to check'), findsOneWidget);
    expect(_action(tester).onTap, isNull);
    await _tap(tester, _button);
    expect(find.byType(TuiDialog), findsNothing);
    expect(link.agent.commands, isEmpty, reason: 'no host is reached for');

    // It connects: asked, and the answer is what is shown.
    link.up.value = true;
    await tester.pumpAndSettle();
    expect(_says('not installed'), findsOneWidget);
    expect(_says('connect to check'), findsNothing);
    expect(_action(tester).onTap, isNotNull);

    // And drops: the last answer stays.
    link.up.value = false;
    await tester.pumpAndSettle();
    expect(_says('not installed · connect to check'), findsOneWidget);
    expect(_action(tester).onTap, isNull);
  });

  testWidgets('a host never heard of says only to connect', (tester) async {
    await _open(tester);
    expect(_says('connect to check'), findsOneWidget);
    expect(_says('installed'), findsNothing);
    expect(_action(tester).onTap, isNull);
  });

  testWidgets('a failure leaves the state as it was', (tester) async {
    final link = _Link();
    link.agent.hookInstallError = 'hook install: permission denied';
    await _open(tester);
    await _tap(tester, _button);
    await _tap(tester, _inDialog('Install'));
    expect(_says('permission denied'), findsOneWidget);
    expect(_says('not installed'), findsOneWidget);
    expect(_action(tester).text, 'Install');
    expect(_action(tester).onTap, isNotNull, reason: 'it can be tried again');
    expect(shownToasts, contains('hook install: permission denied'));
    expect(await AgentWakeHooks.answer('box'), isNull);
    await _end(tester);
  });

  testWidgets('a helper with no hooks is said, and the last state stays', (
    tester,
  ) async {
    _Link(installed: null);
    await _open(tester, prefs: {AgentWakeHooks.key('box'): 'installed'});
    expect(_says('has no wake hooks'), findsOneWidget);
    expect(_says('hook installed'), findsOneWidget);
    expect(shownToasts, contains(startsWith('dev box: This host')));
    expect(await AgentWakeHooks.lastKnown('box'), isTrue);
    await _end(tester);
  });

  testWidgets('a connection lost under the dialog is said', (tester) async {
    final link = _Link();
    await _open(tester);
    await _tap(tester, _button);
    link.up.value = false;
    await _tap(tester, _inDialog('Install'));
    expect(_says('The connection was lost.'), findsOneWidget);
    expect(link.changes, isEmpty);
    await _end(tester);
  });

  testWidgets('what is done elsewhere shows here at once', (tester) async {
    _Link(up: false);
    await _open(tester, prefs: {AgentWakeHooks.key('box'): 'installed'});
    // The agent window's alarm button, say.
    await AgentWakeHooks.remember('box', 'declined');
    await tester.pumpAndSettle();
    expect(_says('not installed'), findsOneWidget);
    // And a host saved while the page is open.
    await HostRepository(InMemorySecretStore())
        .upsert(_plain.copyWith(agentMode: true));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hook-host:plain')), findsOneWidget);
  });

  testWidgets('with no Agent mode host it says so', (tester) async {
    await _open(tester, hosts: const [_plain]);
    expect(find.text('No host uses Agent mode yet'), findsOneWidget);
  });

  testWidgets('this computer is listed once Agent mode is on it', (
    tester,
  ) async {
    _Link(
      installed: true,
      host: const HostProfile(
        id: 'local',
        label: 'This machine',
        host: 'localhost',
        username: 'me',
        agentMode: true,
      ),
    );
    await _open(tester, hosts: const []);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('hook-host:local')),
        matching: find.text('This machine'),
      ),
      findsOneWidget,
    );
    expect(find.text('hook installed'), findsOneWidget);
  });

  testWidgets('on a phone a row counts the hosts and opens them', (
    tester,
  ) async {
    final link = _Link(installed: true);
    await _open(
      tester,
      prefs: {AgentWakeHooks.key('box'): 'installed'},
      size: const Size(390, 850),
    );
    expect(_row, findsNothing);
    expect(find.text('1 host · 1 installed'), findsOneWidget);
    expect(link.asks, isEmpty, reason: 'a count asks no host');

    await _tap(tester, find.text('Hooks per host'));
    expect(_says('hook installed'), findsOneWidget);
    expect(link.asks.single, endsWith('hook status'));
    await _tap(tester, _button);
    await _tap(tester, _inDialog('Remove'));
    expect(_says('not installed'), findsOneWidget);
    await _end(tester);

    await _tap(tester, find.text('‹ Agents'));
    expect(find.text('1 host · 0 installed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a page behind another asks nothing until it shows', (
    tester,
  ) async {
    final link = _Link(installed: true);
    SharedPreferences.setMockInitialValues({
      HostRepository.storageKey: jsonEncode([_box.toJson()]),
    });
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final shown = ValueNotifier(false);
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        // As the tabs hide a Settings tab.
        home: ValueListenableBuilder(
          valueListenable: shown,
          builder: (context, on, child) =>
              TickerMode(enabled: on, child: child!),
          child: const SettingsPage(initialSection: 'agents'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(link.agent.commands, isEmpty);

    shown.value = true;
    await tester.pumpAndSettle();
    expect(link.asks, hasLength(1));

    // Removed on another device while the tab was away: asked again.
    shown.value = false;
    await tester.pumpAndSettle();
    link.agent.hooksInstalled = false;
    shown.value = true;
    await tester.pumpAndSettle();
    expect(link.asks, hasLength(2));
    expect(_says('not installed'), findsOneWidget);
  });

  testWidgets('a window made wide shows the list and asks', (tester) async {
    final link = _Link(installed: true);
    await _open(tester, size: const Size(390, 850));
    expect(link.asks, isEmpty);
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    await tester.pumpAndSettle();
    expect(link.asks, hasLength(1));
    expect(_says('hook installed'), findsOneWidget);
  });

  test('search finds the hooks', () {
    for (final word in ['hook', 'wake', 'settings.json']) {
      expect(
        searchSettings(word).map((e) => e.id),
        contains('agents.hooks'),
        reason: word,
      );
    }
  });

  testWidgets('a host that reconnects during a slow first answer is asked '
      'again, by both parts', (tester) async {
    final agent = FakeAgentHost()
      ..features = ['limit']
      ..hooksInstalled = true;
    final up = ValueNotifier(true);
    final slow = Completer<void>();
    var gone = false;
    addTearDown(
      AgentWakeHooks.register(
        AgentHookLink(
          host: _box,
          cli: AgentCli((command) async {
            if (gone || slow.isCompleted) return agent.run(command);
            await slow.future;
            // The answer of the connection that went.
            throw StateError('closed');
          }),
          isConnected: () => up.value,
          changes: up,
        ),
      ),
    );
    await _open(tester, settle: false);
    up.value = false;
    await _turns(tester);
    up.value = true;
    await _turns(tester);
    slow.complete();
    await tester.pumpAndSettle();
    expect(_says('hook installed'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('limit-host:box')),
        matching: find.byType(TuiSwitch),
      ),
      findsOneWidget,
    );
    await _end(tester);
  });

  testWidgets('a part below the fold asks its host once scrolled to', (
    tester,
  ) async {
    final link = _Link();
    link.agent.features = ['limit'];
    await _open(tester, size: const Size(1000, 240));
    expect(link.agent.commands, isEmpty);
    await tester.ensureVisible(
      find.byKey(const ValueKey('limit-host:box'), skipOffstage: false),
    );
    await tester.pumpAndSettle();
    expect(link.agent.commands, contains(endsWith(' limit')));
    await tester.ensureVisible(_row);
    await tester.pumpAndSettle();
    expect(link.asks.single, endsWith('hook status'));
  });

  group('continue when the usage limit resets (#1276)', () {
    final host = find.byKey(const ValueKey('limit-host:box'));
    final toggle = find.descendant(of: host, matching: find.byType(TuiSwitch));
    Finder says(String text) =>
        find.descendant(of: host, matching: find.text(text));

    testWidgets('a connected host shows its own, on by default, and takes a '
        'change', (tester) async {
      final link = _Link();
      link.agent.features = ['limit'];
      await _open(tester);
      expect(find.text('Continue when the usage limit resets'), findsOneWidget);
      expect(tester.widget<TuiSwitch>(toggle).value, isTrue);
      expect(
        link.agent.commands.where((c) => c.endsWith(' version')),
        isEmpty,
        reason: 'one call answers it',
      );
      await _tap(tester, toggle);
      expect(link.agent.commands.last, endsWith(' limit --default off'));
      expect(link.agent.limitOn, isFalse);
      expect(tester.widget<TuiSwitch>(toggle).value, isFalse);
    });

    testWidgets('a helper without it gets no switch', (tester) async {
      final link = _Link();
      await _open(tester);
      expect(says('needs a newer jeansh-agent'), findsOneWidget);
      expect(toggle, findsNothing);
      // Only such a helper is asked what it has.
      expect(
        link.agent.commands.where(
          (c) =>
              !c.contains(' hook ') &&
              !c.contains(' providers ') &&
              !c.contains(' daemon '),
        ),
        [endsWith(' limit'), endsWith(' version')],
      );
    });

    testWidgets('a host with no connection is not asked, and gets none', (
      tester,
    ) async {
      final link = _Link(up: false);
      await _open(tester);
      expect(says('connect to check'), findsOneWidget);
      expect(toggle, findsNothing);
      expect(link.agent.commands, isEmpty);
    });
  });
}
