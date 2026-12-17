import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/message_time.dart';

void main() {
  final now = DateTime(2026, 12, 18, 12, 0, 0);

  test('the clock is local, two digits', () {
    expect(clock(DateTime(2026, 12, 17, 9, 5)), '09:05');
    expect(clock(DateTime(2026, 12, 17, 16, 46, 12)), '16:46');
    // A UTC time is shown as the local one.
    final utc = DateTime(2026, 12, 17, 16, 46).toUtc();
    expect(clock(utc), '16:46');
  });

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

  test('the full time has the weekday, the date, seconds and how long ago', () {
    expect(
      fullTime(
        DateTime(2026, 12, 17, 16, 46, 12),
        DateTime(2026, 12, 18, 0, 50),
      ),
      'Thursday, 17 December 2026 · 16:46:12 · 8 h ago',
    );
  });

  test('how long ago', () {
    final at = DateTime(2026, 12, 18, 11, 0);
    expect(relative(at, at.add(const Duration(seconds: 20))), 'just now');
    expect(relative(at, at.add(const Duration(minutes: 5))), '5 min ago');
    expect(
      relative(at, at.add(const Duration(hours: 8, minutes: 59))),
      '8 h ago',
    );
    expect(relative(at, at.add(const Duration(days: 3))), '3 d ago');
    expect(relative(at, at.subtract(const Duration(minutes: 1))), 'just now');
  });

  test('only an ISO time is a time', () {
    expect(parseStamp('2026-12-17T16:46:12.000Z'), isNotNull);
    expect(parseStamp('yesterday'), isNull);
    expect(parseStamp(5), isNull);
    expect(parseStamp(''), isNull);
  });
}
