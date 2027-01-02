import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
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

/// The host's `jeansh-agent login`, as the app's channel to it.
class _Login {
  final out = StreamController<Uint8List>.broadcast();
  StreamController<Uint8List>? _now;
  String command = '';
  final written = <String>[];
  bool closed = false;

  CommandChannel open(String c) {
    command = c;
    closed = false;
    final now = _now = StreamController<Uint8List>();
    return (
      output: now.stream,
      write: (Uint8List d) => written.add(utf8.decode(d)),
      close: () => closed = true,
    );
  }

  void say(String text) => _now!.add(Uint8List.fromList(utf8.encode(text)));

  Future<void> end() async => unawaited(_now!.close());
}

Future<void> _turns(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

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
      expect(
        startErrorIsAgyMissing(
          'Antigravity (agy) is not installed on this host (not found in login shell PATH, PATH, or ~/.local/bin/agy)',
        ),
        isTrue,
      );
      expect(
        startErrorIsAgyMissing('agy is not installed on this host'),
        isTrue,
      );
      expect(
        startErrorIsAgyMissing('Claude Code is not installed on this host'),
        isFalse,
      );
      expect(
        startErrorIsBackendMissing(
          'Antigravity (agy) is not installed on this host',
          backend: AgentBackend.agy,
        ),
        isTrue,
      );
      expect(
        missingBackendFromError(
          'Antigravity (agy) is not installed on this host',
        ),
        AgentBackend.agy,
      );
      expect(
        missingBackendFromError('Claude Code is not installed on this host'),
        AgentBackend.claude,
      );
      expect(missingBackendFromError('X is not a folder'), isNull);
      expect(agyLoginCommand, 'agy login');
      expect(
        AgentCommands.login(),
        r'"$HOME/.local/share/jeansh/jeansh-agent" login',
      );
      expect(
        AgentCommands.login(backend: AgentBackend.agy),
        r'"$HOME/.local/share/jeansh/jeansh-agent" login --backend '
        "'agy'",
      );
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
      expect(
        describeBackendCli(null, 'agy 1.6.7', backend: AgentBackend.agy),
        'Antigravity 1.6.7',
      );
      expect(
        describeBackendCli(
          '/Users/me/.local/bin/agy',
          'agy 1.6.7',
          backend: AgentBackend.agy,
        ),
        '/Users/me/.local/bin/agy · 1.6.7',
      );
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
      void Function(StreamController<Uint8List>)? onRelay,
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
      onRelay?.call(out);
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

    testWidgets('a Mac host: the token is the fallback beneath Sign in, the '
        'keychain a lesser hint, and Retry restarts', (tester) async {
      final (chat, written, typed) = await pump(
        tester,
        const OsInfo(id: 'macos'),
      );
      expect(find.byKey(const ValueKey('login-card')), findsOneWidget);
      expect(find.text("Claude isn't signed in on mbpm1"), findsOneWidget);
      expect(find.textContaining('Not logged in'), findsNothing);
      // Sign in is the first action; the token is the fallback beneath it.
      expect(find.text('Sign in'), findsOneWidget);
      await tester.tap(find.text('Set up a token'));
      expect(typed, ['claude setup-token']);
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

    testWidgets('a Linux host: no keychain and no token', (tester) async {
      await pump(tester, const OsInfo(id: 'ubuntu'));
      expect(find.text('Sign in'), findsOneWidget);
      expect(find.text('Unlock keychain'), findsNothing);
      expect(find.text('Set up a token'), findsNothing);
      expect(find.text('Save token'), findsNothing);
    });

    // What `login` on the host says, as a test feeds it.
    const address = 'https://claude.example/oauth/authorize?code=true&state=s';
    const asks =
        'Opening browser to sign in…\n'
        "If the browser didn't open, visit: $address\n"
        'Paste code here if prompted > ';

    /// The card with its sign-in pressed: the agent's chat, what was written to
    /// it, and the host's login program.
    Future<(AgentChat, List<Map>, _Login, void Function(Map))> signIn(
      WidgetTester tester, {
      OsInfo os = const OsInfo(id: 'ubuntu'),
    }) async {
      final login = _Login();
      addTearDown(login.out.close);
      late StreamController<Uint8List> relay;
      var seq = 1;
      final (chat, written, typed) = await pump(
        tester,
        os,
        failed: false,
        openChannel: (command) async => login.open(command),
        onRelay: (r) => relay = r,
      );
      void feed(Map ev) =>
          relay.add(utf8.encode('${jsonEncode({'seq': ++seq, 'ev': ev})}\n'));
      feed({
        'relay': 'user',
        'by': 'mac',
        'message': {
          'type': 'user',
          'message': {'role': 'user', 'content': 'fix the bug'},
        },
      });
      feed(_failedAssistant());
      await _turns(tester);
      await tester.tap(find.text('Sign in'));
      await tester.pump();
      expect(typed, isEmpty, reason: 'nothing typed into a terminal');
      return (chat, written, login, feed);
    }

    testWidgets('Sign in runs login on the host and shows its address, to '
        'open or copy', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      final (_, _, login, _) = await signIn(tester);
      expect(login.command, r'"$HOME/.local/share/jeansh/jeansh-agent" login');
      expect(find.text('Starting claude auth login…'), findsOneWidget);
      // A terminal's colours and line ends, and the address in two pieces.
      login.say('\x1B[1m${asks.substring(0, 80)}');
      await _turns(tester);
      expect(find.byKey(const ValueKey('sign-in-url')), findsNothing);
      login.say('${asks.substring(80)}\x1B[0m'.replaceAll('\n', '\r\n'));
      await _turns(tester);
      expect(find.text(address), findsOneWidget);
      expect(
        find.textContaining('Paste code here if prompted >'),
        findsOneWidget,
      );
      expect(find.text('Open link'), findsOneWidget);
      await tester.tap(find.text('Copy link'));
      expect(copied, [address]);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('the code goes to claude on stdin, hidden, and is never shown '
        'even when the terminal echoes it', (tester) async {
      final (_, _, login, _) = await signIn(tester);
      login.say(asks);
      await _turns(tester);
      final field = find.byWidgetPredicate(
        (w) => w is EditableText && w.obscureText,
      );
      await tester.enterText(field, '  SECRET-CODE#123  ');
      await tester.tap(find.text('Send code'));
      await tester.pump();
      expect(login.written, ['SECRET-CODE#123\n']);
      expect(tester.widget<EditableText>(field).controller.text, isEmpty);
      // The echo arrives in two pieces.
      login.say('SECRET-CO');
      await _turns(tester);
      expect(find.textContaining('SECRET'), findsNothing);
      login.say('DE#123\r\nchecking SECRET-CODE#123\r\n');
      await _turns(tester);
      expect(find.textContaining('SECRET'), findsNothing);
      expect(find.textContaining('checking •••'), findsOneWidget);
    });

    testWidgets('a sign-in that goes through sends the failed message again, '
        'and the card goes once the agent has started again', (tester) async {
      final (chat, written, login, feed) = await signIn(tester);
      login.say(asks);
      await _turns(tester);
      expect(written, isEmpty);
      login.say(
        '\nLogin successful.\n{"jeansh_login":{"ok":true,"token_removed":true}}\n',
      );
      await _turns(tester);
      expect(written, hasLength(1));
      expect(written.single['type'], 'user');
      expect(written.single['message'], {
        'role': 'user',
        'content': 'fix the bug',
      });
      expect(login.closed, isTrue);
      expect(
        find.textContaining('The token saved there was removed'),
        findsOneWidget,
      );
      feed({'relay': 'started', 'resumed': true});
      await _turns(tester);
      expect(find.byKey(const ValueKey('login-card')), findsNothing);
      // Signed out again later: the card says the sign-in had gone through.
      feed(_failedAssistant());
      await _turns(tester);
      expect(
        find.textContaining('this agent still says it is signed out'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a sign-in that fails shows why and what claude said, and can '
        'be tried again', (tester) async {
      final (_, written, login, _) = await signIn(tester);
      login.say(
        '$asks\nLogin failed: Invalid code\n'
        '{"jeansh_login":{"ok":false,"reason":"claude auth login failed."}}\n',
      );
      await _turns(tester);
      expect(find.text('claude auth login failed.'), findsOneWidget);
      expect(find.textContaining('Login failed: Invalid code'), findsOneWidget);
      expect(written, isEmpty, reason: 'nothing is sent again');
      await tester.tap(find.text('Sign in'));
      await tester.pump();
      expect(find.text('Starting claude auth login…'), findsOneWidget);
      expect(find.text('claude auth login failed.'), findsNothing);
      // The host's channel ends without an answer.
      await login.end();
      await _turns(tester);
      expect(find.text('The sign-in ended without an answer.'), findsOneWidget);
    });

    testWidgets('a Mac still signed out after the login is told about the '
        'Keychain and offered a token', (tester) async {
      final (_, _, login, _) = await signIn(
        tester,
        os: const OsInfo(id: 'macos'),
      );
      expect(find.text('Set up a token'), findsNothing, reason: 'signing in');
      login.say(
        '{"jeansh_login":{"ok":false,"still_signed_out":true,'
        '"reason":"Claude still says it is signed out."}}\n',
      );
      await _turns(tester);
      expect(
        find.textContaining(
          'Claude still says it is signed out. Over SSH a Mac may not be able '
          'to reach its Keychain',
        ),
        findsOneWidget,
      );
      expect(find.text('Set up a token'), findsOneWidget);
    });

    testWidgets('Cancel closes the channel, and what it says after is not '
        'heard', (tester) async {
      final (_, written, login, _) = await signIn(tester);
      login.say(asks);
      await _turns(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(login.closed, isTrue);
      expect(find.text(address), findsNothing);
      expect(find.text('Sign in'), findsOneWidget);
      login.say('{"jeansh_login":{"ok":true}}\n');
      await _turns(tester);
      expect(written, isEmpty);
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

    testWidgets('agy 401 sign-in card on Mac hides claude setup-token, passes '
        '--backend agy, and offers agy login terminal fallback', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1200, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final out = StreamController<Uint8List>();
      final written = <Map>[];
      final typed = <String>[];
      final login = _Login();
      addTearDown(login.out.close);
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
        tab: 'p-agy',
        device: 'mac',
        backend: AgentBackend.agy,
        reconnectDelay: const Duration(days: 1),
      );
      await chat.connect();
      out.add(utf8.encode('{"seq":0,"ev":{"relay":"live"}}\n'));
      out.add(
        utf8.encode(
          '${jsonEncode({
            'seq': 1,
            'ev': {
              'relay': 'backend_info',
              'backend': 'agy',
              'modes': ['default', 'plan'],
            },
          })}\n',
        ),
      );
      addTearDown(() {
        chat.dispose();
        out.close();
      });
      final session = SessionManager().create(
        const HostProfile(
          id: 'box-agy',
          label: 'mbpm1',
          host: 'box.example',
          username: 'me',
          os: OsInfo(id: 'macos'),
        ),
      );
      const tab = AgentTab(id: 'p-agy', name: 'agy', backend: AgentBackend.agy);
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
                openChannel: (command) async => login.open(command),
              ),
            ),
          ),
        ),
      );
      out.add(
        utf8.encode(
          '${jsonEncode({
            'seq': 2,
            'ev': {'type': 'result', 'subtype': 'error', 'is_error': true, 'api_error_status': 401, 'result': "Not logged in to Antigravity: run 'agy login' on this host"},
          })}\n',
        ),
      );
      await _turns(tester);
      expect(find.byKey(const ValueKey('login-card')), findsOneWidget);
      expect(find.text("Antigravity isn't signed in on mbpm1"), findsOneWidget);
      expect(find.text("Claude isn't signed in on mbpm1"), findsNothing);
      expect(find.text('Set up a token'), findsNothing);
      expect(find.text('Save token'), findsNothing);
      expect(find.text('Unlock keychain'), findsNothing);
      expect(find.text('Run agy login in terminal'), findsOneWidget);

      await tester.tap(find.text('Run agy login in terminal'));
      expect(typed, ['agy login']);

      await tester.tap(find.text('Sign in'));
      await tester.pump();
      expect(login.command, AgentCommands.login(backend: AgentBackend.agy));
      expect(find.text('Starting agy login…'), findsOneWidget);
      login.say(
        'Open this URL:\nhttps://agy.example/oauth/login?mode=no-browser\n'
        'Paste authorization code here:\n',
      );
      await _turns(tester);
      expect(
        find.text('https://agy.example/oauth/login?mode=no-browser'),
        findsOneWidget,
      );
      expect(find.text('Paste it here; it goes to agy only'), findsOneWidget);
      login.say('{"jeansh_login":{"backend":"agy","ok":true}}\n');
      await _turns(tester);
      expect(login.closed, isTrue);
      expect(find.text('Signed in to Antigravity on mbpm1.'), findsOneWidget);
      expect(written, isEmpty);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('agy missing-binary card shows Antigravity message and hides '
        'Claude installer', (tester) async {
      tester.view
        ..physicalSize = const Size(1200, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final session = SessionManager().create(
        const HostProfile(
          id: 'box-agy-missing',
          label: 'devbox',
          host: 'dev.example',
          username: 'me',
          os: OsInfo(id: 'ubuntu'),
        ),
      );
      const tab = AgentTab(id: 'p-agy', name: 'agy', backend: AgentBackend.agy);
      const project = AgentProject(id: 'p', name: 'svc', path: '/srv/svc');
      var retried = 0;
      var terminals = 0;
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
                chat: null,
                startError:
                    'Antigravity (agy) is not installed on this host (not found '
                    'in login shell PATH, PATH, or ~/.local/bin/agy)',
                onRetry: () => retried++,
                onTypeInTerminal: (_) {},
                onOpenTerminal: () => terminals++,
              ),
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('install-card')), findsOneWidget);
      expect(
        find.text("Antigravity (agy) wasn't found on devbox"),
        findsOneWidget,
      );
      expect(find.text('Install Claude Code'), findsNothing);
      await tester.tap(find.text('Retry'));
      await tester.tap(find.text('Open terminal'));
      expect((retried, terminals), (1, 1));
    });
  });
}
