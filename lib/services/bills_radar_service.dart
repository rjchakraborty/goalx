import 'dart:math' as math;

import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/ledger_math.dart';

enum RadarEntryKind { obligation, recurringHabit, accountMaturity }

enum BillFundingStatus { ready, onTrack, gap, maturityInflow }

class BillsRadarEntry {
  const BillsRadarEntry({
    required this.id,
    required this.kind,
    required this.title,
    required this.dueDate,
    required this.expectedAmount,
    required this.fundedAmount,
    required this.gapAmount,
    required this.status,
    required this.daysUntilDue,
    this.goal,
    this.account,
    this.cycleKey,
    this.occurrenceUuid,
  });

  final String id;
  final RadarEntryKind kind;
  final String title;
  final DateTime dueDate;
  final double expectedAmount;
  final double fundedAmount;
  final double gapAmount;
  final BillFundingStatus status;
  final int daysUntilDue;
  final SavingsGoal? goal;
  final Account? account;
  final String? cycleKey;
  final String? occurrenceUuid;

  bool get isOverdue => daysUntilDue < 0 && status == BillFundingStatus.gap;
}

class BillsRadarMonth {
  const BillsRadarMonth({
    required this.year,
    required this.month,
    required this.label,
    required this.entries,
    required this.totalBillsDue,
    required this.totalBillsFunded,
    required this.totalBillsGap,
    required this.totalMaturityInflow,
    this.worstStatus,
  });

  final int year;
  final int month;
  final String label;
  final List<BillsRadarEntry> entries;
  final double totalBillsDue;
  final double totalBillsFunded;
  final double totalBillsGap;
  final double totalMaturityInflow;
  final BillFundingStatus? worstStatus;

  bool get isEmpty => entries.isEmpty;
}

class BillsRadarSummary {
  const BillsRadarSummary({
    required this.months,
    required this.totalAnnualBills,
    required this.totalFunded,
    required this.totalGap,
    required this.overdueOrGapCount,
    this.nextAttentionEntry,
  });

  final List<BillsRadarMonth> months;
  final double totalAnnualBills;
  final double totalFunded;
  final double totalGap;
  final int overdueOrGapCount;
  final BillsRadarEntry? nextAttentionEntry;
}

/// Projects upcoming recurring bills, recurring habits, and maturing accounts
/// across a 12-calendar-month rolling window starting from [now]'s month.
class BillsRadarService {
  const BillsRadarService._();

