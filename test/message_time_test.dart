import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/message_time.dart';

void main() {
  final now = DateTime(2026, 12, 18, 12, 0, 0);

  test('a day is Today, Yesterday, then the date; the year only when it is '
      'not this year', () {
    expect(dayLabel(DateTime(2026, 12, 18, 0, 1), now), 'Today');
    expect(dayLabel(DateTime(2026, 12, 18, 23, 59), now), 'Today');
    expect(dayLabel(DateTime(2026, 12, 17, 23, 59), now), 'Yesterday');
    expect(dayLabel(DateTime(2026, 12, 15, 8), now), 'Tue, 15 Dec');
    expect(dayLabel(DateTime(2026, 1, 2, 8), now), 'Fri, 2 Jan');
    expect(dayLabel(DateTime(2025, 12, 14, 8), now), 'Sun, 14 Dec 2025');
  });

  test('across midnight is another day, however few minutes apart', () {
    final late = DateTime(2026, 12, 17, 23, 55);
    final early = DateTime(2026, 12, 18, 0, 5);
    expect(dayOf(late) == dayOf(early), isFalse);
    expect(dayLabel(late, early), 'Yesterday');
    expect(dayLabel(early, early), 'Today');
    // Yesterday is by the calendar, not 24 hours: 00:05 now, 23:55 two days
    // before is two days ago, though it is 24 h 10 m.
    expect(
      dayLabel(DateTime(2026, 12, 16, 23, 55), DateTime(2026, 12, 18, 0, 5)),
      'Wed, 16 Dec',
    );
    expect(daysBetween(late, early), 1);
  });

  test(
    'the tooltip is the weekday, date and time with seconds; a divider\'s is '
    'the date',
    () {
      expect(
        fullTime(DateTime(2026, 12, 17, 16, 46, 12)),
        'Thursday, 17 December 2026 · 16:46:12',
      );
      expect(
        fullTime(DateTime(2026, 1, 2, 9, 5, 7)),
        'Friday, 2 January 2026 · 09:05:07',
      );
      expect(
        fullDate(DateTime(2026, 12, 17, 23, 59)),
        'Thursday, 17 December 2026',
      );
      // A UTC time is written as the local one.
      expect(
        fullTime(DateTime(2026, 12, 17, 16, 46, 12).toUtc()),
        'Thursday, 17 December 2026 · 16:46:12',
      );
    },
  );

  test('how long ago, in words', () {
    final at = DateTime(2026, 12, 18, 11, 0);
    String at_(Duration d) => ago(at, at.add(d));
    expect(at_(Duration.zero), 'just now');
    expect(at_(const Duration(seconds: 59)), 'just now');
    expect(at_(const Duration(seconds: 60)), '1 minute ago');
    expect(at_(const Duration(minutes: 5)), '5 minutes ago');
    expect(at_(const Duration(minutes: 59, seconds: 59)), '59 minutes ago');
    expect(at_(const Duration(hours: 1)), '1 hour ago');
    expect(at_(const Duration(hours: 8, minutes: 59)), '8 hours ago');
    expect(at_(const Duration(hours: 23, minutes: 59)), '23 hours ago');
    expect(ago(at, at.subtract(const Duration(minutes: 1))), 'just now');
    // From a day on it is by the calendar.
    expect(
      ago(DateTime(2026, 12, 17, 11), DateTime(2026, 12, 18, 12)),
      'yesterday',
    );
    expect(
      ago(DateTime(2026, 12, 17, 0, 5), DateTime(2026, 12, 18, 23, 0)),
      'yesterday',
    );
    expect(
      ago(DateTime(2026, 12, 16, 23, 55), DateTime(2026, 12, 18, 0, 5)),
      '2 days ago',
      reason: '24 h 10 m, but two calendar days',
    );
    expect(
      ago(DateTime(2026, 12, 15, 9), DateTime(2026, 12, 18, 12)),
      '3 days ago',
    );
    expect(
      ago(DateTime(2025, 12, 18, 9), DateTime(2026, 12, 18, 12)),
      '365 days ago',
    );
  });

  test('only an ISO time is a time', () {
    expect(parseStamp('2026-12-17T16:46:12.000Z'), isNotNull);
    expect(parseStamp('yesterday'), isNull);
    expect(parseStamp(5), isNull);
    expect(parseStamp(''), isNull);
  });
}
