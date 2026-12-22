import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_schedules.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// One attach as the host's jeansh-agent would carry it.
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
  void evAt(int seq, Map<String, dynamic> ev) {
    _seq = seq;
    say({'seq': seq, 'ev': ev});
  }

  void banner(Map<String, dynamic> ev) => say({'seq': 0, 'ev': ev});
  Future<void> flush() => Future<void>.delayed(Duration.zero);
}

Future<(AgentChat, _Attach, List<String>)> _open({String? sessionId}) async {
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
    sessionId: sessionId,
    reconnectDelay: const Duration(milliseconds: 10),
  );
  await chat.connect();
  attach.banner({'relay': 'attached', 'protocol': 1});
  attach.banner({'relay': 'live', 'upto': 0});
  await attach.flush();
  return (chat, attach, commands);
}

Map<String, dynamic> _job(
  String id, {
  String prompt = 'tick',
  bool recurring = true,
  String state = 'active',
  String kind = 'cron',
  List<Map<String, dynamic>> runs = const [],
}) => {
  'id': id,
  'kind': kind,
  'recurring': recurring,
  'pattern': '*/5 * * * *',
  'human': 'Every 5 minutes',
  'prompt': prompt,
  'created': 1797876000000,
  'next': 1797876300000,
  'state': state,
  'runs': runs,
};

Map<String, dynamic> _event({
  List<Map<String, dynamic>> jobs = const [],
  List<Map<String, dynamic>> past = const [],
  List<Map<String, dynamic>> unmatched = const [],
}) => {
  'relay': 'schedules',
  'jobs': jobs,
  'past': past,
  'unmatched_runs': unmatched,
};

