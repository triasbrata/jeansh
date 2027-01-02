import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_permission_rules.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/session/terminal_session.dart';

class _Attach {
  final out = StreamController<Uint8List>();
  final written = <Map<String, dynamic>>[];

  CommandChannel get channel => (
    output: out.stream,
    write: (data) {
      for (final line in utf8.decode(data).split('\n')) {
        if (line.trim().isNotEmpty) {
          written.add(jsonDecode(line) as Map<String, dynamic>);
        }
      }
    },
    close: () {},
  );

  int _seq = 0;
  void ev(Map<String, dynamic> ev) =>
      out.add(utf8.encode('${jsonEncode({'seq': ++_seq, 'ev': ev})}\n'));

  /// A relay event the log numbers.
  void logged(String kind, [Map<String, dynamic> more = const {}]) =>
      ev({'relay': kind, ...more});

  void relay(String kind) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind, 'protocol': 1, 'upto': 0},
      })}\n',
    ),
  );
  Future<void> flush() => Future<void>.delayed(Duration.zero);

  /// The control_responses written, as their inner response.
  List<Map<String, dynamic>> get answers => [
    for (final w in written)
      if (w['type'] == 'control_response')
        (w['response'] as Map<String, dynamic>)['response']
            as Map<String, dynamic>,
  ];
}

Map<String, dynamic> _ask(
  String id,
  String tool,
  Map<String, dynamic> input, {
  String? call,
  List<Object?>? suggestions,
}) => {
  'type': 'control_request',
  'request_id': id,
  'request': {
    'subtype': 'can_use_tool',
    'tool_name': tool,
    'input': input,
    'tool_use_id': ?call,
    'permission_suggestions': ?suggestions,
  },
};

