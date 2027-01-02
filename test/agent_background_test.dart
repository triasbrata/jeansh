import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_background.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/sub_message.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/session/terminal_session.dart';

// The events below are the shapes Claude Code 2.1.353 wrote to stream-json
// when probed (a background Bash, a Monitor, a stop_task, a sub-agent and a
// background one), with the ids shortened.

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
  void relay(String kind, [Map<String, dynamic> more = const {}]) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind, ...more},
      })}\n',
    ),
  );
  Future<void> flush() => Future<void>.delayed(Duration.zero);
}

Future<(AgentChat, _Attach)> _open({AgentHistory? history}) async {
  final attach = _Attach();
  final chat = AgentChat(
    open: (_) async => attach.channel,
    ws: 'w',
    tab: 't',
    device: 'mac',
    sessionId: history == null ? null : 'sess-1',
    history: history,
    reconnectDelay: const Duration(milliseconds: 10),
  );
  await chat.connect();
  attach.relay('attached');
  attach.relay('live', {'upto': 0});
  await attach.flush();
  return (chat, attach);
}

Map<String, dynamic> _call(
  String id,
  String name,
  Map<String, dynamic> input, {
  String? parent,
}) => {
  'type': 'assistant',
  'parent_tool_use_id': parent,
  'message': {
    'role': 'assistant',
    'content': [
      {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
    ],
  },
};

Map<String, dynamic> _result(String id, String out, {String? parent}) => {
  'type': 'user',
  'parent_tool_use_id': parent,
  'message': {
    'role': 'user',
    'content': [
      {'type': 'tool_result', 'tool_use_id': id, 'content': out},
    ],
  },
};

Map<String, dynamic> _says(String text, {String? parent}) => {
  'type': 'assistant',
  'parent_tool_use_id': parent,
  'message': {
    'role': 'assistant',
    'content': [
      {'type': 'text', 'text': text},
    ],
  },
};

Map<String, dynamic> _sys(String sub, Map<String, dynamic> more) => {
  'type': 'system',
  'subtype': sub,
  ...more,
};

Map<String, dynamic> _listed(List<Map<String, dynamic>> tasks) =>
    _sys('background_tasks_changed', {'tasks': tasks});

Map<String, dynamic> _shell(String id, String desc) => {
  'task_id': id,
  'run_id': 'run-$id',
  'task_type': 'local_bash',
  'description': desc,
  'start_time': 1797842248285,
};

Map<String, dynamic> _agentTask(String id, String desc) => {
  'task_id': id,
  'run_id': 'run-$id',
  'task_type': 'local_agent',
  'subagent_type': 'general-purpose',
  'description': desc,
  'start_time': 1797842537491,
};

Map<String, dynamic> _started(
  String id,
  String tool,
  String desc, {
  bool agent = false,
  Map<String, dynamic> more = const {},
}) => _sys('task_started', {
  'task_id': id,
  'run_id': 'run-$id',
  'tool_use_id': tool,
  'description': desc,
  'is_backgrounded': true,
  'task_type': agent ? 'local_agent' : 'local_bash',
  if (agent) 'subagent_type': 'general-purpose',
  ...more,
});

Map<String, dynamic> _ended(
  String id,
  String tool,
  String status, {
  String summary = 'done',
  int ms = 6028,
  Map<String, dynamic>? usage,
}) {
  return _sys('task_notification', {
    'task_id': id,
    'run_id': 'run-$id',
    'tool_use_id': tool,
    'status': status,
    'output_file': '/tmp/x/tasks/$id.output',
    'summary': summary,
    'duration_ms': ms,
    'usage': ?usage,
  });
}

Map<String, dynamic> _updated(String id, String status) =>
    _sys('task_updated', {
      'task_id': id,
      'patch': {'status': status, 'end_time': 1797842254313},
    });

Map<String, dynamic> _result_(String text, {Map<String, dynamic>? origin}) => {
  'type': 'result',
  'subtype': 'success',
  'result': text,
  'origin': ?origin,
};

final _init = _sys('init', {'session_id': 's'});

List<ChatEntry> _main(AgentChat c) => c.entries;

void main() {
  group('background shells', () {
    test(
      'an agent that ends its turn with a task running is Idle · 1 running, '
      'not done and not stuck; the end is a row and a turn of its own',
      () async {
        final (chat, a) = await _open();
        a.relay('user', {
          'message': {
            'type': 'user',
            'message': {'role': 'user', 'content': 'start it'},
          },
        });
        a.ev(_init);
        a.ev(
          _call('toolu_1', 'Bash', {
            'command': 'sleep 6; echo BGDONE',
            'description': 'Sleep 6',
            'run_in_background': true,
          }),
        );
        a.ev(_listed([_shell('b1', 'Sleep 6')]));
        a.ev(_started('b1', 'toolu_1', 'Sleep 6'));
        a.ev(_result('toolu_1', 'Command running in background with ID: b1'));
        a.ev(_says('started'));
        a.ev(_result_('started'));
        await a.flush();
        expect(chat.working, isFalse);
        expect(chat.backgroundRunning, 1);
        expect(chat.activityLabel, 'Idle · 1 running');
        final task = chat.backgroundTasks.single;
        expect(task.kind, BgKind.shell);
        expect(task.description, 'Sleep 6');
        expect(task.toolUseId, 'toolu_1');
        expect(task.running, isTrue);

        // It ends: the notification, the list, and the turn Claude starts by
        // itself (no user message before it, an init and a result whose origin
        // is task-notification).
        a.ev(_updated('b1', 'completed'));
        a.ev(
          _ended(
            'b1',
            'toolu_1',
            'completed',
            summary: 'Background command "Sleep 6" completed (exit code 0)',
          ),
        );
        a.ev(_listed([]));
        a.ev(_init);
        await a.flush();
        expect(chat.working, isTrue, reason: 'init opens a turn of its own');
        expect(chat.activityLabel, 'Working');
        a.ev(_says('The command finished.'));
        a.ev(
          _result_(
            'The command finished.',
            origin: {'kind': 'task-notification', 'producer': 'session-task'},
          ),
        );
        await a.flush();
        expect(chat.working, isFalse);
        expect(chat.activityLabel, 'Idle');
        expect(chat.backgroundRunning, 0);
        final done = chat.backgroundTasks.single;
        expect(done.status, BgStatus.completed);
        expect(done.duration, const Duration(milliseconds: 6028));
        expect(done.outputFile, '/tmp/x/tasks/b1.output');
        final notes = _main(chat).whereType<ChatNotice>().toList();
        expect(
          notes.single.text,
          'Background command "Sleep 6" completed (exit code 0)',
        );
        expect(chat.taskOfNote(notes.single), same(done));
        chat.dispose();
      },
    );

    test('a stopped task and a failed one say so, once', () async {
      final (chat, a) = await _open();
      a.ev(_started('b1', 't1', 'watch'));
      a.ev(_updated('b1', 'killed'));
      a.ev(_ended('b1', 't1', 'stopped', summary: 'watch'));
      a.ev(_started('b2', 't2', 'build'));
      a.ev(
        _ended(
          'b2',
          't2',
          'failed',
          summary: 'Background command "build" failed (exit code 2)',
        ),
      );
      // The same notification replayed (a reconnect) adds no second row.
      a.ev(
        _ended(
          'b2',
          't2',
          'failed',
          summary: 'Background command "build" failed (exit code 2)',
        ),
      );
      await a.flush();
      final notes = _main(chat).whereType<ChatNotice>().toList();
      expect(notes.map((n) => n.text), [
        'Stopped: watch',
        'Background command "build" failed (exit code 2)',
      ]);
      expect(notes[1].failed, isTrue);
      expect(chat.backgroundTasks.first.status, BgStatus.stopped);
      chat.dispose();
    });

    test('what a shell\'s own sub-agent started is not the conversation\'s '
        'to count', () async {
      final (chat, a) = await _open();
      a.ev(_listed([_agentTask('ag1', 'worker')]));
      a.ev(_started('ag1', 'toolu_a', 'worker', agent: true));
      a.ev(
        _started(
          'inner',
          'toolu_in',
          'Sleep 5',
          more: {'owned_by_subagent': true, 'parent_task_id': 'ag1'},
        ),
      );
      await a.flush();
      expect(chat.backgroundRunning, 1);
      expect(chat.subAgentsRunning, 1);
      expect(chat.backgroundTasks.length, 2);
      // Claude's list never names a task a sub-agent started, and that does
      // not end it.
      a.ev(_listed([_agentTask('ag1', 'worker')]));
      await a.flush();
      expect(chat.backgroundTasks.last.running, isTrue);
      chat.dispose();
    });

    test('ids and text from the host are plain: nothing else is read', () {
      final t = BackgroundTasks();
      t.apply(_started('ok-1', 'toolu_1', 'hi\u001b[31m red\u0007'));
      t.apply(_started('bad id; rm -rf', 'toolu_2', 'x'));
      t.apply(_started('../etc', 'toolu_3', 'x'));
      expect(t.all.map((e) => e.taskId), ['ok-1']);
      expect(t.all.single.description, 'hi[31m red');
      t.apply(
        _sys('task_notification', {
          'task_id': 'ok-1',
          'status': 'completed',
          'tool_use_id': 'a b',
          'output_file': 'line\nbreak',
        }),
      );
      expect(t.all.single.outputFile, isNull);
      expect(t.all.single.toolUseId, 'toolu_1');
    });
  });

  group('sub-agents', () {
    test('a sub-agent\'s own events stay out of the conversation, in a '
        'transcript of theirs; the Agent row gets live progress', () async {
      final (chat, a) = await _open();
      a.ev(_init);
      a.ev(
        _call('toolu_A', 'Agent', {
          'description': 'fg echo',
          'subagent_type': 'general-purpose',
          'prompt': 'run echo',
        }),
      );
      a.ev(_listed([_agentTask('ag1', 'fg echo')]));
      a.ev(_started('ag1', 'toolu_A', 'fg echo', agent: true));
      a.ev(_result('toolu_A', 'Async agent launched successfully.'));
      a.ev(_says('waiting'));
      a.ev(_result_('waiting'));
      // The sub-agent works: every line carries the Agent call's id.
      a.ev(
        _call('toolu_B', 'Bash', {'command': 'echo FGSUB'}, parent: 'toolu_A'),
      );
      a.ev(
        _sys('task_progress', {
          'task_id': 'ag1',
          'tool_use_id': 'toolu_A',
          'description': 'Running Echo',
          'subagent_type': 'general-purpose',
          'last_tool_name': 'Bash',
          'usage': {'total_tokens': 7157, 'tool_uses': 1, 'duration_ms': 1044},
        }),
      );
      a.ev(_result('toolu_B', 'FGSUB', parent: 'toolu_A'));
      a.ev(_says('It printed FGSUB', parent: 'toolu_A'));
      await a.flush();

      // The main conversation: the Agent row and the main agent's own words.
      expect(
        [
          for (final e in _main(chat))
            e is ChatToolRun ? e.name : (e as ChatSaid).text,
        ],
        ['Agent', 'waiting'],
      );
      final run = chat.subAgentRun('toolu_A')!;
      expect(run.type, 'general-purpose');
      expect(run.description, 'fg echo');
      expect(run.state, SubAgentState.running);
      expect(run.toolCount, 1);
      expect(run.task!.totalTokens, 7157);
      expect(run.task!.lastTool, 'Bash');
      expect(
        [
          for (final e in run.entries)
            e is ChatToolRun ? '${e.name}:${e.result}' : (e as ChatSaid).text,
        ],
        ['Bash:FGSUB', 'It printed FGSUB'],
      );
      expect(chat.subAgentsRunning, 1);

      a.ev(_updated('ag1', 'completed'));
      a.ev(
        _ended(
          'ag1',
          'toolu_A',
          'completed',
          summary: 'It printed FGSUB',
          usage: {'total_tokens': 25257, 'tool_uses': 1, 'duration_ms': 3288},
        ),
      );
      a.ev(_listed([]));
      await a.flush();
      expect(run.state, SubAgentState.done);
      expect(run.task!.totalTokens, 25257);
      expect(chat.subAgentsRunning, 0);
      chat.dispose();
    });

    test(
      'sub-agents of sub-agents nest by the call that started them',
      () async {
        final (chat, a) = await _open();
        a.ev(_call('toolu_A', 'Agent', {'description': 'outer'}));
        a.ev(_started('ag1', 'toolu_A', 'outer', agent: true));
        a.ev(
          _call('toolu_N', 'Agent', {
            'description': 'inner',
          }, parent: 'toolu_A'),
        );
        a.ev(_started('ag2', 'toolu_N', 'inner', agent: true));
        a.ev(_says('nested says hi', parent: 'toolu_N'));
        await a.flush();
        expect(chat.subAgentsOf(null).map((r) => r.toolUseId), ['toolu_A']);
        expect(chat.subAgentsOf('toolu_A').map((r) => r.toolUseId), [
          'toolu_N',
        ]);
        expect(chat.subAgentsOf('toolu_N'), isEmpty);
        expect(chat.subAgentRun('toolu_A')!.children, ['toolu_N']);
        expect(
          (chat.subAgentRun('toolu_N')!.entries.single as ChatSaid).text,
          'nested says hi',
        );
        // Neither is in the main conversation, but the outer's row.
        expect(_main(chat).whereType<ChatToolRun>().map((r) => r.id), [
          'toolu_A',
        ]);
        expect(_main(chat).whereType<ChatSaid>(), isEmpty);
        chat.dispose();
      },
    );

    test('a stopped sub-agent is stopped, not done', () async {
      final (chat, a) = await _open();
      a.ev(_call('toolu_A', 'Agent', {'description': 'x'}));
      a.ev(_started('ag1', 'toolu_A', 'x', agent: true));
      a.ev(_updated('ag1', 'killed'));
      a.ev(_ended('ag1', 'toolu_A', 'stopped'));
      await a.flush();
      expect(chat.subAgentRun('toolu_A')!.state, SubAgentState.stopped);
      chat.dispose();
    });
  });

  group('every device sees the same', () {
    final events = <Map<String, dynamic>>[
      _init,
      _call('toolu_1', 'Bash', {
        'command': 'sleep 99',
        'run_in_background': true,
      }),
      _listed([_shell('b1', 'sleeper')]),
      _started('b1', 'toolu_1', 'sleeper'),
      _call('toolu_A', 'Agent', {'description': 'worker'}),
      _listed([_shell('b1', 'sleeper'), _agentTask('ag1', 'worker')]),
      _started('ag1', 'toolu_A', 'worker', agent: true),
      _says('inside', parent: 'toolu_A'),
      _result_('ok'),
    ];

    String shape(AgentChat c) => jsonEncode({
      'label': c.activityLabel,
      'running': [for (final t in c.runningBackground) t.taskId],
      'subs': c.subAgentsRunning,
      'sub': [
        for (final e in c.subAgentRun('toolu_A')!.entries) (e as ChatSaid).text,
      ],
      'rows': _main(c).length,
    });

    test(
      'a device that replays the whole log ends where the live one did',
      () async {
        final (live, a) = await _open();
        for (final e in events) {
          a.ev(e);
        }
        await a.flush();
        final (late, b) = await _open();
        for (final e in events) {
          b.ev(e);
        }
        await b.flush();
        expect(shape(late), shape(live));
        expect(live.activityLabel, 'Idle · 2 running');
        live.dispose();
        late.dispose();
      },
    );

    test('a replay that begins after the task began is told what runs, and '
        'the end it then sees makes its row', () async {
      final (chat, a) = await _open();
      // Nothing of the start: only a later event, then the relay's snapshot
      // once the replay is over.
      a.ev(_says('hello'));
      a.relay('background', {
        'tasks': [_shell('b1', 'sleeper'), _agentTask('ag1', 'worker')],
      });
      await a.flush();
      expect(chat.activityLabel, 'Idle · 2 running');
      expect(chat.subAgentsRunning, 1);
      expect(chat.runningBackground.first.description, 'sleeper');

      a.ev(_ended('b1', 'toolu_1', 'completed', summary: 'sleeper finished'));
      a.ev(_listed([_agentTask('ag1', 'worker')]));
      await a.flush();
      expect(chat.activityLabel, 'Idle · 1 running');
      expect(
        _main(chat).whereType<ChatNotice>().single.text,
        'sleeper finished',
      );
      chat.dispose();
    });

    test('a new process ends what the old one ran', () async {
      final (chat, a) = await _open();
      a.ev(_listed([_shell('b1', 'x')]));
      await a.flush();
      expect(chat.backgroundRunning, 1);
      a.relay('started', {'session_id': 's'});
      await a.flush();
      expect(chat.backgroundRunning, 0);
      expect(chat.backgroundTasks.single.status, BgStatus.ended);
      a.ev(_listed([_shell('b2', 'y')]));
      a.relay('exited', {'code': 0});
      await a.flush();
      expect(chat.backgroundRunning, 0);
      chat.dispose();
    });

    test('after a gap the transcript\'s task-notification line is a row, not '
        'a message of the user\'s, and the live one is not doubled', () async {
      final notification = jsonEncode({
        'type': 'user',
        'origin': {'kind': 'task-notification'},
        'message': {
          'role': 'user',
          'content': '<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>toolu_1</tool-use-id>\n<output-file>/tmp/b1.output</output-file>\n<status>completed</status>\n<summary>Background command "sleeper" completed (exit code 0)</summary>\n</task-notification>',
        },
      });
      final transcript = [
        jsonEncode({
          'type': 'user',
          'message': {'role': 'user', 'content': 'hello'},
        }),
        notification,
      ];
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'd',
        sessionId: 'sess-1',
        history: (_) async => transcript,
      );
      await chat.connect();
      attach.relay('attached');
      attach.relay('gap', {'requested': 1, 'first_seq': 500});
      attach.relay('live', {'upto': 600});
      attach.ev(_says('after'));
      await attach.flush();
      await attach.flush();
      final said = _main(chat)
          .whereType<ChatSaid>()
          .map((e) => '${e.mine}:${e.text}')
          .toList();
      expect(said, ['true:hello', 'false:after']);
      final notes = _main(chat)
          .whereType<ChatNotice>()
          .map((n) => n.text)
          .toList();
      expect(
        notes,
        contains('Background command "sleeper" completed (exit code 0)'),
      );
      expect(notes.where((t) => t.contains('sleeper')).length, 1);
      chat.dispose();
    });
  });

  group('stop', () {
    test(
      'Stop asks Claude\'s own stop_task; a task already ended is left alone',
      () async {
        final (chat, a) = await _open();
        a.ev(_listed([_shell('b1', 'long')]));
        a.ev(_started('b1', 'toolu_1', 'long'));
        await a.flush();
        expect(chat.stopBackground('b1'), isTrue);
        final stop = Map<String, dynamic>.of(a.written.single);
        expect(stop.remove('request_id'), startsWith('jeansh-mac-stop-'));
        expect(stop, {
          'type': 'control_request',
          'request': {'subtype': 'stop_task', 'task_id': 'b1'},
        });
        expect(chat.backgroundTasks.single.stopping, isTrue);

        a.ev(_updated('b1', 'killed'));
        a.ev(_ended('b1', 'toolu_1', 'stopped', summary: 'long'));
        a.ev(_listed([]));
        await a.flush();
        expect(chat.backgroundRunning, 0);
        // A second tap, or another device's, after it ended: nothing is sent.
        final sent = a.written.length;
        expect(chat.stopBackground('b1'), isFalse);
        expect(chat.stopBackground('nope'), isFalse);
        expect(a.written.length, sent);
        chat.dispose();
      },
    );

    test('Claude refusing a stop for a task that is still running says so; '
        'for one that had just ended it says nothing', () async {
      final (chat, a) = await _open();
      a.ev(_listed([_shell('b1', 'long'), _shell('b2', 'other')]));
      await a.flush();
      chat.stopBackground('b1');
      chat.stopBackground('b2');
      final ids = [for (final w in a.written) w['request_id'] as String];
      // b2 ended just before Claude read the stop.
      a.ev(_ended('b2', 't2', 'completed', summary: 'other done'));
      a.ev(_listed([_shell('b1', 'long')]));
      a.ev({
        'type': 'control_response',
        'response': {
          'subtype': 'error',
          'request_id': ids[1],
          'error': 'No running task',
        },
      });
      a.ev({
        'type': 'control_response',
        'response': {
          'subtype': 'error',
          'request_id': ids[0],
          'error': 'refused',
        },
      });
      await a.flush();
      final failed = _main(chat)
          .whereType<ChatNotice>()
          .where((n) => n.failed)
          .toList();
      expect(failed.single.text, 'The task was not stopped: refused');
      expect(chat.backgroundTasks.first.stopping, isFalse);
      chat.dispose();
    });

    test('nothing is sent while the attach is down', () async {
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'd',
      );
      await chat.connect();
      attach.ev(_listed([_shell('b1', 'x')]));
      await attach.flush();
      expect(chat.stopBackground('b1'), isFalse);
      expect(chat.backgroundTasks.single.stopping, isFalse);
      chat.dispose();
    });
  });

  group('what the host is asked for', () {
    test('the commands name ids and quote them, never a path', () {
      expect(
        AgentCommands.taskTail('sess-1', 'b1'),
        endsWith("tasktail --session 'sess-1' --task 'b1' --lines 20"),
      );
      expect(
        AgentCommands.taskTail('s', "x'; rm -rf /; '"),
        isNot(contains("x'; rm")),
      );
      expect(
        AgentCommands.subAgents('sess-1'),
        endsWith("subagents --session 'sess-1'"),
      );
      expect(
        AgentCommands.subAgent('sess-1', 'agent-a1'),
        endsWith("subagent --session 'sess-1' --file 'agent-a1'"),
      );
    });

    Future<(AgentChat, _Attach, List<String>)> openWith({
      Future<String> Function(String, String)? tail,
      Future<List<String>> Function(String)? subs,
      Future<List<String>> Function(String, String)? lines,
      bool session = true,
    }) async {
      final attach = _Attach();
      final asked = <String>[];
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'mac',
        sessionId: session ? '11111111-1111-4111-8111-111111111111' : null,
        taskTail: tail == null
            ? null
            : (s, t) {
                asked.add('$s $t');
                return tail(s, t);
              },
        subAgents: subs,
        subAgentLines: lines,
      );
      await chat.connect();
      attach.relay('attached');
      attach.relay('live', {'upto': 0});
      await attach.flush();
      return (chat, attach, asked);
    }

    test('a task\'s last output lines are read by ids, and cleaned', () async {
      final (chat, a, asked) = await openWith(
        tail: (_, _) async => 'one\n\u001b[31mtwo\u0007\n',
      );
      a.ev(_listed([_shell('b1', 'x')]));
      await a.flush();
      expect(await chat.refreshTaskOutput('b1'), isTrue);
      expect(asked, ['11111111-1111-4111-8111-111111111111 b1']);
      expect(chat.backgroundTasks.single.tail, ['one', '[31mtwo']);
      expect(chat.backgroundTasks.single.tailAt, isNotNull);
      // Not for a task nobody listed, a bad id, or without the helper.
      expect(await chat.refreshTaskOutput('zz'), isFalse);
      expect(await chat.refreshTaskOutput('b1; id'), isFalse);
      expect(asked.length, 1);
      chat.dispose();
      final (bare, b, _) = await openWith();
      b.ev(_listed([_shell('b1', 'x')]));
      await b.flush();
      expect(await bare.refreshTaskOutput('b1'), isFalse);
      bare.dispose();
      final (none, c, _) = await openWith(
        tail: (_, _) async => '',
        session: false,
      );
      c.ev(_listed([_shell('b1', 'x')]));
      await c.flush();
      expect(await none.refreshTaskOutput('b1'), isFalse);
      none.dispose();
    });

    test('a sub-agent\'s transcript fills a run the relay\'s log no longer '
        'holds, nested calls included, and never replaces more with less', () async {
      final meta =
          '{"agentType":"general-purpose","description":"outer","toolUseId":"toolu_A"}';
      final (chat, a, _) = await openWith(
        subs: (_) async => [
          'agent-a1\t$meta\t2\t900\t2026-12-21T08:42:19.500Z',
        ],
        lines: (_, file) async => [
          jsonEncode(_call('toolu_B', 'Bash', {'command': 'ls'})),
          jsonEncode(_result('toolu_B', 'files')),
          jsonEncode(_call('toolu_N', 'Agent', {'description': 'inner'})),
          'not json {',
          jsonEncode(_says('all done')),
        ],
      );
      // The replay began after the call; only the task is known.
      a.ev(_started('ag1', 'toolu_A', 'outer', agent: true));
      a.ev(_says('live one', parent: 'toolu_A'));
      await a.flush();
      final run = chat.subAgentRun('toolu_A')!;
      expect(run.entries.length, 1);
      expect(await chat.loadSubAgentHistory('toolu_A'), isTrue);
      expect(
        [
          for (final e in run.entries)
            e is ChatToolRun ? '${e.name}:${e.result}' : (e as ChatSaid).text,
        ],
        // The live one, in none of the file's lines, is kept after them.
        ['Bash:files', 'Agent:null', 'all done', 'live one'],
      );
      // The nested call it found is a sub-agent under this one.
      expect(chat.subAgentsOf('toolu_A').map((r) => r.toolUseId), ['toolu_N']);
      // What the transcript does not have yet stays after what it has.
      for (var i = 0; i < 5; i++) {
        a.ev(_says('more $i', parent: 'toolu_A'));
      }
      await a.flush();
      expect(await chat.loadSubAgentHistory('toolu_A'), isTrue);
      expect(run.entries.length, 9);
      expect((run.entries.last as ChatSaid).text, 'more 4');
      // Unknown to the host, or not an id: nothing.
      expect(await chat.loadSubAgentHistory('toolu_zzz'), isFalse);
      expect(await chat.loadSubAgentHistory('a b'), isFalse);
      chat.dispose();
    });

    test('a transcript behind the live events loses none of them, and puts '
        'what was said in its place', () async {
      final meta = '{"agentType":"general-purpose","toolUseId":"toolu_A"}';
      Map<String, dynamic> told(String t) => {
        'type': 'user',
        'message': {'content': t},
      };
      var file = <String>[];
      final (chat, a, _) = await openWith(
        subs: (_) async => ['agent-a1\t$meta\t0\t9\t2026-12-21T08:42:19Z'],
        lines: (_, _) async => file,
      );
      a.ev(_started('ag1', 'toolu_A', 'outer', agent: true));
      List<String> texts() => [
        for (final e in chat.subAgentRun('toolu_A')!.entries)
          (e as ChatSaid).text,
      ];
      // Live holds the end alone, the file the start.
      for (final t in ['C', 'D']) {
        a.ev(_says(t, parent: 'toolu_A'));
      }
      await a.flush();
      file = [
        jsonEncode(told('do it')),
        jsonEncode(_says('A')),
        jsonEncode(told('only the tests')),
        jsonEncode(_says('B')),
        jsonEncode(_says('C')),
      ];
      expect(await chat.loadSubAgentHistory('toolu_A'), isTrue);
      expect(texts(), ['A', 'only the tests', 'B', 'C', 'D']);
      // Read again, it is all there once.
      await chat.loadSubAgentHistory('toolu_A');
      expect(texts(), ['A', 'only the tests', 'B', 'C', 'D']);
      chat.dispose();
    });

    test('each message it was told goes after what came before it', () {
      ChatSaid own(String t) => ChatSaid(t, mine: false);
      ChatSaid told(String t) => ChatSaid(t, mine: true);
      expect(
        [
          for (final e in mergeSubHistory(
            [own('a'), own('b'), own('c')],
            [
              told('x'),
              own('a'),
              told('y'),
              told('z'),
              own('b'),
              own('gone'),
              told('end'),
            ],
          ))
            (e as ChatSaid).text,
        ],
        ['x', 'a', 'y', 'z', 'b', 'c', 'gone', 'end'],
      );
    });

    test('a file cut at the front, or one with a text said twice, loses no '
        'line', () {
      ChatSaid own(String t) => ChatSaid(t, mine: false);
      ChatSaid told(String t) => ChatSaid(t, mine: true);
      ChatToolRun call(String id) =>
          ChatToolRun(id: id, name: 'Bash', input: {});
      List<String> merged(List<ChatEntry> read, List<ChatEntry> live) => [
        for (final e in mergeSubHistory(read, live))
          e is ChatSaid ? e.text : (e as ChatToolRun).id,
      ];
      // The end of the file alone, as `subagent` prints a long one.
      expect(
        merged(
          [own('D'), own('E')],
          [for (final t in 'ABCDE'.split('')) own(t)],
        ),
        ['A', 'B', 'C', 'D', 'E'],
      );
      expect(
        merged(
          [told('x'), own('D')],
          [own('A'), told('x'), own('D'), own('E')],
        ),
        ['A', 'x', 'D', 'E'],
      );
      const said = 'Checking.';
      for (final read in [
        [own(said)],
        [own('B'), own(said)],
      ]) {
        expect(merged(read, [own(said), own('B'), own(said)]), [
          said,
          'B',
          said,
        ]);
      }
      // The file starts at a call whose words were also said before it.
      expect(
        merged([call('t1'), own(said)], [own(said), call('t1'), own(said)]),
        [said, 't1', said],
      );
      // What it was told stays after the one of the two it came after.
      expect(merged([own(said)], [own(said), own('B'), own(said), told('y')]), [
        said,
        'B',
        said,
        'y',
      ]);
    });

    test('a message that crossed the end of a turn is not lost', () async {
      final (chat, a, _) = await openWith();
      Map<String, dynamic> life(String state) => {
        'type': 'command_lifecycle',
        'command_uuid': 'u2',
        'state': state,
      };
      a.ev({'type': 'system', 'subtype': 'init'});
      a.ev({
        'relay': 'user',
        'by': 'mac',
        'message': {
          'type': 'user',
          'uuid': 'u2',
          'message': {
            'role': 'user',
            'content': subMessageText('t1', 'Explore', 'the docs'),
          },
        },
      });
      await a.flush();
      List<SubRelayState> states() => [
        for (final r in subRelays([
          ...chat.drawn,
          ...chat.queued,
        ], taskId: 't1'))
          r.state,
      ];
      // The turn before ends, then Claude takes it up.
      a.ev({'type': 'result', 'subtype': 'success'});
      await a.flush();
      expect(states(), [SubRelayState.notPassed]);
      a.ev(life('queued'));
      await a.flush();
      expect(chat.queued, hasLength(1));
      expect(states(), [SubRelayState.waiting]);
      a.ev(life('started'));
      a.ev({'type': 'system', 'subtype': 'init'});
      await a.flush();
      expect(states(), [SubRelayState.waiting]);
      // Done with, it is lost after all.
      a.ev({'type': 'result', 'subtype': 'success'});
      a.ev(life('completed'));
      await a.flush();
      expect(states(), [SubRelayState.notPassed]);
      chat.dispose();
    });

    test('one passed on and read is there once, whatever the line ends, and '
        'a call that ended stays ended', () {
      ChatToolRun call({String? result}) =>
          ChatToolRun(id: 'c', name: 'Bash', input: {})..result = result;
      final passed = ChatSaid('one\ntwo', mine: true)..unread = true;
      final merged = mergeSubHistory(
        [call(), ChatSaid('one\r\ntwo', mine: true)],
        [call(result: 'ok'), passed],
      );
      expect(merged, hasLength(2));
      expect((merged.first as ChatToolRun).result, 'ok');
      expect((merged.last as ChatSaid).unread, isFalse);
    });

    test('mergeSubHistory handles 2,000 vs 2,000 entries cleanly and fast', () {
      ChatSaid own(int i) => ChatSaid('entry $i', mine: false);
      ChatSaid told(int i) => ChatSaid('told $i', mine: true);
      final base = [for (var i = 0; i < 2000; i++) own(i)];
      final withTold = [
        for (var i = 0; i < 2000; i++) ...[if (i == 500) told(1), own(i)],
      ];

      final sw = Stopwatch()..start();
      // Identical with interspersed told message.
      final same = mergeSubHistory(withTold, withTold);
      expect(same.length, 2001);
      // Append 5 entries on live side.
      final appended = mergeSubHistory(base, [
        ...base,
        for (var i = 2000; i < 2005; i++) own(i),
      ]);
      expect(appended.length, 2005);
      expect((appended.last as ChatSaid).text, 'entry 2004');
      // Read trimmed at the front (as `subagent` caps to 2 MiB).
      final trimmed = mergeSubHistory(base.sublist(10), base);
      expect(trimmed.length, 2000);
      expect((trimmed.first as ChatSaid).text, 'entry 0');
      expect((trimmed.last as ChatSaid).text, 'entry 1999');
      // Small change in the middle.
      final readMid = [...base]..[1000] = ChatSaid('changed 1000', mine: false);
      final mergedMid = mergeSubHistory(readMid, base);
      expect(mergedMid.length, 2001);
      expect(
        mergedMid.whereType<ChatSaid>().any((e) => e.text == 'changed 1000'),
        isTrue,
      );
      expect(
        mergedMid.whereType<ChatSaid>().any((e) => e.text == 'entry 1000'),
        isTrue,
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });

    test('loadSubAgentHistory skips re-reading lines when listing line is '
        'unchanged', () async {
      final meta = '{"agentType":"general-purpose","toolUseId":"toolu_A"}';
      var size = 100;
      var lineReads = 0;
      final (chat, a, _) = await openWith(
        subs: (_) async => ['agent-a1\t$meta\t1\t$size\t2026-12-21T08:42:19Z'],
        lines: (_, _) async {
          lineReads++;
          return [jsonEncode(_says('step $size'))];
        },
      );
      a.ev(_started('ag1', 'toolu_A', 'outer', agent: true));
      await a.flush();
      expect(await chat.loadSubAgentHistory('toolu_A'), isTrue);
      expect(lineReads, 1);
      // Same listing line: skips reading lines.
      expect(await chat.loadSubAgentHistory('toolu_A'), isTrue);
      expect(lineReads, 1);
      // File grew: reads lines again.
      size = 200;
      expect(await chat.loadSubAgentHistory('toolu_A'), isTrue);
      expect(lineReads, 2);
      chat.dispose();
    });

    test('transcript read before SendMessage replay does not duplicate words, '
        'while a second identical SendMessage is kept', () async {
      final meta = '{"agentType":"general-purpose","toolUseId":"toolu_A"}';
      final (chat, a, _) = await openWith(
        subs: (_) async => ['agent-a1\t$meta\t0\t50\t2026-12-21T08:42:19Z'],
        lines: (_, _) async => [
          jsonEncode({
            'type': 'user',
            'message': {'content': 'the prompt'},
          }),
          jsonEncode({
            'type': 'user',
            'message': {'content': 'do the thing'},
          }),
          jsonEncode(_says('done')),
        ],
      );
      a.ev(_started('ag1', 'toolu_A', 'outer', agent: true));
      await a.flush();
      // Transcript read first: already contains the read message.
      expect(await chat.loadSubAgentHistory('toolu_A'), isTrue);
      final run = chat.subAgentRun('toolu_A')!;
      expect(
        run.entries.whereType<ChatSaid>().where((e) => e.mine),
        hasLength(1),
      );
      // Relay now delivers the SendMessage tool_use + tool_result for the same
      // message.
      a.ev(_call('sm1', 'SendMessage', {'to': 'ag1', 'message': 'do the thing'}));
      a.ev(_result('sm1', '{"success":true}'));
      await a.flush();
      final afterFirst = run.entries.whereType<ChatSaid>().where((e) => e.mine);
      expect(afterFirst, hasLength(1));
      expect(afterFirst.single.unread, isFalse);
      // A legitimate second SendMessage with the exact same words is kept.
      a.ev(_call('sm2', 'SendMessage', {'to': 'ag1', 'message': 'do the thing'}));
      a.ev(_result('sm2', '{"success":true}'));
      await a.flush();
      final afterSecond = run.entries
          .whereType<ChatSaid>()
          .where((e) => e.mine)
          .toList();
      expect(afterSecond, hasLength(2));
      expect(afterSecond.last.unread, isTrue);
      chat.dispose();
    });

    test('ending a sub-agent settles unread messages so a restart does not '
        'mark them Waiting again', () async {
      final (chat, a, _) = await openWith();
      a.ev(_started('ag1', 'toolu_A', 'outer', agent: true));
      a.ev(_call('sm1', 'SendMessage', {'to': 'ag1', 'message': 'first'}));
      a.ev(_result('sm1', '{"success":true}'));
      await a.flush();
      final run = chat.subAgentRun('toolu_A')!;
      expect(run.entries.whereType<ChatSaid>().single.unread, isTrue);

      // Sub-agent ends: unread message is settled.
      a.ev(_ended('ag1', 'toolu_A', 'completed'));
      await a.flush();
      expect(run.entries.whereType<ChatSaid>().single.unread, isFalse);

      // New message restarts the sub-agent: old stays settled, new waits.
      a.ev(_call('sm2', 'SendMessage', {'to': 'ag1', 'message': 'second'}));
      a.ev(_result('sm2', '{"success":true}'));
      a.ev(_started('ag1', 'sm2', 'outer', agent: true));
      await a.flush();
      final mine = run.entries.whereType<ChatSaid>().where((e) => e.mine).toList();
      expect(mine.map((e) => (e.text, e.unread)), [
        ('first', false),
        ('second', true),
      ]);
      chat.dispose();
    });

    test('a sub-agent is not told what Claude Code writes by itself', () {
      final run = SubAgentRun('toolu_A');
      for (final text in [
        'the prompt',
        '<system-reminder>\nx</system-reminder>',
        '[Request interrupted by user]',
        'only the tests',
      ]) {
        run.apply({
          'type': 'user',
          'message': {'content': text},
        });
      }
      expect(
        [for (final e in run.entries) (e as ChatSaid).text],
        ['only the tests'],
      );
    });

    test('a restart as Claude Code 2.1.358 reports it: the SendMessage call '
        'on the task, the Agent call on its events', () {
      final tasks = BackgroundTasks()
        ..apply(_started('ag1', 'toolu_A', 'outer', agent: true))
        ..apply(_updated('ag1', 'completed'))
        ..apply(_ended('ag1', 'toolu_A', 'completed'))
        ..apply(_listed([_agentTask('ag1', 'outer')]))
        ..apply(_started('ag1', 'toolu_send', 'outer', agent: true));
      final task = tasks.byId('ag1')!;
      expect(task.running, isTrue);
      expect(tasks.byToolUse('toolu_A'), same(task));
      expect(tasks.byToolUse('toolu_send'), isNull);
      tasks
        ..apply(_updated('ag1', 'completed'))
        ..apply(_ended('ag1', 'toolu_send', 'completed'));
      expect(task.status, BgStatus.completed);
      expect(task.toolUseId, 'toolu_A');
    });

    test('a task the list names again runs with nothing of its last end', () {
      final tasks = BackgroundTasks()
        ..apply(_started('ag1', 'toolu_A', 'outer', agent: true))
        ..apply(_ended('ag1', 'toolu_A', 'completed'))
        ..apply(_listed([_agentTask('ag1', 'outer')]));
      expect(tasks.byId('ag1')!.running, isTrue);
      expect(tasks.byId('ag1')!.duration, isNull);
    });

    test('what the transcript says it was told, in both of Claude Code\'s '
        'shapes, without the wrapper', () {
      final run = SubAgentRun('toolu_A');
      // With no call known, the first thing said to it is its prompt.
      run.apply({
        'type': 'user',
        'message': {'content': 'the prompt'},
      });
      expect(run.entries, isEmpty);
      // Still running: an attachment, which jeansh-agent prints as a line.
      run.apply({
        'type': 'user',
        'message': {'content': 'only the tests'},
      });
      // Started again for it.
      run.apply({
        'type': 'user',
        'isMeta': true,
        'origin': {'kind': 'coordinator'},
        'message': {
          'content':
              'The coordinator sent a message while you were working:\n'
              'now the docs\nand the changelog\n\n'
              'Address this before completing your current task.',
        },
      });
      // Anything else of Claude Code's own is not said to it.
      run.apply({
        'type': 'user',
        'isMeta': true,
        'message': {'content': 'a hook said this'},
      });
      expect(
        [for (final e in run.entries) (e as ChatSaid).text],
        ['only the tests', 'now the docs\nand the changelog'],
      );
    });

    test('the end of an earlier run, read later from the transcript, ends '
        'nothing that runs now', () async {
      String notice(String at) => jsonEncode({
        'type': 'user',
        'timestamp': at,
        'message': {
          'role': 'user',
          'content':
              '<task-notification>\n<task-id>ag1</task-id>\n'
              '<status>completed</status>\n<summary>first</summary>\n'
              '</task-notification>',
        },
      });
      // The present run started 2026-12-22 and more.
      final now = {..._agentTask('ag1', 'outer'), 'start_time': 1797900000000};
      for (final (at, running) in [
        ('2026-12-21T00:00:00Z', true),
        ('2027-01-05T00:00:00Z', false),
      ]) {
        final attach = _Attach();
        final chat = AgentChat(
          open: (_) async => attach.channel,
          ws: 'w',
          tab: 't',
          device: 'd',
          sessionId: 'sess-1',
          history: (_) async => [notice(at)],
        );
        await chat.connect();
        attach.relay('attached');
        attach.relay('background', {
          'tasks': [now],
        });
        attach.relay('gap', {'requested': 1, 'first_seq': 500});
        attach.relay('live', {'upto': 600});
        await attach.flush();
        await attach.flush();
        expect(chat.backgroundTasks.single.running, running, reason: at);
        chat.dispose();
      }
    });

    test(
      'a message said mid-turn and never said to wait ends with the turn',
      () async {
        final (chat, a, _) = await openWith();
        a.ev({'type': 'system', 'subtype': 'init'});
        a.ev({
          'relay': 'user',
          'by': 'mac',
          'message': {
            'type': 'user',
            'uuid': 'u1',
            'message': {'role': 'user', 'content': 'first'},
          },
        });
        a.ev({
          'relay': 'user',
          'by': 'mac',
          'message': {
            'type': 'user',
            'uuid': 'u2',
            'message': {'role': 'user', 'content': 'mid-turn'},
          },
        });
        await a.flush();
        List<bool> over() => [
          for (final e in chat.entries.whereType<ChatSaid>())
            if (e.mine) e.turnOver,
        ];
        expect(over(), [false, false]);
        a.ev({'type': 'result', 'subtype': 'success'});
        await a.flush();
        expect(over(), [true, true]);
        chat.dispose();
      },
    );

    test('reopened mid-turn, what was read from the transcript is not proof '
        'that it was lost', () async {
      String said(String uuid, String words) => jsonEncode({
        'type': 'user',
        'uuid': uuid,
        'message': {
          'role': 'user',
          'content': subMessageText('t1', 'Explore', words),
        },
      });
      final attach = _Attach();
      final chat = AgentChat(
        open: (_) async => attach.channel,
        ws: 'w',
        tab: 't',
        device: 'd',
        sessionId: 'sess-1',
        history: (_) async => [said('u1', 'long ago'), said('u2', 'just now')],
      );
      await chat.connect();
      attach.relay('attached');
      attach.relay('gap', {'requested': 1, 'first_seq': 500});
      attach.relay('live', {'upto': 600});
      attach.ev({'type': 'system', 'subtype': 'init'});
      await attach.flush();
      await attach.flush();
      expect(chat.working, isTrue);
      List<(SubRelayState, bool)> now() => [
        for (final r in subRelays(chat.drawn, taskId: 't1'))
          (r.state, r.waits(working: chat.working, running: false)),
      ];
      // The newest may be what it is on; the older one is only sent.
      expect(now(), [
        (SubRelayState.waiting, false),
        (SubRelayState.waiting, true),
      ]);
      // A turn that ends now is proof.
      attach.ev({'type': 'result', 'subtype': 'success'});
      await attach.flush();
      expect(now(), [
        (SubRelayState.notPassed, false),
        (SubRelayState.notPassed, false),
      ]);
      chat.dispose();
    });

    test('a sub-agent started again under its first call runs again', () {
      final tasks = BackgroundTasks()
        ..apply(_started('ag1', 'toolu_A', 'outer', agent: true))
        ..apply(_ended('ag1', 'toolu_A', 'completed'));
      expect(tasks.byId('ag1')!.running, isFalse);
      tasks.apply(_started('ag1', 'toolu_A', 'outer', agent: true));
      expect(tasks.byId('ag1')!.running, isTrue);
      expect(tasks.byId('ag1')!.endedAt, isNull);
      expect(tasks.byId('ag1')!.duration, isNull);
    });
  });

  group('task notification text', () {
    test('parses a transcript\'s XML and refuses anything else', () {
      final n = TaskNotificationText.parse(
        '<task-notification>\n<task-id>a5cb</task-id>\n<tool-use-id>call_03</tool-use-id>\n<output-file>/tmp/a.output</output-file>\n<status>completed</status>\n<summary>Agent "x" done</summary>\n</task-notification>',
      )!;
      expect(n.taskId, 'a5cb');
      expect(n.toolUseId, 'call_03');
      expect(n.status, 'completed');
      expect(n.summary, 'Agent "x" done');
      expect(TaskNotificationText.parse('hello'), isNull);
      expect(
        TaskNotificationText.parse(
          '<task-notification><task-id>a b</task-id></task-notification>',
        ),
        isNull,
      );
    });
  });
}
