import 'package:flutter/material.dart';
import 'search_result.dart';
import '../models/savings_goal.dart';
import '../models/account_transaction.dart';
import '../models/account.dart';
import '../services/goal_schedule_service.dart';

/// Types of filters that can be shown in the filter chip bar.
enum FilterType { dateRange, transactionType, goalStatus }

/// Predefined date range presets for quick filtering.
enum DateRangePreset {
  lastWeek('Last 7 days'),
  lastMonth('Last month'),
  last3Months('Last 3 months'),
  next3Months('Next 3 months'),
  next6Months('Next 6 months'),
  thisYear('This year'),
  custom('Custom');

  final String label;
  const DateRangePreset(this.label);

  /// Selected calendar dates, inclusive at both ends when filters are applied.
  /// Month presets remain rolling windows, clamped to the destination month's
  /// last day instead of overflowing into the following month.
  DateTimeRange toDateRange({DateTime? now}) {
    final reference = (now ?? DateTime.now()).toLocal();
    final today = DateTime(reference.year, reference.month, reference.day);

    switch (this) {
      case DateRangePreset.lastWeek:
        return DateTimeRange(
          start: DateTime(today.year, today.month, today.day - 6),
          end: today,
        );
      case DateRangePreset.lastMonth:
        return DateTimeRange(
          start: _shiftMonths(today, -1),
          end: today,
        );
      case DateRangePreset.last3Months:
        return DateTimeRange(
          start: _shiftMonths(today, -3),
          end: today,
        );
      case DateRangePreset.next3Months:
        return DateTimeRange(
          start: today,
          end: _shiftMonths(today, 3),
        );
      case DateRangePreset.next6Months:
        return DateTimeRange(
          start: today,
          end: _shiftMonths(today, 6),
        );
      case DateRangePreset.thisYear:
        return DateTimeRange(
          start: DateTime(today.year, 1, 1),
          end: DateTime(today.year, 12, 31),
        );
      case DateRangePreset.custom:
        // Custom returns a wide range — actual range is set separately
        return DateTimeRange(
          start: DateTime(2000),
          end: DateTime(2099, 12, 31),
        );
    }
  }

  static DateTime _shiftMonths(DateTime date, int months) {
    final month = DateTime(date.year, date.month + months, 1);
    final lastDay = DateTime(month.year, month.month + 1, 0).day;
    final day = date.day > lastDay ? lastDay : date.day;
    return DateTime(month.year, month.month, day);
  }
}

/// Immutable filter configuration applied on top of search results.
class FilterConfig {
  final DateTimeRange? dateRange;
  final DateRangePreset? activePreset;
  final String? transactionType; // 'credit' / 'debit' / null
  final String? goalStatus; // 'active' / 'completed' / 'archived' / null

  const FilterConfig({
    this.dateRange,
    this.activePreset,
    this.transactionType,
    this.goalStatus,
  });

  /// Default empty filter (no filtering applied).
  static const FilterConfig empty = FilterConfig();

  bool get isEmpty =>
      dateRange == null &&
      activePreset == null &&
      transactionType == null &&
      goalStatus == null;

  int get activeCount {
    int count = 0;
    if (dateRange != null) count++;
    if (transactionType != null) count++;
    if (goalStatus != null) count++;
    return count;
  }

  FilterConfig copyWith({
    DateTimeRange? Function()? dateRange,
    DateRangePreset? Function()? activePreset,
    String? Function()? transactionType,
    String? Function()? goalStatus,
  }) {
    return FilterConfig(
      dateRange: dateRange != null ? dateRange() : this.dateRange,
      activePreset: activePreset != null ? activePreset() : this.activePreset,
      transactionType:
          transactionType != null ? transactionType() : this.transactionType,
      goalStatus: goalStatus != null ? goalStatus() : this.goalStatus,
    );
  }

  /// Apply this filter config to a list of search results.
  List<SearchResult> apply(List<SearchResult> results) {
    if (isEmpty) return results;

    final range = dateRange;
    final start = range == null
        ? null
        : DateTime(range.start.year, range.start.month, range.start.day);
    final endExclusive = range == null
        ? null
        : DateTime(range.end.year, range.end.month, range.end.day + 1);

    bool includesDate(DateTime value) {
      final local = value.toLocal();
      return !local.isBefore(start!) && local.isBefore(endExclusive!);
    }

    return results.where((r) {
      // --- Date range filter ---
      if (dateRange != null) {
        if (r.type == SearchResultType.transaction) {
          final tx = r.data as AccountTransaction;
          if (!includesDate(tx.date)) {
            return false;
          }
        } else if (r.type == SearchResultType.goal) {
          final goal = r.data as SavingsGoal;
          final dateToCheck = goal.isRecurring
              ? GoalScheduleService.currentWindow(goal, DateTime.now())
                      ?.dueDate ??
                  goal.recurrenceAnchorDate ??
                  goal.created_at
              : goal.targetDate ?? goal.created_at;
          if (!includesDate(dateToCheck)) {
            return false;
          }
        }
        // Accounts are not date-filtered (they don't have meaningful dates)
      }

      // --- Transaction type filter ---
      if (transactionType != null && r.type == SearchResultType.transaction) {
        final tx = r.data as AccountTransaction;
        if (tx.type != transactionType) return false;
      }

      // --- Goal status filter ---
      if (goalStatus != null && r.type == SearchResultType.account) {
        final account = r.data as Account;
        if (goalStatus == 'completed' ||
            (goalStatus == 'active' && account.archived) ||
            (goalStatus == 'archived' && !account.archived)) {
          return false;
        }
      }
      if (goalStatus != null && r.type == SearchResultType.goal) {
        final goal = r.data as SavingsGoal;
        switch (goalStatus) {
          case 'active':
            if (goal.completed || goal.archived) return false;
            break;
          case 'completed':
            if (!goal.completed) return false;
            break;
          case 'archived':
            if (!goal.archived) return false;
            break;
        }
      }

      return true;
    }).toList();
  }
}
