import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_login.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/models/os_info.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/tui.dart';

Map<String, dynamic> _failedAssistant() => {
  'type': 'assistant',
  'error': 'authentication_failed',
  'message': {
    'role': 'assistant',
    'content': [
      {'type': 'text', 'text': 'Not logged in · Please run /login'},
    ],
  },
};

Map<String, dynamic> _failedResult() => {
  'type': 'result',
  'subtype': 'success',
  'is_error': true,
  'result': 'Not logged in · Please run /login',
};

void main() {
  group('reading the error from the stream', () {
    test('an assistant message flagged authentication_failed, and an error '
        'result that says Not logged in or is a 401', () {
      expect(eventIsNotLoggedIn(_failedAssistant()), isTrue);
      expect(eventIsNotLoggedIn(_failedResult()), isTrue);
      expect(
        eventIsNotLoggedIn({
          'type': 'result',
          'is_error': true,
          'api_error_status': 401,
          'result': 'x',
        }),
        isTrue,
      );
    });

    test('never free text: a model writing the words, a success, another '
        'error', () {
      expect(
        eventIsNotLoggedIn({
          'type': 'assistant',
          'message': {
            'content': [
              {'type': 'text', 'text': 'Not logged in · Please run /login'},
            ],
          },
        }),
        isFalse,
      );
      expect(
        eventIsNotLoggedIn({
          'type': 'result',
          'is_error': false,
          'result': 'Not logged in',
        }),
        isFalse,
      );
      expect(
        eventIsNotLoggedIn({
          'type': 'result',
          'is_error': true,
          'result': 'Rate limited',
        }),
        isFalse,
      );
      expect(eventIsNotLoggedIn({'type': 'user'}), isFalse);
    });
  });

  group('what to do by the host\'s OS', () {
    test('a Mac unlocks the login keychain, anywhere else signs in', () {
      expect(loginHostOf(const OsInfo(id: 'macos')), LoginHost.mac);
      expect(loginHostOf(const OsInfo(kernel: 'Darwin')), LoginHost.mac);
      expect(loginHostOf(const OsInfo(id: 'ubuntu')), LoginHost.other);
      expect(loginHostOf(null), LoginHost.other);
      expect(
        loginCommandFor(LoginHost.mac),
        'security unlock-keychain ~/Library/Keychains/login.keychain-db',
      );
      expect(loginCommandFor(LoginHost.other), 'claude');
    });
  });

  group('the agent chat', () {
    Future<(AgentChat, StreamController<Uint8List>, List<Map>)> open() async {
      final out = StreamController<Uint8List>();
      final written = <Map>[];
      final chat = AgentChat(
        open: (_) async => (
          output: out.stream,
          write: (Uint8List d) {
            for (final l in utf8.decode(d).split('\n')) {
              if (l.trim().isNotEmpty) written.add(jsonDecode(l) as Map);
            }
          },
          close: () {},
        ),
        ws: 'w',
        tab: 't',
        device: 'mac',
        reconnectDelay: const Duration(days: 1),
      );
      await chat.connect();
      out.add(utf8.encode('{"seq":0,"ev":{"relay":"live"}}\n'));
      addTearDown(() {
        chat.dispose();
        out.close();
      });
      // A helper to feed events as the relay does.
      return (chat, out, written);
    }

    void feed(StreamController<Uint8List> out, int seq, Map ev) =>
        out.add(utf8.encode('${jsonEncode({'seq': seq, 'ev': ev})}\n'));

    test('the error sets notSignedIn and adds no raw line; a restart or an '
        'answer clears it', () async {
      final (chat, out, written) = await open();
      feed(out, 1, _failedAssistant());
      feed(out, 2, _failedResult());
      await Future<void>.delayed(Duration.zero);
      expect(chat.notSignedIn, isTrue);
      expect(chat.entries, isEmpty, reason: 'no "Not logged in" line');
      // Retry is the relay's plain restart.
      expect(chat.restart(), isTrue);
      expect(written.single, {'type': 'jeansh_restart'});
      feed(out, 3, {'relay': 'started', 'resumed': true});
      await Future<void>.delayed(Duration.zero);
      expect(chat.notSignedIn, isFalse);
      // And an answer that is not the error clears it too.
      feed(out, 4, _failedAssistant());
      feed(out, 5, {
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': 'hello'},
          ],
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(chat.notSignedIn, isFalse);
      expect(chat.entries, hasLength(1));
    });
  });

  group('the card in the tab', () {
    Future<(AgentChat, List<Map>, List<String>)> pump(
      WidgetTester tester,
      OsInfo os, {
      bool failed = true,
    }) async {
      tester.view
        ..physicalSize = const Size(1200, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final out = StreamController<Uint8List>();
      final written = <Map>[];
      final chat = AgentChat(
        open: (_) async => (
          output: out.stream,
          write: (Uint8List d) {
            for (final l in utf8.decode(d).split('\n')) {
              if (l.trim().isNotEmpty) written.add(jsonDecode(l) as Map);
            }
          },
          close: () {},
        ),
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
        reconnectDelay: const Duration(days: 1),
      );
      await chat.connect();
      out.add(utf8.encode('{"seq":0,"ev":{"relay":"live"}}\n'));
      addTearDown(() {
        chat.dispose();
        out.close();
      });
      final typed = <String>[];
      final session = SessionManager().create(
        HostProfile(
          id: 'box',
          label: 'mbpm1',
          host: 'box.example',
          username: 'me',
          os: os,
        ),
      );
      const tab = AgentTab(id: 'p-main', name: 'main');
      const project = AgentProject(id: 'p', name: 'svc', path: '/srv/svc');
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: AgentTabView(
              tabContext: AgentTabContext(
                session: session,
                workspace: const Workspace(
                  id: 'w',
                  name: 'w',
                  projects: [project],
                ),
                project: project,
                tab: tab,
                chat: chat,
                onTypeInTerminal: typed.add,
              ),
            ),
          ),
        ),
      );
      if (failed) {
        out.add(
          utf8.encode('${jsonEncode({'seq': 1, 'ev': _failedAssistant()})}\n'),
        );
      }
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      return (chat, written, typed);
    }

    testWidgets('a Mac host: the card names the host, Unlock keychain types '
        'the command into the terminal, Retry restarts', (tester) async {
      final (chat, written, typed) = await pump(
        tester,
        const OsInfo(id: 'macos'),
      );
      expect(find.byKey(const ValueKey('login-card')), findsOneWidget);
      expect(find.text("Claude isn't signed in on mbpm1"), findsOneWidget);
      expect(find.textContaining('Not logged in'), findsNothing);
      expect(find.textContaining('claude setup-token'), findsOneWidget);
      expect(find.text('SIGN IN'), findsNothing);
      await tester.tap(find.text('UNLOCK KEYCHAIN'));
      expect(typed, [
        'security unlock-keychain ~/Library/Keychains/login.keychain-db',
      ]);
      expect(written, isEmpty, reason: 'nothing sent to Claude');
      await tester.tap(find.text('RETRY'));
      expect(written.single, {'type': 'jeansh_restart'});
      expect(chat.notSignedIn, isTrue, reason: 'until the relay restarts it');
    });

    testWidgets('a Linux host: Sign in types claude, and no keychain', (
      tester,
    ) async {
      final (_, _, typed) = await pump(tester, const OsInfo(id: 'ubuntu'));
      expect(find.text('UNLOCK KEYCHAIN'), findsNothing);
      expect(find.textContaining('setup-token'), findsNothing);
      await tester.tap(find.text('SIGN IN'));
      expect(typed, ['claude']);
    });

    testWidgets('typing /login shows the card and sends nothing to Claude', (
      tester,
    ) async {
      final (_, written, _) = await pump(
        tester,
        const OsInfo(id: 'ubuntu'),
        failed: false,
      );
      expect(find.byKey(const ValueKey('login-card')), findsNothing);
      await tester.enterText(find.byType(TextField).last, '/login');
      await tester.tap(find.text('SEND'));
      await tester.pump();
      expect(find.byKey(const ValueKey('login-card')), findsOneWidget);
      expect(written, isEmpty);
    });
  });
}
