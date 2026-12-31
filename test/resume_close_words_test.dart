// #1342: what closing a resumed tab says, where its session stays on the host
// because another device is attached to it, or the tab never attached.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/toast.dart';

import 'support/tmux_pane_host.dart';

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String? value) async {}

  @override
  Future<void> purgeHost(String hostId) async {}
}

const _box = HostProfile(
  id: 'box',
  label: 'box',
  host: '10.0.2.2',
  username: 'me',
  useTmux: true,
);

const _name = 'sshbox-abc';
const _willEnd = 'The program running in a shell will end.';
const _leftRunning = 'What runs in them is left running on the host.';

void main() {
  late SessionManager manager;
  late TmuxPaneHost host;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    shownToasts.clear();
    manager = SessionManager();
    host = TmuxPaneHost()..program = 'claude';
  });
  tearDown(() => manager.closeAll());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// A tab Resume opened, on the screen and, with [attach], attached.
  Future<LiveSession> resumed(WidgetTester tester, {bool attach = true}) async {
    final session = manager.create(
      _box,
      tmuxName: _name,
      waitingAs: 'claude · ~/app',
      transport: (_, _) => host,
    );
    manager.add(session, show: false);
    await tester.pumpWidget(
      MaterialApp(
        home: TabsShell(
          repository: HostRepository(_NoSecrets()),
          secrets: _NoSecrets(),
          sessions: manager,
          onOpenHost: (_) async {},
        ),
      ),
    );
    if (attach) {
      unawaited(session.connect(secrets: _NoSecrets()));
      await settle(tester);
      expect(session.tmux, isNotNull);
    }
    return session;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.tap(find.byTooltip(RegExp('^Close ')).first);
    await settle(tester);
    expect(manager.sessions, isEmpty);
  }

  Future<void> closeAllInTag(WidgetTester tester, LiveSession session) async {
    manager.newTag(['t:${session.tmuxName}'], 'Work', 'blue');
    await settle(tester);
    await tester.longPress(find.text('Work').first);
    await settle(tester);
    await tester.tap(find.text('Close all tabs in tag'));
    await settle(tester);
  }

  testWidgets('✕ on a session another device is on says it was left', (
    tester,
  ) async {
    host.attached = 2;
    await resumed(tester);
    await close(tester);
    expect(shownToasts, [
      'Left $_name running on box: another device is attached to it.',
    ]);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('✕ on a session only this tab is on ends it and says nothing', (
    tester,
  ) async {
    await resumed(tester);
    await close(tester);
    expect(shownToasts, isEmpty);
    expect(host.commands, contains(contains('kill-session')));
  });

  testWidgets('✕ on a tab that never attached says it was left', (
    tester,
  ) async {
    await resumed(tester, attach: false);
    await close(tester);
    expect(shownToasts, [
      'Left $_name running on box: this tab was not attached to it.',
    ]);
    await tester.pump(const Duration(seconds: 10));
  });

  for (final (attached, said, unsaid) in [
    (2, _leftRunning, _willEnd),
    (1, _willEnd, _leftRunning),
  ]) {
    testWidgets('Close all with $attached attached says the program '
        '${attached > 1 ? 'is left running' : 'will end'}', (tester) async {
      host.attached = attached;
      await closeAllInTag(tester, await resumed(tester));
      expect(find.text(said), findsOneWidget);
      expect(find.text(unsaid), findsNothing);
      await tester.tap(find.bySemanticsLabel('Keep them'));
      await settle(tester);
      expect(manager.sessions, hasLength(1));
    });
  }
}
