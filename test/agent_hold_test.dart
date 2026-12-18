import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_agent_host.dart';

const _bg = '6c3fe7f4-b127-4333-a028-100daf37672a';
const _host = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
  agentMode: true,
);

String _user(String t) => jsonEncode({
  'type': 'user',
  'uuid': 'u-$t',
  'message': {'role': 'user', 'content': t},
});

String _said(String t) => jsonEncode({
  'type': 'assistant',
  'uuid': 'a-$t',
  'message': {
    'role': 'assistant',
    'model': 'claude-opus-4-5',
    'content': [
      {'type': 'text', 'text': t},
    ],
  },
});

class _Attach {
  final out = StreamController<Uint8List>();
  CommandChannel get channel =>
      (output: out.stream, write: (_) {}, close: () {});
  int seq = 0;
  void ev(Map<String, dynamic> ev) =>
      out.add(utf8.encode('${jsonEncode({'seq': ++seq, 'ev': ev})}\n'));
  void banner(String kind) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind},
      })}\n',
    ),
  );
}

class _Harness {
  final host = FakeAgentHost();
  late final AgentWorkspaces ws;
  late final LiveSession session;
  final attached = <String>[];
  final attaches = <_Attach>[_Attach()];
  _Attach get attach => attaches.last;

  /// Makes the host's `start` fail the way a dropped connection does.
  Object? startThrows;

  _Harness() {
    host.files['dev'] = {
      'v': 2,
      'id': 'dev',
      'name': 'Dev',
      'projects': [
        {
          'id': 'dev',
          'name': 'dev',
          'path': '/srv/dev',
          'tabs': [
            {'id': 'dev-ootd', 'name': 'ootd work', 'session': _bg},
          ],
        },
      ],
      'updated': 'u0',
      'by': 'x',
    };
    host.sessions[_bg] = {
      'found': true,
      'live': true,
      'busy': false,
      'id': '6c3fe7f4',
    };
    host.transcripts[_bg] = [
      _user('fix the login'),
      _said('it was the cookie'),
    ];
    ws = AgentWorkspaces(
      AgentCli((command) {
        if (startThrows != null && command.contains(' start ')) {
          throw startThrows!;
        }
        return host.run(command);
      }),
    );
    session = SessionManager().create(_host);
  }

  List<String> get commands => host.commands;

  VoidCallback? onOpenTerminal;

  Widget app() => MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: AgentWorkspaceView(
      session: session,
      onClose: () {},
      onOpenTerminal: onOpenTerminal,
      workspaces: ws,
      pollEvery: const Duration(days: 1),
      holdEvery: const Duration(milliseconds: 200),
      chatFor: (wsId, tab, sid) {
        attached.add('$wsId/${tab.id}/$sid');
        if (attached.length > attaches.length) attaches.add(_Attach());
        return AgentChat(
          open: (_) async => attach.channel,
          ws: wsId,
          tab: tab.id,
          device: 'test',
          sessionId: sid,
          history: ws.cli.transcript,
        );
      },
    ),
  );
}

Future<void> _pump(WidgetTester tester, _Harness h) async {
  tester.view
    ..physicalSize = const Size(1280, 900)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(h.app());
  await tester.pumpAndSettle();
}

Future<void> _end(WidgetTester tester) => tester.pumpWidget(const SizedBox());

Finder _key(String k) => find.byKey(ValueKey(k));

/// Text in any case: the buttons draw their labels in capitals.
Finder _label(String text) => find.byWidgetPredicate(
  (w) =>
      w is Text &&
      (w.data ?? w.textSpan?.toPlainText())?.toLowerCase() ==
          text.toLowerCase(),
);

