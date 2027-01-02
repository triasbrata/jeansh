// A long conversation read a page at a time from the host's index: it opens
// with the last page, older pages come as the reader goes up and move nothing,
// a jump far back leaves a gap that fills as it is reached, and the app speaks
// to a helper without the index as it did before.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/anchored_scroll_view.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_ensure.dart';
import 'package:sshbox/src/agent/agent_files.dart';
import 'package:sshbox/src/agent/agent_history.dart';
import 'package:sshbox/src/agent/agent_working.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';
import 'package:sshbox/src/ui/tui.dart';

const _sid = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';

/// When message [i] was written, and half a second after it.
String _ts(int i, [bool after = false]) =>
    DateTime.utc(2026, 12, 24, 8, 0, i, after ? 500 : 0).toIso8601String();

String _line(int i) => jsonEncode({
  'type': 'assistant',
  'uuid': 'u$i',
  'timestamp': _ts(i),
  'message': {
    'content': [
      {
        'type': 'text',
        'text': [
          'msg $i',
          for (var k = 0; k < i % 4; k++) 'line $k of $i',
        ].join('\n\n'),
      },
    ],
  },
});

/// A host whose commands answer when the test says so.
class _Host extends Fake implements LiveSession {
  final asked = <StreamController<Uint8List>>[];
  final closed = <int>[];

  @override
  Future<CommandChannel> openChannel(String command) async {
    final n = asked.length;
    final out = StreamController<Uint8List>();
    asked.add(out);
    return (
      output: out.stream,
      write: (Uint8List _) {},
      close: () => closed.add(n),
    );
  }
}

/// The index of a host: [total] messages, read a page at a time.
class _Index implements AgentHistoryPages {
  _Index(this.total);
  int total;
  final asked = <String>[];
  String generation = 'g1';
  bool fails = false;
  Completer<void>? hold;
  String? holdOnly;
  List<AgentPrompt> typed = const [];
  List<String> wrote = const [];

  /// A line that is not one, at the head of every page.
  bool torn = false;

  /// The pages after a message come back empty.
  bool dry = false;
  bool noPrompts = false;

  /// Lines other than [_line]'s, by their number.
  final other = <int, String>{};

  int _at(String id) => int.parse(id.substring(1));

  /// A message the user typed, at [i].
  void prompt(int i, String text) => other[i] = jsonEncode({
    'type': 'user',
    'uuid': 'u$i',
    'timestamp': _ts(i),
    'message': {'role': 'user', 'content': text},
  });

  Future<AgentHistoryPage> _page(String what, int from, int to) async {
    asked.add(what);
    if (holdOnly == null || holdOnly == what) await hold?.future;
    if (fails) throw const FormatException('gone quiet');
    final a = math.max(0, from), b = math.min(total, to);
    return AgentHistoryPage(
      at: a,
      total: total,
      generation: generation,
      lines: [
        if (torn) '{torn',
        for (var i = a; i < b; i++) other[i] ?? _line(i),
      ],
    );
  }

  @override
  Future<bool> supported() async => true;
  @override
  Future<AgentHistoryPage> open(String session) =>
      _page('open', total - 50, total);
  @override
  Future<AgentHistoryPage> before(String session, String id) =>
      _page('before $id', _at(id) - 50, _at(id));
  @override
  Future<AgentHistoryPage> after(String session, String id) =>
      _page('after $id', _at(id) + 1, _at(id) + (dry ? 1 : 51));
  @override
  Future<AgentHistoryPage> jump(String session, String id) =>
      _page('jump $id', _at(id) - 25, _at(id) + 26);
  @override
  Future<List<AgentPrompt>> prompts(String session) async =>
      noPrompts ? throw const FormatException('old') : typed;
  @override
  Future<List<String>> changes(String session) async => wrote;
}

class _Wire {
  final out = StreamController<Uint8List>();
  final commands = <String>[];
  int attaches = 0;
  int seq = 1000;

  Future<CommandChannel> open(String command) async {
    commands.add(command);
    final o = attaches++ == 0 ? out : StreamController<Uint8List>();
    return (output: o.stream, write: (Uint8List _) {}, close: () {});
  }

  void send(Map<String, dynamic> ev) =>
      out.add(utf8.encode('${jsonEncode({'seq': ++seq, 'ev': ev})}\n'));

  /// An attach by the tail: the last few messages alone follow.
  void tail(
    int total, {
    List<Map<String, dynamic>> rows = const [],
    List<Map<String, dynamic>> then = const [],
  }) {
    send({'relay': 'attached', 'session_id': _sid, 'tail': true});
    send({'relay': 'state', 'working': false, 'rows': rows});
    for (var i = total - 5; i < total; i++) {
      send(jsonDecode(_line(i)) as Map<String, dynamic>);
    }
    then.forEach(send);
    send({'relay': 'live'});
  }
}

Future<void> _tick() => Future<void>.delayed(const Duration(milliseconds: 10));

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await _tick();
  }
  expect(done(), isTrue);
}

Future<(AgentChat, _Wire, _Index)> _open(int total) async {
  final wire = _Wire();
  final index = _Index(total);
  final chat = AgentChat(
    open: wire.open,
    ws: 'w',
    tab: 'p-main',
    device: 'mac',
    sessionId: _sid,
    reconnectDelay: const Duration(days: 1),
    pages: index,
    history: (_) async => fail('the whole transcript was read'),
  );
  await chat.connect();
  return (chat, wire, index);
}

/// What is loaded: the numbers of the messages, gaps as `from-to`.
List<String> _loaded(AgentChat chat) => [
  for (final e in chat.entries)
    if (e is ChatHole)
      '${e.from}-${e.to}'
    else if (e is ChatSaid)
      e.text.split('\n').first.substring(4),
];

