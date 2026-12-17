import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/session/terminal_session.dart';

class _Attach {
  final out = StreamController<Uint8List>();
  CommandChannel get channel =>
      (output: out.stream, write: (_) {}, close: () {});
  int _seq = 0;
  void ev(Map<String, dynamic> ev) =>
      out.add(utf8.encode('${jsonEncode({'seq': ++_seq, 'ev': ev})}\n'));
  void banner(String kind, [Map<String, dynamic> more = const {}]) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind, ...more},
      })}\n',
    ),
  );
  Future<void> flush() => Future<void>.delayed(Duration.zero);
}

String _user(String t) => jsonEncode({
  'type': 'user',
  'uuid': 'u-$t',
  'message': {'role': 'user', 'content': t},
});

String _said(String t, {String model = 'claude-opus-4-5'}) => jsonEncode({
  'type': 'assistant',
  'uuid': 'a-$t',
  'message': {
    'role': 'assistant',
    'model': model,
    'content': [
      {'type': 'text', 'text': t},
    ],
  },
});

List<String> _texts(AgentChat c) => [
  for (final e in c.entries)
    if (e is ChatSaid) e.text,
];

void main() {
  group('a session made elsewhere and resumed here (an import)', () {
    test('its conversation is read from the Claude transcript before what the '
        'relay logged, which begins with the resume', () async {
      final asked = <String>[];
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'd',
        sessionId: 'sess-1',
        history: (id) async {
          asked.add(id);
          return [_user('fix the login'), _said('done, see auth.go')];
        },
      );
      await chat.connect();
      attach.banner('attached');
      attach.ev({'relay': 'started', 'resumed': true, 'claude_version': '2'});
      attach.banner('live', {'upto': 1});
      attach.ev(_textEvent('hello from here'));
      await attach.flush();
      await attach.flush();
      expect(asked, ['sess-1']);
      expect(_texts(chat), [
        'fix the login',
        'done, see auth.go',
        'hello from here',
      ]);
      expect(
        chat.entries.whereType<ChatNotice>().map((n) => n.text),
        contains('Earlier output is read from the Claude transcript.'),
      );
      chat.dispose();
    });

    test(
      'the model it last answered with shows at once, not "Session"',
      () async {
        final attach = _Attach();
        final chat = AgentChat(
          open: (_) async => attach.channel,
          ws: 'w',
          tab: 't',
          device: 'd',
          sessionId: 'sess-1',
          history: (_) async => [_said('hi', model: 'claude-sonnet-5-5')],
        );
        await chat.connect();
        attach.banner('attached');
        attach.ev({'relay': 'started', 'resumed': true});
        attach.banner('live');
        await attach.flush();
        await attach.flush();
        expect(chat.modelId, 'claude-sonnet-5-5');
        chat.dispose();
      },
    );

    test('an agent that began here has its own log: no transcript is read, '
        'and neither is one that woke later', () async {
      var reads = 0;
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'd',
        sessionId: 'sess-1',
        history: (_) async {
          reads++;
          return [_user('x')];
        },
      );
      await chat.connect();
      attach.banner('attached');
      attach.ev({'relay': 'started', 'resumed': false});
      attach.ev(_textEvent('first'));
      attach.ev({'relay': 'sleeping'});
      attach.ev({'relay': 'started', 'resumed': true});
      attach.banner('live');
      await attach.flush();
      await attach.flush();
      expect(reads, 0);
      expect(_texts(chat), ['first']);
      chat.dispose();
    });
  });

  group('why an agent went', () {
    Future<AgentChat> exited(Map<String, dynamic> ev) async {
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'd',
      );
      await chat.connect();
      attach.banner('attached');
      attach.ev({'relay': 'exited', ...ev});
      attach.banner('live');
      await attach.flush();
      return chat;
    }

    test('claude refusing a session that runs in the background says so, and '
        'asks for the tab to be held', () async {
      final chat = await exited({
        'code': 1,
        'reason': 'running_in_background',
        'stderr': 'Error: That session is running in the background (6c3fe7f4)',
      });
      final text = (chat.entries.last as ChatNotice).text;
      expect(text, contains('running in the background elsewhere'));
      expect(chat.bgRefused, isTrue);
      chat.dispose();
    });

    test('claude\'s own last words are in the notice', () async {
      final chat = await exited({'code': 1, 'stderr': 'Error: no credits'});
      final n = chat.entries.last as ChatNotice;
      expect(n.text, 'The agent has exited (code 1): Error: no credits');
      expect(n.failed, isTrue);
      expect(chat.bgRefused, isFalse);
      chat.dispose();
    });

    test('never a bare "exited": a code with nothing said says that', () async {
      final chat = await exited({'code': 2});
      expect(
        (chat.entries.last as ChatNotice).text,
        'The agent has exited with code 2 and said nothing.',
      );
      chat.dispose();
    });

    test('a clean exit is a plain notice, not a failure', () async {
      final chat = await exited({'code': 0});
      final n = chat.entries.last as ChatNotice;
      expect(n.text, 'The agent has exited.');
      expect(n.failed, isFalse);
      chat.dispose();
    });
  });

  group('a session that runs in the background elsewhere', () {
    test('is read only: no attach is opened, the transcript is shown and '
        'follows the session as it grows', () async {
      var opens = 0;
      var lines = [_user('start'), _said('working on it')];
      final chat = AgentChat(
        open: (_) async {
          opens++;
          return _Attach().channel;
        },
        ws: 'w',
        tab: 't',
        device: 'd',
        sessionId: 'sess-1',
        history: (_) async => lines,
        hold: const BackgroundHold(session: 'sess-1', id: '6c3fe7f4'),
        holdPoll: const Duration(milliseconds: 20),
      );
      await chat.connect();
      expect(opens, 0);
      expect(chat.link, AgentLink.closed);
      expect(_texts(chat), ['start', 'working on it']);
      expect(chat.modelId, 'claude-opus-4-5');
      expect(chat.send('hello'), isFalse, reason: 'nothing to type into');
      lines = [...lines, _said('and now this')];
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(_texts(chat), ['start', 'working on it', 'and now this']);
      chat.dispose();
    });

    test(
      'a transcript that cannot be read leaves the tab empty, not broken',
      () async {
        final chat = AgentChat(
          open: (_) async => _Attach().channel,
          ws: 'w',
          tab: 't',
          device: 'd',
          sessionId: 'sess-1',
          history: (_) async => throw StateError('nope'),
          hold: const BackgroundHold(session: 'sess-1'),
          holdPoll: const Duration(days: 1),
        );
        await chat.connect();
        expect(chat.entries, isEmpty);
        chat.dispose();
      },
    );
  });
}

Map<String, dynamic> _textEvent(String t) => {
  'type': 'assistant',
  'message': {
    'role': 'assistant',
    'content': [
      {'type': 'text', 'text': t},
    ],
  },
};
