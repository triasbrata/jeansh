/// How long an agent may sit idle before it sleeps is the user's to set,
/// never to force: one value for the host, one for each agent that wants its
/// own, and "Never". Kept on the host by jeansh-agent, so every device sees the
/// same, and taken by a running agent at once.
library;

import '../chat/claude_chat.dart' show chatNow;
import 'agent_cli.dart' show AgentInfo;
import 'agent_limit.dart';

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

/// `next in 4 min`, to whole minutes rounded up.
String nextInWords(Duration left) {
  if (left.inSeconds < 60) return 'next in <1 min';
  final min = (left.inSeconds / 60).ceil();
  if (min < 60) return 'next in $min min';
  if (min >= 24 * 60) return 'next in ${min ~/ (24 * 60)} d';
  final rest = min % 60;
  return rest == 0
      ? 'next in ${min ~/ 60} h'
      : 'next in ${min ~/ 60} h $rest min';
}

String _tasks(int n) => n == 1 ? '1 task' : '$n tasks';

/// What a row says of an agent that goes on by itself once the plan's usage
/// limit resets, instead of that it is idle or asleep; null for any other.
String? agentLimitNote(AgentInfo? a) {
  if (a == null || a.limit != 'waiting') return null;
  final at = limitTime(a.limitAt);
  // A time gone by: claude is waking for it.
  return at != null && at.isAfter(chatNow())
      ? 'Waiting for limit · ${limitClock(at)}'
      : 'Waiting for limit';
}

/// What the list says of an agent whose relay predates the sleep settings.
const oldHelperNote = 'Old helper: reload to use Sleep settings';

/// The line under a running agent in the agent list: what holds it awake and
/// when it will sleep. Null when there is nothing to add (it is working,
/// asleep or stopped, which have their own word).
String? agentIdleNote(
  AgentInfo? a, {
  DateTime? now,
  int? background,
  int? schedules,
  DateTime? next,
}) {
  if (a == null) return null;
  // Why an old one sleeps whatever was set is said while it sleeps too.
  if (a.needsReload && a.state == 'sleeping') return oldHelperNote;
  if (a.state != 'running') return null;
  // An older helper says nothing true about sleeping.
  if (a.needsReload) return oldHelperNote;
  final running = background ?? a.bg;
  final scheduled = schedules ?? a.cron;
  if (running + scheduled > 0) {
    final soonest =
        next ??
        (a.nextRun > 0 ? DateTime.fromMillisecondsSinceEpoch(a.nextRun) : null);
    final held = [
      'Idle',
      if (running > 0) '$running running',
      if (scheduled > 0) ...[
        scheduled == 1 ? '1 schedule' : '$scheduled schedules',
        if (soonest != null)
          nextInWords(soonest.difference(now ?? DateTime.now())),
      ],
    ].join(' · ');
    return a.restartPending.isEmpty
        ? held
        : '$held · applies after ${_tasks(running + scheduled)} finish';
  }
  if (a.idleSecs == 0) return 'Never sleeps';
  if (a.sleepAt <= 0) return null; // a turn or an ask holds it: it is not idle
  final left = DateTime.fromMillisecondsSinceEpoch(a.sleepAt)
      .difference(now ?? DateTime.now());
  final min = (left.inSeconds / 60).ceil();
  return min <= 0 ? 'Idle · sleeps in <1 min' : 'Idle · sleeps in $min min';
}
