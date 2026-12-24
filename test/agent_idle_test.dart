import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_idle.dart';

import 'fake_agent_host.dart';

AgentInfo _a({
  String state = 'running',
  int idle = 900,
  int bg = 0,
  int cron = 0,
  int sleepAt = 0,
  String pending = '',
  bool old = false,
}) => AgentInfo(
  ws: 'w',
  tab: 't',
  state: state,
  needsReload: old,
  idleSecs: idle,
  bg: bg,
  cron: cron,
  sleepAt: sleepAt,
  restartPending: pending,
);

void main() {
  final now = DateTime(2026, 12, 22, 10, 0, 0);
  int at(Duration d) => now.add(d).millisecondsSinceEpoch;

  group('the line under a running agent', () {
    test('says when it will sleep, in whole minutes rounded up', () {
      expect(
        agentIdleNote(_a(sleepAt: at(const Duration(minutes: 12))), now: now),
        'Idle · sleeps in 12 min',
      );
      expect(
        agentIdleNote(
          _a(sleepAt: at(const Duration(minutes: 11, seconds: 1))),
          now: now,
        ),
        'Idle · sleeps in 12 min',
      );
      expect(
        agentIdleNote(_a(sleepAt: at(const Duration(seconds: 20))), now: now),
        'Idle · sleeps in 1 min',
      );
      expect(
        agentIdleNote(_a(sleepAt: at(const Duration(seconds: -5))), now: now),
        'Idle · sleeps in <1 min',
      );
    });

    test('counts what runs and the schedules apart, with the next run', () {
      expect(
        agentIdleNote(_a(bg: 1, cron: 1), now: now),
        'Idle · 1 running · 1 schedule',
      );
      expect(
        agentIdleNote(
          _a(cron: 1, sleepAt: at(const Duration(minutes: 3))),
          now: now,
        ),
        'Idle · 1 schedule',
        reason: 'a job holds it: no time to sleep is shown',
      );
      expect(
        agentIdleNote(
          _a(cron: 2),
          now: now,
          next: now.add(const Duration(minutes: 3, seconds: 20)),
        ),
        'Idle · 2 schedules · next in 4 min',
      );
    });

    test('words the time to the next run', () {
      expect(nextInWords(const Duration(seconds: 30)), 'next in <1 min');
      expect(nextInWords(const Duration(minutes: 59)), 'next in 59 min');
      expect(nextInWords(const Duration(minutes: 120)), 'next in 2 h');
      expect(nextInWords(const Duration(minutes: 125)), 'next in 2 h 5 min');
      expect(nextInWords(const Duration(hours: 50)), 'next in 2 d');
    });

    test('says why an old helper sleeps whatever was set, asleep too', () {
      for (final state in ['running', 'sleeping']) {
        expect(
          agentIdleNote(_a(state: state, idle: 0, old: true), now: now),
          oldHelperNote,
        );
      }
      expect(agentIdleNote(_a(state: 'exited', old: true), now: now), isNull);
      expect(agentIdleNote(_a(state: 'sleeping'), now: now), isNull);
    });

    test('says "Never sleeps" for an agent set to Never', () {
      expect(agentIdleNote(_a(idle: 0), now: now), 'Never sleeps');
      expect(
        agentIdleNote(_a(idle: 0, bg: 2), now: now),
        'Idle · 2 running',
        reason: 'what runs is more to the point',
      );
    });

    test('says a restart waits, and for how many', () {
      expect(
        agentIdleNote(_a(bg: 2, pending: 'plan'), now: now),
        'Idle · 2 running · applies after 2 tasks finish',
      );
      expect(
        agentIdleNote(_a(cron: 1, pending: 'plan'), now: now),
        'Idle · 1 schedule · applies after 1 task finish',
      );
    });

    test(
      'has nothing to say while a turn holds it, or when it is not running',
      () {
        expect(agentIdleNote(_a(), now: now), isNull);
        expect(agentIdleNote(_a(state: 'sleeping', idle: 0), now: now), isNull);
        expect(agentIdleNote(_a(state: 'exited', bg: 3), now: now), isNull);
        expect(agentIdleNote(null, now: now), isNull);
      },
    );
  });

  test('the choices are 5, 15, 30, 60 minutes and Never', () {
    expect(
      [for (final c in idleChoices) c.label],
      ['5 min', '15 min', '30 min', '60 min', 'Never'],
    );
    expect(idleLabelFor(0), 'Never');
    expect(idleLabelFor(3600), '60 min');
    expect(idleLabelFor(120), '2 min');
    expect(idleValueFor(1800), '30m');
    expect(idleValueFor(0), 'never');
    expect(idleValueFor(77), isNull);
  });

  group('the commands and the list', () {
    test('quote the value and name the agent', () {
      expect(AgentCommands.idleDefault('1h'), endsWith("idle --default '1h'"));
      expect(
        AgentCommands.idleSet('blur', "a'b", 'never'),
        endsWith("idle --ws 'blur' --tab 'a'\\''b' --set 'never'"),
      );
    });

    test(
      'list carries the idle time, what holds the agent and when it sleeps',
      () async {
        final h = FakeAgentHost();
        h.states['w/t'] = 'running';
        h.idleSet['w/t'] = 'never';
        h.holds['w/t'] = {
          'bg': 2,
          'cron': 1,
          'sleep_at': 1766400000000,
          'restart_pending': 'plan',
        };
        final cli = AgentCli(h.run);
        final a = (await cli.agents()).single;
        expect(a.idleSecs, 0);
        expect(a.idleSet, 'never');
        expect(
          [a.bg, a.cron, a.sleepAt, a.restartPending],
          [2, 1, 1766400000000, 'plan'],
        );
        // An older jeansh-agent that says none of it: the defaults.
        final old = AgentInfo(ws: 'w', tab: 't', state: 'running');
        expect([old.idleSecs, old.bg, old.cron, old.sleepAt], [900, 0, 0, 0]);
      },
    );

    test('the host\'s own time is set and read back', () async {
      final h = FakeAgentHost();
      final cli = AgentCli(h.run);
      expect((await cli.idleDefault())!.set, isFalse);
      await cli.setIdleDefault('30m');
      final d = (await cli.idleDefault())!;
      expect((d.secs, d.set), (1800, true));
      await cli.setIdle('w', 't', 'never');
      expect(h.idleSet['w/t'], 'never');
      await cli.setIdle('w', 't', 'default');
      expect(h.idleSet, isEmpty);
    });
  });
}
