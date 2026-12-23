import 'dart:math' as math;

import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/calculators/sara_finance_calculators.dart';
import 'package:goal_x/services/account_maturity_service.dart';
import 'package:goal_x/services/ledger_math.dart';

class ForecastPoint {
  const ForecastPoint({
    required this.monthOffset,
    required this.date,
    required this.cashTruthBaseline,
    required this.projectedCorpus,
    required this.inflationAdjustedTarget,
  });

  final int monthOffset;
  final DateTime date;
  final double cashTruthBaseline;
  final double projectedCorpus;
  final double inflationAdjustedTarget;
}

class GoalForecastResult {
  const GoalForecastResult({
    required this.cashTruthSaved,
    required this.nominalTarget,
    required this.inflationAdjustedTarget,
    required this.projectedCorpusAtTarget,
    required this.projectedRealProgress,
    required this.assumedReturnPercent,
    required this.assumedInflationPercent,
    required this.monthlyContributionAssumed,
    required this.requiredMonthlySaving,
    required this.projectedMonthsToTarget,
    required this.returnSourceLabel,
    required this.disclaimer,
    required this.curvePoints,
  });

  final double cashTruthSaved;
  final double nominalTarget;
  final double inflationAdjustedTarget;
  final double projectedCorpusAtTarget;
  final double projectedRealProgress;
  final double assumedReturnPercent;
  final double assumedInflationPercent;
  final double monthlyContributionAssumed;
  final double requiredMonthlySaving;
  final int projectedMonthsToTarget;
  final String returnSourceLabel;
  final String disclaimer;
  final List<ForecastPoint> curvePoints;
}

/// Computes non-mutating, illustrative growth and inflation projections for a
/// [SavingsGoal], wired 1:1 to [SaraFinanceCalculators.calculateGoalGap].
///
/// Cash-Truth progress balances are never mutated by projections.
class GoalForecastService {
  const GoalForecastService._();

  static ({double ratePercent, String sourceLabel}) deriveExpectedReturnPercent({
    required SavingsGoal goal,
    required Iterable<Account> accounts,
    required Iterable<AccountTransaction> transactions,
  }) {
    final accountByUuid = <String, Account>{
      for (final a in accounts)
        if (a.deletedAt == null && !a.archived) a.uuid: a,
    };

    final goalAccountNet = <String, double>{};
    for (final tx in transactions) {
      if (tx.deletedAt != null || tx.goalUuid != goal.uuid) continue;
      final delta = tx.type.toLowerCase() == 'credit' ? tx.amount : -tx.amount;
      goalAccountNet[tx.accountUuid] =
          LedgerMath.addAmounts(goalAccountNet[tx.accountUuid] ?? 0.0, delta);
    }

    var weightedSum = 0.0;
    var weightTotal = 0.0;
    var usedExplicitLinked = false;

    for (final entry in goalAccountNet.entries) {
      final account = accountByUuid[entry.key];
      if (account == null || entry.value <= 0) continue;
      final explicit = AccountMaturityService.annualYieldOf(account);
      final rate = explicit ??
          AccountMaturityService.defaultYieldForType(account.accountType);
      if (explicit != null) usedExplicitLinked = true;
      weightedSum += entry.value * rate;
      weightTotal += entry.value;
    }

    if (weightTotal > 0) {
      final avg = ((weightedSum / weightTotal) * 10).roundToDouble() / 10;
      return (
        ratePercent: avg.clamp(0.0, 30.0),
        sourceLabel: usedExplicitLinked
            ? 'Weighted from linked accounts'
            : 'Estimated from funding account types',
      );
    }

    var portfolioWeightedSum = 0.0;
    var portfolioWeight = 0.0;
    for (final account in accountByUuid.values) {
      if (account.goalAvailability != GoalAvailability.availableNow.name) {
        continue;
      }
      final explicit = AccountMaturityService.annualYieldOf(account);
      if (explicit == null || account.currentBalance <= 0) continue;
      portfolioWeightedSum += account.currentBalance * explicit;
      portfolioWeight += account.currentBalance;
    }

    if (portfolioWeight > 0) {
      final avg =
          ((portfolioWeightedSum / portfolioWeight) * 10).roundToDouble() / 10;
      return (
        ratePercent: avg.clamp(0.0, 30.0),
        sourceLabel: 'Weighted from available accounts',
      );
    }

    return (
      ratePercent: 0.0,
      sourceLabel: 'Conservative cash baseline (0%)',
    );
  }

