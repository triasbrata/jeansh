import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_attach.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/telemetry/app_log.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/db/ai/db_result.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/prompt_pin.dart';

/// One attach as the host's jeansh-agent would carry it: lines in, lines out.
class _Attach {
  final out = StreamController<Uint8List>();
  final written = <Map<String, dynamic>>[];
  bool closed = false;

  CommandChannel get channel => (
    output: out.stream,
    write: (data) {
      for (final line in utf8.decode(data).split('\n')) {
        if (line.trim().isNotEmpty) {
          written.add(jsonDecode(line) as Map<String, dynamic>);
        }
      }
    },
    close: () => closed = true,
  );

  void say(Map<String, dynamic> envelope) =>
      out.add(utf8.encode('${jsonEncode(envelope)}\n'));

  int _seq = 0;
  void ev(Map<String, dynamic> ev) => say({'seq': ++_seq, 'ev': ev});
  void relay(String kind, [Map<String, dynamic> more = const {}]) => say({
    'seq': 0,
    'ev': {'relay': kind, ...more},
  });
  void logged(String kind, [Map<String, dynamic> more = const {}]) =>
      ev({'relay': kind, ...more});

  Future<void> flush() => Future<void>.delayed(Duration.zero);
}

Map<String, dynamic> _text(String t) => {
  'type': 'assistant',
  'message': {
    'role': 'assistant',
    'content': [
      {'type': 'text', 'text': t},
    ],
  },
};

Map<String, dynamic> _canUse(
  String id,
  String tool,
  Map<String, dynamic> input, {
  String? call,
}) => {
  'type': 'control_request',
  'request_id': id,
  'request': {
    'subtype': 'can_use_tool',
    'tool_name': tool,
    'input': input,
    'tool_use_id': ?call,
  },
};

Future<(AgentChat, _Attach, List<String>)> _open({
  AgentHistory? history,
  String? sessionId,
  String? hostKey,
}) async {
  final attach = _Attach();
  final commands = <String>[];
  final chat = AgentChat(
    open: (command) async {
      commands.add(command);
      return attach.channel;
    },
    ws: 'blur',
    tab: 'svc-main',
    device: 'mac',
    history: history,
    sessionId: sessionId,
    hostKey: hostKey,
    reconnectDelay: const Duration(milliseconds: 10),
  );
  await chat.connect();
  attach.relay('attached', {'protocol': 1});
  attach.relay('live', {'upto': 0});
  await attach.flush();
  return (chat, attach, commands);
}