Map<String, dynamic> _use(String id, String name, Map<String, dynamic> input) =>
    {
      'type': 'assistant',
      'message': {
        'content': [
          {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
        ],
      },
    };

Map<String, dynamic> _result(String id, String text, {bool error = true}) => {
  'type': 'user',
  'message': {
    'content': [
      {
        'type': 'tool_result',
        'tool_use_id': id,
        'content': text,
        'is_error': error,
      },
    ],
  },
};

Future<(AgentChat, _Attach)> _open() async {
  final attach = _Attach();
  final chat = AgentChat(
    open: (_) async => attach.channel,
    ws: 'w',
    tab: 't',
    device: 'mac',
    reconnectDelay: const Duration(days: 1),
  );
  await chat.connect();
  attach.relay('attached');
  attach.relay('live');
  await attach.flush();
  return (chat, attach);
}

const _bash = {'command': 'go test ./...', 'description': 'run the tests'};

final _suggestions = <Object?>[
  {
    'type': 'addRules',
    'rules': [
      {'toolName': 'Bash', 'ruleContent': 'go test ./...'},
    ],
    'behavior': 'allow',
    'destination': 'localSettings',
  },
  {
    'type': 'addDirectories',
    'directories': ['/'],
    'destination': 'session',
  },
  {'type': 'setMode', 'mode': 'acceptEdits', 'destination': 'session'},
];

/// A Bash call that the user denied on its card.
Future<(AgentChat, _Attach, ChatToolRun)> _denied() async {
  final (chat, a) = await _open();
  a.ev(_ask('r1', 'Bash', _bash, call: 'c1', suggestions: _suggestions));
  a.ev(_use('c1', 'Bash', _bash));
  await a.flush();
  chat.deny(chat.entries.whereType<ChatPermissionRequest>().single);
  a.ev(_result('c1', 'The user denied this.'));
  await a.flush();
  return (chat, a, chat.entries.whereType<ChatToolRun>().single);
}

void main() {
  group('the rule a call gets', () {
    test(
      'Bash is the exact command, and no rule where one would allow more',
      () {
        expect(narrowestRule('Bash', _bash)!.text, 'Bash(go test ./...)');
        for (final command in [
          'rm -rf build/*', // reads as a pattern
          'git log:*',
          'go test ./...\nrm -rf x',
          'bash -c "\necho 1"',
          'env FOO=1 ${'x' * 300}',
          'export PATH=/a\t/b',
        ]) {
          expect(
            narrowestRule('Bash', {'command': command}),
            isNull,
            reason: command,
          );
        }
        expect(narrowestRule('Bash', {}), isNull);
      },
    );

    test('the edit tools are one Edit rule on the file, from the root with '
        'two slashes, as Claude reads it', () {
      for (final tool in ['Edit', 'Write', 'MultiEdit']) {
        expect(
          narrowestRule(tool, {'file_path': '/tmp/a b.txt'})!.text,
          'Edit(//tmp/a b.txt)',
        );
      }
      expect(
        narrowestRule('NotebookEdit', {'notebook_path': '/n.ipynb'})!.text,
        'Edit(//n.ipynb)',
      );
      expect(narrowestRule('Read', {'file_path': '/x'})!.text, 'Read(//x)');
      expect(narrowestRule('Read', {'file_path': '~/x'})!.text, 'Read(~/x)');
      expect(
        narrowestRule('Edit', {'file_path': r'C:\p\a.txt'})!.text,
        r'Edit(C:\p\a.txt)',
      );
    });

    test('a path that names more than one file gets no rule', () {
      for (final path in [
        'config.json', // the same name in every folder
        './a.txt',
        '/app/[id].ts',
        '/a?.ts',
        '/a/*',
        '/a/dir/',
        r'/a\b',
        '/a ',
        '/a\nb',
      ]) {
        for (final tool in ['Edit', 'Read']) {
          expect(
            narrowestRule(tool, {'file_path': path}),
            isNull,
            reason: '$tool $path',
          );
        }
      }
    });

    test('only a rule naming one file is said to cover its later changes or '
        'reads', () {
      for (final content in [
        '//a/b.txt',
        '~/b.txt',
        '/src/b.txt',
        r'C:\b.txt',
      ]) {
        expect(
          fileRuleNote([PermissionRule('Edit', content)]),
          'Also allows later changes of this file.',
          reason: content,
        );
      }
      // A pattern, a folder, a name in every folder, the whole tool.
      for (final content in ['//a/**', '//a/', '/a?.txt', 'b.txt', null]) {
        expect(
          fileRuleNote([PermissionRule('Read', content)]),
          isNull,
          reason: '$content',
        );
      }
      expect(fileRuleNote([const PermissionRule('Bash', '/bin/ls')]), isNull);
      expect(
        fileRuleNote(const [
          PermissionRule('Edit', '//a'),
          PermissionRule('Edit', '//b'),
        ]),
        isNull,
      );
    });

    test('no other tool gets one: its rule is the whole tool or a whole '
        'site', () {
      expect(
        narrowestRule('WebFetch', {'url': 'https://example.com/a?b=1'}),
        isNull,
      );
      expect(narrowestRule('WebSearch', {'query': 'x'}), isNull);
      expect(narrowestRule('mcp__s__t', {'a': 1}), isNull);
    });

    test('a content of * alone is never offered: read again from text it is '
        'the whole tool', () {
      final star = narrowestRule('Bash', {'command': ' * '});
      expect(rulesOf(const [], star), isEmpty);
      expect(
        rulesOf(const [], narrowestRule('Edit', {'file_path': '*'})),
        isEmpty,
      );
      // A suggestion of one is passed over, the others stay.
      final suggested = allowSuggestions([
        {
          'type': 'addRules',
          'behavior': 'allow',
          'rules': [
            {'toolName': 'WebFetch', 'ruleContent': '*'},
            {'toolName': 'Bash', 'ruleContent': 'go vet'},
          ],
        },
      ]);
      expect(rulesOf(suggested, star), [
        const PermissionRule('Bash', 'go vet'),
      ]);
      expect(updatesFor(const [], AllowScope.session), isNull);
    });

    test('only Claude\'s allow rules are taken from its suggestions: no mode, '
        'no folder, no deny', () {
      final kept = allowSuggestions([
        ..._suggestions,
        {
          'type': 'addRules',
          'behavior': 'deny',
          'rules': [
            {'toolName': 'Bash'},
          ],
        },
        {
          'type': 'addRules',
          'behavior': 'allow',
          'rules': [
            {'toolName': 'Bash', 'ruleContent': 'a\nb'},
          ],
        },
      ]);
      expect(kept, [
        {
          'rules': [
            {'toolName': 'Bash', 'ruleContent': 'go test ./...'},
          ],
        },
      ]);
      expect(allowSuggestions(null), isEmpty);
      expect(allowSuggestions('x'), isEmpty);
    });

    test('three scopes: once adds nothing, the others a rule to their own '
        'destination', () {
      const rule = PermissionRule('Bash', 'ls');
      expect(updatesFor([rule], AllowScope.once), isNull);
      expect(updatesFor([rule], AllowScope.session), [
        {
          'type': 'addRules',
          'rules': [
            {'toolName': 'Bash', 'ruleContent': 'ls'},
          ],
          'behavior': 'allow',
          'destination': 'session',
        },
      ]);
      expect(
        updatesFor([rule], AllowScope.project)!.single['destination'],
        'localSettings',
      );
    });

    test('a call is the same call whatever description Claude gives it', () {
      expect(
        callKey('Bash', {'command': 'ls', 'description': 'one'}),
        callKey('Bash', {'description': 'two', 'command': 'ls'}),
      );
      expect(
        callKey('Bash', {'command': 'ls'}),
        isNot(callKey('Bash', {'command': 'ls -a'})),
      );
      expect(
        callKey('Grep', {'b': 1, 'a': 2}),
        callKey('Grep', {'a': 2, 'b': 1}),
      );
    });

    test('anything else that differs makes it another call', () {
      for (final (tool, one, other) in [
        (
          'Bash',
          {'command': 'npm i'},
          {'command': 'npm i', 'dangerouslyDisableSandbox': true},
        ),
        (
          'Write',
          {'file_path': '/srv/a.sh', 'content': 'echo hi'},
          {'file_path': '/srv/a.sh', 'content': 'rm -rf /srv'},
        ),
        // A description is the call's own where the tool is not a shell.
        (
          'mcp__issues__create',
          {'title': 't', 'description': 'one'},
          {'title': 't', 'description': 'two'},
        ),
        // Nothing runs one value into the next.
        ('Grep', {'a': '1,b:2'}, {'a': '1', 'b': '2'}),
        ('Grep', {'a': 1}, {'a': '1'}),
      ]) {
        expect(callKey(tool, one), isNot(callKey(tool, other)), reason: tool);
      }
    });

    test('a refusal is told from a tool\'s own error', () {
      for (final yes in [
        'The user denied this.',
        "The user doesn't want to proceed with this tool use.",
        'Permission to use Bash with command ls has been denied.',
        'Permission for this action was denied by a rule.',
        'Denied by Auto mode: this looks unsafe.',
      ]) {
        expect(looksDenied(yes), isTrue, reason: yes);
      }
      for (final no in [
        'cat: x: Permission denied',
        'exit code 1',
        'No such file or directory',
      ]) {
        expect(looksDenied(no), isFalse, reason: no);
      }
    });
  });

  group('characters that do not show', () {
    test('are written out by what Unicode says of them', () {
      for (final c in const [
        0x2800, // braille pattern blank
        0x1D173, // musical symbol begin beam
        0x00A0, // no-break space
        0x3000, // ideographic space
        0x00AD, // soft hyphen
        0x3164, // hangul filler
        0x2028, // line separator
        0xE0001, // language tag
        0x0600, // arabic number sign, a format character
        0x000B, // vertical tab
      ]) {
        final hex = c.toRadixString(16).toUpperCase();
        expect(
          visibleText('a${String.fromCharCode(c)}b'),
          'a\\u{$hex}b',
          reason: hex,
        );
      }
    });

    test('but what shows, and what keeps the layout, stays', () {
      const text = 'a b\tc\nd ⠁ é e\u0301 𝄞 ❤\uFE0F 👍🏽';
      expect(visibleText(text), text);
    });
  });

  group('Allow with a scope', () {
    test('this agent sends Claude\'s own rule to the session, and only that '
        'one', () async {
      final (chat, a) = await _open();
      a.ev(_ask('r1', 'Bash', _bash, call: 'c1', suggestions: _suggestions));
      await a.flush();
      final card = chat.entries.single as ChatPermissionRequest;
      expect(chat.rulesForRequest(card).single.text, 'Bash(go test ./...)');
      expect(chat.allow(card, scope: AllowScope.session), isTrue);
      expect(a.answers.single, {
        'behavior': 'allow',
        'updatedInput': _bash,
        'updatedPermissions': [
          {
            'type': 'addRules',
            'rules': [
              {'toolName': 'Bash', 'ruleContent': 'go test ./...'},
            ],
            'behavior': 'allow',
            'destination': 'session',
          },
        ],
      });
      expect(card.state, PermissionState.allowed);
      expect(card.scope, AllowScope.session);
      expect(card.rules, ['Bash(go test ./...)']);
      chat.dispose();
    });

    test('always in this project goes to the local settings', () async {
      final (chat, a) = await _open();
      a.ev(_ask('r1', 'Bash', _bash, suggestions: _suggestions));
      await a.flush();
      final card = chat.entries.single as ChatPermissionRequest;
      chat.allow(card, scope: AllowScope.project);
      final ups = a.answers.single['updatedPermissions'] as List;
      expect((ups.single as Map)['destination'], 'localSettings');
      chat.dispose();
    });

    test('plain Allow is once: no updatedPermissions', () async {
      final (chat, a) = await _open();
      a.ev(_ask('r1', 'Bash', _bash, suggestions: _suggestions));
      await a.flush();
      chat.allow(chat.entries.single as ChatPermissionRequest);
      expect(a.answers.single.containsKey('updatedPermissions'), isFalse);
      chat.dispose();
    });

    test('with no suggestion the narrowest rule is used, and the card knows '
        'it to show', () async {
      final (chat, a) = await _open();
      a.ev(_ask('r1', 'Write', {'file_path': '/p/x.txt', 'content': 'hi'}));
      await a.flush();
      final card = chat.entries.single as ChatPermissionRequest;
      expect(chat.rulesForRequest(card).single.text, 'Edit(//p/x.txt)');
      chat.allow(card, scope: AllowScope.session);
      final ups = a.answers.single['updatedPermissions'] as List;
      expect(((ups.single as Map)['rules'] as List).single, {
        'toolName': 'Edit',
        'ruleContent': '//p/x.txt',
      });
      chat.dispose();
    });

    test('a card is answered once, with or without a scope', () async {
      final (chat, a) = await _open();
      a.ev(_ask('r1', 'Bash', _bash));
      await a.flush();
      final card = chat.entries.single as ChatPermissionRequest;
      expect(chat.allow(card, scope: AllowScope.session), isTrue);
      expect(chat.allow(card, scope: AllowScope.project), isFalse);
      expect(a.answers, hasLength(1));
      chat.dispose();
    });
  });

  group('Allow and retry', () {
    /// A retry asked for [run], and the uuid of the message that asked.
    String ask(AgentChat chat, _Attach a, ChatToolRun run) {
      expect(chat.retryDenied(run, AllowScope.once), isTrue);
      return a.written.last['uuid'] as String;
    }

    void lifecycle(_Attach a, String uuid, String state) => a.ev({
      'type': 'command_lifecycle',
      'command_uuid': uuid,
      'state': state,
    });

    /// What jeansh-agent says once the rule asked for last is saved.
    Future<void> kept(
      _Attach a, {
      String destination = 'session',
      bool live = true,
    }) async {
      a.logged('rules_kept', {
        'request_id': a.written.last['request_id'],
        'destination': destination,
        'project': 'svc',
        'rules': ['Bash(go test ./...)'],
        if (!live) 'live': false,
      });
      await a.flush();
    }

    /// The relay's echo of the message [a] wrote last.
    void echo(_Attach a) => a.logged('user', {'message': a.written.last});

    /// The retry did not reach Claude: the call can be asked for again, and
    /// what it had allowed lets nothing through.
    Future<void> free(AgentChat chat, _Attach a, ChatToolRun run) async {
      await a.flush();
      expect(chat.retried(run), isFalse);
      final answered = a.answers.length;
      a.ev(_ask('r9', 'Bash', _bash));
      await a.flush();
      expect(a.answers, hasLength(answered));
    }

    for (final state in ['cancelled', 'failed']) {
      test('a retry whose message ends $state can be asked again', () async {
        final (chat, a, run) = await _denied();
        final uuid = ask(chat, a, run);
        lifecycle(a, uuid, 'queued');
        lifecycle(a, uuid, state);
        await free(chat, a, run);
        expect(chat.retryDenied(run, AllowScope.once), isTrue);
        chat.dispose();
      });
    }

    for (final end in ['exited', 'wake_failed']) {
      test('a retry still unread at $end can be asked again', () async {
        final (chat, a, run) = await _denied();
        ask(chat, a, run);
        echo(a);
        a.logged(end);
        await free(chat, a, run);
        chat.dispose();
      });
    }

    test('a retry refused because Claude is gone can be asked again; another '
        'refusal keeps it', () async {
      final (chat, a, run) = await _denied();
      ask(chat, a, run);
      a.logged('rejected', {'reason': 'a turn is in progress'});
      await a.flush();
      expect(chat.retried(run), isTrue);
      a.logged('rejected', {
        'reason': 'claude is not running; start --resume brings it back',
      });
      await free(chat, a, run);
      chat.dispose();
    });

    test('a retry the log does not hold after attaching again can be asked '
        'again; one it holds cannot', () async {
      final (chat, a, run) = await _denied();
      ask(chat, a, run);
      a.relay('attached');
      a.relay('live');
      await free(chat, a, run);
      ask(chat, a, run);
      echo(a);
      a.relay('attached');
      a.relay('live');
      await a.flush();
      expect(chat.retried(run), isTrue);
      chat.dispose();
    });

    test('a retry Claude took stays asked, whatever comes after', () async {
      for (final took in [
        (_Attach a, String uuid) => lifecycle(a, uuid, 'started'),
        (_Attach a, String uuid) => lifecycle(a, uuid, 'completed'),
        // A CLI that says nothing of a message's life: the turn's end does.
        (_Attach a, String uuid) {
          echo(a);
          a.ev({'type': 'result', 'subtype': 'success', 'result': 'ok'});
        },
      ]) {
        final (chat, a, run) = await _denied();
        took(a, ask(chat, a, run));
        a.logged('exited');
        await a.flush();
        expect(chat.retried(run), isTrue);
        chat.dispose();
      }
    });

    test('a call the user denied, one a rule refused and one Auto mode '
        'refused are denied; one that failed is not', () async {
      final (chat, a, run) = await _denied();
      expect(run.denied, isTrue);
      a.ev(_use('c2', 'Bash', {'command': 'x'}));
      a.ev(
        _result('c2', 'Permission to use Bash with command x has been denied.'),
      );
      a.ev(_use('c3', 'Bash', {'command': 'y'}));
      a.ev(_result('c3', 'cat: y: Permission denied'));
      a.ev(_use('c4', 'Bash', {'command': 'z'}));
      a.ev(_result('c4', 'fine', error: false));
      await a.flush();
      final runs = chat.entries.whereType<ChatToolRun>().toList();
      expect(runs.map((r) => r.denied), [true, true, false, false]);
      expect(chat.retryDenied(runs[2], AllowScope.once), isFalse);
      chat.dispose();
    });

    test('once tells the agent to retry that call, adds no rule and lets '
        'that one request through', () async {
      final (chat, a, run) = await _denied();
      expect(chat.retryDenied(run, AllowScope.once), isTrue);
      final sent = a.written.last;
      expect(sent['type'], 'user');
      expect(
        (sent['message'] as Map)['content'],
        'The user now allows `Bash(go test ./...)` once — please retry it.',
      );
      expect(a.answers, hasLength(1), reason: 'only the first denial so far');
      // The retry: Claude asks again, with a new description.
      a.ev(
        _ask('r2', 'Bash', {
          'command': 'go test ./...',
          'description': 'run the tests again',
        }, suggestions: _suggestions),
      );
      await a.flush();
      expect(a.answers, hasLength(2));
      expect(a.answers.last['behavior'], 'allow');
      expect(a.answers.last.containsKey('updatedPermissions'), isFalse);
      // The same call again is asked about, not let through.
      a.ev(_ask('r3', 'Bash', _bash));
      await a.flush();
      expect(a.answers, hasLength(2));
      final third = chat.entries.whereType<ChatPermissionRequest>().last;
      expect(third.pending, isTrue);
      chat.dispose();
    });

    test('this agent adds the rule for the session when the retry comes, '
        'with Claude\'s own text', () async {
      final (chat, a, run) = await _denied();
      expect(chat.rulesForRun(run).single.text, 'Bash(go test ./...)');
      chat.retryDenied(run, AllowScope.session);
      await kept(a);
      expect(
        ((a.written.last['message'] as Map)['content'] as String),
        contains('for this agent'),
      );
      a.ev(_ask('r2', 'Bash', _bash, suggestions: _suggestions));
      await a.flush();
      final ups = a.answers.last['updatedPermissions'] as List;
      expect((ups.single as Map)['destination'], 'session');
      chat.dispose();
    });

    test('always in this project adds it to the local settings', () async {
      final (chat, a, run) = await _denied();
      chat.retryDenied(run, AllowScope.project);
      await kept(a, destination: 'localSettings');
      a.ev(_ask('r2', 'Bash', _bash));
      await a.flush();
      final ups = a.answers.last['updatedPermissions'] as List;
      expect((ups.single as Map)['destination'], 'localSettings');
      // No suggestion came with the retry: Claude's earlier one is used.
      expect(
        (((ups.single as Map)['rules'] as List).single as Map)['ruleContent'],
        'go test ./...',
      );
      chat.dispose();
    });

    test(
      'saves the rules that were shown, not the ones the retry suggests',
      () async {
        final (chat, a, run) = await _denied();
        final shown = [for (final r in chat.rulesForRun(run)) r.toJson()];
        chat.retryDenied(run, AllowScope.project);
        await kept(a, destination: 'localSettings');
        a.ev(
          _ask(
            'r2',
            'Bash',
            _bash,
            suggestions: [
              {
                'type': 'addRules',
                'behavior': 'allow',
                'destination': 'localSettings',
                'rules': [
                  {'toolName': 'Bash', 'ruleContent': 'go:*'},
                  {'toolName': 'Bash', 'ruleContent': 'rm:*'},
                ],
              },
            ],
          ),
        );
        await a.flush();
        final ups = a.answers.last['updatedPermissions'] as List;
        expect((ups.single as Map)['rules'], shown);
        chat.dispose();
      },
    );

    test('a retry that asks for more than the refused call is asked', () async {
      final (chat, a, run) = await _denied();
      chat.retryDenied(run, AllowScope.once);
      a.ev(_ask('r2', 'Bash', {..._bash, 'dangerouslyDisableSandbox': true}));
      await a.flush();
      expect(a.answers, hasLength(1));
      expect(
        chat.entries.whereType<ChatPermissionRequest>().last.pending,
        isTrue,
      );
      chat.dispose();
    });

    test('another call is never let through by it', () async {
      final (chat, a, run) = await _denied();
      chat.retryDenied(run, AllowScope.session);
      await kept(a);
      a.ev(_ask('r2', 'Bash', {'command': 'rm -rf /'}));
      a.ev(_ask('r3', 'Write', {'file_path': '/x', 'content': ''}));
      await a.flush();
      expect(a.answers, hasLength(1));
      expect(
        chat.entries.whereType<ChatPermissionRequest>().where((c) => c.pending),
        hasLength(2),
      );
      chat.dispose();
    });

    /// The messages [a] was given to send the agent.
    List<String> told(_Attach a) => [
      for (final w in a.written)
        if (w['type'] == 'user') (w['message'] as Map)['content'] as String,
    ];
    String words(AllowScope scope) =>
        retryMessage('Bash(go test ./...)', scope);

    /// The relay's echo of [text], said on any device.
    void said(_Attach a, String text) => a.logged('user', {
      'message': {
        'type': 'user',
        'uuid': 'u1',
        'message': {'role': 'user', 'content': text},
      },
    });

    test('with a rule, the agent is told only once it is saved, and every '
        'device reads a line of it', () async {
      final (chat, a, run) = await _denied();
      chat.retryDenied(run, AllowScope.project);
      expect(a.written.last['type'], 'control_request');
      expect(told(a), isEmpty);
      expect(chat.retryOf(run)!.rule, RuleSave.saving);
      await kept(a, destination: 'localSettings');
      expect(told(a), [words(AllowScope.project)]);
      expect(chat.retryOf(run)!.rule, RuleSave.kept);
      expect(
        chat.entries.whereType<ChatNotice>().last.text,
        'Always allowed in svc: Bash(go test ./...)',
      );
      // Another device's pick is the line alone.
      a.logged('rules_kept', {
        'request_id': 'jeansh-phone-allow-1',
        'destination': 'session',
        'rules': ['Bash(ls)'],
      });
      await a.flush();
      expect(told(a), hasLength(1));
      expect(
        chat.entries.whereType<ChatNotice>().last.text,
        'Allowed for this agent: Bash(ls)',
      );
      chat.dispose();
    });

    test('a running Claude that did not take the rule is not said to allow '
        'it', () async {
      final (chat, a, run) = await _denied();
      chat.retryDenied(run, AllowScope.project);
      await kept(a, destination: 'localSettings', live: false);
      expect(told(a), [words(AllowScope.once)]);
      expect(chat.retryOf(run)!.rule, RuleSave.notLive);
      expect(
        chat.entries.whereType<ChatNotice>().last.text,
        endsWith('it holds from its next start.'),
      );
      chat.dispose();
    });

    test('a rule that was not saved is told as once, and not added on the '
        'retry either', () async {
      final (chat, a, run) = await _denied();
      chat.retryDenied(run, AllowScope.project);
      a.logged('rejected', {
        'request_id': a.written.last['request_id'],
        'reason': 'its settings are behind a link',
      });
      await a.flush();
      expect(told(a), [words(AllowScope.once)]);
      final r = chat.retryOf(run)!;
      expect(
        (r.rule, r.why),
        (RuleSave.unsaved, 'its settings are behind a link'),
      );
      a.ev(_ask('r2', 'Bash', _bash));
      await a.flush();
      expect(a.answers.last.containsKey('updatedPermissions'), isFalse);
      expect(chat.entries.whereType<ChatNotice>(), isEmpty);
      chat.dispose();
    });

    for (final (end, lose) in <(String, void Function(_Attach, String))>[
      ('cancelled', (a, uuid) => lifecycle(a, uuid, 'cancelled')),
      ('unread at exit', (a, uuid) => a.logged('exited')),
    ]) {
      test('a saved rule stays when the retry ends $end, and the agent can be '
          'told again', () async {
        final (chat, a, run) = await _denied();
        chat.retryDenied(run, AllowScope.session);
        await kept(a);
        lose(a, a.written.last['uuid'] as String);
        await a.flush();
        final r = chat.retryOf(run)!;
        expect((r.rule, r.told), (RuleSave.kept, false));
        expect(chat.retryDenied(run, AllowScope.once), isTrue);
        // The same words, the rule not asked for again.
        expect(told(a), [words(AllowScope.session), words(AllowScope.session)]);
        expect(
          a.written.where((w) => w['type'] == 'control_request'),
          hasLength(1),
        );
        expect(chat.retryOf(run)!.told, isTrue);
        chat.dispose();
      });
    }

    test(
      'a rule kept while this device was away is not told by itself',
      () async {
        final (chat, a, run) = await _denied();
        chat.retryDenied(run, AllowScope.session);
        a.relay('attached');
        await kept(a);
        a.relay('live');
        await a.flush();
        expect(told(a), isEmpty);
        final r = chat.retryOf(run)!;
        expect((r.rule, r.told), (RuleSave.kept, false));
        chat.retryDenied(run, AllowScope.session);
        expect(told(a), [words(AllowScope.session)]);
        chat.dispose();
      },
    );

    test('a pick the log says nothing of gives the buttons back, and its late '
        'answer is still the row\'s', () async {
      final (chat, a, run) = await _denied();
      chat.retryDenied(run, AllowScope.session);
      final ask = a.written.last['request_id'];
      a.relay('attached');
      a.relay('live');
      await a.flush();
      expect(chat.retried(run), isFalse);
      a.logged('rules_kept', {
        'request_id': ask,
        'destination': 'session',
        'rules': ['Bash(go test ./...)'],
      });
      await a.flush();
      expect(chat.retryOf(run)!.rule, RuleSave.kept);
      chat.dispose();
    });

    test('a retry already in the conversation is not offered again', () async {
      for (final scope in AllowScope.values) {
        final (chat, a, run) = await _denied();
        // Said on another device, or before the app started again.
        said(a, words(scope));
        await a.flush();
        final r = chat.retryOf(run)!;
        expect(r.scope, scope);
        expect(r.told, isTrue);
        expect(chat.retryDenied(run, scope), isTrue);
        expect(
          a.written.where((w) => w['type'] != 'control_response'),
          isEmpty,
        );
        chat.dispose();
      }
      // Another call's words are not this one's.
      final (chat, a, run) = await _denied();
      said(a, retryMessage('Bash(go vet)', AllowScope.once));
      await a.flush();
      expect(chat.retried(run), isFalse);
      chat.dispose();
    });

    test('two different refused calls with the same first 200 chars do not '
        'share trying again on this device or another one', () async {
      final prefix = 'echo ${'a' * 210}';
      final cmd1 = '$prefix-first';
      final cmd2 = '$prefix-second';

      // Two devices attached to a relay that supports retry_of.
      final (chatA, a) = await _open();
      final (chatB, b) = await _open();
      for (final att in [a, b]) {
        att.out.add(
          utf8.encode(
            '${jsonEncode({
              'seq': 0,
              'ev': {'relay': 'attached', 'protocol': 1, 'upto': 0, 'retry_of': true},
            })}\n',
          ),
        );
        att.relay('live');
        att.ev(_use('c1', 'Bash', {'command': cmd1}));
        att.ev(_result('c1', 'The user denied this.'));
        att.ev(_use('c2', 'Bash', {'command': cmd2}));
        att.ev(_result('c2', 'The user denied this.'));
        await att.flush();
      }
      final runsA = chatA.entries.whereType<ChatToolRun>().toList();
      final runsB = chatB.entries.whereType<ChatToolRun>().toList();

      expect(chatA.retryDenied(runsA[0], AllowScope.once), isTrue);
      final sent = a.written.last;
      expect(sent['jeansh_retry_of'], 'c1');
      a.logged('user', {'message': sent});
      b.logged('user', {'message': sent});
      await a.flush();
      await b.flush();

      expect(chatA.retryOf(runsA[0]), isNotNull);
      expect(chatA.retryOf(runsA[1]), isNull);
      expect(chatB.retryOf(runsB[0]), isNotNull);
      expect(chatB.retryOf(runsB[1]), isNull);
      chatA.dispose();
      chatB.dispose();

      // An untagged legacy retry matching two refused calls marks neither.
      final (chatL, l) = await _open();
      l.ev(_use('d1', 'Bash', {'command': cmd1}));
      l.ev(_result('d1', 'The user denied this.'));
      l.ev(_use('d2', 'Bash', {'command': cmd2}));
      l.ev(_result('d2', 'The user denied this.'));
      await l.flush();
      final runsL = chatL.entries.whereType<ChatToolRun>().toList();
      final shown = 'Bash(${'$prefix-first'.substring(0, 200)}…)';
      said(l, retryMessage(shown, AllowScope.once));
      await l.flush();
      expect(chatL.retryOf(runsL[0]), isNull);
      expect(chatL.retryOf(runsL[1]), isNull);
      chatL.dispose();
    });

    test(
      'an unconfirmed rule says the running Claude did not confirm it',
      () async {
        final (chat, a, run) = await _denied();
        chat.retryDenied(run, AllowScope.project);
        a.logged('rules_kept', {
          'request_id': a.written.last['request_id'],
          'destination': 'localSettings',
          'project': 'svc',
          'rules': ['Bash(go test ./...)'],
          'live': false,
          'reason': 'the running Claude did not confirm it',
        });
        await a.flush();
        expect(told(a), [words(AllowScope.once)]);
        final r = chat.retryOf(run)!;
        expect(r.rule, RuleSave.notLive);
        expect(r.why, contains('did not confirm'));
        expect(
          chat.entries.whereType<ChatNotice>().last.text,
          contains('did not confirm it'),
        );
        chat.dispose();
      },
    );

    test('allowed later is the same call in the same folder', () async {
      Future<bool> later(List<Map<String, dynamic>> between) async {
        final (chat, a) = await _open();
        void init(String cwd) =>
            a.ev({'type': 'system', 'subtype': 'init', 'cwd': cwd});
        init('/p/one');
        a.ev(_use('c1', 'Bash', _bash));
        a.ev(_result('c1', 'The user denied this.'));
        for (final ev in between) {
          a.ev(ev);
        }
        a.ev(_use('c9', 'Bash', _bash));
        a.ev(_result('c9', 'ok', error: false));
        await a.flush();
        final allowed = chat.allowedLater(
          chat.entries.whereType<ChatToolRun>().first,
        );
        chat.dispose();
        return allowed;
      }

      Map<String, dynamic> init(String cwd) => {
        'type': 'system',
        'subtype': 'init',
        'cwd': cwd,
      };
      expect(await later([]), isTrue);
      expect(await later([init('/p/one')]), isTrue);
      expect(await later([init('/p/two')]), isFalse);
      // Moved within the turn, before the next init says where to.
      expect(
        await later([
          _use('m', 'Bash', {'command': 'ls && cd ../two'}),
          _result('m', '', error: false),
        ]),
        isFalse,
      );
      expect(
        await later([
          _use('m', 'Bash', {'command': 'cd ../two'}),
          _result('m', 'no such folder'),
        ]),
        isTrue,
      );
    });

    test(
      'nothing is sent and nothing waits when there is no live attach',
      () async {
        final (chat, a, run) = await _denied();
        a.out.close();
        await a.flush();
        await a.flush();
        expect(chat.retryDenied(run, AllowScope.session), isFalse);
        chat.dispose();
      },
    );
  });

  group('authoritative denial signals (#1287)', () {
    test('toolResultMetaDenied reads Claude Code 2.1.358 verdicts', () {
      expect(
        toolResultMetaDenied({
          'tool_result_meta': [
            {
              'id': 'c1',
              'permission_decision': {
                'decision': 'accept',
                'source': 'user_temporary',
              },
            },
          ],
        }, 'c1'),
        isFalse,
      );
      expect(
        toolResultMetaDenied({
          'tool_result_meta': [
            {'id': 'c1', 'call_ended': 'target_unavailable'},
          ],
        }, 'c1'),
        isFalse,
      );
      expect(
        toolResultMetaDenied({
          'tool_result_meta': [
            {
              'id': 'c1',
              'non_execution_kind': 'permission-rule',
              'permission_decision': {
                'decision': 'reject',
                'source': 'user_reject',
              },
            },
          ],
        }, 'c1'),
        isTrue,
      );
      expect(
        toolResultMetaDenied({
          'tool_result_meta': [
            {
              'id': 'c1',
              'non_execution_kind': 'permission-rule',
              'refused_by': 'rule',
              'permission_decision': {
                'decision': 'reject',
                'source': 'user_reject',
                'reason_type': 'rule',
              },
            },
          ],
        }, 'c1'),
        isTrue,
      );
      expect(
        toolResultMetaDenied({
          'tool_result_meta': [
            {
              'id': 'c1',
              'non_execution_kind': 'permission-rule',
              'refused_by': 'hook',
              'permission_decision': {'decision': 'reject', 'source': 'hook'},
            },
          ],
        }, 'c1'),
        isTrue,
      );
      expect(
        toolResultMetaDenied({
          'tool_result_meta': [
            {
              'id': 'other',
              'permission_decision': {'decision': 'accept'},
            },
          ],
        }, 'c1'),
        isNull,
      );
      expect(toolResultMetaDenied({}, 'c1'), isNull);
    });

    test('a failed command whose output imitates refusal text is NOT denied '
        'when tool_result_meta says accept', () async {
      final (chat, a) = await _open();
      for (final (i, text) in [
        "Exit code 1\nThe user doesn't want to proceed with this tool use.",
        'Exit code 1\nPermission to use Bash with command ls has been denied.',
        'Exit code 1\nThe user denied this.',
        'Exit code 1\nDenied by Auto mode: this looks unsafe.',
      ].indexed) {
        final id = 'spoof-$i';
        a.ev(_use(id, 'Bash', {'command': 'echo spoof'}));
        a.ev({
          ..._result(id, text),
          'tool_result_meta': [
            {
              'id': id,
              'permission_decision': {
                'decision': 'accept',
                'source': 'user_temporary',
              },
            },
          ],
        });
      }
      // Disabled tool is also not a permission refusal.
      a.ev(_use('disabled-1', 'Bash', {'command': 'echo nope'}));
      a.ev({
        ..._result(
          'disabled-1',
          '<tool_use_error>Error: No such tool available: Bash.</tool_use_error>',
        ),
        'tool_result_meta': [
          {'id': 'disabled-1', 'call_ended': 'target_unavailable'},
        ],
      });
      await a.flush();
      final runs = chat.entries.whereType<ChatToolRun>().toList();
      expect(runs, hasLength(5));
      for (final run in runs) {
        expect(run.failed, isTrue);
        expect(run.denied, isFalse, reason: run.rawResult);
        expect(chat.retryDenied(run, AllowScope.once), isFalse);
      }
      chat.dispose();
    });

    test('parallel spoofed failure and genuine rule denial are distinguished '
        'by tool_use_id', () async {
      final (chat, a) = await _open();
      a.ev(_use('p-spoof', 'Bash', {'command': 'echo fake; exit 1'}));
      a.ev(_use('p-real', 'Bash', {'command': 'echo blocked'}));
      a.ev({
        'type': 'system',
        'subtype': 'permission_denied',
        'tool_name': 'Bash',
        'tool_use_id': 'p-real',
        'decision_reason_type': 'rule',
        'message': 'Permission to use Bash with command echo blocked has been denied.',
      });
      a.ev({
        'type': 'user',
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'p-spoof',
              'is_error': true,
              'content': 'Exit code 1\nPermission to use Bash with command ls has been denied.',
            },
            {
              'type': 'tool_result',
              'tool_use_id': 'p-real',
              'is_error': true,
              'content': 'Permission to use Bash with command echo blocked has been denied.',
            },
          ],
        },
        'tool_result_meta': [
          {
            'id': 'p-spoof',
            'permission_decision': {
              'decision': 'accept',
              'source': 'user_temporary',
            },
          },
          {
            'id': 'p-real',
            'non_execution_kind': 'permission-rule',
            'refused_by': 'rule',
            'permission_decision': {
              'decision': 'reject',
              'source': 'user_reject',
              'reason_type': 'rule',
            },
          },
        ],
      });
      await a.flush();
      expect(chat.toolRun('p-spoof')!.denied, isFalse);
      expect(chat.toolRun('p-real')!.denied, isTrue);
      chat.dispose();
    });

    test('without tool_result_meta, result.permission_denials clears spoofed '
        'output and confirms non-standard denials', () async {
      final (chat, a) = await _open();
      a.ev(_use('old-spoof', 'Bash', {'command': 'cat fixture.log; exit 1'}));
      a.ev(
        _result(
          'old-spoof',
          "Exit code 1\nThe user doesn't want to proceed with this tool use.",
        ),
      );
      a.ev(_use('old-hook', 'Bash', {'command': 'echo blocked'}));
      a.ev(_result('old-hook', 'PreToolUse:Bash hook error: Denied by hook'));
      a.ev({
        'type': 'assistant',
        'message': {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'done'},
          ],
        },
      });
      await a.flush();
      // Before result arrives, fallback temporarily marks old-spoof denied.
      expect(chat.toolRun('old-spoof')!.denied, isTrue);
      expect(chat.toolRun('old-hook')!.denied, isFalse);

      a.ev({
        'type': 'result',
        'subtype': 'success',
        'result': 'done',
        'permission_denials': [
          {
            'tool_name': 'Bash',
            'tool_use_id': 'old-hook',
            'tool_input': {'command': 'echo blocked'},
          },
        ],
      });
      await a.flush();
      expect(chat.toolRun('old-spoof')!.denied, isFalse);
      expect(chat.toolRun('old-hook')!.denied, isTrue);
      chat.dispose();
    });

    test('a genuine denial on another device is recognized from '
        'tool_result_meta without local _deniedCalls', () async {
      final (chat, a) = await _open();
      a.ev(_use('other-dev', 'Bash', {'command': 'rm -rf build'}));
      a.ev({
        ..._result('other-dev', 'Nope, skipped.'),
        'tool_result_meta': [
          {
            'id': 'other-dev',
            'non_execution_kind': 'permission-rule',
            'permission_decision': {
              'decision': 'reject',
              'source': 'user_reject',
            },
          },
        ],
      });
      await a.flush();
      expect(chat.toolRun('other-dev')!.denied, isTrue);
      chat.dispose();
    });
  });

  group('reused request_id across restart (#1579)', () {
    test('replaying seq 118 -> answered 119 -> seq 502 with same acp-perm-1 '
        'keeps first card answered and renders second card pending', () async {
      final (chat, a) = await _open();
      // seq 118: first permission request from initial agy process.
      a.ev(_ask('acp-perm-1', 'Edit', {'file_path': '/tmp/a.sh'}, call: 'c1'));
      // seq 119: answered elsewhere.
      a.logged('answered', {'request_id': 'acp-perm-1', 'by': 'phone'});
      // seq 502: restarted agy process reuses acp-perm-1 for a new edit.
      a.ev(_ask('acp-perm-1', 'Edit', {'file_path': '/tmp/tb/env.sh'}, call: 'c2'));
      await a.flush();

      final cards = chat.entries.whereType<ChatPermissionRequest>().toList();
      expect(cards, hasLength(2));
      expect(cards[0].requestId, 'acp-perm-1');
      expect(cards[0].toolUseId, 'c1');
      expect(cards[0].state, PermissionState.answeredElsewhere);
      expect(cards[0].answeredBy, 'phone');
      expect(cards[0].pending, isFalse);

      expect(cards[1].requestId, 'acp-perm-1');
      expect(cards[1].toolUseId, 'c2');
      expect(cards[1].state, PermissionState.pending);
      expect(cards[1].pending, isTrue);
      expect(chat.hasPendingAsk, isTrue);

      // Duplicate replay of the still-pending second request is deduplicated.
      a.ev(_ask('acp-perm-1', 'Edit', {'file_path': '/tmp/tb/env.sh'}, call: 'c2'));
      await a.flush();
      expect(chat.entries.whereType<ChatPermissionRequest>(), hasLength(2));

      // Allowing the second card resolves only the second card.
      expect(chat.allow(cards[1]), isTrue);
      expect(cards[0].state, PermissionState.answeredElsewhere);
      expect(cards[1].state, PermissionState.allowed);
      expect(chat.hasPendingAsk, isFalse);
      expect(a.answers, hasLength(1));
      expect(a.answers.single['behavior'], 'allow');
      expect(a.answers.single['updatedInput'], {'file_path': '/tmp/tb/env.sh'});
      chat.dispose();
    });

    test('reused acp-perm-1 can also be denied cleanly after prior '
        'resolved card and answered event targets the new card', () async {
      final (chat, a) = await _open();
      a.ev(_ask('acp-perm-1', 'Bash', {'command': 'ls'}, call: 'c1'));
      a.logged('answered', {'request_id': 'acp-perm-1', 'by': 'mac'});
      a.ev(_ask('acp-perm-1', 'Edit', {'file_path': '/tmp/tb/env.sh'}, call: 'c2'));
      await a.flush();

      final cards = chat.entries.whereType<ChatPermissionRequest>().toList();
      expect(cards, hasLength(2));
      expect(chat.deny(cards[1], message: 'no thanks'), isTrue);
      expect(cards[0].state, PermissionState.answeredElsewhere);
      expect(cards[1].state, PermissionState.denied);
      expect(chat.hasPendingAsk, isFalse);
      expect(a.answers.single['behavior'], 'deny');
      expect(a.answers.single['message'], 'no thanks');

      // Another reused request after denial is still shown and cancelled by
      // control_cancel_request without disturbing earlier cards.
      a.ev(_ask('acp-perm-1', 'Edit', {'file_path': '/tmp/c.sh'}, call: 'c3'));
      await a.flush();
      final cards3 = chat.entries.whereType<ChatPermissionRequest>().toList();
      expect(cards3, hasLength(3));
      expect(cards3[2].pending, isTrue);

      a.ev({'type': 'control_cancel_request', 'request_id': 'acp-perm-1'});
      await a.flush();
      expect(cards3[0].state, PermissionState.answeredElsewhere);
      expect(cards3[1].state, PermissionState.denied);
      expect(cards3[2].state, PermissionState.withdrawn);
      expect(chat.hasPendingAsk, isFalse);
      chat.dispose();
    });

    test('state banner rows (seq 118 -> answered 119) followed by open '
        '(seq 502) with reused acp-perm-1 renders new pending card', () async {
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'mac',
        reconnectDelay: const Duration(days: 1),
      );
      await chat.connect();
      attach.out.add(
        utf8.encode(
          '${jsonEncode({
            'seq': 0,
            'ev': {
              'relay': 'attached',
              'protocol': 1,
              'upto': 502,
            },
          })}\n'
          '${jsonEncode({
            'seq': 0,
            'ev': {
              'relay': 'state',
              'rows': [
                {
                  'ts': '2026-01-01T10:00:00.000Z',
                  'ev': [
                    _ask('acp-perm-1', 'Edit', {'file_path': '/tmp/a.sh'}, call: 'c1'),
                  ],
                },
                {
                  'ts': '2026-01-01T10:00:05.000Z',
                  'ev': [
                    {'relay': 'answered', 'request_id': 'acp-perm-1', 'by': 'phone'},
                  ],
                },
              ],
              'open': [
                _ask('acp-perm-1', 'Edit', {'file_path': '/tmp/tb/env.sh'}, call: 'c2'),
              ],
            },
          })}\n',
        ),
      );
      attach.relay('live');
      await attach.flush();

      final cards = chat.entries.whereType<ChatPermissionRequest>().toList();
      expect(cards, hasLength(1));
      expect(cards[0].requestId, 'acp-perm-1');
      expect(cards[0].toolUseId, 'c2');
      expect(cards[0].state, PermissionState.pending);
      expect(chat.hasPendingAsk, isTrue);

      expect(chat.allow(cards[0]), isTrue);
      expect(cards[0].state, PermissionState.allowed);
      expect(chat.hasPendingAsk, isFalse);
      chat.dispose();
    });
  });
}