  static GoalForecastResult projectGoal({
    required SavingsGoal goal,
    required double cashTruthSaved,
    required Iterable<Account> accounts,
    required Iterable<AccountTransaction> transactions,
    required DateTime now,
    double? returnPercentOverride,
    double? inflationPercentOverride,
    double defaultInflationPercent = 6.0,
  }) {
    final derived = deriveExpectedReturnPercent(
      goal: goal,
      accounts: accounts,
      transactions: transactions,
    );
    final returnPercent = (returnPercentOverride ?? derived.ratePercent)
        .clamp(0.0, 30.0);
    final inflationPercent =
        (inflationPercentOverride ?? defaultInflationPercent).clamp(0.0, 20.0);
    final sourceLabel = returnPercentOverride != null
        ? 'Custom scenario'
        : derived.sourceLabel;

    final nominalTarget = goal.isRecurring
        ? (goal.overallTargetAmount ?? goal.effectiveCycleTarget)
        : goal.targetAmount;
    final safeSaved = math.max(0.0, cashTruthSaved);

    final monthsRemaining = _monthsRemaining(goal, now);
    final safeTarget = math.max(0.0, nominalTarget);
    final gapResult = SaraFinanceCalculators.calculateGoalGap(
      targetAmount: safeTarget,
      currentSaved: safeSaved,
      monthsRemaining: monthsRemaining,
      annualInflationPercent: inflationPercent,
      expectedAnnualReturnPercent: returnPercent,
    );

    final monthlyPace = _assumedMonthlyContribution(goal);
    final monthlyReturnRate = returnPercent / 100.0 / 12.0;
    final annualInflationRate = inflationPercent / 100.0;
    final stepUpRate =
        (goal.stepUpPercent ?? 0.0) > 0 ? goal.stepUpPercent! / 100.0 : 0.0;
    final stepUpInterval =
        goal.stepUpIntervalMonths > 0 ? goal.stepUpIntervalMonths : 12;

    var corpus = safeSaved;
    var currentMonthly = monthlyPace;
    final sampledPoints = <ForecastPoint>[];
    final stepIndices = _sampleOffsets(monthsRemaining);

    if (stepIndices.contains(0)) {
      sampledPoints.add(ForecastPoint(
        monthOffset: 0,
        date: now,
        cashTruthBaseline: _round2(safeSaved),
        projectedCorpus: _round2(corpus),
        inflationAdjustedTarget: _round2(safeTarget),
      ));
    }

    for (var m = 1; m <= monthsRemaining; m++) {
      if (stepUpRate > 0 && m > 1 && (m - 1) % stepUpInterval == 0) {
        currentMonthly *= (1.0 + stepUpRate);
      }
      corpus = (corpus + currentMonthly) * (1.0 + monthlyReturnRate);
      if (stepIndices.contains(m)) {
        final inflTargetAtM =
            safeTarget * math.pow(1.0 + annualInflationRate, m / 12.0);
        sampledPoints.add(ForecastPoint(
          monthOffset: m,
          date: DateTime(now.year, now.month + m, now.day),
          cashTruthBaseline: _round2(safeSaved),
          projectedCorpus: _round2(corpus),
          inflationAdjustedTarget: _round2(inflTargetAtM),
        ));
      }
    }

    final projectedCorpus = _round2(corpus);
    final inflAdjustedTarget = gapResult.inflationAdjustedTarget;
    final projectedProgress = inflAdjustedTarget > 0
        ? (projectedCorpus / inflAdjustedTarget).clamp(0.0, 2.0)
        : 0.0;

    final disclaimer =
        'Projection assumes ${returnPercent.toStringAsFixed(1)}% return & ${inflationPercent.toStringAsFixed(1)}% inflation — not guaranteed';

    return GoalForecastResult(
      cashTruthSaved: _round2(safeSaved),
      nominalTarget: _round2(safeTarget),
      inflationAdjustedTarget: inflAdjustedTarget,
      projectedCorpusAtTarget: projectedCorpus,
      projectedRealProgress: projectedProgress,
      assumedReturnPercent: returnPercent,
      assumedInflationPercent: inflationPercent,
      monthlyContributionAssumed: _round2(monthlyPace),
      requiredMonthlySaving: gapResult.requiredMonthlySaving,
      projectedMonthsToTarget: monthsRemaining,
      returnSourceLabel: sourceLabel,
      disclaimer: disclaimer,
      curvePoints: List<ForecastPoint>.unmodifiable(sampledPoints),
    );
  }

  static int _monthsRemaining(SavingsGoal goal, DateTime now) {
    final targetDate = goal.targetDate;
    if (targetDate == null) return 12;
    final today = DateTime(now.year, now.month, now.day);
    final end = DateTime(targetDate.year, targetDate.month, targetDate.day);
    final days = end.difference(today).inDays;
    if (days <= 0) return 1;
    final months = (days / 30.4375).ceil();
    return months.clamp(1, 600);
  }

  static double _assumedMonthlyContribution(SavingsGoal goal) {
    if ((goal.monthlyCommitment ?? 0) > 0) {
      return goal.monthlyCommitment!;
    }
    if (!goal.isRecurring) return 0.0;
    final cycleTarget = goal.effectiveCycleTarget;
    final interval = math.max(1, goal.recurrenceInterval);
    return switch (goal.resolvedRecurrenceFrequency) {
      RecurrenceFrequency.daily => cycleTarget * 30.0 / interval,
      RecurrenceFrequency.weekly => cycleTarget * 4.33 / interval,
      RecurrenceFrequency.monthly => cycleTarget / interval,
      RecurrenceFrequency.quarterly => cycleTarget / (3.0 * interval),
      RecurrenceFrequency.halfYearly => cycleTarget / (6.0 * interval),
      RecurrenceFrequency.yearly => cycleTarget / (12.0 * interval),
    };
  }

  static Set<int> _sampleOffsets(int totalMonths) {
    if (totalMonths <= 10) {
      return {for (var i = 0; i <= totalMonths; i++) i};
    }
    final set = <int>{0, totalMonths};
    const segments = 9;
    for (var s = 1; s < segments; s++) {
      set.add(((totalMonths * s) / segments).round());
    }
    return set;
  }

  static double _round2(double value) => (value * 100.0).roundToDouble() / 100.0;
}