void main() {
  test('a claude started again for a newer version says which, once', () async {
    final (chat, attach, _) = await _open();
    List<String> notices() => [
      for (final n in chat.entries.whereType<ChatNotice>())
        if (!n.failed) n.text,
    ];
    attach.relay('claude_reloaded', {'from': '2.1.357 (Claude Code)'});
    await attach.flush();
    expect(notices(), isEmpty, reason: 'no version, nothing to say');
    expect(chat.claudeVersion, isNull);
    attach.relay('claude_reloaded', {
      'version': '2.1.360\u001b (Claude Code)',
      'from': '2.1.357 (Claude Code)',
    });
    await attach.flush();
    expect(notices(), ['Reloaded for Claude Code 2.1.360']);
    expect(chat.claudeVersion, '2.1.360 (Claude Code)');
    chat.dispose();
  });

  test('a reload somebody asked for is just Reloaded', () async {
    final (chat, attach, _) = await _open();
    attach.relay('claude_reloaded', {
      'version': '2.1.360 (Claude Code)',
      'from': '2.1.360 (Claude Code)',
    });
    attach.relay('claude_reloaded', {'version': '2.1.360', 'from': ''});
    await attach.flush();
    final notices = chat.entries.whereType<ChatNotice>().toList();
    expect([for (final n in notices) n.text], ['Reloaded', 'Reloaded']);
    expect(notices.every((n) => n.reload), isTrue);
    chat.dispose();
  });

  Map<String, Object?> card(
    String phase,
    String state, {
    String? asked,
    int? left,
  }) => {
    'id': 'a',
    'phase': phase,
    'left_ms': ?left,
    'asked': ?asked,
    'items': [
      {
        'id': 'r1',
        'kind': 'shell',
        'label': 'bun\u001b run dev',
        'state': state,
        'reason': 'why',
      },
      'junk',
    ],
  };

  const message =
      '$restoreAskPrefix, which stopped these.\n1. Bash {}\n2. Monitor {}';

  test('a restore is one card kept up to date, and what Claude was asked '
      'is a row of its own, once', () async {
    final now = DateTime(2026, 12, 24, 10);
    chatNow = () => now;
    addTearDown(() => chatNow = DateTime.now);
    final (chat, attach, _) = await _open();
    attach.relay('restore', {'id': 1, 'items': <Object?>[]});
    attach.relay('restore', {'id': 'a'});
    attach.logged('restore', card('counting', 'pending', left: 6000));
    await attach.flush();
    final r = chat.entries.whereType<ChatRestore>().single;
    expect(r.phase, 'counting');
    expect(r.due, now.add(const Duration(seconds: 6)));
    expect(r.items.single.label, 'bun run dev');
    expect(r.items.single.reason, 'why');
    expect(chat.working, isFalse);
    attach.logged('restore', card('asking', 'starting', asked: message));
    attach.logged('restore', card('asking', 'restarted', asked: message));
    await attach.flush();
    expect(chat.entries.whereType<ChatRestore>().single, same(r));
    expect(r.due, isNull);
    expect(r.items.single.state, 'restarted');
    expect(chat.entries.whereType<ChatAsked>().single.count, 2);
    expect(chat.working, isTrue);
    attach.logged('restore', {'id': 'a', 'items': <Object?>[]});
    await attach.flush();
    expect(r.phase, 'done');
    chat.dispose();
  });

  test("each reload's restore card stays right under its Reloaded note in "
      'both arrival orders and across multiple reloads', () async {
    Map<String, Object?> restoreEv(String id, String phase, {String? asked}) =>
        {
          'id': id,
          'phase': phase,
          'asked': ?asked,
          'items': [
            {
              'id': 'r1',
              'kind': 'shell',
              'label': 'bun run dev',
              'state': phase == 'done' ? 'restarted' : 'pending',
            },
          ],
        };

    // Order 1: note first, then card -> note at n, card at n + 1.
    final (first, a1, _) = await _open();
    a1.ev(_text('before'));
    a1.logged('claude_reloaded', {'version': '2.1.360', 'from': '2.1.359'});
    a1.logged('restore', restoreEv('r1', 'counting'));
    await a1.flush();
    final n1 = first.entries.indexWhere((e) => e is ChatNotice && e.reload);
    expect(n1, 1);
    expect(first.entries[n1 + 1], isA<ChatRestore>());
    expect((first.entries[n1 + 1] as ChatRestore).id, 'r1');
    expect(first.idOf(first.entries[n1]), isNotNull);
    first.dispose();

    // Order 2: card first (even updating before note arrives), then note ->
    // note inserted right above card at n, card at n + 1.
    final (second, a2, _) = await _open();
    a2.ev(_text('before'));
    a2.logged('restore', restoreEv('r1', 'counting'));
    a2.logged('restore', restoreEv('r1', 'asking', asked: message));
    a2.logged('claude_reloaded', {'version': '2.1.360', 'from': '2.1.359'});
    await a2.flush();
    final n2 = second.entries.indexWhere((e) => e is ChatNotice && e.reload);
    expect(n2, 1);
    expect(
      (second.entries[n2] as ChatNotice).text,
      'Reloaded for Claude Code 2.1.360',
    );
    expect(second.entries[n2 + 1], isA<ChatRestore>());
    expect((second.entries[n2 + 1] as ChatRestore).id, 'r1');
    expect(second.entries[n2 + 2], isA<ChatAsked>());
    expect(second.idOf(second.entries[n2]), isNotNull);
    second.dispose();

    // Two reloads in one conversation keep their pairs; a reload with nothing
    // to restore shows its note alone.
    final (multi, a3, _) = await _open();
    // Reload 1: note then card.
    a3.logged('started', {'claude_version': '2.1.360'});
    a3.logged('claude_reloaded', {'version': '2.1.360', 'from': '2.1.359'});
    a3.logged('restore', restoreEv('r1', 'done'));
    // Reload 2: card then note.
    a3.logged('started', {'claude_version': '2.1.361'});
    a3.logged('restore', restoreEv('r2', 'counting'));
    a3.logged('claude_reloaded', {'version': '2.1.361', 'from': '2.1.360'});
    // Reload 3: nothing to restore -> note alone.
    a3.logged('started', {'claude_version': '2.1.362'});
    a3.logged('claude_reloaded', {'version': '2.1.362', 'from': '2.1.361'});
    // Reload 4: card then note after an empty reload.
    a3.logged('started', {'claude_version': '2.1.363'});
    a3.logged('restore', restoreEv('r4', 'counting'));
    a3.logged('claude_reloaded', {'version': '2.1.363', 'from': '2.1.362'});
    await a3.flush();

    expect(multi.entries, hasLength(7));
    expect(
      (multi.entries[0] as ChatNotice).text,
      'Reloaded for Claude Code 2.1.360',
    );
    expect((multi.entries[1] as ChatRestore).id, 'r1');
    expect(
      (multi.entries[2] as ChatNotice).text,
      'Reloaded for Claude Code 2.1.361',
    );
    expect((multi.entries[3] as ChatRestore).id, 'r2');
    expect(
      (multi.entries[4] as ChatNotice).text,
      'Reloaded for Claude Code 2.1.362',
    );
    expect(
      (multi.entries[5] as ChatNotice).text,
      'Reloaded for Claude Code 2.1.363',
    );
    expect((multi.entries[6] as ChatRestore).id, 'r4');
    multi.dispose();
  });

  test('a pick of the default names no model until a turn does, live or '
      'from the state of a tail', () async {
    Map<String, dynamic> init(String model) => {
      'type': 'system',
      'subtype': 'init',
      'model': model,
    };
    final (chat, attach, _) = await _open();
    attach.ev(init('claude-opus-5-5'));
    attach.logged('settings_changed', {'model': 'default'});
    await attach.flush();
    expect(chat.modelId, 'default');
    attach.ev(init('claude-sonnet-5-6'));
    await attach.flush();
    expect(chat.modelId, 'claude-sonnet-5-6');
    expect(chat.modelAlias, 'default');

    // The banner of a tail keeps the pick and leaves the old model out.
    attach.relay('state', {
      'init': init('claude-opus-5-5'),
      'settings': {'model': 'default'},
    });
    await attach.flush();
    expect(chat.modelId, 'default');
    attach.relay('state', {
      'init': init('claude-opus-5-5'),
      'settings': {'model': 'default'},
      'model': 'claude-sonnet-5-6',
    });
    await attach.flush();
    expect(chat.modelId, 'claude-sonnet-5-6');
    chat.dispose();
  });

  test('cancelling says which item, or none for all', () async {
    final (chat, attach, _) = await _open();
    final before = attach.written.length;
    expect(chat.cancelRestore('r2'), isTrue);
    expect(chat.cancelRestore(), isTrue);
    expect(attach.written.skip(before).toList(), [
      {'type': 'jeansh_restore_cancel', 'item': 'r2'},
      {'type': 'jeansh_restore_cancel'},
    ]);
    chat.dispose();
  });

  test("the message the relay sent is never the user's bubble", () async {
    final (chat, attach, _) = await _open();
    for (final content in <Object>[
      message,
      [
        {'type': 'text', 'text': message},
      ],
    ]) {
      attach.logged('user', {
        'message': {
          'type': 'user',
          'message': {'role': 'user', 'content': content},
        },
      });
    }
    await attach.flush();
    expect(chat.entries.whereType<ChatSaid>(), isEmpty);
    expect(chat.entries.whereType<ChatAsked>().length, 2);
    chat.dispose();
  });

  test('a call a Stop cut short is not offered Allow and retry; a call '
      'refused is', () async {
    final out = StreamController<Uint8List>();
    final chat = AgentChat(
      open: (_) async => (output: out.stream, write: (_) {}, close: () {}),
      ws: 'w',
      tab: 't',
      device: 'mac',
    );
    await chat.connect();
    var seq = 0;
    Future<void> ev(Map<String, dynamic> e) async {
      out.add(utf8.encode('${jsonEncode({'seq': ++seq, 'ev': e})}\n'));
      await pumpEventQueue();
    }

    Future<void> call(String id) => ev({
      'type': 'assistant',
      'message': {
        'role': 'assistant',
        'content': [
          {
            'type': 'tool_use',
            'id': id,
            'name': 'Bash',
            'input': {'command': 'make'},
          },
        ],
      },
    });
    Future<void> refused(String id) => ev({
      'type': 'user',
      'message': {
        'role': 'user',
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': id,
            'is_error': true,
            'content':
                "The user doesn't want to proceed with this tool use. The "
                'tool use was rejected.',
          },
        ],
      },
    });
    await call('a');
    await refused('a');
    await call('b');
    await refused('b');
    await ev({
      'type': 'user',
      'message': {
        'role': 'user',
        'content': [
          {
            'type': 'text',
            'text': '[Request interrupted by user for tool use]',
          },
        ],
      },
    });
    final runs = chat.entries.whereType<ChatToolRun>().toList();
    expect([for (final r in runs) r.denied], [true, false]);
    chat.dispose();
  });

  test('a turn stopped before is a note in the history read from the '
      'transcript, not something the user said', () async {
    final chat = AgentChat(
      open: (_) => Completer<Never>().future,
      ws: 'w',
      tab: 't',
      device: 'mac',
      sessionId: 's',
      history: (_) async => [
        jsonEncode({
          'type': 'user',
          'uuid': 'u1',
          'message': {'role': 'user', 'content': 'count to ten'},
        }),
        jsonEncode({
          'type': 'user',
          'uuid': 'u2',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': '[Request interrupted by user]'},
            ],
          },
        }),
      ],
    );
    expect(await chat.reveal('u1'), isTrue);
    expect(
      [for (final e in chat.entries.whereType<ChatSaid>()) e.text],
      ['count to ten'],
    );
    expect(
      chat.entries.whereType<ChatNotice>().map((n) => n.text),
      contains('Interrupted'),
    );
    chat.dispose();
  });

  group("jeansh-agent's own messages", () {
    const lines = [
      '[jeansh] job a1 finished, exit 0, log /tmp/a1.output',
      '[jeansh] job a2 finished, exit 3, log /tmp/a2.output$relayNote',
      '[jeansh] job a3 was stopped by the user, exit 143, log /tmp/a3$relayNote',
      '[jeansh] job a4 ended without a result, log /tmp/a4.output',
      '[jeansh] the wakeup you scheduled is due.$relayNote',
    ];
    const rows = [
      'Background command finished',
      'Background command finished (exit 3)',
      'Background command stopped (exit 143)',
      'Background command ended without a result',
      'Scheduled wakeup',
    ];
    const mention = 'why [jeansh] job a1 finished, exit 0, log /x?';
    const wakeup =
        '[jeansh] the wakeup you scheduled is due.$relayNote\n'
        'check the deploy\nand say';
    // Without the note no helper sent words under the line: typed, then.
    const typed = '[jeansh] the wakeup you scheduled is due.\nis this you?';
    Map<String, dynamic> line(String content) => {
      'type': 'user',
      'message': {'role': 'user', 'content': content},
    };
    Map<String, dynamic> relayed(String content, {String by = 'jeansh'}) => {
      'by': by,
      'message': line(content),
    };
    List<String> users(AgentChat chat) => [
      for (final e in chat.entries.whereType<ChatSaid>())
        if (e.mine) e.text,
    ];
    List<String> notices(AgentChat chat) => [
      for (final n in chat.entries.whereType<ChatNotice>()) n.text,
    ];
    void expectNobodys(AgentChat chat) {
      expect(users(chat), isEmpty);
      // Nor a title, nor anything ↑ would bring back.
      expect(chat.firstSaid, isNull);
      expect(chat.entries.map(promptOf).nonNulls, isEmpty);
    }

    test('live: joined, one row each, and not what was sent last', () async {
      final (chat, attach, _) = await _open();
      attach.logged('user', relayed(lines.join('\n')));
      attach.logged('user', relayed(wakeup));
      // An older helper sends a wakeup's prompt bare: only `by` tells.
      attach.logged('user', relayed('check the deploy'));
      await attach.flush();
      expect(notices(chat), [...rows, 'Scheduled wakeup', 'Scheduled wakeup']);
      expectNobodys(chat);
      expect(chat.lastSent, isNull);
      final details = chat.entries.whereType<ChatNotice>().map(
        (n) => n.details,
      );
      expect(details.first, '/tmp/a1.output');
      expect(details.skip(rows.length), [
        'check the deploy\nand say',
        'check the deploy',
      ]);
      chat.dispose();
    });

    test('after a reattach: the log replayed', () async {
      final (chat, attach, _) = await _open();
      attach.relay('attached', {'protocol': 1});
      for (final l in [...lines, wakeup]) {
        attach.logged('user', relayed(l));
      }
      attach.relay('live', {'upto': lines.length + 1});
      await attach.flush();
      expect(notices(chat), [...rows, 'Scheduled wakeup']);
      expectNobodys(chat);
      chat.dispose();
    });

    test('from a transcript, by the shape of the lines alone', () async {
      final chat = AgentChat(
        open: (_) => Completer<Never>().future,
        ws: 'w',
        tab: 't',
        device: 'mac',
        sessionId: 's',
        history: (_) async => [
          jsonEncode({...line(lines.join('\n')), 'uuid': 'u1'}),
          jsonEncode({
            'type': 'user',
            'uuid': 'u2',
            'message': {
              'role': 'user',
              'content': [
                {'type': 'text', 'text': lines.first},
              ],
            },
          }),
          jsonEncode({...line(mention), 'uuid': 'u3'}),
          jsonEncode({...line('[jeansh] is this you?'), 'uuid': 'u4'}),
          jsonEncode({...line(wakeup), 'uuid': 'u5'}),
          jsonEncode({...line(typed), 'uuid': 'u6'}),
        ],
      );
      expect(await chat.reveal('u1'), isTrue);
      expect(notices(chat).where(rows.contains), [
        ...rows,
        rows.first,
        'Scheduled wakeup',
      ]);
      expect(users(chat), [mention, '[jeansh] is this you?', typed]);
      chat.dispose();
    });

    test('what another device typed stays its message, whatever it reads, '
        'and a mention is a message', () async {
      final (chat, attach, _) = await _open();
      attach.logged('user', relayed(lines.first, by: 'phone'));
      attach.logged('user', relayed(mention, by: 'mac'));
      await attach.flush();
      expect(users(chat), [lines.first, mention]);
      expect(chat.lastSent, mention);
      chat.dispose();
    });
  });

  test(
    'it attaches from the start, then from after the last seq seen',
    () async {
      final (chat, attach, commands) = await _open();
      expect(
        commands.single,
        contains("--ws 'blur' --tab 'svc-main' --from 0"),
      );
      expect(commands.single, contains("--label 'mac'"));
      attach.ev(_text('hello'));
      attach.ev(_text('again'));
      await attach.flush();
      expect(chat.lastSeq, 2);
      // The attach drops; it comes back from seq 3.
      await attach.out.close();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(commands.length, greaterThanOrEqualTo(2));
      expect(commands[1], contains('--from 3'));
      chat.dispose();
    },
  );

  test('Claude\'s text and the user\'s messages (from any device) become the '
      'chat\'s entries; a tool call and its result are one row', () async {
    final (chat, a, _) = await _open();
    a.logged('user', {
      'by': 'tablet',
      'message': {
        'type': 'user',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'run the tests'},
          ],
        },
      },
    });
    a.ev(_text('# Plan\n\n| a | b |\n|---|---|\n| 1 | 2 |'));
    a.ev({
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'tool_use',
            'id': 't1',
            'name': 'Bash',
            'input': {'command': 'cargo test'},
          },
        ],
      },
    });
    a.ev({
      'type': 'user',
      'message': {
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': 't1',
            'content': '38 passed',
            'is_error': false,
          },
        ],
      },
    });
    await a.flush();
    final e = chat.entries;
    expect(e, hasLength(3));
    expect((e[0] as ChatSaid).mine, isTrue);
    expect((e[0] as ChatSaid).text, 'run the tests');
    expect((e[1] as ChatSaid).text, startsWith('# Plan'));
    final run = e[2] as ChatToolRun;
    expect(run.summary, 'cargo test');
    expect(run.result, '38 passed');
    expect(run.failed, isFalse);
    expect(chat.working, isTrue);
    a.ev({'type': 'result', 'subtype': 'success', 'is_error': false});
    await a.flush();
    expect(chat.working, isFalse);
    chat.dispose();
  });

  test('send writes the user line only while attached', () async {
    final attach = _Attach();
    final chat = AgentChat(
      open: (_) async => attach.channel,
      ws: 'w',
      tab: 't',
      device: 'd',
    );
    expect(chat.send('too early'), isFalse);
    await chat.connect();
    attach.relay('live');
    await attach.flush();
    expect(chat.send('  hello  '), isTrue);
    expect(chat.send('   '), isFalse);
    expect(attach.written, hasLength(1));
    final line = attach.written.single;
    expect(line['type'], 'user');
    expect(line['message']['content'], 'hello');
    chat.dispose();
  });

  test('a message with a picture is image blocks ahead of its text, and the '
      'echo shows it with its picture; one with the bytes left out keeps its place', () async {
    final (chat, a, _) = await _open();
    final img = AttachedImage(
      name: 'a.png',
      mediaType: 'image/png',
      bytes: Uint8List.fromList(base64Decode(_onePixel)),
    );
    expect(chat.sendWith('what is this?', [img]), isTrue);
    expect(chat.sendWith('', [img]), isTrue, reason: 'a picture alone');
    final content = (a.written.first['message'] as Map)['content'] as List;
    expect((content[0] as Map)['type'], 'image');
    expect(((content[0] as Map)['source'] as Map)['data'], _onePixel);
    expect((content[1] as Map)['text'], 'what is this?');
    expect(((a.written.last['message'] as Map)['content'] as List).length, 1);
    // The relay's echo of the first, as the log holds it.
    a.logged('user', {'by': 'mac', 'message': a.written.first});
    // And one whose pictures the relay left out of a message too big.
    a.logged('user', {
      'by': 'mac',
      'message': {
        'type': 'user',
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': 'image/png',
                'data': '',
                'omitted': true,
              },
            },
            {'type': 'text', 'text': 'and this'},
          ],
        },
      },
    });
    await a.flush();
    final said = chat.entries.whereType<ChatSaid>().toList();
    expect(said.length, 2);
    expect(said[0].text, 'what is this?');
    expect(said[0].pictures.length, 1);
    expect(said[0].pictures.single.bytes, isNotEmpty);
    expect(said[1].text, 'and this');
    // Kept, with neither bytes nor a name to fetch it by: a lost one.
    expect(said[1].pictures.single.bytes, isNull);
    expect(said[1].pictures.single.ref, isNull);
    chat.dispose();
  });

  group('the permission card', () {
    Future<(AgentChat, _Attach, ChatPermissionRequest)> ask() async {
      final (chat, a, _) = await _open();
      a.ev(_canUse('r1', 'Bash', {'command': 'git push'}, call: 'c1'));
      await a.flush();
      final card = chat.entries.single as ChatPermissionRequest;
      return (chat, a, card);
    }

    test(
      'Allow writes one control_response with the call\'s own input, once',
      () async {
        final (chat, a, card) = await ask();
        expect(card.tool, 'Bash');
        expect(card.pending, isTrue);
        expect(chat.allow(card), isTrue);
        // Every other press is refused and writes nothing.
        expect(chat.allow(card), isFalse);
        expect(chat.deny(card), isFalse);
        expect(a.written, hasLength(1));
        final r = a.written.single['response'] as Map;
        expect(a.written.single['type'], 'control_response');
        expect(r['request_id'], 'r1');
        expect(r['response'], {
          'behavior': 'allow',
          'updatedInput': {'command': 'git push'},
        });
        expect(card.state, PermissionState.allowed);
        chat.dispose();
      },
    );

    test('Deny writes one deny with a message, once', () async {
      final (chat, a, card) = await ask();
      expect(chat.deny(card), isTrue);
      expect(chat.deny(card), isFalse);
      expect(chat.allow(card), isFalse);
      expect(a.written, hasLength(1));
      final resp = (a.written.single['response'] as Map)['response'] as Map;
      expect(resp['behavior'], 'deny');
      expect(resp['message'], isNotEmpty);
      expect(card.state, PermissionState.denied);
      chat.dispose();
    });

    test('answered from another device closes it, and no answer is written '
        'afterwards', () async {
      final (chat, a, card) = await ask();
      a.logged('answered', {'request_id': 'r1', 'by': 'tablet'});
      await a.flush();
      expect(card.state, PermissionState.answeredElsewhere);
      expect(card.answeredBy, 'tablet');
      expect(chat.allow(card), isFalse);
      expect(chat.deny(card), isFalse);
      expect(a.written, isEmpty);
      chat.dispose();
    });

    test(
      'our answer that lost the race says another device answered',
      () async {
        final (chat, a, card) = await ask();
        chat.allow(card);
        a.relay('dropped_answer', {'request_id': 'r1'});
        await a.flush();
        expect(card.state, PermissionState.answeredElsewhere);
        expect(a.written, hasLength(1));
        chat.dispose();
      },
    );

    test('replayed with its answer, the card is closed from the start; a '
        'restart or exit withdraws one still open', () async {
      final (chat, a, _) = await _open();
      a.ev(_canUse('old', 'Bash', {'command': 'ls'}));
      a.logged('answered', {'request_id': 'old', 'by': 'mac'});
      a.ev(_canUse('open', 'Edit', {'file_path': '/x'}));
      await a.flush();
      final cards = chat.entries.whereType<ChatPermissionRequest>().toList();
      expect(cards[0].pending, isFalse);
      expect(cards[1].pending, isTrue);
      a.logged('started', {'pid': 1, 'session_id': 's', 'resumed': true});
      await a.flush();
      expect(cards[1].state, PermissionState.withdrawn);
      expect(chat.allow(cards[1]), isFalse);
      chat.dispose();
    });

    test('Claude withdrawing the request closes the card', () async {
      final (chat, a, card) = await ask();
      a.ev({'type': 'control_cancel_request', 'request_id': 'r1'});
      await a.flush();
      expect(card.state, PermissionState.withdrawn);
      expect(chat.allow(card), isFalse);
      chat.dispose();
    });
  });

  group('a question Claude asks', () {
    final input = {
      'questions': [
        {
          'question': 'Which colour?',
          'header': 'Colour',
          'multiSelect': false,
          'options': [
            {'label': 'Blue', 'description': 'cool'},
            {'label': 'Red', 'description': 'warm'},
          ],
        },
      ],
    };

    test('is answered once with the answers added to its own input', () async {
      final (chat, a, _) = await _open();
      a.ev(_canUse('q1', 'AskUserQuestion', input, call: 'c9'));
      await a.flush();
      final q = chat.entries.single as ChatQuestion;
      expect(q.ask.answerable, isTrue);
      expect(chat.answerAsk(q.ask, {'Which colour?': 'Blue'}), isTrue);
      expect(chat.answerAsk(q.ask, {'Which colour?': 'Red'}), isFalse);
      expect(a.written, hasLength(1));
      final resp = (a.written.single['response'] as Map)['response'] as Map;
      expect(resp['behavior'], 'allow');
      expect(resp['updatedInput']['answers'], {'Which colour?': 'Blue'});
      chat.dispose();
    });

    test('answered on another device closes it with its name', () async {
      final (chat, a, _) = await _open();
      a.ev(_canUse('q1', 'AskUserQuestion', input, call: 'c9'));
      a.logged('answered', {'request_id': 'q1', 'by': 'tablet'});
      await a.flush();
      final q = chat.entries.single as ChatQuestion;
      expect(q.ask.answerable, isFalse);
      expect(chat.askHint(q.ask), 'Answered on tablet.');
      expect(chat.answerAsk(q.ask, {'Which colour?': 'Blue'}), isFalse);
      expect(a.written, isEmpty);
      chat.dispose();
    });
  });

  test(
    'a turn another Claude session started says so, once, after it',
    () async {
      final (chat, a, _) = await _open();
      a.ev(_text('peer: ping'));
      a.ev({
        'type': 'result',
        'subtype': 'success',
        'result': 'peer: ping',
        'origin': {'kind': 'peer', 'name': 'ann'},
      });
      await a.flush();
      final notices = chat.entries.whereType<ChatNotice>().toList();
      expect(notices, hasLength(1));
      expect(notices.single.text, contains('message from ann'));
      expect(notices.single.failed, isFalse);
      expect(chat.entries.last, same(notices.single));
      // A turn of the user's own, and one with no name, say what they are.
      a.ev({
        'type': 'result',
        'subtype': 'success',
        'result': 'x',
        'origin': {'kind': 'user'},
      });
      a.ev({
        'type': 'result',
        'subtype': 'success',
        'result': 'y',
        'origin': {'kind': 'peer'},
      });
      await a.flush();
      final all = chat.entries.whereType<ChatNotice>().map((n) => n.text);
      expect(all, hasLength(2));
      expect(all.last, 'Answered a message from another Claude session.');
      chat.dispose();
    },
  );

  test('sleeping, waking and started set the state a tab shows', () async {
    final (chat, a, _) = await _open();
    a.logged('sleeping');
    await a.flush();
    expect(chat.sleep, 'sleeping');
    expect(chat.working, isFalse);
    a.logged('waking');
    await a.flush();
    expect(chat.sleep, 'waking');
    a.logged('started', {'pid': 2, 'resumed': true});
    await a.flush();
    expect(chat.sleep, isNull);
    a.logged('waking');
    a.logged('user', {
      'message': {
        'type': 'user',
        'message': {'role': 'user', 'content': 'hi'},
      },
    });
    a.logged('started', {'pid': 3, 'resumed': true, 'waking': true});
    await a.flush();
    expect(chat.sleep, 'waking');
    expect(chat.working, isTrue);
    a.logged('running');
    await a.flush();
    expect(chat.sleep, isNull);
    expect(chat.working, isTrue);
    a.logged('exited', {'code': 0});
    await a.flush();
    expect((chat.entries.last as ChatNotice).text, contains('exited'));
    chat.dispose();
  });

  test('a gap reads the Claude transcript, drops the replay\'s content and '
      'keeps what comes live after it', () async {
    final asked = <String>[];
    final transcript = [
      jsonEncode({
        'type': 'user',
        'message': {'role': 'user', 'content': 'from the transcript'},
      }),
      jsonEncode({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': 'old answer'},
          ],
        },
      }),
      jsonEncode({
        'type': 'assistant',
        'isSidechain': true,
        'message': {
          'content': [
            {'type': 'text', 'text': 'a sub-agent\'s'},
          ],
        },
      }),
    ];
    final attach = _Attach();
    final chat = AgentChat(
      open: (_) async => attach.channel,
      ws: 'w',
      tab: 't',
      device: 'd',
      sessionId: 'sess-1',
      history: (id) async {
        asked.add(id);
        return transcript;
      },
    );
    await chat.connect();
    attach.relay('attached');
    attach.relay('gap', {'requested': 1, 'first_seq': 500});
    attach.ev(_text('replayed, also in the transcript'));
    attach.relay('live', {'upto': 600});
    attach.ev(_text('brand new'));
    await attach.flush();
    await attach.flush();
    expect(asked, ['sess-1']);
    final texts = [
      for (final e in chat.entries)
        if (e is ChatSaid) e.text,
    ];
    expect(texts, ['from the transcript', 'old answer', 'brand new']);
    chat.dispose();
  });

  group('after a gap', () {
    Map<String, dynamic> said(String text, String uuid) => {
      'type': 'assistant',
      'uuid': uuid,
      'message': {
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    };

    /// A reloaded agent's view: a new chat, whose log begins past the start.
    Future<(AgentChat, _Attach)> reloaded(
      AgentHistory history, {
      List<Map<String, dynamic>> replay = const [],
    }) async {
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'd',
        sessionId: 'sess-1',
        history: history,
        reconnectDelay: const Duration(milliseconds: 1),
      );
      await chat.connect();
      attach.relay('attached');
      attach.relay('gap', {'requested': 0, 'first_seq': 500});
      for (final ev in replay) {
        attach.ev(ev);
      }
      attach.relay('live', {'upto': 600});
      // Every outcome of the read leaves a note; a busy machine takes a while
      // over the three tries.
      for (
        var i = 0;
        i < 500 && !chat.entries.any((e) => e is ChatNotice);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await attach.flush();
      return (chat, attach);
    }

    List<String> texts(AgentChat chat) => [
      for (final e in chat.entries)
        if (e is ChatSaid) e.text else if (e is ChatNotice) '(${e.text})',
    ];

    Future<List<String>> lines(List<Map<String, dynamic>> all) async => [
      for (final e in all) jsonEncode(e),
    ];

    test('a transcript that goes back further than the log is shown above '
        'it, each message once', () async {
      final (chat, _) = await reloaded(
        (_) =>
            lines([said('one', 'u1'), said('two', 'u2'), said('three', 'u3')]),
        replay: [said('three', 'u3')],
      );
      expect(texts(chat), [
        'one',
        'two',
        '(Earlier output is read from the Claude transcript.)',
        'three',
      ]);
      chat.dispose();
    });

    test('a log that goes back further than the transcript is kept', () async {
      final (chat, _) = await reloaded(
        (_) => lines([said('three', 'u3')]),
        replay: [said('one', 'u1'), said('two', 'u2'), said('three', 'u3')],
      );
      expect(texts(chat), [
        '(Earlier output is no longer kept on the host.)',
        'one',
        'two',
        'three',
      ]);
      chat.dispose();
    });

    test('a transcript that cannot be read leaves the conversation on show, '
        'and Retry reads it', () async {
      var fail = true;
      var reads = 0;
      final (chat, _) = await reloaded((_) async {
        reads++;
        if (fail) throw Exception('no channel');
        return lines([said('one', 'u1'), said('two', 'u2')]);
      }, replay: [said('two', 'u2')]);
      expect(reads, 3);
      expect(
        appLog.current,
        contains('agent chat t: history not read: Exception: no channel'),
      );
      expect(texts(chat), [
        '(Earlier turns could not be read from the Claude transcript.)',
        'two',
      ]);
      fail = false;
      final notice = chat.entries.whereType<ChatNotice>().single;
      await notice.retry!();
      expect(texts(chat), [
        'one',
        '(Earlier output is read from the Claude transcript.)',
        'two',
      ]);
      chat.dispose();
    });

    test('a read that fails once is tried again by itself', () async {
      var reads = 0;
      final (chat, _) = await reloaded((_) async {
        if (reads++ == 0) throw Exception('no channel');
        return lines([said('one', 'u1')]);
      });
      expect(texts(chat), [
        'one',
        '(Earlier output is read from the Claude transcript.)',
      ]);
      chat.dispose();
    });

    test('a transcript with nothing in it leaves the log on show', () async {
      final (chat, _) = await reloaded(
        (_) async => const [],
        replay: [said('two', 'u2')],
      );
      expect(texts(chat), [
        '(Earlier output is no longer kept on the host.)',
        'two',
      ]);
      chat.dispose();
    });

    test('a card still waiting is not lost under the transcript', () async {
      final (chat, _) = await reloaded(
        (_) => lines([said('one', 'u1'), said('two', 'u2')]),
        replay: [
          _canUse('r-1', 'Bash', {'command': 'ls'}),
        ],
      );
      expect(
        chat.entries.whereType<ChatPermissionRequest>().single.pending,
        isTrue,
      );
      expect(texts(chat).first, 'one');
      chat.dispose();
    });

    test('what arrives while the transcript is still being read stays, '
        'once', () async {
      final read = Completer<List<String>>();
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'd',
        sessionId: 'sess-1',
        history: (_) => read.future,
      );
      await chat.connect();
      attach.relay('attached');
      attach.relay('gap', {'requested': 0, 'first_seq': 500});
      attach.relay('live', {'upto': 600});
      attach.ev(said('two', 'u2'));
      attach.ev(said('three', 'u3'));
      await attach.flush();
      // The transcript was read after two was written, before three.
      read.complete(await lines([said('one', 'u1'), said('two', 'u2')]));
      await attach.flush();
      expect(texts(chat), [
        'one',
        '(Earlier output is read from the Claude transcript.)',
        'two',
        'three',
      ]);
      chat.dispose();
    });

    test('a gap met on reattaching keeps what was on show before it', () async {
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'd',
        sessionId: 'sess-1',
        history: (_) =>
            lines([said('two', 'u2'), said('three', 'u3'), said('four', 'u4')]),
      );
      await chat.connect();
      attach.relay('attached');
      attach.ev(said('one', 'u1'));
      attach.ev(said('two', 'u2'));
      attach.relay('live', {'upto': 2});
      // The log turned over while away: three is in no replay any more.
      attach.relay('attached');
      attach.relay('gap', {'requested': 3, 'first_seq': 500});
      attach.ev(said('four', 'u4'));
      attach.relay('live', {'upto': 600});
      await attach.flush();
      await attach.flush();
      expect(texts(chat), [
        'one',
        '(Earlier output is read from the Claude transcript.)',
        'two',
        'three',
        'four',
      ]);
      chat.dispose();
    });
  });

  test('an attach that fails for good says so and does not retry', () async {
    final attach = _Attach();
    var opens = 0;
    final chat = AgentChat(
      open: (_) async {
        opens++;
        return attach.channel;
      },
      ws: 'w',
      tab: 't',
      device: 'd',
      reconnectDelay: const Duration(milliseconds: 5),
    );
    await chat.connect();
    attach.out.add(
      utf8.encode(
        '${jsonEncode({'error': 'attach: agent w/t is not running'})}\n',
      ),
    );
    await attach.out.close();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(chat.link, AgentLink.closed);
    expect(opens, 1);
    expect((chat.entries.last as ChatNotice).failed, isTrue);
    chat.dispose();
  });

  test('what Claude reports of the session is kept for the composer: the '
      'model and mode, the context, the cost and tokens, the limits — and '
      'nothing it did not say', () async {
    final (chat, a, _) = await _open();
    expect(chat.context, isNull);
    expect(chat.costUsd, isNull);
    expect(chat.quota, isNull);
    expect(chat.permission, isNull);
    a.ev({
      'type': 'system',
      'subtype': 'init',
      'model': 'claude-opus-5-5',
      'permissionMode': 'plan',
    });
    a.ev({
      'type': 'assistant',
      'message': {
        'role': 'assistant',
        'model': 'claude-opus-5-5',
        'usage': {'input_tokens': 1, 'cache_read_input_tokens': 55999},
        'content': [
          {'type': 'text', 'text': 'ok'},
        ],
      },
    });
    a.ev({
      'type': 'rate_limit_event',
      'rate_limit_info': {
        'status': 'allowed',
        'unifiedWindows': {
          'five_hour': {'utilization': 0.9, 'resetsAt': 1797083400},
        },
      },
    });
    a.ev({
      'type': 'result',
      'subtype': 'success',
      'total_cost_usd': 0.42,
      'usage': {'input_tokens': 5, 'output_tokens': 7},
      'modelUsage': {
        'claude-opus-5-5': {'contextWindow': 1000000},
      },
    });
    a.ev({
      'type': 'system',
      'subtype': 'status',
      'permissionMode': 'bypassPermissions',
    });
    await a.flush();
    expect(chat.modelId, 'claude-opus-5-5');
    expect(chat.permission, ChatPermission.bypass);
    expect(chat.context!.tokens, 56000);
    expect(chat.context!.window, 1000000);
    expect(chat.costUsd, 0.42);
    expect(chat.tokensIn, 5);
    expect(chat.tokensOut, 7);
    expect(chat.quota!.windows.single.percent.round(), 90);
    chat.dispose();
  });

  test('a change of mode, model or effort goes to the relay as a control '
      'request with this device\'s id, and what the relay announces is '
      'kept for every device', () async {
    final (chat, a, _) = await _open();
    expect(chat.canChange, isTrue);
    expect(chat.setPermission(ChatPermission.plan), isTrue);
    expect(chat.setModel('haiku'), isTrue);
    expect(chat.setEffort('xhigh'), isTrue);
    // Not a model this app offers, not a level it knows: nothing is sent.
    expect(chat.setModel('x; touch pwned'), isFalse);
    expect(chat.setModel('--resume'), isFalse);
    expect(chat.setEffort('turbo'), isFalse);
    expect(a.written.map((l) => l['request']), [
      {'subtype': 'set_permission_mode', 'mode': 'plan'},
      {'subtype': 'set_model', 'model': 'haiku'},
      {
        'subtype': 'apply_flag_settings',
        'settings': {'effortLevel': 'xhigh'},
      },
    ]);
    final ids = a.written.map((l) => l['request_id'] as String).toList();
    expect(ids.toSet(), hasLength(3));
    expect(ids.every((id) => id.startsWith('jeansh-mac-')), isTrue);

    // Another device's change reaches this one through the log.
    a.logged('settings_changed', {'by': 'tablet', 'model': 'sonnet'});
    a.logged('settings_changed', {
      'by': 'tablet',
      'permission_mode': 'auto',
      'effort': 'low',
    });
    await a.flush();
    expect(chat.modelAlias, 'sonnet');
    expect(chat.effort, 'low');
    expect(chat.permission, ChatPermission.auto);
    chat.dispose();
  });

  test(
    'Bypass is the relay\'s own restart line, never a live request',
    () async {
      final (chat, a, _) = await _open();
      expect(chat.setPermission(ChatPermission.bypass), isTrue);
      expect(a.written.single, {
        'type': 'jeansh_restart',
        'permission_mode': 'bypassPermissions',
      });
      chat.dispose();
    },
  );

  test('a change Claude refuses is said, and one it takes is not', () async {
    final (chat, a, _) = await _open();
    chat.setPermission(ChatPermission.auto);
    chat.setEffort('high');
    final ids = a.written.map((l) => l['request_id'] as String).toList();
    a.ev({
      'type': 'control_response',
      'response': {
        'subtype': 'error',
        'request_id': ids[0],
        'error': 'Cannot set permission mode to auto',
      },
    });
    a.ev({
      'type': 'control_response',
      'response': {'subtype': 'success', 'request_id': ids[1]},
    });
    await a.flush();
    final notices = chat.entries.whereType<ChatNotice>().toList();
    expect(notices, hasLength(1));
    expect(
      notices.single.text,
      'The mode was not changed: Cannot set permission mode to auto',
    );
    expect(notices.single.failed, isTrue);
    expect(chat.permission, isNull);
    chat.dispose();
  });

  test('a rejected change from the relay is a notice', () async {
    final (chat, a, _) = await _open();
    a.relay('rejected', {'reason': 'a turn is in progress'});
    await a.flush();
    expect(chat.entries.last, isA<ChatNotice>());
    chat.dispose();
  });

  test('nothing can be changed while the attach is down', () async {
    final attach = _Attach();
    final chat = AgentChat(
      open: (_) async => attach.channel,
      ws: 'blur',
      tab: 'svc-main',
      device: 'mac',
      reconnectDelay: const Duration(days: 1),
    );
    expect(chat.canChange, isFalse);
    chat.dispose();
  });
  test('a restart that waits for tasks says so once, and is done when the '
      'agent restarts', () async {
    final (chat, attach, _) = await _open();
    attach.logged('restart_deferred', {
      'permission_mode': 'plan',
      'tasks': 1,
      'scheduled': 1,
      'waiting_for': 'background tasks are running',
    });
    await attach.flush();
    expect(chat.restartWaiting, 'applies after 2 tasks finish');
    final notes = chat.entries.whereType<ChatNotice>().toList();
    expect(
      notes.single.text,
      'The restart to Plan applies after 2 tasks finish.',
    );
    // The same again, as a device that attaches later is told: not twice.
    attach.relay('restart_deferred', {
      'permission_mode': 'plan',
      'tasks': 1,
      'scheduled': 1,
    });
    await attach.flush();
    expect(chat.entries.whereType<ChatNotice>().length, 1);
    attach.logged('restarted', {'permission_mode': 'plan'});
    await attach.flush();
    expect(chat.restartWaiting, isNull);
    chat.dispose();
  });

  group('the models, the recommended effort and Ultracode (#1174)', () {
    Map<String, dynamic> applied({
      bool ultracode = false,
      bool available = true,
      String? requestId,
    }) => {
      'model': 'claude-opus-5-6',
      'effort': 'medium',
      'recommended': 'medium',
      'ultracode': ultracode,
      'ultracode_available': available,
      'request_id': ?requestId,
    };

    List<String> notices(AgentChat chat) => [
      for (final n in chat.entries.whereType<ChatNotice>()) n.text,
    ];

    test('a pick on a sleeping agent is what the chat holds, and a refused '
        'one goes back', () async {
      final (chat, a, _) = await _open();
      addTearDown(chat.dispose);
      a.logged('claude_applied', applied());
      a.logged('sleeping');
      await a.flush();
      // The relay keeps each pick and says what is now to be expected.
      expect(chat.setModel('haiku'), isTrue);
      a.logged('settings_changed', {'by': 'mac', 'model': 'haiku'});
      expect(chat.setEffort('high'), isTrue);
      a.logged('settings_changed', {'by': 'mac', 'effort': 'high'});
      expect(chat.setUltracode(true), isTrue);
      a.logged('settings_changed', {'by': 'mac', 'ultracode': true});
      a.logged('claude_applied', {
        'effort': 'high',
        'ultracode': true,
        'ultracode_available': true,
      });
      await a.flush();
      expect(chat.pickedModel, 'haiku');
      expect(chat.effort, 'high');
      expect(chat.appliedEffort, 'high');
      expect(chat.recommendedEffort, isNull);
      expect(chat.ultracode, isTrue);
      expect(notices(chat), isEmpty);
      // The wake: Claude takes the effort and refuses the model.
      a.logged('waking');
      a.logged('started', {'pid': 2});
      a.logged('rejected', {'reason': 'The model was not changed: no'});
      a.logged('settings_changed', {'by': 'jeansh', 'model': 'default'});
      a.logged('claude_applied', applied());
      await a.flush();
      expect(chat.pickedModel, isNull);
      expect(chat.effort, 'high');
      expect(chat.ultracode, isFalse);
      expect(notices(chat), ['The model was not changed: no']);
    });

    test('a helper too old to keep a pick is answered plainly', () async {
      final (chat, a, _) = await _open();
      addTearDown(chat.dispose);
      a.logged('claude_applied', applied());
      await a.flush();
      for (final (pick, state, what) in [
        (() => chat.setModel('haiku'), 'sleeping', 'model'),
        (() => chat.setEffort('high'), 'sleeping', 'effort'),
        (() => chat.setUltracode(true), 'waking', 'Ultracode setting'),
      ]) {
        expect(pick(), isTrue);
        a.relay('rejected', {
          'request_id': a.written.last['request_id'],
          'reason': 'claude is $state: change it once it is running',
        });
        await a.flush();
        final word = state == 'sleeping' ? 'asleep' : 'waking up';
        expect(
          notices(chat).last,
          'The $what was not changed: the agent is $word. '
          'It can be changed once the agent runs.',
        );
      }
      // The Ultracode ask is over: a later read-back does not fail it again.
      final ask = a.written.last['request_id'] as String;
      a.logged('claude_applied', applied(requestId: ask));
      await a.flush();
      expect(notices(chat), hasLength(3));
      // Any other refusal is said as it came.
      expect(chat.setModel('haiku'), isTrue);
      a.relay('rejected', {
        'request_id': a.written.last['request_id'],
        'reason': 'unknown model',
      });
      await a.flush();
      expect(notices(chat).last, 'unknown model');
    });

    test('what the relay says is what the chat offers', () async {
      forgetModelCatalogs();
      final (chat, a, _) = await _open(hostKey: 'box');
      addTearDown(chat.dispose);
      // An older relay says neither.
      expect(chat.catalog, same(ModelCatalog.fallback));
      expect(chat.ultracode, isNull);
      expect(chat.recommendedEffort, isNull);
      expect(chat.pickedModel, isNull);
      expect(chat.setUltracode(true), isFalse);
      expect(a.written, isEmpty);

      var told = 0;
      chat.addListener(() => told++);
      a.logged('claude_models', {
        'models': [
          {
            'value': 'default',
            'resolvedModel': 'claude-opus-5-6',
            'effortLevels': ['low', 'high'],
          },
          {'value': 'haiku', 'effortLevels': <String>[]},
        ],
      });
      a.logged('claude_applied', applied());
      await a.flush();
      expect(told, greaterThan(0));
      expect(chat.catalog.models.map((m) => m.value), ['default', 'haiku']);
      expect(chat.catalog.of('haiku')!.effortLevels, isEmpty);
      expect(lastModelCatalog.value, same(chat.catalog));
      // Under its host, and no other's.
      expect(hostModelCatalog('box'), same(chat.catalog));
      expect(hostModelCatalog('other'), same(ModelCatalog.fallback));
      expect(chat.recommendedEffort, 'medium');
      expect(chat.appliedEffort, 'medium');
      expect(chat.effort, isNull);
      expect(chat.ultracode, isFalse);
      a.logged('settings_changed', {'by': 'tablet', 'model': 'haiku'});
      await a.flush();
      expect(chat.pickedModel, 'haiku');

      // Not available, as with workflows off on the host.
      a.relay('claude_applied', applied(available: false));
      await a.flush();
      expect(chat.ultracode, isNull);

      // A new process is asked again.
      a.relay('claude_applied', applied(ultracode: true));
      a.logged('started', {'pid': 2});
      await a.flush();
      expect(chat.ultracode, isNull);
      expect(chat.recommendedEffort, isNull);
      expect(chat.appliedEffort, isNull);
    });

    test('Ultracode: asked, read back, refused or not in effect', () async {
      final (chat, a, _) = await _open();
      addTearDown(chat.dispose);
      a.logged('claude_applied', applied());
      await a.flush();

      expect(chat.setUltracode(true), isTrue);
      final ask = a.written.single;
      expect(ask['request'], {
        'subtype': 'apply_flag_settings',
        'settings': {'ultracode': true},
      });
      expect(chat.ultracode, isFalse);
      // Another device's read-back says nothing about this one's ask.
      a.logged('claude_applied', applied(requestId: 'jeansh-tablet-1'));
      a.logged(
        'claude_applied',
        applied(ultracode: true, requestId: ask['request_id'] as String),
      );
      await a.flush();
      expect(chat.ultracode, isTrue);
      expect(notices(chat), isEmpty);

      expect(chat.setUltracode(false), isTrue);
      a.logged(
        'claude_applied',
        applied(
          ultracode: true,
          requestId: a.written.last['request_id'] as String,
        ),
      );
      await a.flush();
      expect(notices(chat).single, startsWith('Ultracode did not turn off'));

      expect(chat.setUltracode(false), isTrue);
      a.ev({
        'type': 'control_response',
        'response': {
          'subtype': 'error',
          'request_id': a.written.last['request_id'],
          'error': 'not now',
        },
      });
      await a.flush();
      expect(
        notices(chat).last,
        'The Ultracode setting was not changed: not now',
      );
    });

    test('a pick after an Ultracode ask is not its failure', () async {
      final (chat, a, _) = await _open();
      addTearDown(chat.dispose);
      a.logged('claude_applied', applied());
      await a.flush();
      for (final pick in [
        () => chat.setEffort('low'),
        () => chat.setModel('haiku'),
      ]) {
        expect(chat.setUltracode(true), isTrue);
        final ask = a.written.last['request_id'] as String;
        expect(pick(), isTrue);
        // Read back with the pick already applied.
        a.logged('claude_applied', applied(requestId: ask));
        await a.flush();
        expect(notices(chat), isEmpty);
      }
      // The same, picked on another device.
      for (final theirs in [
        {'effort': 'low'},
        {'model': 'haiku'},
      ]) {
        expect(chat.setUltracode(true), isTrue);
        final ask = a.written.last['request_id'] as String;
        a.logged('settings_changed', theirs);
        a.logged('claude_applied', applied(requestId: ask));
        await a.flush();
        expect(notices(chat), isEmpty);
      }
    });

    test('reading the whole log again forgets what was said', () async {
      final attaches = <_Attach>[];
      final chat = AgentChat(
        open: (_) async {
          attaches.add(_Attach());
          return attaches.last.channel;
        },
        ws: 'blur',
        tab: 'svc-main',
        device: 'mac',
        reconnectDelay: const Duration(milliseconds: 10),
      );
      addTearDown(chat.dispose);
      await chat.connect();
      var a = attaches.single;
      a.relay('attached', {'protocol': 1});
      a.relay('live', {'upto': 0});
      a.logged('claude_models', {
        'models': [
          {'value': 'haiku', 'effortLevels': <String>[]},
        ],
      });
      a.logged('claude_applied', applied(ultracode: true));
      await a.flush();
      expect(chat.setUltracode(false), isTrue);
      final ask = a.written.single['request_id'] as String;
      expect(chat.catalog.reported, isTrue);

      chat.showAll();
      await a.flush();
      expect(chat.catalog, same(ModelCatalog.fallback));
      expect(chat.ultracode, isNull);
      expect(chat.recommendedEffort, isNull);
      // The replay's read-back of the old ask says nothing again.
      a = attaches.last;
      a.relay('attached', {'protocol': 1});
      a.relay('live', {'upto': 0});
      a.logged('claude_applied', applied(ultracode: true, requestId: ask));
      await a.flush();
      expect(notices(chat), isEmpty);
    });
  });

  group("the plan's usage limit (#1276)", () {
    const due =
        '[jeansh] the usage limit has reset. Go on where you stopped.'
        '$relayNote';
    String stamp(Duration from) =>
        DateTime.now().add(from).toUtc().toIso8601String();
    int ms(Duration from) => DateTime.now().add(from).millisecondsSinceEpoch;
    Map<String, Object> user(String text) => {
      'type': 'user',
      'message': {'role': 'user', 'content': text},
    };

    Future<(AgentChat, _Attach)> open({bool knows = true}) async {
      final (chat, attach, _) = await _open();
      attach.relay('attached', {'protocol': 1, if (knows) 'limit': true});
      attach.relay('live');
      await attach.flush();
      return (chat, attach);
    }

    List<String> notes(AgentChat chat) => [
      for (final n in chat.entries.whereType<ChatNotice>()) n.text,
    ];
    List<String> said(AgentChat chat) => [
      for (final e in chat.entries.whereType<ChatSaid>())
        if (e.mine) e.text,
    ];
    const instead = 'Your message was sent instead of continuing by itself';

    test(
      'what is cut off follows the relay, and a choice goes to it',
      () async {
        final (chat, attach) = await open();
        final at = ms(const Duration(hours: 2));
        attach.relay('limit', {
          'state': 'waiting',
          'at': at,
          'reset': at - 30000,
          'window': 'five_hour',
        });
        await attach.flush();
        expect(chat.limit!.waiting, isTrue);
        expect(chat.limit!.at!.millisecondsSinceEpoch, at);
        expect(chat.limit!.window, 'five_hour');
        expect(chat.chooseLimit('off'), isTrue);
        expect(attach.written.last, {'type': 'jeansh_limit', 'action': 'off'});

        attach.relay('limit', {'state': 'held', 'why': 'off', 'reset': at});
        await attach.flush();
        expect(chat.limit!.waiting, isFalse);
        expect(chat.limit!.why, 'off');

        attach.relay('limit', {'state': 'none', 'why': 'continued'});
        await attach.flush();
        expect(chat.limit, isNull);

        // A new attach starts from what it is told.
        attach.relay('limit', {'state': 'waiting', 'at': at});
        attach.relay('attached', {'protocol': 1, 'limit': true});
        await attach.flush();
        expect(chat.limit, isNull);
        chat.dispose();
      },
    );

    test(
      'a relay from before it is promised nothing and sent nothing',
      () async {
        final (chat, attach) = await open(knows: false);
        attach.relay('limit', {'state': 'waiting', 'at': ms(Duration.zero)});
        await attach.flush();
        expect(chat.limit, isNull);
        final before = attach.written.length;
        expect(chat.chooseLimit('now'), isFalse);
        expect(attach.written.length, before);
        chat.dispose();
      },
    );

    test('the automatic message is a quiet line, live', () async {
      final (chat, attach) = await open();
      attach.logged('user', {'by': 'jeansh', 'message': user(due)});
      await attach.flush();
      expect(notes(chat), ['Limit reset, continued automatically']);
      expect(said(chat), isEmpty, reason: 'not typed by anyone');
      chat.dispose();
    });

    test('and from the transcript', () async {
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'd',
        sessionId: 's',
        history: (_) async => [
          jsonEncode({...user('typed by me'), 'uuid': 'u1'}),
          jsonEncode({...user(due), 'uuid': 'u2'}),
        ],
      );
      await chat.connect();
      attach.relay('attached');
      attach.relay('gap', {'requested': 1, 'first_seq': 500});
      attach.relay('live', {'upto': 600});
      await attach.flush();
      await attach.flush();
      expect(said(chat), ['typed by me']);
      expect(notes(chat).first, 'Limit reset, continued automatically');
      chat.dispose();
    });

    test('a message that took the place of the due line is said once, and '
        'the line comes back for a new limit', () async {
      final (chat, attach) = await open();
      final past = ms(const Duration(seconds: -5));
      attach.logged('limit', {'state': 'waiting', 'at': past});
      attach.logged('limit', {
        'state': 'none',
        'why': 'answered',
        'ts': stamp(Duration.zero),
      });
      attach.logged('user', {'by': 'phone', 'message': user('/cost')});
      attach.logged('user', {'by': 'phone', 'message': user('and this')});
      await attach.flush();
      expect(chat.limit, isNull);
      expect(said(chat), ['/cost', 'and this']);
      expect(notes(chat), [instead]);

      attach.relay('limit', {
        'state': 'waiting',
        'at': ms(const Duration(hours: 1)),
      });
      await attach.flush();
      expect(chat.limit!.waiting, isTrue);
      chat.dispose();
    });

    test('no note for an answer before the line was due, nor for a turn that '
        "was nobody's message", () async {
      final (chat, attach) = await open();
      // Read long after: the relay's own time says it was not due yet.
      attach.relay('limit', {
        'state': 'waiting',
        'at': ms(const Duration(minutes: -10)),
      });
      attach.relay('limit', {
        'state': 'none',
        'why': 'answered',
        'ts': stamp(const Duration(minutes: -20)),
      });
      attach.logged('user', {'by': 'mac', 'message': user('early')});
      // Due, but claude's own turn answered: something else comes next.
      attach.relay('limit', {
        'state': 'waiting',
        'at': ms(const Duration(seconds: -5)),
      });
      // As the relay logs it: the limit's word, then claude's `result`.
      attach.logged('limit', {'state': 'none', 'why': 'answered'});
      attach.ev({'type': 'result', 'subtype': 'success', 'result': 'ok'});
      attach.logged('user', {'by': 'mac', 'message': user('later')});
      await attach.flush();
      expect(said(chat), ['early', 'later']);
      expect(notes(chat), isEmpty);
      chat.dispose();
    });

    test('a wait the log ends on is gone once live, unless the relay says it '
        'again', () async {
      // Stopped and started again: limit.json went with the stop.
      final (chat, attach, _) = await _open();
      final wait = {'state': 'waiting', 'at': ms(const Duration(hours: 1))};
      attach.relay('attached', {'protocol': 1, 'limit': true});
      attach.logged('limit', wait);
      attach.relay('live');
      await attach.flush();
      expect(chat.limit, isNull);
      attach.relay('limit', wait);
      await attach.flush();
      expect(chat.limit, isNotNull);
      chat.dispose();
    });

    test('nothing is promised while claude is gone', () async {
      final (chat, attach) = await open();
      final wait = {'state': 'waiting', 'at': ms(const Duration(hours: 1))};
      for (final (gone, more) in [
        ('exited', {'code': 1}),
        ('wake_failed', {'error': 'no claude'}),
      ]) {
        attach.logged('started', {'resumed': true});
        attach.relay('limit', wait);
        await attach.flush();
        expect(chat.limit, isNotNull, reason: gone);
        attach.logged(gone, more);
        await attach.flush();
        expect(chat.limit, isNull, reason: gone);
        // A device that attaches now is still told of the wait, after `live`.
        attach.relay('attached', {'protocol': 1, 'limit': true});
        attach.relay('live');
        attach.relay('limit', wait);
        await attach.flush();
        expect(chat.limit, isNull, reason: gone);
      }
      attach.logged('started', {'resumed': true});
      await attach.flush();
      expect(chat.limit, isNotNull);
      chat.dispose();
    });

    test(
      'a second Continue is not sent while the first is on its way',
      () async {
        final (chat, attach) = await open();
        int sent() => [
          for (final l in attach.written)
            if (l['action'] == 'now') l,
        ].length;
        expect(chat.chooseLimit('now'), isTrue);
        expect(chat.chooseLimit('now'), isTrue);
        expect(sent(), 1);
        // Once the relay has answered, either way, it can be asked again.
        attach.relay('limit', {'state': 'held', 'why': 'tries'});
        await attach.flush();
        chat.chooseLimit('now');
        expect(sent(), 2);
        attach.relay('rejected', {
          'reason': 'there is nothing to continue now',
        });
        await attach.flush();
        chat.chooseLimit('now');
        expect(sent(), 3);
        chat.dispose();
      },
    );

    test('Continue pressed by hand is not said to be by itself', () async {
      final (chat, attach) = await open();
      const asked =
          '[jeansh] continue after the usage limit. Go on where you stopped.'
          '$relayNote';
      attach.logged('user', {'by': 'jeansh', 'message': user(asked)});
      await attach.flush();
      expect(notes(chat), ['Continued after the limit']);
      expect(said(chat), isEmpty);
      chat.dispose();
    });

    test('a Stop that held the line back is not said to have failed', () async {
      final (chat, attach) = await open();
      attach.logged('user', {'by': 'mac', 'message': user('go')});
      await attach.flush();
      expect(chat.interrupt(), isTrue);
      final id = attach.written.last['request_id'];
      attach.relay('limit', {
        'state': 'waiting',
        'at': ms(const Duration(seconds: -1)),
      });
      attach.relay('limit', {'state': 'none', 'why': 'stopped'});
      attach.relay('interrupt_failed', {
        'request_id': id,
        'reason': 'Claude is still waking up: stop it once it is running.',
      });
      await attach.flush();
      expect(chat.stopping, isFalse);
      expect(notes(chat), isEmpty);

      // Any other failed Stop is still said.
      expect(chat.interrupt(), isTrue);
      attach.relay('interrupt_failed', {
        'request_id': attach.written.last['request_id'],
        'reason': 'Claude would not stop: no.',
      });
      await attach.flush();
      expect(notes(chat), ['Claude would not stop: no.']);
      chat.dispose();
    });
  });

  group('slash commands and wake on demand', () {
    test(
      'state available_commands and live available_commands populate commands',
      () async {
        final attach = _Attach();
        final chat = AgentChat(
          open: (_) async => attach.channel,
          ws: 'blur',
          tab: 'svc-main',
          device: 'mac',
          reconnectDelay: const Duration(milliseconds: 10),
        );
        await chat.connect();
        attach.relay('attached', {'protocol': 1, 'wake': true});
        attach.relay('state', {
          'sleep': 'sleeping',
          'available_commands': {
            'relay': 'available_commands',
            'commands': [
              {
                'name': 'compact',
                'description': 'Keep a summary',
                'builtin': true,
              },
              {'name': 'deploy-check', 'description': 'Check deploy'},
            ],
          },
        });
        attach.relay('live', {'upto': 0});
        await attach.flush();

        expect(chat.sleep, 'sleeping');
        expect(chat.slashCommands?.map((c) => c.name), [
          'compact',
          'deploy-check',
        ]);
        expect(chat.loadingSlashCommands, isFalse);
        expect(chat.slashCommandsError, isNull);

        attach.relay('available_commands', {
          'commands': [
            {'name': 'plan', 'description': 'Plan mode'},
            {'name': 'review', 'description': 'Review changes'},
          ],
        });
        await attach.flush();
        expect(chat.slashCommands?.map((c) => c.name), ['plan', 'review']);
        chat.dispose();
      },
    );

    test('requestSlashCommands sends jeansh_wake when sleeping and resolves on available_commands', () async {
      final (chat, attach, _) = await _open();
      attach.relay('sleeping', {});
      await attach.flush();
      expect(chat.sleep, 'sleeping');
      expect(chat.slashCommands, isNull);

      expect(chat.requestSlashCommands(), isTrue);
      expect(chat.loadingSlashCommands, isTrue);
      expect(chat.slashCommandsError, isNull);
      expect(attach.written.last['type'], 'jeansh_wake');
      final rid = attach.written.last['request_id'] as String;
      expect(rid, isNotEmpty);

      attach.relay('waking', {'by': 'mac'});
      attach.relay('started', {'claude_version': '2.1.357'});
      attach.relay('available_commands', {
        'commands': [
          {'name': 'compact', 'description': 'Keep a summary', 'builtin': true},
          {'name': 'plan', 'description': 'Switch to plan mode'},
        ],
      });
      await attach.flush();

      expect(chat.loadingSlashCommands, isFalse);
      expect(chat.slashCommandsError, isNull);
      expect(chat.slashCommands?.map((c) => c.name), ['compact', 'plan']);
      chat.dispose();
    });

    test('wake failures, rejections, old relays, and exits clear loading state cleanly', () async {
      final (chat, attach, _) = await _open();
      attach.relay('sleeping', {});
      await attach.flush();

      expect(chat.requestSlashCommands(), isTrue);
      final rid1 = attach.written.last['request_id'];
      attach.relay('rejected', {
        'request_id': rid1,
        'reason': 'backend switch is in progress',
      });
      await attach.flush();
      expect(chat.loadingSlashCommands, isFalse);
      expect(chat.slashCommandsError, 'backend switch is in progress');

      // Old relay without jeansh_wake support rejects without request_id.
      expect(chat.requestSlashCommands(refresh: true), isTrue);
      attach.relay('rejected', {'reason': 'unknown type jeansh_wake'});
      await attach.flush();
      expect(chat.loadingSlashCommands, isFalse);
      expect(
        chat.slashCommandsError,
        contains('Update jeansh-agent on this host'),
      );

      // Agent goes back to sleep before listing commands.
      expect(chat.requestSlashCommands(refresh: true), isTrue);
      attach.relay('sleeping', {});
      await attach.flush();
      expect(chat.loadingSlashCommands, isFalse);
      expect(
        chat.slashCommandsError,
        'The agent went to sleep without listing commands.',
      );

      // wake_failed stops loading and surfaces the error.
      expect(chat.requestSlashCommands(refresh: true), isTrue);
      attach.relay('wake_failed', {'error': 'ssh closed'});
      await attach.flush();
      expect(chat.loadingSlashCommands, isFalse);
      expect(chat.slashCommandsError, 'ssh closed');
      chat.dispose();
    });
  });

  group('large database query results', () {
    String bigDbPayload(int count, int got, {bool truncated = false}) =>
        jsonEncode({
          'name': 'orders',
          'engine': 'postgres',
          'statement': 'SELECT id, note FROM orders',
          'class': 'read',
          'columns': [
            {'name': 'id', 'type': 'int4'},
            {'name': 'note', 'type': 'text'},
          ],
          'rows': [
            for (var i = 0; i < got; i++) [i, 'note_${i}_${'a' * 40}'],
          ],
          'row_count': count,
          'truncated': truncated,
          'ms': 42,
        });

    test('live and history replay parse DbAiResult before truncating raw text, '
        'cap rows to 50, and keep refusal text plain', () async {
      final raw120 = bigDbPayload(120, 120);
      final raw200 = bigDbPayload(4812, 200, truncated: true);
      expect(raw120.length, greaterThan(4000));
      expect(raw200.length, greaterThan(4000));

      final (chat, attach, _) = await _open();
      for (final (id, content) in [
        ('q120', raw120),
        ('q200', raw200),
        ('qref', 'Wren refused: orders is read-only'),
      ]) {
        attach.ev({
          'type': 'assistant',
          'message': {
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': id,
                'name': dbQueryTool,
                'input': {'query': 'SELECT 1'},
              },
            ],
          },
        });
        attach.ev({
          'type': 'user',
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': id,
                'content': [
                  {'type': 'text', 'text': content},
                ],
              },
            ],
          },
        });
      }
      await attach.flush();

      final runs = chat.entries.whereType<ChatToolRun>().toList();
      expect(runs, hasLength(3));

      expect(runs[0].dbResult, isNotNull);
      expect(runs[0].dbResult!.rows, hasLength(dbCardMaxRows));
      expect(runs[0].dbResult!.rowCount, 120);
      expect(runs[0].dbResult!.got, 120);
      expect(runs[0].result!.length, lessThanOrEqualTo(4001));
      expect(runs[0].result, endsWith('…'));

      expect(runs[1].dbResult, isNotNull);
      expect(runs[1].dbResult!.rows, hasLength(dbCardMaxRows));
      expect(runs[1].dbResult!.rowCount, 4812);
      expect(runs[1].dbResult!.got, 200);
      expect(runs[1].dbResult!.truncated, isTrue);
      expect(runs[1].result, endsWith('…'));

      expect(runs[2].dbResult, isNull);
      expect(runs[2].result, 'Wren refused: orders is read-only');
      chat.dispose();

      // Replaying from transcript history produces the exact same bounded result.
      final replayed = AgentChat(
        open: (_) => Completer<Never>().future,
        ws: 'w',
        tab: 't',
        device: 'mac',
        sessionId: 's',
        history: (_) async => [
          jsonEncode({
            'type': 'assistant',
            'uuid': 'a1',
            'message': {
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 'qh1',
                  'name': dbQueryTool,
                  'input': {'query': 'SELECT 1'},
                },
              ],
            },
          }),
          jsonEncode({
            'type': 'user',
            'uuid': 'u1',
            'message': {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 'qh1',
                  'content': raw200,
                },
              ],
            },
          }),
        ],
      );
      expect(await replayed.reveal('a1'), isTrue);
      final hRun = replayed.entries.whereType<ChatToolRun>().single;
      expect(hRun.dbResult, isNotNull);
      expect(hRun.dbResult!.rows, hasLength(dbCardMaxRows));
      expect(hRun.dbResult!.rowCount, 4812);
      expect(hRun.dbResult!.got, 200);
      expect(hRun.dbResult!.truncated, isTrue);
      expect(hRun.result, endsWith('…'));
      replayed.dispose();
    });

    test('result populates ChatContext from usage and modelUsage when assistant carried none, without hijacking state banners', () async {
      final (chat, a, _) = await _open();
      expect(chat.context, isNull);
      a.ev({
        'type': 'result',
        'subtype': 'success',
        'usage': {
          'input_tokens': 12000,
          'cache_read_input_tokens': 3000,
          'output_tokens': 500,
        },
        'modelUsage': {
          'gemini-4-neon': {'contextWindow': 1000000},
        },
      });
      await a.flush();
      expect(chat.context, isNotNull);
      expect(chat.context!.tokens, 15500);
      expect(chat.context!.window, 1000000);
      expect(chat.context!.model, 'gemini-4-neon');
      expect(chat.context!.fraction, closeTo(0.0155, 1e-6));
      chat.dispose();

      // A tail `relay: state` banner carrying cumulative usage without `context`
      // must NOT turn cumulative session tokens into the context ring.
      final (tailNoCtx, a2, _) = await _open();
      a2.relay('state', {
        'working': false,
        'usage': {'input': 900000, 'output': 50000, 'window': 1000000},
      });
      await a2.flush();
      expect(tailNoCtx.context, isNull);
      expect(tailNoCtx.tokensIn, 900000);
      expect(tailNoCtx.tokensOut, 50000);
      tailNoCtx.dispose();

      // A tail `relay: state` banner carrying `context` restores tokens and window.
      final (tailWithCtx, a3, _) = await _open();
      a3.relay('state', {
        'working': false,
        'context': {
          'model': 'gemini-4-neon',
          'usage': {'input_tokens': 12000, 'output_tokens': 500},
        },
        'usage': {'input': 12000, 'output': 500, 'window': 1000000},
      });
      await a3.flush();
      expect(tailWithCtx.context, isNotNull);
      expect(tailWithCtx.context!.tokens, 12500);
      expect(tailWithCtx.context!.window, 1000000);
      tailWithCtx.dispose();
    });
  });
}

// A 1×1 PNG.
const _onePixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
