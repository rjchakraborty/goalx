import 'dart:math' as math;

import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/calculators/sara_finance_calculators.dart';
import 'package:goal_x/services/account_allocation_service.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/ledger_math.dart';

enum DashboardInsightKind {
  overAllocatedCash,
  paydayReady,
  upcomingObligation,
  emergencyRunway,
  accountMaturity,
}

class DashboardInsight {
  const DashboardInsight({
    required this.id,
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.ctaLabel,
    required this.priority,
    this.isWarning = false,
    this.goalUuid,
    this.accountUuid,
  });

  final String id;
  final DashboardInsightKind kind;
  final String title;
  final String subtitle;
  final String ctaLabel;
  final int priority;
  final bool isWarning;
  final String? goalUuid;
  final String? accountUuid;
}

/// Evaluates calm, high-signal proactive Dashboard insights (capped at max 2)
/// 100% locally on-device from existing Goals, Accounts, Occurrences & baselines.
class DashboardInsightService {
  const DashboardInsightService._();

  static const int maxVisibleInsights = 2;

  static List<DashboardInsight> evaluate({
    required Iterable<SavingsGoal> goals,
    required Iterable<Account> accounts,
    required Iterable<AccountTransaction> transactions,
    required Iterable<GoalOccurrence> occurrences,
    required DateTime now,
    required String currencySymbol,
    required int paydayDayOfMonth,
    required String? lastPaydaySplitMonth,
    double? monthlyBaselineExpenses,
    bool Function(String insightId)? isDismissed,
  }) {
    final activeGoals = goals
        .where((g) => g.deletedAt == null && !g.archived && !g.completed)
        .toList(growable: false);
    final activeAccounts = accounts
        .where((a) => a.deletedAt == null && !a.archived)
        .toList(growable: false);
    final activeTx =
        transactions.where((t) => t.deletedAt == null).toList(growable: false);
    final activeOcc =
        occurrences.where((o) => o.deletedAt == null).toList(growable: false);

    final candidates = <DashboardInsight>[];

    // 1. Over-allocated cash guard
    final portfolio = AccountAllocationService.summarize(
      accounts: activeAccounts,
      goals: goals,
      transactions: activeTx,
    );
    if (portfolio.hasOverAllocation) {
      final firstOver = portfolio.byAccountUuid.values
          .firstWhere((summary) => summary.isOverAllocated);
      candidates.add(DashboardInsight(
        id: 'over_allocated_${firstOver.account.uuid}',
        kind: DashboardInsightKind.overAllocatedCash,
        title: 'Cash check: ${firstOver.account.name}',
        subtitle:
            'Goal allocations exceed this account balance by $currencySymbol${_fmt(firstOver.overAllocatedBy)}. Review your accounts.',
        ctaLabel: 'Review accounts',
        priority: 1,
        isWarning: true,
        accountUuid: firstOver.account.uuid,
      ));
    }

    // 2. Payday split ready
    final currentMonthKey =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
    if (activeGoals.isNotEmpty &&
        activeAccounts.isNotEmpty &&
        lastPaydaySplitMonth != currentMonthKey &&
        now.day >= paydayDayOfMonth) {
      candidates.add(DashboardInsight(
        id: 'payday_ready_$currentMonthKey',
        kind: DashboardInsightKind.paydayReady,
        title: 'Monthly savings split ready',
        subtitle:
            'Allocate this month\'s surplus across ${activeGoals.length} active ${activeGoals.length == 1 ? 'goal' : 'goals'} in one tap.',
        ctaLabel: 'Split payday',
        priority: 2,
      ));
    }

    // 3. Upcoming recurring obligation due within 45 days with gap
    DashboardInsight? nearestObligation;
    var bestObligationDays = 46;
    for (final goal in activeGoals.where((g) => g.isRecurringObligation)) {
      final goalTx = activeTx.where((t) => t.goalUuid == goal.uuid).toList();
      final openOcc = activeOcc
          .where((o) =>
              o.goalUuid == goal.uuid &&
              o.scheduleVersion == goal.scheduleVersion &&
              !o.isClosed)
          .toList()
        ..sort((a, b) => a.dueDate.compareTo(b.dueDate));

      DateTime? dueDate;
      var expected = 0.0;
      var funded = 0.0;
      if (openOcc.isNotEmpty) {
        final occ = openOcc.first;
        dueDate = occ.dueDate;
        expected = occ.targetAmount;
        funded = LedgerMath.goalProgress(
          goalTx
              .where((t) => t.goalOccurrenceKey == occ.uuid)
              .map((t) => (type: t.type, amount: t.amount)),
        );
      } else {
        final window = GoalScheduleService.currentWindow(goal, now);
        if (window != null) {
          dueDate = window.dueDate;
          expected = GoalScheduleService.contributionTargetOn(
            goal,
            window.dueDate,
          );
          funded = LedgerMath.goalProgress(
            goalTx
                .where((t) => t.goalOccurrenceKey == window.occurrenceUuid)
                .map((t) => (type: t.type, amount: t.amount)),
          );
        }
      }

      if (dueDate == null) continue;
      final daysLeft = dueDate.difference(now).inDays;
      final gap = LedgerMath.subtractAmounts(expected, funded);
      if (daysLeft >= 0 && daysLeft <= 45 && gap > 0 && daysLeft < bestObligationDays) {
        bestObligationDays = daysLeft;
        final label = goal.title?.trim().isNotEmpty == true
            ? goal.title!.trim()
            : 'Upcoming bill';
        nearestObligation = DashboardInsight(
          id: 'obligation_${goal.uuid}',
          kind: DashboardInsightKind.upcomingObligation,
          title: '$label due in ${math.max(1, daysLeft)}d',
          subtitle:
              '$currencySymbol${_fmt(funded)} ready of $currencySymbol${_fmt(expected)} — $currencySymbol${_fmt(gap)} left for this cycle.',
          ctaLabel: 'Fund cycle',
          priority: 3,
          goalUuid: goal.uuid,
        );
      }
    }
    if (nearestObligation != null) {
      candidates.add(nearestObligation);
    }

    // 4. Emergency runway watch (when monthly expenses baseline is known)
    if (monthlyBaselineExpenses != null &&
        monthlyBaselineExpenses > 0 &&
        activeAccounts.isNotEmpty) {
      final liquidTotal = activeAccounts
          .where((a) => a.goalAvailability == GoalAvailability.availableNow.name)
          .fold<double>(
              0.0, (sum, a) => LedgerMath.addAmounts(sum, a.currentBalance));
      final ef = SaraFinanceCalculators.calculateEmergencyFund(
        monthlyEssentialExpenses: monthlyBaselineExpenses,
        targetMonths: 6,
        currentLiquidSavings: liquidTotal,
      );
      if (ef.monthsCovered < 6.0) {
        candidates.add(DashboardInsight(
          id: 'emergency_runway',
          kind: DashboardInsightKind.emergencyRunway,
          title:
              'Emergency runway: ${ef.monthsCovered.toStringAsFixed(1)} months',
          subtitle:
              'Liquid accounts cover ${ef.monthsCovered.toStringAsFixed(1)} of your 6-month safety target ($currencySymbol${_fmt(ef.gap)} gap).',
          ctaLabel: 'Open Plan',
          priority: 4,
        ));
      }
    }

    // 5. Account maturity approaching within 30 days
    DashboardInsight? nearestMaturity;
    var bestMaturityDays = 31;
    for (final account in activeAccounts) {
      final maturity = account.maturityDate;
      if (maturity == null) continue;
      final daysLeft = maturity.difference(now).inDays;
      if (daysLeft >= 0 && daysLeft <= 30 && daysLeft < bestMaturityDays) {
        bestMaturityDays = daysLeft;
        nearestMaturity = DashboardInsight(
          id: 'maturity_${account.uuid}',
          kind: DashboardInsightKind.accountMaturity,
          title: '${account.name} matures in ${math.max(1, daysLeft)}d',
          subtitle:
              '$currencySymbol${_fmt(account.currentBalance)} unlocks soon — decide which goal receives it next.',
          ctaLabel: 'View account',
          priority: 5,
          accountUuid: account.uuid,
        );
      }
    }
    if (nearestMaturity != null) {
      candidates.add(nearestMaturity);
    }

    candidates.sort((a, b) => a.priority.compareTo(b.priority));

    final visible = <DashboardInsight>[];
    for (final insight in candidates) {
      if (isDismissed != null && isDismissed(insight.id)) continue;
      visible.add(insight);
      if (visible.length >= maxVisibleInsights) break;
    }
    return List<DashboardInsight>.unmodifiable(visible);
  }

  static String _fmt(double value) {
    if (value >= 1000 && value == value.roundToDouble()) {
      return value.round().toString();
    }
    return value == value.roundToDouble()
        ? value.round().toString()
        : value.toStringAsFixed(2);
  }
}
