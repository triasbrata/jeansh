/// A turn the plan's usage limit cut off, and whether jeansh-agent goes on by
/// itself once it resets (agent/README.md, "The plan's usage limit").
library;

import '../chat/claude_chat.dart' show chatNow;
import '../ui/composer_chips.dart' show resetsOn;

/// What the relay's `limit` event says while work is cut off.
class AgentLimit {
  const AgentLimit({
    required this.waiting,
    this.why = '',
    this.at,
    this.reset,
    this.window = '',
  });

  /// It goes on by itself at [at]; else it is held, for [why]: `off`,
  /// `passed`, `far`, `no_reset` or `tries`.
  final bool waiting;
  final String why;

  /// When it goes on, the host's random delay after the [reset] included. It
  /// can lie in the past while claude wakes.
  final DateTime? at;
  final DateTime? reset;

  /// Claude's name of the limit's window, `five_hour` or `seven_day…`.
  final String window;

  /// Null once nothing is cut off any more.
  static AgentLimit? parse(Map<String, dynamic> ev) {
    final state = ev['state'];
    if (state != 'waiting' && state != 'held') return null;
    final why = ev['why'];
    final window = ev['window'];
    return AgentLimit(
      waiting: state == 'waiting',
      why: why is String ? why : '',
      at: limitTime(ev['at']),
      reset: limitTime(ev['reset']),
      window: window is String ? window : '',
    );
  }
}

/// Unix milliseconds from the host, as a time; null for none, or for a number
/// no date holds.
DateTime? limitTime(Object? ms) => ms is int && ms > 0 && ms <= 8640000000000000
    ? DateTime.fromMillisecondsSinceEpoch(ms)
    : null;

/// `23:10` here, with its day before it when a day or more off.
String limitClock(DateTime at) {
  final said = resetsOn(at);
  return at.difference(chatNow()).abs() < const Duration(hours: 24)
      ? said.substring(said.indexOf(' ') + 1)
      : said;
}