  static const List<String> _shortMonths = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  static DateTime _dateOnly(DateTime date) {
    final local = date.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  static DateTime _addMonths(DateTime monthStart, int delta) {
    final total = (monthStart.year * 12) + (monthStart.month - 1) + delta;
    return DateTime(total ~/ 12, (total % 12) + 1, 1);
  }

  static BillsRadarSummary build12MonthRadar({
    required Iterable<SavingsGoal> goals,
    required Iterable<Account> accounts,
    required Iterable<AccountTransaction> transactions,
    required Iterable<GoalOccurrence> occurrences,
    required DateTime now,
    bool includeObligations = true,
    bool includeMaturities = false,
    bool includeRecurringHabits = false,
  }) {
    final today = _dateOnly(now);
    final month0Start = DateTime(today.year, today.month, 1);
    final windowEndInclusive = DateTime(
      _addMonths(month0Start, 11).year,
      _addMonths(month0Start, 11).month + 1,
      0,
    );

    final activeTx =
        transactions.where((t) => t.deletedAt == null).toList(growable: false);
    final occByUuid = <String, GoalOccurrence>{
      for (final occ in occurrences)
        if (occ.deletedAt == null) occ.uuid: occ,
    };

    final monthBuckets = List.generate(12, (_) => <BillsRadarEntry>[]);

    void addToMonth(DateTime anchorDate, BillsRadarEntry entry) {
      final monthDiff =
          ((anchorDate.year - month0Start.year) * 12) +
              (anchorDate.month - month0Start.month);
      final bucketIdx = monthDiff < 0 ? 0 : monthDiff;
      if (bucketIdx >= 0 && bucketIdx < 12) {
        monthBuckets[bucketIdx].add(entry);
      }
    }

    final activeGoals = goals
        .where((g) => g.deletedAt == null && !g.archived && !g.completed)
        .toList(growable: false);

    for (final goal in activeGoals) {
      final isObligation = goal.isRecurringObligation;
      final isHabit = goal.isRecurringContribution;
      if (!isObligation && !isHabit) continue;
      if (isObligation && !includeObligations) continue;
      if (isHabit && !includeRecurringHabits) continue;
      if (GoalScheduleService.validate(goal) != null) continue;

      final goalTx =
          activeTx.where((t) => t.goalUuid == goal.uuid).toList(growable: false);
      final seenOccurrenceUuids = <String>{};

      void considerWindow(GoalCycleWindow window, {required bool forceBucket0}) {
        if (!seenOccurrenceUuids.add(window.occurrenceUuid)) return;
        final occ = occByUuid[window.occurrenceUuid];
        if (occ != null && occ.resolvedStatus == GoalOccurrenceStatus.skipped) {
          return;
        }
        final expected =
            GoalScheduleService.contributionTargetOn(goal, window.dueDate);
        if (expected <= 0) return;

        final ledgerFunded = LedgerMath.goalProgress(
          goalTx
              .where((t) => t.goalOccurrenceKey == window.occurrenceUuid)
              .map((t) => (type: t.type, amount: t.amount)),
        );
        final funded = occ != null && occ.fulfilledAmount > ledgerFunded
            ? occ.fulfilledAmount
            : ledgerFunded;
        final gap = math.max(0.0, LedgerMath.subtractAmounts(expected, funded));
        final daysLeft = _dateOnly(window.dueDate).difference(today).inDays;

        final status = _classifyStatus(
          expectedAmount: expected,
          fundedAmount: funded,
          cycleStart: window.start,
          dueDate: window.dueDate,
          today: today,
          daysUntilDue: daysLeft,
          isFulfilled: occ?.resolvedStatus == GoalOccurrenceStatus.fulfilled,
        );

        final entry = BillsRadarEntry(
          id: '${goal.uuid}:${window.occurrenceUuid}',
          kind: isObligation
              ? RadarEntryKind.obligation
              : RadarEntryKind.recurringHabit,
          title: goal.title?.trim().isNotEmpty == true
              ? goal.title!.trim()
              : (isObligation ? 'Upcoming bill' : 'Recurring saving'),
          dueDate: window.dueDate,
          expectedAmount: expected,
          fundedAmount: funded,
          gapAmount: gap,
          status: status,
          daysUntilDue: daysLeft,
          goal: goal,
          cycleKey: window.cycleKey,
          occurrenceUuid: window.occurrenceUuid,
        );

        addToMonth(forceBucket0 ? month0Start : window.dueDate, entry);
      }

      // Include any overdue open cycle before current month start in month 0.
      final current = GoalScheduleService.currentWindow(goal, today);
      if (current != null &&
          _dateOnly(current.dueDate).isBefore(month0Start)) {
        considerWindow(current, forceBucket0: true);
      }

      // Also include any persisted unclosed past occurrence (e.g., an unpaid
      // earlier bill on an ongoing recurring obligation) in month 0.
      for (final occ in occByUuid.values) {
        if (occ.goalUuid != goal.uuid ||
            occ.scheduleVersion != goal.scheduleVersion ||
            occ.isClosed ||
            !_dateOnly(occ.dueDate).isBefore(month0Start)) {
          continue;
        }
        considerWindow(
          GoalCycleWindow(
            index: -1,
            start: occ.windowStart,
            dueDate: occ.dueDate,
            cycleKey: occ.cycleKey,
            occurrenceUuid: occ.uuid,
          ),
          forceBucket0: true,
        );
      }

      // Enumerate forward cycles falling inside the 12-month radar window.
      final maxScan = 400;
      for (var index = 0; index < maxScan; index++) {
        final window = GoalScheduleService.windowForIndex(goal, index);
        if (window == null) break;
        final due = _dateOnly(window.dueDate);
        if (due.isAfter(windowEndInclusive)) break;
        if (!due.isBefore(month0Start)) {
          considerWindow(window, forceBucket0: false);
        }
      }
    }

    if (includeMaturities) {
      final activeAccounts = accounts
          .where((a) =>
              a.deletedAt == null && !a.archived && a.maturityDate != null)
          .toList(growable: false);
      for (final account in activeAccounts) {
        final maturity = _dateOnly(account.maturityDate!);
        if (maturity.isBefore(month0Start) ||
            maturity.isAfter(windowEndInclusive)) {
          continue;
        }
        final daysLeft = maturity.difference(today).inDays;
        addToMonth(
          maturity,
          BillsRadarEntry(
            id: 'maturity:${account.uuid}',
            kind: RadarEntryKind.accountMaturity,
            title: '${account.name} maturity',
            dueDate: account.maturityDate!,
            expectedAmount: account.currentBalance,
            fundedAmount: account.currentBalance,
            gapAmount: 0.0,
            status: BillFundingStatus.maturityInflow,
            daysUntilDue: daysLeft,
            account: account,
          ),
        );
      }
    }

    var totalAnnualBills = 0.0;
    var totalFunded = 0.0;
    var totalGap = 0.0;
    var overdueOrGapCount = 0;
    BillsRadarEntry? nextAttention;

    final months = <BillsRadarMonth>[];
    for (var i = 0; i < 12; i++) {
      final mDate = _addMonths(month0Start, i);
      final entries = monthBuckets[i]
        ..sort((a, b) => a.dueDate.compareTo(b.dueDate));

      var monthDue = 0.0;
      var monthFunded = 0.0;
      var monthGap = 0.0;
      var monthMaturity = 0.0;
      BillFundingStatus? worst;

      for (final entry in entries) {
        if (entry.kind == RadarEntryKind.accountMaturity) {
          monthMaturity =
              LedgerMath.addAmounts(monthMaturity, entry.expectedAmount);
          worst ??= BillFundingStatus.maturityInflow;
          continue;
        }
        monthDue = LedgerMath.addAmounts(monthDue, entry.expectedAmount);
        monthFunded = LedgerMath.addAmounts(monthFunded, entry.fundedAmount);
        monthGap = LedgerMath.addAmounts(monthGap, entry.gapAmount);
        if (entry.status == BillFundingStatus.gap) {
          overdueOrGapCount++;
          worst = BillFundingStatus.gap;
          if (nextAttention == null ||
              entry.dueDate.isBefore(nextAttention.dueDate)) {
            nextAttention = entry;
          }
        } else if (entry.status == BillFundingStatus.onTrack &&
            worst != BillFundingStatus.gap) {
          worst = BillFundingStatus.onTrack;
        } else if (entry.status == BillFundingStatus.ready &&
            (worst == null || worst == BillFundingStatus.maturityInflow)) {
          worst = BillFundingStatus.ready;
        }
      }

      totalAnnualBills = LedgerMath.addAmounts(totalAnnualBills, monthDue);
      totalFunded = LedgerMath.addAmounts(totalFunded, monthFunded);
      totalGap = LedgerMath.addAmounts(totalGap, monthGap);

      months.add(BillsRadarMonth(
        year: mDate.year,
        month: mDate.month,
        label: '${_shortMonths[mDate.month - 1]} ${mDate.year % 100}',
        entries: List<BillsRadarEntry>.unmodifiable(entries),
        totalBillsDue: monthDue,
        totalBillsFunded: monthFunded,
        totalBillsGap: monthGap,
        totalMaturityInflow: monthMaturity,
        worstStatus: worst,
      ));
    }

    return BillsRadarSummary(
      months: List<BillsRadarMonth>.unmodifiable(months),
      totalAnnualBills: totalAnnualBills,
      totalFunded: totalFunded,
      totalGap: totalGap,
      overdueOrGapCount: overdueOrGapCount,
      nextAttentionEntry: nextAttention,
    );
  }

  static BillFundingStatus _classifyStatus({
    required double expectedAmount,
    required double fundedAmount,
    required DateTime cycleStart,
    required DateTime dueDate,
    required DateTime today,
    required int daysUntilDue,
    required bool isFulfilled,
  }) {
    if (isFulfilled ||
        (expectedAmount > 0 && fundedAmount + 0.005 >= expectedAmount)) {
      return BillFundingStatus.ready;
    }
    if (daysUntilDue < 0) return BillFundingStatus.gap;
    if (daysUntilDue <= 45 && fundedAmount + 0.005 < expectedAmount) {
      return BillFundingStatus.gap;
    }

    final start = _dateOnly(cycleStart);
    final due = _dateOnly(dueDate);
    final totalDays = math.max(1, due.difference(start).inDays);
    if (!today.isBefore(start) && daysUntilDue < totalDays) {
      final elapsedFraction =
          (today.difference(start).inDays / totalDays).clamp(0.0, 1.0);
      if (fundedAmount < (elapsedFraction - 0.15) * expectedAmount) {
        return BillFundingStatus.gap;
      }
    }
    return BillFundingStatus.onTrack;
  }
}
