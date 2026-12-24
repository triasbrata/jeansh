/// How long an agent may sit idle before it sleeps is the user's to set,
/// never to force: one value for the host, one for each agent that wants its
/// own, and "Never". Kept on the host by jeansh-agent, so every device sees the
/// same, and taken by a running agent at once.
library;

import 'agent_cli.dart' show AgentInfo;

/// The values the app offers, as jeansh-agent takes them, with their labels.
const idleChoices = <({String value, String label})>[
  (value: '5m', label: '5 min'),
  (value: '15m', label: '15 min'),
  (value: '30m', label: '30 min'),
  (value: '1h', label: '60 min'),
  (value: 'never', label: 'Never'),
];

/// What a new host starts with when nobody set anything.
const idleFallback = '15m';

/// The label of a value jeansh-agent reported in seconds (0 is never), or
/// "N min" for one that is not among the choices.
String idleLabelFor(int secs) {
  if (secs <= 0) return 'Never';
  for (final c in idleChoices) {
    if (c.value != 'never' && _secs(c.value) == secs) return c.label;
  }
  return secs % 60 == 0 ? '${secs ~/ 60} min' : '$secs s';
}

/// The choice that matches [secs], as a value; null when none does.
String? idleValueFor(int secs) {
  if (secs <= 0) return 'never';
  for (final c in idleChoices) {
    if (c.value != 'never' && _secs(c.value) == secs) return c.value;
  }
  return null;
}

int _secs(String v) => switch (v) {
  '5m' => 300,
  '15m' => 900,
  '30m' => 1800,
  '1h' => 3600,
  _ => 0,
};

String _tasks(int n) => n == 1 ? '1 task' : '$n tasks';

/// What the list says of an agent whose relay predates the sleep settings.
const oldHelperNote = 'Old helper: reload to use Sleep settings';

/// The line under a running agent in the agent list: what holds it awake and
/// when it will sleep. Null when there is nothing to add (it is working,
/// asleep or stopped, which have their own word).
String? agentIdleNote(AgentInfo? a, {DateTime? now}) {
  if (a == null) return null;
  // Why an old one sleeps whatever was set is said while it sleeps too.
  if (a.needsReload && a.state == 'sleeping') return oldHelperNote;
  if (a.state != 'running') return null;
  // An older helper says nothing true about sleeping.
  if (a.needsReload) return oldHelperNote;
  final running = a.bg + a.cron;
  if (running > 0) {
    final held = 'Idle · $running running';
    return a.restartPending.isEmpty
        ? held
        : '$held · applies after ${_tasks(running)} finish';
  }
  if (a.idleSecs == 0) return 'Never sleeps';
  if (a.sleepAt <= 0) return null; // a turn or an ask holds it: it is not idle
  final left = DateTime.fromMillisecondsSinceEpoch(a.sleepAt)
      .difference(now ?? DateTime.now());
  final min = (left.inSeconds / 60).ceil();
  return min <= 0 ? 'Idle · sleeps in <1 min' : 'Idle · sleeps in $min min';
}