void main() {
  testWidgets('a session that runs in the background shows its history read '
      'only with the banner, and no agent is started', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    expect(_key('hold-banner'), findsOneWidget);
    expect(_label('Running in the background elsewhere.'), findsOneWidget);
    expect(find.text('it was the cookie'), findsOneWidget);
    expect(find.text('fix the login'), findsOneWidget);
    expect(_label('Wait — it opens here when it finishes'), findsOneWidget);
    expect(_label('Fork a copy here'), findsOneWidget);
    expect(_label('Stop it there and continue here…'), findsOneWidget);
    // Nothing to type into.
    expect(find.text('Send'), findsNothing);
    expect(h.attached, isEmpty);
    expect(h.commands.where((c) => c.contains(' start ')), isEmpty);
    await _end(tester);
  });

  testWidgets('a session that is done is resumed as an agent, with its '
      'history, and no banner', (tester) async {
    final h = _Harness();
    h.host.sessions[_bg]!['live'] = false;
    await _pump(tester, h);
    expect(_key('hold-banner'), findsNothing);
    expect(h.attached, ['dev/dev-ootd/$_bg']);
    final start = h.commands.firstWhere((c) => c.contains(' start '));
    expect(start, contains("--resume '$_bg'"));
    expect(start, isNot(contains('--fork-session')));
    await _end(tester);
  });

  testWidgets('when the other session finishes the tab opens here by itself, '
      'resumed, whether or not Wait was pressed', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    await tester.tap(_key('hold-wait'));
    await tester.pump();
    expect(_label('Waiting…'), findsOneWidget);
    expect(h.attached, isEmpty);
    h.host.sessions[_bg]!['live'] = false;
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(_key('hold-banner'), findsNothing);
    expect(h.attached, ['dev/dev-ootd/$_bg']);
    expect(
      h.commands.where((c) => c.contains(' start ') && c.contains(_bg)),
      hasLength(1),
    );
    await _end(tester);
  });

  testWidgets('Fork a copy starts the session with --fork-session and opens '
      'it here', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    await tester.tap(_key('hold-fork'));
    await tester.pumpAndSettle();
    final start = h.commands.firstWhere((c) => c.contains(' start '));
    expect(start, contains("--resume '$_bg'"));
    expect(start, endsWith(' -- --fork-session'));
    expect(_key('hold-banner'), findsNothing);
    expect(h.attached, hasLength(1));
    await _end(tester);
  });

  testWidgets('Stop it there asks first, naming the session, and does nothing '
      'on Leave it running', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    await tester.tap(_key('hold-stop'));
    await tester.pumpAndSettle();
    expect(find.text('Stop "ootd work" and continue it here?'), findsOneWidget);
    expect(find.textContaining('6c3fe7f4'), findsWidgets);
    await tester.tap(_label('Leave it running'));
    await tester.pumpAndSettle();
    expect(h.commands.where((c) => c.contains('import adopt')), isEmpty);
    expect(_key('hold-banner'), findsOneWidget);
    expect(h.host.sessions[_bg]!['live'], isTrue);
    await _end(tester);
  });

  testWidgets('confirming stops it through import adopt --stop and continues '
      'here; a working one also gets --force', (tester) async {
    final h = _Harness();
    h.host.sessions[_bg]!['busy'] = true;
    await _pump(tester, h);
    expect(
      _label('Running in the background elsewhere, working now.'),
      findsOneWidget,
    );
    await tester.tap(_key('hold-stop'));
    await tester.pumpAndSettle();
    expect(find.textContaining('working right now'), findsOneWidget);
    await tester.tap(_label('Stop it anyway'));
    await tester.pumpAndSettle();
    final adopt = h.commands.firstWhere((c) => c.contains('import adopt'));
    expect(adopt, contains('--stop'));
    expect(adopt, contains('--force'));
    expect(adopt, contains("--session '$_bg'"));
    expect(_key('hold-banner'), findsNothing);
    expect(h.attached, hasLength(1));
    await _end(tester);
  });

  testWidgets('a relay that says claude refused the resume turns the tab into '
      'a held one, not a bare "exited"', (tester) async {
    final h = _Harness();
    // The host has not heard of it as alive when the tab opens.
    h.host.sessions[_bg]!['live'] = false;
    await _pump(tester, h);
    expect(h.attached, hasLength(1));
    // Then it turns out claude refuses: the session runs in the background.
    h.host.sessions[_bg]!['live'] = true;
    h.attach.banner('attached');
    h.attach.ev({
      'relay': 'exited',
      'code': 1,
      'reason': 'running_in_background',
      'stderr': 'Error: That session is running in the background (6c3fe7f4).',
    });
    h.attach.banner('live');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(_key('hold-banner'), findsOneWidget);
    expect(find.text('The agent has exited.'), findsNothing);
    expect(find.text('it was the cookie'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('a start that fails for a reason of the app\'s own says what it '
      'was, not "could not start" alone', (tester) async {
    final h = _Harness();
    h.host.sessions[_bg]!['live'] = false;
    h.startThrows = StateError('the channel closed');
    await _pump(tester, h);
    expect(
      find.textContaining(
        'Could not start the agent on the host: '
        'Bad state: the channel closed',
      ),
      findsWidgets,
    );
    await _end(tester);
  });

  testWidgets('"Not logged in" first moves the relay into the tmux server and '
      'only a second one shows the sign-in card', (tester) async {
    final h = _Harness();
    h.host.sessions[_bg]!['live'] = false;
    await _pump(tester, h);
    expect(h.attached, hasLength(1));
    Map<String, dynamic> notIn() => {
      'type': 'result',
      'is_error': true,
      'result': 'Not logged in · Please run /login',
    };
    h.attach.banner('attached');
    h.attach.ev(notIn());
    h.attach.banner('live');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    final stopAt = h.commands.indexWhere((c) => c.contains(' stop '));
    final viaAt = h.commands.indexWhere((c) => c.contains("--via 'tmux'"));
    expect(stopAt, isNonNegative, reason: 'the old relay is stopped first');
    expect(viaAt, greaterThan(stopAt), reason: 'then started from tmux');
    expect(_key('login-card'), findsNothing, reason: 'no card yet');
    expect(h.attached, hasLength(2), reason: 'the tab is attached again');
    // Signed out in tmux too: the card, and no second try.
    final before = h.commands.where((c) => c.contains('--via')).length;
    // The new relay's log replays the old "Not logged in" and goes live: the
    // card was waiting for that, and the replay alone does not bring it.
    h.attach.banner('attached');
    h.attach.ev(notIn());
    await tester.pump(const Duration(milliseconds: 100));
    expect(_key('login-card'), findsNothing, reason: 'not while it replays');
    h.attach.banner('live');
    await tester.pump(const Duration(milliseconds: 100));
    h.attach.ev(notIn());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(_key('login-card'), findsOneWidget);
    expect(h.commands.where((c) => c.contains('--via')).length, before);
    await _end(tester);
  });

  testWidgets('the top bar has an SSH terminal button when the window can open '
      'one, and it does', (tester) async {
    final h = _Harness();
    var opened = 0;
    h.onOpenTerminal = () => opened++;
    await _pump(tester, h);
    await tester.tap(_key('agent-ssh-terminal'));
    await tester.pump();
    expect(opened, 1);
    await _end(tester);
  });

  testWidgets('with no way to open one there is no SSH terminal button', (
    tester,
  ) async {
    final h = _Harness();
    await _pump(tester, h);
    expect(_key('agent-ssh-terminal'), findsNothing);
    await _end(tester);
  });
}
