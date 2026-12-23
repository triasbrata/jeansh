import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_background.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_jobs.dart';

/// A row as `jobs list` prints it.
Map<String, dynamic> _row(
  String id,
  String state, [
  Map<String, dynamic>? more,
]) => {
  'id': id,
  'state': state,
  'command': 'bun run build',
  'log': '/tmp/tasks/$id.output',
  'started': '2026-12-23T04:00:00Z',
  ...?more,
};

BackgroundTask _task(String id, BgStatus status, [String said = '']) =>
    BackgroundTask(taskId: id, kind: BgKind.shell, description: said)
      ..status = status;

AgentJob _job(String id, AgentJobState state, {int? exit}) =>
    AgentJob(id: id, state: state, exit: exit, command: 'sleep 9');

void main() {
  group('parse', () {
    test('a running and an ended job', () {
      final jobs = AgentJob.parse([
        _row('b1', 'running', {'pid': 7}),
        _row('b2', 'stopped', {'exit': 143, 'by': 'user'}),
        _row('b3', 'finished', {'exit': 0}),
        _row('b4', 'lost'),
      ]);
      expect(jobs.map((j) => j.state), [
        AgentJobState.running,
        AgentJobState.stopped,
        AgentJobState.finished,
        AgentJobState.lost,
      ]);
      expect(jobs.first.command, 'bun run build');
      expect(jobs.first.log, '/tmp/tasks/b1.output');
      expect(jobs.first.started, DateTime.utc(2026, 12, 23, 4));
      expect(jobs.first.exit, isNull);
      expect((jobs[1].exit, jobs[1].stoppedBy), (143, 'user'));
    });

    test('what is not a job is left out', () {
      expect(AgentJob.parse(null), isEmpty);
      expect(AgentJob.parse('jobs'), isEmpty);
      expect(
        AgentJob.parse([
          {'id': 'b1', 'state': 'unwrapped'},
          _row('../etc', 'running'),
          _row('b2', 'sleeping'),
          {'state': 'running'},
          7,
        ]),
        isEmpty,
      );
    });

    test('control characters do not reach the screen', () {
      final job = AgentJob.parse([
        _row('b1', 'running', {'command': 'echo \x1b[2Jhi\x07'}),
      ]).single;
      expect(job.command, 'echo [2Jhi');
    });
  });

  group('merge', () {
    test('a task and its job are one, and the job says how it is', () {
      // After a resume claude says stopped; the command still runs.
      final items = mergeBackground(
        [_task('b1', BgStatus.stopped, 'Build the app')],
        [_job('b1', AgentJobState.running)],
      );
      expect(items, hasLength(1));
      expect(items.single.status, BgStatus.running);
      expect(items.single.title, 'Build the app');
      expect(items.single.throughHost, isTrue);
    });

    test('an ended job says how it ended', () {
      BgStatus of(AgentJobState s, [int? exit]) => mergeBackground(
        [_task('b1', BgStatus.running)],
        [_job('b1', s, exit: exit)],
      ).single.status;
      expect(of(AgentJobState.finished, 0), BgStatus.completed);
      expect(of(AgentJobState.finished, 2), BgStatus.failed);
      expect(of(AgentJobState.stopped, 143), BgStatus.stopped);
      expect(of(AgentJobState.lost), BgStatus.ended);
    });

    test('each alone, tasks first', () {
      final items = mergeBackground(
        [_task('a1', BgStatus.running)],
        [_job('b1', AgentJobState.running)],
      );
      expect(items.map((i) => i.id), ['a1', 'b1']);
      expect(items[0].throughHost, isFalse);
      expect(items[0].status, BgStatus.running);
      expect(items[1].title, 'sleep 9');
      expect(items[1].throughHost, isTrue);
    });

    test('an ended job is read through the task', () {
      final item = mergeBackground(
        [_task('b1', BgStatus.completed)],
        [_job('b1', AgentJobState.finished, exit: 0)],
      ).single;
      expect(item.throughHost, isFalse);
    });
  });

  group('cli', () {
    final asked = <String>[];
    AgentCli cli(String answer) {
      asked.clear();
      return AgentCli((c) async {
        asked.add(c);
        return answer;
      });
    }

    test('list asks for the agent and reads the rows', () async {
      final jobs = await cli(
        '{"jobs":[{"id":"b1","state":"running","command":"make"}]}\n',
      ).jobs('w', 't');
      expect(jobs.single.command, 'make');
      expect(asked.single, AgentCommands.jobsList('w', 't'));
      expect(asked.single, endsWith("jobs list --ws 'w' --tab 't'"));
    });

    test('stop says whether it stopped one', () async {
      expect(await cli('{"stopped":true}').stopJob('w', 't', 'b1'), isTrue);
      expect(asked.single, endsWith("jobs stop --ws 'w' --tab 't' --id 'b1'"));
      expect(
        await cli('{"state":"finished","stopped":false}')
            .stopJob('w', 't', 'b1'),
        isFalse,
      );
      await expectLater(
        cli('{"error":"jobs stop: no job b1"}').stopJob('w', 't', 'b1'),
        throwsA(isA<AgentCliException>()),
      );
    });

    test('tail gives the output as it is, and the refusal as one', () async {
      expect(
        await cli('{"error":"mine"}\nbuilt\n').jobTail('w', 't', 'b1'),
        '{"error":"mine"}\nbuilt\n',
      );
      expect(
        asked.single,
        endsWith("jobs tail --ws 'w' --tab 't' --id 'b1' --lines 200"),
      );
      await expectLater(
        cli('{"error":"jobs tail: no output"}\n').jobTail('w', 't', 'b1'),
        throwsA(isA<AgentCliException>()),
      );
    });

    test('an id cannot break out of its argument', () {
      expect(
        AgentCommands.jobStop('w', 't', "x'; rm -rf /; '"),
        endsWith(r"""--id 'x'\''; rm -rf /; '\'''"""),
      );
    });
  });
}
