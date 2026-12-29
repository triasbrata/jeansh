// How a message's time is written in an agent's conversation: how long ago
// under it, the whole of it in its tooltip, and a divider between days.

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

String _two(int n) => n.toString().padLeft(2, '0');

/// The calendar day of [at], local, as a date with no time.
DateTime dayOf(DateTime at) {
  final t = at.toLocal();
  return DateTime(t.year, t.month, t.day);
}

/// Whole calendar days from [from] to [to], not hours: 23:50 to 00:10 is one.
int daysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

/// `Today`, `Yesterday`, else `Mon, 14 Dec`, with the year (`Mon, 14 Dec 2025`)
/// only when it is not [now]'s.
String dayLabel(DateTime at, DateTime now) {
  final day = dayOf(at);
  final today = dayOf(now);
  final ago = daysBetween(day, today);
  if (ago == 0) return 'Today';
  if (ago == 1) return 'Yesterday';
  final name = _weekdays[day.weekday - 1].substring(0, 3);
  final month = _months[day.month - 1].substring(0, 3);
  final year = day.year == today.year ? '' : ' ${day.year}';
  return '$name, ${day.day} $month$year';
}

/// `just now`, `5 minutes ago`, `8 hours ago`, `yesterday`, `3 days ago`: how
/// long before [now]. Under a day it is by the clock; from a day on it is by
/// the calendar, so 24 h 10 m across midnight is two days, not yesterday.
String ago(DateTime at, DateTime now) {
  final d = now.difference(at);
  if (d.isNegative || d.inSeconds < 60) return 'just now';
  if (d.inMinutes < 60) {
    final m = d.inMinutes;
    return m == 1 ? '1 minute ago' : '$m minutes ago';
  }
  if (d.inHours < 24) {
    final h = d.inHours;
    return h == 1 ? '1 hour ago' : '$h hours ago';
  }
  final days = daysBetween(at.toLocal(), now.toLocal());
  return days <= 1 ? 'yesterday' : '$days days ago';
}

/// `Thursday, 17 December 2026`: a day written out, for a divider's tooltip.
String fullDate(DateTime at) {
  final t = at.toLocal();
  return '${_weekdays[t.weekday - 1]}, ${t.day} ${_months[t.month - 1]} '
      '${t.year}';
}

/// `Thursday, 17 December 2026 · 16:46:12`: the tooltip of a message's time.
String fullTime(DateTime at) {
  final t = at.toLocal();
  return '${fullDate(at)} · ${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';
}

/// The time in a record's `timestamp` or `ts`: ISO 8601, null for anything
/// else.
DateTime? parseStamp(Object? value) =>
    value is String && value.isNotEmpty ? DateTime.tryParse(value) : null;

/// The clock the conversation reads "now" from; a test sets it.
DateTime Function() messageNow = DateTime.now;

/// `14:02`, `Yesterday 14:02`, `Mon, 14 Dec 14:02`: a time said once, which
/// does not age while it stands.
String shortWhen(DateTime at, DateTime now) {
  final t = at.toLocal();
  final clock = '${_two(t.hour)}:${_two(t.minute)}';
  final day = dayLabel(at, now);
  return day == 'Today' ? clock : '$day $clock';
}
