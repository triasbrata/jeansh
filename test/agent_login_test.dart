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
        macUnlockCommand,
        'security unlock-keychain ~/Library/Keychains/login.keychain-db',
      );
      // Sign in is claude's own login on any OS; the token is the fallback.
      expect(loginCommandFor(LoginHost.mac), 'claude');
      expect(loginCommandFor(LoginHost.other), 'claude');
      expect(tokenCommand, 'claude setup-token');
    });
  });

  group('claude missing from the host', () {
    test('the relay\'s reason, and the official installers', () {
      expect(
        startErrorIsClaudeMissing(
          'Claude Code is not installed on this host (the login shell finds no claude)',
        ),
        isTrue,
      );
      expect(startErrorIsClaudeMissing('X is not a folder'), isFalse);
      expect(
        claudeInstallFor(windows: false).command,
        'curl -fsSL https://claude.ai/install.sh | bash',
      );
      expect(claudeInstallFor(windows: true).command, contains('install.ps1'));
    });
  });

  group('naming the claude', () {
    test('the version is bare, the name has a path or says Claude Code', () {
      expect(cleanClaudeVersion('2.1.347 (Claude Code)'), '2.1.347');
      expect(cleanClaudeVersion('2.1.347'), '2.1.347');
      expect(cleanClaudeVersion('nonsense'), isNull);
      expect(cleanClaudeVersion(null), isNull);
      expect(
        describeClaude(null, '2.1.347 (Claude Code)'),
        'Claude Code 2.1.347',
      );
      expect(
        describeClaude('', '2.1.347 (Claude Code)'),
        'Claude Code 2.1.347',
      );
      expect(
        describeClaude('/opt/homebrew/bin/claude', '2.1.347 (Claude Code)'),
        '/opt/homebrew/bin/claude · 2.1.347',
      );
      expect(describeClaude('/x/claude', null), '/x/claude');
      expect(describeClaude(null, null), '');
    });
  });

  group('saving a token', () {
    test('only a plain run of characters is taken', () async {
      Future<CommandChannel> never(String c) => throw StateError('opened');
      expect(await saveClaudeToken(never, ''), isNotNull);
      expect(await saveClaudeToken(never, 'two words'), isNotNull);
      expect(await saveClaudeToken(never, 'a\nb'), isNotNull);
      expect(await saveClaudeToken(never, 'x' * 5000), isNotNull);
      expect(plausibleToken('sk-ant-oat01-AbC_123'), isTrue);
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
      Future<CommandChannel> Function(String command)? openChannel,
      Map<String, dynamic>? started,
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
                openChannel: openChannel,
              ),
            ),
          ),
        ),
      );
      if (started != null) {
        out.add(utf8.encode('${jsonEncode({'seq': 1, 'ev': started})}\n'));
      }
      if (failed) {
        out.add(
          utf8.encode('${jsonEncode({'seq': 1, 'ev': _failedAssistant()})}\n'),
        );
      }
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      return (chat, written, typed);
    }

    testWidgets('a Mac host: Sign in types claude, the token is the fallback '
        'beneath it, the keychain a lesser hint, and Retry restarts', (
      tester,
    ) async {
      final (chat, written, typed) = await pump(
        tester,
        const OsInfo(id: 'macos'),
      );
      expect(find.byKey(const ValueKey('login-card')), findsOneWidget);
      expect(find.text("Claude isn't signed in on mbpm1"), findsOneWidget);
      expect(find.textContaining('Not logged in'), findsNothing);
      // Sign in is the first action; the token is the fallback beneath it.
      await tester.tap(find.text('Sign in'));
      expect(typed, ['claude']);
      await tester.tap(find.text('Set up a token'));
      expect(typed.last, 'claude setup-token');
      await tester.tap(find.text('Unlock keychain'));
      expect(typed.last, macUnlockCommand);
      expect(written, isEmpty, reason: 'nothing sent to Claude');
      await tester.tap(find.text('Retry'));
      expect(written.single, {'type': 'jeansh_restart'});
      expect(chat.notSignedIn, isTrue, reason: 'until the relay restarts it');
    });

    testWidgets('the pasted token goes to the host on stdin, never in the '
        'command, and the field is emptied and was a password field', (
      tester,
    ) async {
      final commands = <String>[];
      final sent = <String>[];
      final out = StreamController<Uint8List>();
      addTearDown(out.close);
      final (_, _, _) = await pump(
        tester,
        const OsInfo(id: 'macos'),
        openChannel: (command) async {
          commands.add(command);
          return (
            output: out.stream,
            write: (Uint8List d) {
              sent.add(utf8.decode(d));
              out.add(utf8.encode('saved\n'));
            },
            close: () {},
          );
        },
      );
      final field = find.byWidgetPredicate(
        (w) => w is EditableText && w.obscureText,
      );
      expect(field, findsOneWidget, reason: 'a password field');
      await tester.enterText(field, '  sk-ant-oat01-SECRET  ');
      await tester.tap(find.text('Save token'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      expect(sent, ['CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-SECRET\n']);
      expect(commands.single, isNot(contains('SECRET')));
      expect(commands.single, contains('umask 077'));
      expect(commands.single, contains('chmod 600'));
      expect(commands.single, contains('head -c 44'));
      expect(tester.widget<EditableText>(field).controller.text, isEmpty);
      expect(find.text('Saved on the host. Retry now.'), findsOneWidget);
      expect(find.textContaining('SECRET'), findsNothing);
    });

    testWidgets('a token that does not save says so without it', (
      tester,
    ) async {
      await pump(
        tester,
        const OsInfo(id: 'macos'),
        openChannel: (command) async => throw StateError('no route SECRET'),
      );
      await tester.enterText(
        find.byWidgetPredicate((w) => w is EditableText && w.obscureText),
        'sk-ant-SECRET',
      );
      await tester.tap(find.text('Save token'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Could not reach the host to save it.'), findsOneWidget);
      expect(find.textContaining('SECRET'), findsNothing);
    });

    CommandChannel version(String text) => (
      output: Stream.value(Uint8List.fromList(utf8.encode(text))),
      write: (_) {},
      close: () {},
    );

    testWidgets('an agent started before the relay recorded a path: Claude '
        'Code 2.1.347, not the raw "(Claude Code)" in brackets', (
      tester,
    ) async {
      await pump(
        tester,
        const OsInfo(id: 'macos'),
        started: {
          'relay': 'started',
          'claude_version': '2.1.347 (Claude Code)',
        },
        openChannel: (c) async => version('2.1.347 (Claude Code)\n'),
      );
      expect(
        find.text('Claude Code 2.1.347 says it is not signed in.'),
        findsOneWidget,
      );
      expect(find.textContaining('(Claude Code)'), findsNothing);
      expect(
        find.byKey(const ValueKey('claude-version-differs')),
        findsNothing,
        reason: 'the same claude would be started again',
      );
    });

    testWidgets('with a path: path · version; and when a fresh start would '
        'run another claude, the card says so', (tester) async {
      await pump(
        tester,
        const OsInfo(id: 'macos'),
        started: {
          'relay': 'started',
          'claude_path': '/opt/homebrew/bin/claude',
          'claude_version': '2.1.347 (Claude Code)',
        },
        openChannel: (c) async => version('2.1.350 (Claude Code)\n'),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text(
          '/opt/homebrew/bin/claude · 2.1.347 says it is not signed in.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Started with 2.1.347; Retry restarts with the current claude (2.1.350).',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a Linux host: Sign in types claude, and no keychain', (
      tester,
    ) async {
      final (_, _, typed) = await pump(tester, const OsInfo(id: 'ubuntu'));
      expect(find.text('Unlock keychain'), findsNothing);
      expect(find.text('Set up a token'), findsNothing);
      expect(find.text('Save token'), findsNothing);
      await tester.tap(find.text('Sign in'));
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
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pump();
      expect(find.byKey(const ValueKey('login-card')), findsOneWidget);
      expect(written, isEmpty);
    });
  });
}
