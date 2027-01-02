// Closing an agent on a slow host (#1181): while the close waits on the host
// (checking status, reading DB grants, stopping, writing the workspace), the
// row shows "Closing…" with a spinner and hides its ✕.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/agent/close_agent.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'fake_agent_host.dart';

const _host = HostProfile(
  id: 'box',
  label: 'slow box',
  host: '10.0.0.5',
  username: 'me',
  agentMode: true,
);

Future<void> _pump(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

FakeAgentHost _makeHost({bool unstoppable = false}) => FakeAgentHost()
  ..files['w'] = {
    'v': 2,
    'id': 'w',
    'name': 'Work',
    'updated': 'u1',
    'projects': [
      {
        'id': 'p',
        'name': 'api',
        'path': '/srv/api',
        'tabs': [
          {'id': 'a', 'name': 'backend'},
        ],
      },
    ],
  }
  ..states['w/a'] = 'running'
  ..holds['w/a'] = {'turn': false}
  ..unstoppable.addAll(unstoppable ? const ['w/a'] : const []);

void main() {
  testWidgets(
    'slow host shows Closing… and a spinner during status check, grants, stop, and workspace write',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final host = _makeHost();

      Completer<void>? gateList;
      Completer<void>? gateGrants;
      Completer<void>? gateStop;
      Completer<void>? gatePut;

      Future<String> slowRun(String command) async {
        if (command.endsWith(' list')) {
          final g = gateList;
          if (g != null) await g.future;
        } else if (command.contains(' db grants ')) {
          final g = gateGrants;
          if (g != null) await g.future;
          return jsonEncode({'agents': {}});
        } else if (command.contains(' stop ')) {
          final g = gateStop;
          if (g != null) await g.future;
        } else if (command.contains(' ws put ')) {
          final g = gatePut;
          if (g != null) await g.future;
        }
        return host.run(command);
      }

      final sessions = SessionManager();
      final tabs = TabsShellController();
      final store = HomeStore(
        connect: (context, profile) async => HomeLink(
          run: slowRun,
          changes: ChangeNotifier(),
          isConnected: () => true,
          close: () {},
        ),
      );
      addTearDown(sessions.dispose);
      store.show('default', const [_host]);

      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                ctx = context;
                return SizedBox(
                  width: 280,
                  height: 600,
                  child: ListenableBuilder(
                    listenable: store,
                    builder: (context, _) => HomeMode(
                      sessions: sessions,
                      tabs: tabs,
                      store: store,
                      noHosts: false,
                      onAddHost: () {},
                      onOpenAgent: (_, _) {},
                      phone: true,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await store.connectHost(ctx, _host);
      await _pump(tester);

      final row = find.ancestor(
        of: find.text('backend'),
        matching: find.byType(SidebarRow),
      );
      expect(row, findsOneWidget);
      expect(find.text('Closing…'), findsNothing);
      expect(
        find.descendant(of: row, matching: find.byType(SidebarSpinner)),
        findsNothing,
      );
      final closeBtn = find.byTooltip('Close backend');
      expect(closeBtn, findsOneWidget);

      final list = Completer<void>();
      final grants = Completer<void>();
      final stop = Completer<void>();
      final put = Completer<void>();
      gateList = list;
      gateGrants = grants;
      gateStop = stop;
      gatePut = put;

      await tester.tap(closeBtn);
      await tester.pump();

      // Phase 1: checking status (`list`).
      expect(isClosingAgent(_host.id, 'w', 'a'), isTrue);
      expect(find.text('Closing…'), findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.byType(SidebarSpinner)),
        findsOneWidget,
      );
      expect(find.byTooltip('Close backend'), findsNothing);
      // A second close while closing is ignored.
      expect(await store.closeAgent(ctx, store.workspace!.allTabs.single), isFalse);

      // Phase 2: reading DB grants.
      list.complete();
      await tester.pump();
      await tester.pump();
      expect(isClosingAgent(_host.id, 'w', 'a'), isTrue);
      expect(find.text('Closing…'), findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.byType(SidebarSpinner)),
        findsOneWidget,
      );

      // Phase 3: stopping the agent.
      grants.complete();
      await tester.pump();
      await tester.pump();
      expect(isClosingAgent(_host.id, 'w', 'a'), isTrue);
      expect(find.text('Closing…'), findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.byType(SidebarSpinner)),
        findsOneWidget,
      );

      // Phase 4: writing the workspace.
      stop.complete();
      await tester.pump();
      await tester.pump();
      expect(isClosingAgent(_host.id, 'w', 'a'), isTrue);
      expect(find.text('Closing…'), findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.byType(SidebarSpinner)),
        findsOneWidget,
      );

      // Finish.
      put.complete();
      await _pump(tester);
      expect(isClosingAgent(_host.id, 'w', 'a'), isFalse);
      expect(find.text('Closing…'), findsNothing);
      expect(row, findsNothing);

      // Let the Undo toast timer finish cleanly and dispose the poll timer.
      await tester.pumpWidget(const SizedBox());
      store.dispose();
      await tester.pump(const Duration(seconds: 7));
    },
  );

  testWidgets(
    'when a close fails because the host will not stop the agent, progress clears and row stays',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final host = _makeHost(unstoppable: true);

      final gateStop = Completer<void>();
      Future<String> slowRun(String command) async {
        if (command.contains(' stop ')) await gateStop.future;
        if (command.contains(' db grants ')) {
          return jsonEncode({'agents': {}});
        }
        return host.run(command);
      }

      final sessions = SessionManager();
      final tabs = TabsShellController();
      final store = HomeStore(
        connect: (context, profile) async => HomeLink(
          run: slowRun,
          changes: ChangeNotifier(),
          isConnected: () => true,
          close: () {},
        ),
      );
      addTearDown(sessions.dispose);
      store.show('default', const [_host]);

      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                ctx = context;
                return SizedBox(
                  width: 280,
                  height: 600,
                  child: ListenableBuilder(
                    listenable: store,
                    builder: (context, _) => HomeMode(
                      sessions: sessions,
                      tabs: tabs,
                      store: store,
                      noHosts: false,
                      onAddHost: () {},
                      onOpenAgent: (_, _) {},
                      phone: true,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await store.connectHost(ctx, _host);
      await _pump(tester);

      await tester.tap(find.byTooltip('Close backend'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Closing…'), findsOneWidget);

      gateStop.complete();
      await _pump(tester);

      expect(isClosingAgent(_host.id, 'w', 'a'), isFalse);
      expect(find.text('Closing…'), findsNothing);
      expect(find.text('backend'), findsOneWidget);
      expect(find.byTooltip('Close backend'), findsOneWidget);
      expect(find.textContaining('could not be stopped'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      store.dispose();
      await tester.pump(const Duration(seconds: 7));
    },
  );
}
