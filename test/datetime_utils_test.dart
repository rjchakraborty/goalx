import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:intl/intl.dart';

void main() {
  test('previous calendar day remains Yesterday before 24 hours elapsed', () {
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day - 1, 23, 59);
    expect(DateTimeUtils.formatFriendlyDateTime(yesterday),
        "Yesterday at ${DateFormat('h:mm a').format(yesterday)}");
  });

  test('same calendar day has Today label', () {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    expect(DateTimeUtils.formatFriendlyDateTime(today),
        "Today at ${DateFormat('h:mm a').format(today)}");
  });

  test('UTC input is displayed as the same local instant', () {
    final utc = DateTime.now().toUtc();
    expect(DateTimeUtils.formatFriendlyDateTime(utc),
        "Today at ${DateFormat('h:mm a').format(utc.toLocal())}");
  });

  test('older calendar dates retain absolute date formatting', () {
    final now = DateTime.now();
    final old = DateTime(now.year, now.month, now.day - 8, 12);
    expect(DateTimeUtils.formatFriendlyDateTime(old),
        DateFormat('MMM d, yyyy, h:mm a').format(old));
  });

  test('two calendar days ago uses weekday rather than Yesterday', () {
    final now = DateTime.now();
    final date = DateTime(now.year, now.month, now.day - 2, 23, 59);
    expect(DateTimeUtils.formatFriendlyDateTime(date),
        DateFormat('EEEE, h:mm a').format(date));
  });

  test('future calendar dates show an explicit date', () {
    final now = DateTime.now();
    final future = DateTime(now.year, now.month, now.day + 8, 12);
    expect(DateTimeUtils.formatFriendlyDateTime(future),
        DateFormat('MMM d, yyyy, h:mm a').format(future));
  });

  test('calendar difference crosses month and year boundaries', () {
    expect(
        DateTimeUtils.daysBetween(
            DateTime(2026, 12, 31, 23, 59), DateTime(2027, 1, 1)),
        1);
    expect(
        DateTimeUtils.daysBetween(
            DateTime(2024, 2, 29, 23, 59), DateTime(2024, 3, 1)),
        1);
  });
}