void main() {
  group('the model', () {
    test('reads what the relay sends: jobs, history, runs, unmatched runs', () {
      final s = AgentSchedules.parse(
        _event(
          jobs: [
            _job(
              'c001',
              prompt: 'check the build',
              runs: [
                {'at': 1797876000000, 'seq': 41, 'uuid': 'u-1'},
              ],
            ),
            _job('w001', kind: 'wakeup', recurring: false),
          ],
          past: [_job('c000', recurring: false, state: 'fired')],
          unmatched: [
            {'at': 1797875000000, 'seq': 7},
          ],
        ),
      );
      expect(s.jobs.map((j) => j.id), ['c001', 'w001']);
      final j = s.jobs.first;
      expect(j.recurring, isTrue);
      expect(j.isWakeup, isFalse);
      expect(j.pattern, '*/5 * * * *');
      expect(j.human, 'Every 5 minutes');
      expect(j.prompt, 'check the build');
      expect(j.state, ScheduleState.active);
      expect(j.runs.single.seq, 41);
      expect(j.runs.single.uuid, 'u-1');
      expect(j.lastRun!.at.millisecondsSinceEpoch, 1797876000000);
      expect(s.jobs.last.isWakeup, isTrue);
      expect(s.past.single.state, ScheduleState.fired);
      expect(s.past.single.active, isFalse);
      expect(s.unmatched.single.seq, 7);
      expect(s.byId('c000')!.state, ScheduleState.fired);
      expect(s.byId('nope'), isNull);
      expect(s.isEmpty, isFalse);
      expect(AgentSchedules.parse({}).isEmpty, isTrue);
    });

    test('the time to the next run counts down, is never negative, and is '
        'none for a job that is over', () {
      final s = AgentSchedules.parse(
        _event(
          jobs: [_job('c001')],
          past: [_job('c000', state: 'cancelled')],
        ),
      );
      final next = DateTime.fromMillisecondsSinceEpoch(1797876300000);
      expect(
        s.jobs.single.untilNext(next.subtract(const Duration(seconds: 90))),
        const Duration(seconds: 90),
      );
      expect(
        s.jobs.single.untilNext(next.add(const Duration(seconds: 5))),
        Duration.zero,
      );
      expect(s.past.single.untilNext(next), isNull);
      final unknown = ScheduleJob.parse({'id': 'x1', 'state': 'active'})!;
      expect(unknown.untilNext(next), isNull);
    });

    test('host text is drawn, never trusted: ids that are no ids, odd shapes, '
        'control characters and long text', () {
      final s = AgentSchedules.parse({
        'jobs': [
          _job('../etc'),
          _job('c001', prompt: 'red\x1b[31m alert\x07'),
          'not a job',
          {'id': 5},
          {
            ..._job('c002'),
            'prompt': 'x' * 5000,
            'runs': [
              'bad',
              {'at': 'soon', 'seq': 1},
              {'at': 1, 'seq': 2},
            ],
          },
        ],
        'past': 'no',
        'unmatched_runs': [1, 2],
      });
      expect(s.jobs.map((j) => j.id), ['c001', 'c002']);
      expect(s.jobs.first.prompt, isNot(contains('\x1b')));
      expect(s.jobs.first.prompt, isNot(contains('\x07')));
      expect(s.jobs.last.prompt.length, 2000);
      expect(s.jobs.last.runs.single.seq, 2);
      expect(s.past, isEmpty);
      expect(s.unmatched, isEmpty);
      // An unknown state is not a reason to call a job over.
      expect(ScheduleState.read('something new'), ScheduleState.active);
    });
  });

  group('in the conversation', () {
    test('the event and the banner replace what was known', () async {
      final (chat, attach, _) = await _open();
      expect(chat.schedules.isEmpty, isTrue);
      attach.ev(_event(jobs: [_job('c001')]));
      await attach.flush();
      expect(chat.schedules.jobs.single.id, 'c001');
      attach.ev(
        _event(
          jobs: [_job('c002')],
          past: [_job('c001', state: 'cancelled')],
        ),
      );
      await attach.flush();
      expect(chat.schedules.jobs.single.id, 'c002');
      expect(chat.schedules.past.single.state, ScheduleState.cancelled);
      // A device that attaches late is told with a banner.
      attach.banner(_event(jobs: [_job('c003', prompt: 'late')]));
      await attach.flush();
      expect(chat.schedules.jobs.single.prompt, 'late');
      expect(chat.schedules.past, isEmpty);
      chat.dispose();
    });

    test('a run points at the turn it began', () async {
      final (chat, attach, _) = await _open();
      attach.evAt(4, {
        'type': 'assistant',
        'message': {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'before'},
          ],
        },
      });
      // The fire's own start says nothing; the turn is what is said after it.
      attach.evAt(9, {
        'type': 'system',
        'subtype': 'command_lifecycle',
        'state': 'started',
        'wakeup_source': 'schedule_wakeup',
      });
      attach.evAt(11, {
        'type': 'assistant',
        'message': {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'ran: tick'},
          ],
        },
      });
      await attach.flush();
      final turn = chat.turnOfSeq(9);
      expect(turn, isA<ChatSaid>());
      expect((turn as ChatSaid).text, 'ran: tick');
      expect(chat.turnOfSeq(4), isNot(same(turn)));
      expect((chat.turnOfSeq(4) as ChatSaid).text, 'before');
      expect(chat.turnOfSeq(500), isNull);
      chat.dispose();
    });

    test('Cancel asks the agent to run CronDelete, shows as cancelling until '
        'the relay says it is gone, and asks only once', () async {
      final (chat, attach, _) = await _open();
      expect(chat.cancelSchedule('c001'), isFalse, reason: 'not a known job');
      attach.ev(
        _event(
          jobs: [_job('c001')],
          past: [_job('c000', state: 'cancelled')],
        ),
      );
      await attach.flush();
      expect(chat.cancelSchedule('c000'), isFalse, reason: 'already over');
      expect(attach.written, isEmpty);

      expect(chat.cancelSchedule('c001'), isTrue);
      expect(chat.isCancelling('c001'), isTrue);
      final msg = attach.written.single;
      expect(msg['type'], 'user');
      expect(
        (msg['message'] as Map)['content'],
        'Cancel the scheduled job c001 with CronDelete, and say nothing else.',
      );
      expect(chat.cancelSchedule('c001'), isFalse, reason: 'already asked');
      expect(attach.written, hasLength(1));

      // Still live in the next picture: still cancelling.
      attach.ev(_event(jobs: [_job('c001')]));
      await attach.flush();
      expect(chat.isCancelling('c001'), isTrue);
      // Gone from it: cancelled.
      attach.ev(_event(past: [_job('c001', state: 'cancelled')]));
      await attach.flush();
      expect(chat.isCancelling('c001'), isFalse);
      expect(chat.schedules.past.single.state, ScheduleState.cancelled);
      chat.dispose();
    });

    test('nothing is sent while there is no live attach', () async {
      final chat = AgentChat(
        open: (_) async => throw StateError('no host'),
        ws: 'w',
        tab: 't',
        device: 'mac',
      );
      expect(chat.cancelSchedule('c001'), isFalse);
      chat.dispose();
    });
  });

  group('following a task', () {
    const session = '11111111-1111-4111-8111-111111111111';

    test(
      'streams the output lines as plain text and ends with the task',
      () async {
        final (chat, attach, commands) = await _open(sessionId: session);
        final out = StreamController<Uint8List>();
        var closed = false;
        final followOpen = <String>[];
        final follower = AgentChat(
          open: (c) async {
            followOpen.add(c);
            return (
              output: out.stream,
              write: (_) {},
              close: () => closed = true,
            );
          },
          ws: 'blur',
          tab: 'svc-main',
          device: 'mac',
          sessionId: session,
        );
        final lines = <String>[];
        var done = false;
        final stream = follower.followTask('t1', lines: 5)!;
        stream.listen(lines.add, onDone: () => done = true);
        await attach.flush();
        expect(
          followOpen.single,
          allOf(
            contains('taskfollow'),
            contains("--session '$session'"),
            contains("--task 't1'"),
            contains("--ws 'blur' --tab 'svc-main'"),
            contains('--lines 5'),
          ),
        );
        out.add(utf8.encode('first\nsecond \x1b[31mred\x07\npart'));
        await attach.flush();
        expect(lines, ['first', 'second [31mred']);
        out.add(utf8.encode('ial\n'));
        await attach.flush();
        expect(lines.last, 'partial');
        await out.close();
        await attach.flush();
        expect(done, isTrue);
        expect(commands, hasLength(1), reason: 'the attach was left alone');
        chat.dispose();
        follower.dispose();
        expect(closed, isTrue, reason: 'the helper is let go when it is over');
      },
    );

    test('cancelling the stream closes the helper', () async {
      final out = StreamController<Uint8List>();
      var closed = false;
      final chat = AgentChat(
        open: (_) async =>
            (output: out.stream, write: (_) {}, close: () => closed = true),
        ws: 'w',
        tab: 't',
        device: 'mac',
        sessionId: session,
      );
      final sub = chat.followTask('t1')!.listen((_) {});
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(closed, isTrue);
      chat.dispose();
    });

    test(
      'a task id or a session that is not an id is never sent to the host',
      () {
        final chat = AgentChat(
          open: (_) async => throw StateError('must not open'),
          ws: 'w',
          tab: 't',
          device: 'mac',
          sessionId: session,
        );
        expect(chat.followTask('../x'), isNull);
        expect(chat.followTask("t1'; rm -rf ~; '"), isNull);
        expect(chat.followTask(''), isNull);
        final none = AgentChat(
          open: (_) async => throw StateError('must not open'),
          ws: 'w',
          tab: 't',
          device: 'mac',
        );
        expect(none.followTask('t1'), isNull, reason: 'no session yet');
        chat.dispose();
        none.dispose();
      },
    );

    test(
      'a host that cannot be reached ends the stream with the error',
      () async {
        final stream = followCommand(
          (_) async => throw StateError('offline'),
          'x',
        );
        await expectLater(stream, emitsError(isA<StateError>()));
      },
    );
  });

  test('the commands name ids and quote them', () {
    expect(
      AgentCommands.taskFollow('w s', 't', 'abc', "x'y"),
      "${AgentCommands.program} taskfollow --session 'abc' --task 'x'\\''y'"
      " --ws 'w s' --tab 't' --lines 20",
    );
    expect(
      AgentCommands.schedules('w', 't'),
      "${AgentCommands.program} schedules --ws 'w' --tab 't'",
    );
  });
}