List<String> _range(int a, int b) => [for (var i = a; i < b; i++) '$i'];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group("a reload's card", () {
    const asked = '$restoreAskPrefix, which stopped these.\n1. Bash {}';
    Map<String, dynamic> card(String phase, {String? said}) => {
      'relay': 'restore',
      'id': 'a',
      'phase': phase,
      'asked': ?said,
      'items': [
        {'id': 'r1', 'kind': 'shell', 'label': 'build', 'state': 'restarted'},
      ],
    };
    String askedLine(int i) => jsonEncode({
      'type': 'user',
      'uuid': 'u$i',
      'timestamp': _ts(i),
      'message': {'role': 'user', 'content': asked},
    });

    test('comes back where it began after a tail attach, and what was asked '
        "is the transcript's", () async {
      final (chat, wire, index) = await _open(120);
      index.other[91] = askedLine(91);
      wire.tail(
        120,
        rows: [
          {
            'ts': _ts(90, true),
            'ev': [card('done', said: asked)],
          },
        ],
      );
      await _until(() => chat.moreBefore && !chat.loading);
      final entries = chat.entries;
      final at = entries.indexWhere((e) => e is ChatRestore);
      expect(entries.whereType<ChatRestore>().single.phase, 'done');
      expect((entries[at - 1] as ChatSaid).text, startsWith('msg 90'));
      expect(entries[at + 1], isA<ChatAsked>());
      expect(entries.whereType<ChatAsked>(), hasLength(1));
      expect(chat.working, isFalse);
      chat.dispose();
    });

    test('that the log still carries says what was asked once a time it was '
        'asked', () async {
      final (chat, wire, index) = await _open(120);
      index.other[80] = askedLine(80);
      index.other[112] = askedLine(112);
      wire.tail(
        120,
        then: [
          card('counting'),
          card('done', said: asked),
        ],
      );
      await _until(() => chat.moreBefore && !chat.loading);
      expect(chat.entries.whereType<ChatRestore>(), hasLength(1));
      expect(chat.entries.whereType<ChatAsked>(), hasLength(2));
      chat.dispose();
    });

    test('a second device reading from tail + history keeps each Reloaded '
        'note directly above its restore card', () async {
      final (chat, wire, index) = await _open(120);
      index.other[91] = askedLine(91);
      wire.tail(
        120,
        rows: [
          // Reload 1: nothing to restore -> note alone.
          {
            'ts': _ts(85, true),
            'ev': [
              {
                'relay': 'claude_reloaded',
                'version': '2.1.399',
                'from': '2.1.398',
              },
            ],
          },
          // Reload 2: note had a later timestamp than restore start, and
          // arrived after it in rows.
          {
            'ts': _ts(90, true),
            'ev': [card('done', said: asked)],
          },
          {
            'ts': DateTime.utc(2026, 12, 24, 8, 0, 90, 900).toIso8601String(),
            'ev': [
              {
                'relay': 'claude_reloaded',
                'version': '2.1.400',
                'from': '2.1.399',
              },
            ],
          },
        ],
      );
      await _until(() => chat.moreBefore && !chat.loading);
      final entries = chat.entries;
      final notes = [
        for (var i = 0; i < entries.length; i++)
          if (entries[i] is ChatNotice && (entries[i] as ChatNotice).reload) i,
      ];
      expect(notes, hasLength(2));
      // Reload 1: note alone before msg 86.
      expect(
        (entries[notes[0]] as ChatNotice).text,
        'Reloaded for Claude Code 2.1.399',
      );
      expect(entries[notes[0] + 1], isA<ChatSaid>());
      // Reload 2: note at n, restore card at n+1, asked at n+2.
      expect(
        (entries[notes[1]] as ChatNotice).text,
        'Reloaded for Claude Code 2.1.400',
      );
      expect(entries[notes[1] + 1], isA<ChatRestore>());
      expect(entries[notes[1] + 2], isA<ChatAsked>());
      chat.dispose();
    });
  });

  group('the conversation', () {
    Future<(AgentChat, _Wire, _Index)> opened(int total) async {
      final (chat, wire, index) = await _open(total);
      wire.tail(total);
      await _until(() => chat.moreBefore && !chat.loading);
      return (chat, wire, index);
    }

    test('a page being read is waited for, not asked for twice', () async {
      final (chat, _, index) = await opened(120);
      index
        ..hold = Completer<void>()
        ..fails = true;
      final first = chat.loadOlder();
      final second = chat.loadOlder(asked: true);
      expect(chat.loadingOlder, isTrue);
      index.hold!.complete();
      expect([await first, await second], [false, false]);
      expect(index.asked, ['open', 'before u70']);
      expect(chat.loadingOlder, isFalse);
      // By itself not at once again; asked for, at once.
      index.fails = false;
      expect(await chat.loadOlder(), isFalse);
      expect(await chat.loadOlder(asked: true), isTrue);
      expect(index.asked, ['open', 'before u70', 'before u70']);
      chat.dispose();
    });

    test('a chat gone while a page is read says it was not', () async {
      final (chat, _, index) = await opened(120);
      index.hold = Completer<void>();
      final reading = chat.loadOlder();
      chat.dispose();
      index.hold!.complete();
      expect(await reading, isFalse);
      // Nor is a gone chat asked to read.
      expect(await chat.loadOlder(asked: true), isFalse);
      expect(index.asked, ['open', 'before u70']);
    });

    test('opens with the last page and pages back to its start', () async {
      final (chat, _, index) = await opened(120);
      index.typed = const [(uuid: 'x', text: 'typed long ago')];
      expect(_loaded(chat), _range(70, 120));
      expect(chat.pastPrompts, isEmpty);
      await chat.loadOlder();
      expect(_loaded(chat), _range(20, 120));
      expect(chat.olderSaid, 50);
      await chat.loadOlder();
      expect(_loaded(chat), _range(0, 120));
      expect(chat.moreBefore, isFalse);
      await chat.loadOlder();
      expect(index.asked, ['open', 'before u70', 'before u20']);
      chat.dispose();
    });

    test('keeps what was typed and written before the page', () async {
      final wire = _Wire();
      final index = _Index(120)
        ..typed = const [
          (uuid: 'x', text: 'typed long ago'),
          (uuid: 'u80', text: 'loaded already'),
        ]
        ..wrote = [
          jsonEncode({
            'type': 'assistant',
            'uuid': 'w1',
            'message': {
              'content': [
                {
                  'type': 'tool_use',
                  'id': 'toolu_w',
                  'name': 'Write',
                  'input': {'file_path': '/srv/a', 'content': 'x'},
                },
              ],
            },
          }),
        ];
      final chat = AgentChat(
        open: wire.open,
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
        sessionId: _sid,
        pages: index,
      );
      await chat.connect();
      wire.tail(120);
      await _until(() => chat.fileHistory.firstOrNull is ChatToolRun);
      expect((chat.fileHistory.first as ChatToolRun).result, isNotNull);
      expect(chat.fileHistory, hasLength(51));
      expect(chat.entries, hasLength(50));
      expect(chat.pastPrompts, ['typed long ago']);
      chat.dispose();
    });

    test('jumps far back, leaving a gap read from either side', () async {
      final (chat, _, index) = await opened(500);
      expect(await chat.reveal('u100'), isTrue);
      expect(_loaded(chat), [
        ..._range(75, 126),
        '126-450',
        ..._range(450, 500),
      ]);
      var hole = chat.entries.whereType<ChatHole>().single;
      await chat.fillHole(hole, down: true);
      expect(_loaded(chat), [
        ..._range(75, 176),
        '176-450',
        ..._range(450, 500),
      ]);
      await chat.fillHole(hole, down: false);
      expect(_loaded(chat), [
        ..._range(75, 176),
        '176-400',
        ..._range(400, 500),
      ]);
      // A jump into the gap splits it; one over its end narrows it.
      expect(await chat.reveal('u300'), isTrue);
      expect(_loaded(chat), [
        ..._range(75, 176),
        '176-275',
        ..._range(275, 326),
        '326-400',
        ..._range(400, 500),
      ]);
      expect(await chat.reveal('u190'), isTrue);
      expect(await chat.reveal('u390'), isTrue);
      expect(_loaded(chat), [
        ..._range(75, 216),
        '216-275',
        ..._range(275, 326),
        '326-365',
        ..._range(365, 500),
      ]);
      // And one before all that is loaded puts its window on top.
      expect(await chat.reveal('u10'), isTrue);
      expect(_loaded(chat).take(37), [..._range(0, 36), '36-75']);
      for (var i = 0; i < 20; i++) {
        final left = chat.entries.whereType<ChatHole>().firstOrNull;
        if (left == null) break;
        await chat.fillHole(left, down: i.isEven);
      }
      expect(_loaded(chat), _range(0, 500));
      // Every message came from a page, the first of them asked for once.
      expect(index.asked.where((a) => a == 'open'), hasLength(1));
      chat.dispose();
    });

    test('a failed page is not asked for again at once', () async {
      final (chat, _, index) = await opened(120);
      index.fails = true;
      await chat.loadOlder();
      await chat.loadOlder();
      expect(index.asked, ['open', 'before u70']);
      expect(_loaded(chat), _range(70, 120));
      expect(chat.loadingOlder, isFalse);
      expect(await chat.reveal('u10'), isFalse);
      chat.dispose();
    });

    test('an index built again starts the conversation over', () async {
      final (chat, wire, index) = await opened(120);
      index.generation = 'g2';
      await chat.loadOlder();
      expect(chat.entries, isEmpty);
      await _until(() => wire.attaches == 2);
      expect(wire.commands.last, contains('--from 0'));
      expect(wire.commands.last, contains('--tail'));
      chat.dispose();
    });
  });

  group('the log and the page as one', () {
    test('a card still waiting and a notice before where they meet stay, '
        'what the transcript has past the log follows, and the log saying '
        'a paged message again adds nothing', () async {
      final (chat, wire, _) = await _open(122);
      wire.send({'relay': 'attached', 'session_id': _sid, 'tail': true});
      wire.send({
        'relay': 'state',
        'working': false,
        'status': {
          'type': 'system',
          'subtype': 'status',
          'permissionMode': 'plan',
        },
      });
      wire.send({
        'relay': 'restart_deferred',
        'permission_mode': 'plan',
        'tasks': 1,
      });
      wire.send({
        'type': 'control_request',
        'request_id': 'p1',
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'Bash',
          'tool_use_id': 't1',
          'input': {'command': 'ls'},
        },
      });
      for (var i = 110; i < 120; i++) {
        wire.send(jsonDecode(_line(i)) as Map<String, dynamic>);
      }
      wire.send({'relay': 'live'});
      await _until(() => chat.moreBefore && !chat.loading);
      final kinds = [
        for (final e in chat.entries)
          if (e is ChatSaid)
            e.text.split('\n').first.substring(4)
          else
            '${e.runtimeType}',
      ];
      expect(kinds, [
        ..._range(72, 110),
        'ChatNotice',
        'ChatPermissionRequest',
        ..._range(110, 122),
      ]);
      expect(chat.permission?.name, 'plan');
      // The log catching up with what the page brought.
      wire.send(jsonDecode(_line(121)) as Map<String, dynamic>);
      await _tick();
      expect(chat.entries, hasLength(52));
      chat.dispose();
    });

    for (final tail in [0, 10]) {
      test('a question still waiting stands where the page has it, not below '
          'what was said after it ($tail messages of the log sent)', () async {
        final (chat, wire, index) = await _open(122);
        const input = {
          'questions': [
            {
              'question': 'Which one?',
              'options': [
                {'label': 'A'},
                {'label': 'B'},
              ],
            },
          ],
        };
        // Asked before the log's end; the page comes once what was said
        // during the wait for the index is in it.
        index.other[108] = jsonEncode({
          'type': 'assistant',
          'uuid': 'u108',
          'timestamp': _ts(108),
          'message': {
            'content': [
              {
                'type': 'tool_use',
                'id': 'q1',
                'name': 'AskUserQuestion',
                'input': input,
              },
            ],
          },
        });
        index.hold = Completer<void>();
        wire.send({'relay': 'attached', 'session_id': _sid, 'tail': true});
        wire.send({
          'relay': 'state',
          'working': true,
          'open': [
            {
              '_at': _ts(108),
              'type': 'control_request',
              'request_id': 'r1',
              'request': {
                'subtype': 'can_use_tool',
                'tool_name': 'AskUserQuestion',
                'tool_use_id': 'q1',
                'input': input,
              },
            },
          ],
        });
        for (var i = 120 - tail; i < 120; i++) {
          wire.send(jsonDecode(_line(i)) as Map<String, dynamic>);
        }
        wire.send({'relay': 'live'});
        await _tick();
        index.hold!.complete();
        await _until(() => chat.moreBefore && !chat.loading);
        final seen = [
          for (final e in chat.entries)
            if (e is ChatSaid)
              e.text.split('\n').first.substring(4)
            else
              '${e.runtimeType}',
        ];
        expect(seen, [..._range(72, 108), 'ChatQuestion', ..._range(109, 122)]);
        expect(
          chat.entries.whereType<ChatQuestion>().single.ask.requestId,
          'r1',
        );
        expect(chat.waitsForAnswer, isTrue);
        chat.dispose();
      });
    }

    test('a small log, replayed whole, is paged once a jump goes before '
        'it', () async {
      final (chat, wire, index) = await _open(500);
      wire.send({'relay': 'attached', 'session_id': _sid});
      for (var i = 490; i < 500; i++) {
        wire.send(jsonDecode(_line(i)) as Map<String, dynamic>);
      }
      wire.send({'relay': 'live'});
      await _until(() => chat.entries.length == 10);
      expect(index.asked, isEmpty);
      expect(await chat.reveal('u10'), isTrue);
      expect(index.asked, ['open', 'jump u10']);
      expect(_loaded(chat), [..._range(0, 36), '36-450', ..._range(450, 500)]);
      chat.dispose();
    });

    test('a gap that cannot be read stays, and one with nothing in it goes; '
        'a torn line and no prompts are passed over', () async {
      final (chat, wire, index) = await _open(500);
      index
        ..noPrompts = true
        ..torn = true;
      wire.tail(500);
      await _until(() => chat.moreBefore && !chat.loading);
      expect(_loaded(chat), _range(450, 500));
      index.torn = false;
      expect(await chat.reveal('u100'), isTrue);
      final hole = chat.entries.whereType<ChatHole>().single;
      index.hold = Completer<void>();
      final beforeCount = index.asked.length;
      final first = chat.fillHole(hole, down: true);
      final second = chat.fillHole(hole, down: true);
      await _tick();
      expect(index.asked.length, beforeCount + 1);
      expect(index.asked.last, 'after u125');
      index.hold!.complete();
      index.hold = null;
      expect(await first, isTrue);
      expect(await second, isTrue);

      index.fails = true;
      expect(await chat.fillHole(hole, down: true), isFalse);
      expect(chat.entries, contains(hole));
      index
        ..fails = false
        ..dry = true;
      expect(await chat.fillHole(hole, down: true), isTrue);
      expect(chat.entries.whereType<ChatHole>(), isEmpty);
      chat.dispose();
    });
  });

  test('after a gap, a page that cannot be read gives way to the transcript '
      'as before', () async {
    final wire = _Wire();
    final index = _Index(120)..fails = true;
    final chat = AgentChat(
      open: wire.open,
      ws: 'w',
      tab: 'p-main',
      device: 'mac',
      sessionId: _sid,
      pages: index,
      history: (_) async => [_line(1), _line(2)],
    );
    await chat.connect();
    wire.send({'relay': 'attached', 'session_id': _sid});
    wire.send({'relay': 'gap', 'requested': 0, 'first_seq': 500});
    wire.send(jsonDecode(_line(2)) as Map<String, dynamic>);
    wire.send({'relay': 'live'});
    await _until(() => _loaded(chat).length == 2);
    expect(index.asked, ['open']);
    expect(_loaded(chat), ['1', '2']);
    expect(chat.moreBefore, isFalse);
    chat.dispose();
  });

  test('what only the log held is put where it happened, once what is '
      'around it is read', () async {
    Map<String, dynamic> row(int after, List<Map<String, dynamic>> events) => {
      'ts': _ts(after, true),
      'ev': events,
    };
    Map<String, dynamic> card(int after, String id) => row(after, [
      {
        'type': 'control_request',
        'request_id': id,
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'Bash',
          'input': {'command': id},
        },
      },
      {'relay': 'answered', 'request_id': id, 'by': 'phone'},
    ]);
    Map<String, dynamic> task(int after, String id) => row(after, [
      {
        'type': 'system',
        'subtype': 'task_started',
        'task_id': id,
        'task_type': 'local_bash',
        'description': id,
      },
      {
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': id,
        'status': 'completed',
      },
    ]);

    final (chat, wire, index) = await _open(500);
    // The transcript tells of one task's end itself.
    index.other[460] = jsonEncode({
      'type': 'user',
      'uuid': 'u460',
      'timestamp': _ts(460),
      'message': {
        'role': 'user',
        'content':
            '<task-notification>\n<task-id>told</task-id>\n'
            '<status>completed</status>\n<summary>told ended</summary>\n'
            '</task-notification>',
      },
    });
    wire.tail(
      500,
      rows: [
        {'ts': 'no time', 'ev': <dynamic>[]},
        row(-1, [
          {'relay': 'interrupt_failed', 'reason': 'at the start'},
        ]),
        card(100, 'far'),
        card(300, 'between'),
        card(420, 'older'),
        task(460, 'told'),
        task(470, 'untold'),
        card(480, 'open'),
        row(481, [
          {'relay': 'exited', 'code': 1},
        ]),
      ],
      // Another claude started since: the exit before it is no note.
      then: [
        {'relay': 'started', 'session_id': _sid},
      ],
    );
    await _until(() => chat.moreBefore && !chat.loading);

    List<String> seen() => [
      for (final e in chat.entries)
        switch (e) {
          ChatSaid() => e.text.split('\n').first.substring(4),
          ChatPermissionRequest() => e.requestId,
          ChatNotice() => e.text,
          _ => '${e.runtimeType}',
        },
    ];
    void follows(String what, int message) {
      final at = seen().indexOf(what);
      expect(at, greaterThan(0), reason: '$what in ${seen()}');
      expect(seen()[at - 1], '$message', reason: what);
    }

    follows('open', 480);
    follows('Finished: untold', 470);
    expect(seen().where((t) => t.contains('told ended')), hasLength(1));
    expect(seen(), isNot(contains('Finished: told')));
    expect(seen().where((t) => t.contains('exited')), isEmpty);
    expect(seen(), isNot(contains('older')));

    await chat.loadOlder();
    follows('older', 420);
    expect(seen(), isNot(contains('far')));

    expect(await chat.reveal('u100'), isTrue);
    follows('far', 100);
    expect(seen(), isNot(contains('between')));
    expect(seen(), isNot(contains('at the start')));
    final hole = chat.entries.whereType<ChatHole>().single;
    while (chat.entries.contains(hole) && !seen().contains('between')) {
      await chat.fillHole(hole, down: true);
    }
    follows('between', 300);

    while (chat.moreBefore) {
      await chat.loadOlder();
    }
    expect(seen().first, 'at the start');
    chat.dispose();
  });

  test('the panel lists what was read and which sub-agents ran before the '
      'page, and a tab is named for the first thing typed', () async {
    String call(String id, String name, Map<String, dynamic> input) =>
        jsonEncode({
          'type': 'assistant',
          'uuid': 'c$id',
          'message': {
            'content': [
              {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
            ],
          },
        });
    final (chat, wire, index) = await _open(500);
    // One sub-agent on the page, which the host lists among the calls too.
    index.other[490] = call('a2', 'Agent', {'description': 'on show'});
    index
      ..typed = const [(uuid: 'u1', text: 'the first ask')]
      ..wrote = [
        call('r1', 'Read', {'file_path': '/src/old.txt'}),
        call('a1', 'Agent', {
          'description': 'look',
          'subagent_type': 'Explore',
        }),
        index.other[490]!,
      ];
    wire.tail(500);
    await _until(() => chat.subAgentsOf(null).length == 2);
    expect([for (final r in chat.subAgentsOf(null)) r.toolUseId], ['a1', 'a2']);
    expect(
      chat.subAgentsOf(null).last.call,
      same(chat.entries.whereType<ChatToolRun>().single),
    );
    expect(sessionFiles(chat.fileHistory).single.path, '/src/old.txt');
    expect(changedFiles(chat.fileHistory), isEmpty);
    expect(chat.firstSaid, 'the first ask');
    chat.dispose();
  });

  test('a restart the state says is waiting is not noted twice, and a whole '
      'conversation names the first thing typed', () async {
    final (chat, wire, index) = await _open(30);
    index.other[3] = jsonEncode({
      'type': 'user',
      'uuid': 'u3',
      'message': {'role': 'user', 'content': 'the only ask'},
    });
    const waiting = {
      'relay': 'restart_deferred',
      'permission_mode': 'plan',
      'tasks': 1,
    };
    wire.send({'relay': 'attached', 'session_id': _sid, 'tail': true});
    wire.send({'relay': 'state', 'restart': waiting});
    wire.send({'relay': 'live'});
    wire.send(waiting);
    await _until(() => chat.entries.length == 30);
    expect(chat.restartWaiting, 'applies after 1 task finish');
    expect(chat.entries.whereType<ChatNotice>(), isEmpty);
    expect(chat.firstSaid, 'the only ask');
    chat.dispose();
  });

  group('the helper is asked what it can do', () {
    AgentCli cli(String version, [List<String>? ran]) => AgentCli((c) async {
      ran?.add(c);
      return c.endsWith(' version') ? version : '';
    });

    test('by its version', () async {
      expect(
        await cli(
          '{"version":"9","protocol":1,"features":["history","tail"]}\n',
        ).pages.supported(),
        isTrue,
      );
      expect(
        await cli('{"version":"1","protocol":1}\n').pages.supported(),
        isFalse,
      );
      expect(await cli('not found').pages.supported(), isFalse);
    });

    /// What an attach runs on a host whose `version` answers only from try
    /// [from] on.
    Future<(List<String>, String)> attachAfter(
      WidgetTester tester,
      int from,
    ) async {
      final ran = <String>[];
      final output = StreamController<Uint8List>();
      var attached = '';
      final chat = AgentChat(
        open: (c) async {
          attached = c;
          return (output: output.stream, write: (Uint8List _) {}, close: () {});
        },
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
        pages: AgentCli((c) {
          ran.add(c);
          return ran.length < from
              ? Completer<String>().future
              : Future.value(
                  '{"version":"9","protocol":1,'
                  '"features":["history","tail"]}\n',
                );
        }).pages,
      );
      unawaited(chat.connect());
      await tester.pump(const Duration(seconds: 15));
      await tester.pump(const Duration(seconds: 15));
      chat.dispose();
      unawaited(output.close());
      return (ran, attached);
    }

    testWidgets('again where it did not answer in time', (tester) async {
      final (ran, attached) = await attachAfter(tester, 2);
      expect(ran, hasLength(2));
      expect(attached, contains(' attach '));
      expect(attached, contains('--tail $agentTailBytes'));
    });

    testWidgets('but not a third time', (tester) async {
      final (ran, attached) = await attachAfter(tester, 3);
      expect(ran, hasLength(2));
      expect(attached, contains(' attach '));
      expect(attached, isNot(contains('--tail')));
    });

    /// The `version` asked over the app's own runner of commands: the first
    /// asked answers after [late], the second never. What was asked, what of
    /// it was closed, and the attach that followed.
    Future<(_Host, String)> attachOver(
      WidgetTester tester,
      Duration? late, {
      String? first,
    }) async {
      final host = _Host();
      final output = StreamController<Uint8List>();
      var attached = '';
      final chat = AgentChat(
        open: (c) async {
          attached = c;
          return (output: output.stream, write: (Uint8List _) {}, close: () {});
        },
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
        pages: AgentCli(LiveAgentRemote(host).exec).pages,
      );
      unawaited(chat.connect());
      await tester.pump(const Duration(seconds: 15));
      await tester.pump(const Duration(seconds: 5));
      if (first != null) {
        host.asked.first.add(utf8.encode(first));
        unawaited(host.asked.first.close());
        await tester.pump();
        expect(attached, isEmpty, reason: 'the other ask may still say yes');
        host.asked.last.add(utf8.encode('{"features":["history","tail"]}\n'));
        unawaited(host.asked.last.close());
      }
      if (late != null) {
        expect(host.asked, hasLength(2));
        expect(host.closed, isEmpty, reason: 'both still listened to');
        host.asked.first.add(utf8.encode('{"features":["history","tail"]}\n'));
        unawaited(host.asked.first.close());
      }
      await tester.pump(late ?? const Duration(seconds: 10));
      await tester.pump();
      chat.dispose();
      unawaited(output.close());
      return (host, attached);
    }

    testWidgets('by the first answer, come after the second ask', (
      tester,
    ) async {
      final (host, attached) = await attachOver(
        tester,
        const Duration(milliseconds: 100),
      );
      expect(attached, contains('--tail $agentTailBytes'));
      expect(host.closed, unorderedEquals([0, 1]));
    });

    for (final (what, first) in [('nothing', ''), ('no JSON', 'not found\n')]) {
      testWidgets('by a later yes, past a first answer of $what', (
        tester,
      ) async {
        final (_, attached) = await attachOver(tester, null, first: first);
        expect(attached, contains('--tail $agentTailBytes'));
      });
    }

    testWidgets('and both asks are ended where neither answers', (
      tester,
    ) async {
      final (host, attached) = await attachOver(tester, null);
      expect(attached, contains(' attach '));
      expect(attached, isNot(contains('--tail')));
      expect(host.closed, unorderedEquals([0, 1]));
    });

    test('and its pages are read', () async {
      final ran = <String>[];
      final out =
          '{"at":3,"n":1,"total":4,"generation":"ab","first":"u3"}\n'
          '${_line(3)}\n';
      final pages = AgentCli((c) async {
        ran.add(c);
        if (c.contains(' prompts ')) {
          return '{"prompts":[{"uuid":"u","text":"hi"}]}\n';
        }
        if (c.contains(' changes ')) return '{"truncated":false}\n{"a":1}\n';
        return out;
      }).pages;
      final page = await pages.open('s 1');
      expect([page.at, page.total, page.generation], [3, 4, 'ab']);
      expect(page.lines, [_line(3)]);
      await pages.before('s', 'u3');
      await pages.after('s', 'u3');
      await pages.jump('s', 'u3');
      expect(await pages.prompts('s'), [(uuid: 'u', text: 'hi')]);
      expect(await pages.changes('s'), ['{"a":1}']);
      expect(
        [for (final c in ran) c.substring(c.indexOf(' history '))],
        [
          " history open --session 's 1'",
          " history page --session 's' --before 'u3'",
          " history page --session 's' --after 'u3'",
          " history jump --session 's' --id 'u3'",
          " history prompts --session 's' --limit 100",
          " history changes --session 's'",
        ],
      );
      expect(
        () => AgentHistoryPage.parse('{"error":"not found"}'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'not found',
          ),
        ),
      );
    });
  });

  group('the list', () {
    Widget view(AgentChat chat, {String? reveal}) {
      final session = SessionManager().create(
        const HostProfile(id: 'b', label: 'box', host: 'h', username: 'me'),
      );
      const tab = AgentTab(id: 'p-main', name: 'main');
      const project = AgentProject(
        id: 'p',
        name: 'svc',
        path: '/srv/svc',
        tabs: [tab],
      );
      return MaterialApp(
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
              revealUuid: reveal,
            ),
          ),
        ),
      );
    }

    void big(WidgetTester tester) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 900);
      addTearDown(tester.view.reset);
    }

    Finder msg(int i) => find.textContaining(
      RegExp('^msg $i\$', multiLine: true),
      findRichText: true,
    );

    ScrollPosition list(WidgetTester tester) => tester
        .widget<CustomScrollView>(find.byType(AnchoredScrollView))
        .controller!
        .position;

    Future<void> frames(WidgetTester tester, [int n = 6]) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> end(WidgetTester tester, AgentChat chat) async {
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }

    testWidgets('opens at its end with one page, and going up reads the one '
        'before without moving what is read', (tester) async {
      big(tester);
      final (chat, wire, index) = await _open(300);
      await tester.pumpWidget(view(chat));
      wire.tail(300);
      await frames(tester);
      expect(msg(299).hitTestable(), findsOneWidget);
      expect(index.asked, ['open']);
      expect(_loaded(chat), _range(250, 300));
      // Nothing new to see for having been read.
      expect(find.textContaining('new', findRichText: true), findsNothing);

      index.hold = Completer<void>();
      final p = list(tester);
      for (var i = 0; i < 40 && index.asked.length == 1; i++) {
        p.jumpTo(math.max(p.minScrollExtent, p.pixels - 600));
        await frames(tester, 2);
      }
      expect(index.asked, ['open', 'before u250']);
      expect(find.text('Loading…'), findsNothing, reason: 'still above');
      // The extent above is an estimate until the rows there are laid out.
      for (var i = 0; i < 10 && find.text('Loading…').evaluate().isEmpty; i++) {
        p.jumpTo(p.minScrollExtent);
        await frames(tester);
      }
      expect(find.text('Loading…'), findsOneWidget);
      expect(find.byType(TuiSpinner), findsWidgets);
      final y = tester.getTopLeft(msg(250)).dy;
      final at = p.pixels;

      index.hold!.complete();
      index.hold = null;
      await frames(tester);
      expect(_loaded(chat).first, '200');
      // Not moved; a jump to the very edge settles by a fraction of a pixel.
      expect(p.pixels, closeTo(at, 1));
      expect(tester.getTopLeft(msg(250)).dy, closeTo(y, 1));
      // What came above is not news.
      expect(find.textContaining('50 new'), findsNothing);
      await end(tester, chat);
    });

    Finder arrow(String name) => find.byWidgetPredicate(
      (w) =>
          w is SidebarAction &&
          (w.tooltip.startsWith(name) || w.busy && name == 'Previous prompt'),
    );

    bool enabled(WidgetTester tester) {
      final a = tester.widget<SidebarAction>(arrow('Previous prompt'));
      return !a.busy && a.onPressed != null;
    }

    double fromTop(WidgetTester tester, String text) =>
        tester
            .getTopLeft(
              find.descendant(
                of: find.byType(AnchoredScrollView),
                matching: find.textContaining(text, findRichText: true),
              ),
            )
            .dy -
        tester.getTopLeft(find.byType(AnchoredScrollView)).dy;

    /// A conversation at its end, the one prompt of the loaded page at 260
    /// and, unless not [early], another in the oldest page.
    Future<(AgentChat, _Wire, _Index)> asked(
      WidgetTester tester, {
      bool early = true,
    }) async {
      big(tester);
      final (chat, wire, index) = await _open(300);
      if (early) index.prompt(10, 'the early ask');
      index.prompt(260, 'the late ask');
      await tester.pumpWidget(view(chat));
      wire.tail(300);
      await frames(tester, 20);
      expect(index.asked, ['open']);
      expect(enabled(tester), isTrue);
      return (chat, wire, index);
    }

    testWidgets('↑ at the oldest loaded prompt reads older pages to the one '
        'before, saying so', (tester) async {
      final (chat, _, index) = await asked(tester);
      index.hold = Completer<void>();
      await tester.tap(arrow('Previous prompt'));
      await frames(tester);
      expect(index.asked, ['open', 'before u250']);
      expect(enabled(tester), isFalse);
      expect(find.byTooltip('Loading earlier messages'), findsOneWidget);
      expect(
        find.descendant(
          of: arrow('Previous prompt'),
          matching: find.byType(TuiSpinner),
        ),
        findsOneWidget,
      );

      index.hold!.complete();
      index.hold = null;
      // A long walk: some fifty steps up to the oldest page.
      await frames(tester, 80);
      expect(index.asked.where((a) => a.startsWith('before')), hasLength(5));
      expect(fromTop(tester, 'the early ask'), inInclusiveRange(-1, 40));
      expect(find.byTooltip('Loading earlier messages'), findsNothing);
      expect(enabled(tester), isFalse, reason: 'the first of them');
      await end(tester, chat);
    });

    testWidgets('⌥↑ reads older pages too', (tester) async {
      final (chat, _, _) = await asked(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await frames(tester, 80);
      expect(fromTop(tester, 'the early ask'), inInclusiveRange(-1, 40));
      await end(tester, chat);
    });

    testWidgets('↑ is off once the start is read and holds no prompt before', (
      tester,
    ) async {
      final (chat, _, index) = await asked(tester, early: false);
      final at = list(tester).pixels;
      await tester.tap(arrow('Previous prompt'));
      await frames(tester, 30);
      expect(chat.moreBefore, isFalse);
      expect(index.asked.where((a) => a.startsWith('before')), hasLength(5));
      expect(list(tester).pixels, closeTo(at, 1), reason: 'nowhere to go');
      expect(enabled(tester), isFalse);
      await end(tester, chat);
    });

    testWidgets('a page ↑ could not read is said, and ↑ tries again', (
      tester,
    ) async {
      final (chat, _, index) = await asked(tester);
      index.fails = true;
      await tester.tap(arrow('Previous prompt'));
      await frames(tester);
      expect(
        shownToasts,
        contains('Earlier messages were not read. Try ↑ again.'),
      );
      expect(enabled(tester), isTrue);

      // The toast goes, off the arrow it lies over here. The reading by
      // itself still waits after the failure; ↑ does not.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      index.fails = false;
      await tester.tap(arrow('Previous prompt'));
      await frames(tester, 80);
      expect(fromTop(tester, 'the early ask'), inInclusiveRange(-1, 40));
      await end(tester, chat);
    });

    testWidgets('a reader who scrolls while ↑ reads is not taken away', (
      tester,
    ) async {
      final (chat, _, index) = await asked(tester);
      index.hold = Completer<void>();
      await tester.tap(arrow('Previous prompt'));
      await frames(tester);
      await tester.drag(find.byType(AnchoredScrollView), const Offset(0, 100));
      await frames(tester);
      expect(find.byTooltip('Loading earlier messages'), findsNothing);
      final at = list(tester).pixels;
      index.hold!.complete();
      index.hold = null;
      await frames(tester, 30);
      expect(index.asked, ['open', 'before u250']);
      expect(list(tester).pixels, closeTo(at, 1));
      await end(tester, chat);
    });

    /// At the end of 500 messages, a search match whose page is still being
    /// read.
    Future<(AgentChat, _Wire, _Index)> looking(WidgetTester tester) async {
      big(tester);
      final (chat, wire, index) = await _open(500);
      await tester.pumpWidget(view(chat));
      wire.tail(500);
      await frames(tester, 20);
      index.hold = Completer<void>();
      await tester.pumpWidget(view(chat, reveal: 'u100'));
      await frames(tester);
      expect(index.asked, ['open', 'jump u100']);
      return (chat, wire, index);
    }

    /// The match's page comes.
    Future<void> arrive(WidgetTester tester, _Index index) async {
      index.hold!.complete();
      index.hold = null;
      await frames(tester, 60);
    }

    double fromEnd(WidgetTester tester) =>
        list(tester).maxScrollExtent - list(tester).pixels;

    Future<void> more(WidgetTester tester, _Wire wire) async {
      for (var i = 500; i < 520; i++) {
        wire.send(jsonDecode(_line(i)) as Map<String, dynamic>);
      }
      await frames(tester);
    }

    final takes = <String, Future<void> Function(WidgetTester)>{
      'drags': (tester) =>
          tester.drag(find.byType(AnchoredScrollView), const Offset(0, 100)),
      'presses Page Up': (tester) =>
          tester.sendKeyEvent(LogicalKeyboardKey.pageUp),
    };
    for (final MapEntry(key: how, value: take) in takes.entries) {
      testWidgets(
        'a reader who $how while a search match\'s page is read is not '
        'taken to it',
        (tester) async {
          final (chat, _, index) = await looking(tester);
          final before = list(tester).pixels;
          await take(tester);
          await frames(tester, 10);
          final at = list(tester).pixels;
          expect(at, lessThan(before - 50));
          await arrive(tester, index);
          expect(list(tester).pixels, closeTo(at, 1));
          expect(msg(100), findsNothing);
          await end(tester, chat);
        },
      );
    }

    final sends = <String, Future<void> Function(WidgetTester)>{
      'sends a message': (tester) async {
        await tester.enterText(find.byType(TextField), 'go on');
        await tester.pump();
        await tester.tap(find.bySemanticsLabel('Send'));
      },
      'taps Jump to latest': (tester) =>
          tester.tap(find.byKey(const ValueKey('jump-latest'))),
    };
    for (final MapEntry(key: how, value: take) in sends.entries) {
      testWidgets(
        'a reader who $how while a search match\'s page is read stays '
        'at the end',
        (tester) async {
          final (chat, wire, index) = await looking(tester);
          await take(tester);
          await frames(tester, 10);
          await arrive(tester, index);
          expect(msg(100), findsNothing);
          await more(tester, wire);
          expect(msg(519).hitTestable(), findsOneWidget);
          expect(fromEnd(tester), lessThan(1));
          await end(tester, chat);
        },
      );
    }

    testWidgets(
      'a press that moves nothing while a search match\'s page is read '
      'leaves the end followed',
      (tester) async {
        final (chat, wire, index) = await looking(tester);
        await tester.tapAt(tester.getCenter(find.byType(AnchoredScrollView)));
        await frames(tester);
        await arrive(tester, index);
        expect(msg(100), findsNothing);
        await more(tester, wire);
        expect(msg(519).hitTestable(), findsOneWidget);
        await end(tester, chat);
      },
    );

    testWidgets('a chat replaced while a search match\'s page is read opens at '
        'its end', (tester) async {
      final (chat, _, index) = await looking(tester);
      final (other, wire, _) = await _open(200);
      // The shell still asks for the match as it hands the view the new chat.
      await tester.pumpWidget(view(other, reveal: 'u100'));
      await frames(tester);
      wire.tail(200);
      await frames(tester, 20);
      await arrive(tester, index);
      expect(msg(199).hitTestable(), findsOneWidget);
      // The old conversation's match takes nothing from this one.
      await more(tester, wire);
      expect(msg(519).hitTestable(), findsOneWidget);
      expect(fromEnd(tester), lessThan(1));
      chat.dispose();
      await end(tester, other);
    });

    testWidgets('a chat gone while ↑ reads is not asked for more', (
      tester,
    ) async {
      final (chat, _, index) = await asked(tester);
      index.hold = Completer<void>();
      await tester.tap(arrow('Previous prompt'));
      await frames(tester);
      chat.dispose();
      index.hold!.complete();
      index.hold = null;
      await frames(tester, 10);
      expect(index.asked, ['open', 'before u250']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a place kept on the second block of a message in an older '
        'page is gone back to', (tester) async {
      big(tester);
      SharedPreferences.setMockInitialValues({
        'sshbox.agent.scroll.b.w.p-main': jsonEncode({
          'bottom': false,
          'id': 'u:u100#1',
          'offset': 40,
          'said': 40,
          'sid': _sid,
        }),
      });
      final (chat, wire, index) = await _open(300);
      index.other[100] = jsonEncode({
        'type': 'assistant',
        'uuid': 'u100',
        'timestamp': _ts(100),
        'message': {
          'content': [
            for (final name in ['first half', 'other half'])
              {'type': 'text', 'text': '$name\n\nof a hundred'},
          ],
        },
      });
      await tester.pumpWidget(view(chat));
      wire.tail(300);
      await frames(tester, 20);
      expect(fromTop(tester, 'other half'), closeTo(40, 12));
      await end(tester, chat);
    });

    testWidgets('a jump goes to its message, and the gap under it fills as it '
        'is reached', (tester) async {
      big(tester);
      final (chat, wire, index) = await _open(500);
      await tester.pumpWidget(view(chat, reveal: 'u100'));
      wire.tail(500);
      await frames(tester, 20);
      expect(msg(100).hitTestable(), findsOneWidget);
      expect(index.asked.take(2), ['open', 'jump u100']);
      final p = list(tester);
      for (
        var i = 0;
        i < 80 && !index.asked.any((a) => a.startsWith('after'));
        i++
      ) {
        p.jumpTo(math.min(p.maxScrollExtent, p.pixels + 600));
        await frames(tester, 2);
      }
      expect(index.asked, contains('after u125'));
      await frames(tester);
      expect(_loaded(chat), containsAll(_range(126, 176)));
      await end(tester, chat);
    });

    testWidgets('a place that is nowhere any more opens at the end', (
      tester,
    ) async {
      big(tester);
      SharedPreferences.setMockInitialValues({
        'sshbox.agent.scroll.b.w.p-main': jsonEncode({
          'bottom': false,
          'id': 'u:u9999',
          'offset': 40,
          'said': 40,
          'sid': _sid,
        }),
      });
      final (chat, wire, index) = await _open(300);
      await tester.pumpWidget(view(chat));
      wire.tail(300);
      await frames(tester, 20);
      expect(index.asked.take(2), ['open', 'jump u9999']);
      expect(msg(299).hitTestable(), findsOneWidget);
      await end(tester, chat);
    });

    testWidgets('a place left further back than the page is gone back to', (
      tester,
    ) async {
      big(tester);
      SharedPreferences.setMockInitialValues({
        'sshbox.agent.scroll.b.w.p-main': jsonEncode({
          'bottom': false,
          'id': 'u:u100',
          'offset': 40,
          'said': 40,
          'seen': 'u:u497',
          'sid': _sid,
        }),
      });
      final (chat, wire, index) = await _open(500);
      await tester.pumpWidget(view(chat));
      wire.tail(500);
      await frames(tester, 20);
      expect(index.asked.take(2), ['open', 'jump u100']);
      final top = tester.getTopLeft(find.byType(AnchoredScrollView)).dy;
      final row = find.ancestor(
        of: msg(100),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container && w.padding == const EdgeInsets.only(bottom: 10),
        ),
      );
      expect(tester.getTopLeft(row).dy - top, closeTo(40, 1));
      // The two after the newest one seen.
      expect(find.textContaining('2 new'), findsOneWidget);
      await end(tester, chat);
    });

    /// 500 messages with prompts at 90, 200, 300, 400 and 470. Opened at its
    /// end, jumped to match 100 (leaving a gap 126..450), then back at the
    /// end.
    Future<(AgentChat, _Wire, _Index)> gapped(WidgetTester tester) async {
      big(tester);
      final (chat, wire, index) = await _open(500);
      for (final at in [90, 200, 300, 400, 470]) {
        index.prompt(at, 'prompt $at');
      }
      await tester.pumpWidget(view(chat));
      wire.tail(500);
      await frames(tester, 20);
      await tester.pumpWidget(view(chat, reveal: 'u100'));
      await frames(tester, 40);
      expect(chat.entries.whereType<ChatHole>(), hasLength(1));
      await tester.tap(find.byKey(const ValueKey('jump-latest')));
      await frames(tester, 20);
      expect(msg(499).hitTestable(), findsOneWidget);
      expect(enabled(tester), isTrue);
      return (chat, wire, index);
    }

    testWidgets(
      '↑ fills a gap left by a far search jump from below, visiting every '
      'prompt',
      (tester) async {
        final (chat, _, index) = await gapped(tester);
        index.hold = Completer<void>();
        await tester.tap(arrow('Previous prompt'));
        await frames(tester);
        expect(index.asked.last, 'before u450');
        expect(enabled(tester), isFalse);
        expect(find.byTooltip('Loading earlier messages'), findsOneWidget);
        expect(
          find.descendant(
            of: arrow('Previous prompt'),
            matching: find.byType(TuiSpinner),
          ),
          findsOneWidget,
        );

        index.hold!.complete();
        index.hold = null;
        await frames(tester, 60);
        expect(fromTop(tester, 'prompt 400'), inInclusiveRange(-1, 40));
        expect(find.byTooltip('Loading earlier messages'), findsNothing);

        for (final want in [300, 200, 90]) {
          await tester.tap(arrow('Previous prompt'));
          await frames(tester, 80);
          expect(fromTop(tester, 'prompt $want'), inInclusiveRange(-1, 40));
        }
        expect(chat.entries.whereType<ChatHole>(), isEmpty);
        await end(tester, chat);
      },
    );

    testWidgets('⌥↑ fills a gap left by a far search jump', (tester) async {
      final (chat, _, index) = await gapped(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await frames(tester, 60);
      expect(index.asked, contains('before u450'));
      expect(fromTop(tester, 'prompt 400'), inInclusiveRange(-1, 40));
      await end(tester, chat);
    });

    testWidgets('a gap read ↑ could not read is said, and ↑ tries again', (
      tester,
    ) async {
      final (chat, _, index) = await gapped(tester);
      index.fails = true;
      await tester.tap(arrow('Previous prompt'));
      await frames(tester);
      expect(
        shownToasts,
        contains('Earlier messages were not read. Try ↑ again.'),
      );
      expect(enabled(tester), isTrue);

      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      index.fails = false;
      await tester.tap(arrow('Previous prompt'));
      await frames(tester, 60);
      expect(fromTop(tester, 'prompt 400'), inInclusiveRange(-1, 40));
      await end(tester, chat);
    });

    testWidgets('a reader who scrolls while ↑ fills a gap is not taken away', (
      tester,
    ) async {
      final (chat, _, index) = await gapped(tester);
      index.hold = Completer<void>();
      await tester.tap(arrow('Previous prompt'));
      await frames(tester);
      await tester.drag(find.byType(AnchoredScrollView), const Offset(0, 100));
      await frames(tester);
      expect(find.byTooltip('Loading earlier messages'), findsNothing);
      final at = list(tester).pixels;
      final askedCount = index.asked.length;
      index.hold!.complete();
      index.hold = null;
      await frames(tester, 40);
      expect(index.asked, hasLength(askedCount));
      expect(list(tester).pixels, closeTo(at, 1));
      await end(tester, chat);
    });

    /// A saved place far back whose page is still being read.
    Future<(AgentChat, _Wire, _Index)> restoringSaved(
      WidgetTester tester,
    ) async {
      big(tester);
      SharedPreferences.setMockInitialValues({
        'sshbox.agent.scroll.b.w.p-main': jsonEncode({
          'bottom': false,
          'id': 'u:u100',
          'offset': 40,
          'said': 40,
          'seen': 'u:u499',
          'sid': _sid,
        }),
      });
      final (chat, wire, index) = await _open(500);
      index
        ..holdOnly = 'jump u100'
        ..hold = Completer<void>();
      await tester.pumpWidget(view(chat));
      wire.tail(500);
      await frames(tester);
      index.holdOnly = null;
      expect(index.asked, ['open', 'jump u100']);
      return (chat, wire, index);
    }

    final savedTakes = <String, (Future<void> Function(WidgetTester), bool)>{
      'drags': (
        (tester) =>
            tester.drag(find.byType(AnchoredScrollView), const Offset(0, -100)),
        true,
      ),
      'presses Page Down': (
        (tester) => tester.sendKeyEvent(LogicalKeyboardKey.pageDown),
        true,
      ),
      'presses Page Up': (
        (tester) => tester.sendKeyEvent(LogicalKeyboardKey.pageUp),
        false,
      ),
    };
    for (final MapEntry(key: how, value: (take, moves)) in savedTakes.entries) {
      testWidgets(
        'a reader who $how while a saved place\'s page is read is not '
        'taken to it',
        (tester) async {
          final (chat, _, index) = await restoringSaved(tester);
          final before = list(tester).pixels;
          await take(tester);
          await frames(tester, 10);
          final at = list(tester).pixels;
          if (moves) expect(at, greaterThan(before + 50));
          await arrive(tester, index);
          expect(list(tester).pixels, closeTo(at, 1));
          expect(msg(100), findsNothing);
          await end(tester, chat);
        },
      );
    }

    for (final MapEntry(key: how, value: take) in sends.entries) {
      testWidgets(
        'a reader who $how while a saved place\'s page is read stays '
        'at the end',
        (tester) async {
          final (chat, wire, index) = await restoringSaved(tester);
          await take(tester);
          await frames(tester, 10);
          await arrive(tester, index);
          expect(msg(100), findsNothing);
          await more(tester, wire);
          expect(msg(519).hitTestable(), findsOneWidget);
          expect(fromEnd(tester), lessThan(1));
          await end(tester, chat);
        },
      );
    }

    testWidgets(
      'a press that moves nothing while a saved place\'s page is read '
      'cancels the restore',
      (tester) async {
        final (chat, _, index) = await restoringSaved(tester);
        final at = list(tester).pixels;
        await tester.tapAt(tester.getCenter(find.byType(AnchoredScrollView)));
        await frames(tester);
        await arrive(tester, index);
        expect(list(tester).pixels, closeTo(at, 1));
        expect(msg(100), findsNothing);
        await end(tester, chat);
      },
    );
  });
}
