import 'dart:math' as math;

import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_pulse_service.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/ledger_math.dart';

/// Single goal allocation bucket in a Payday Split plan.
class PaydaySplitBucket {
  const PaydaySplitBucket({
    required this.goal,
    required this.suggestedAmount,
    required this.amount,
    required this.reasonLabel,
    required this.priorityRank,
    this.selected = true,
    this.locked = false,
    this.occurrenceKey,
    this.targetAccountUuid,
  });

  final SavingsGoal goal;
  final double suggestedAmount;
  final double amount;
  final String reasonLabel;
  final int priorityRank;
  final bool selected;
  final bool locked;
  final String? occurrenceKey;
  final String? targetAccountUuid;

  PaydaySplitBucket copyWith({
    double? suggestedAmount,
    double? amount,
    String? reasonLabel,
    int? priorityRank,
    bool? selected,
    bool? locked,
    String? occurrenceKey,
    String? targetAccountUuid,
  }) {
    return PaydaySplitBucket(
      goal: goal,
      suggestedAmount: suggestedAmount ?? this.suggestedAmount,
      amount: amount ?? this.amount,
      reasonLabel: reasonLabel ?? this.reasonLabel,
      priorityRank: priorityRank ?? this.priorityRank,
      selected: selected ?? this.selected,
      locked: locked ?? this.locked,
      occurrenceKey: occurrenceKey ?? this.occurrenceKey,
      targetAccountUuid: targetAccountUuid ?? this.targetAccountUuid,
    );
  }
}

/// Complete deterministic Payday Split allocation plan.
class PaydaySplitPlan {
  const PaydaySplitPlan({
    required this.totalSurplus,
    required this.buckets,
  });

  final double totalSurplus;
  final List<PaydaySplitBucket> buckets;

  double get allocatedTotal => buckets
      .where((b) => b.selected && b.amount > 0)
      .fold<double>(0.0, (sum, b) => LedgerMath.addAmounts(sum, b.amount));

  double get unassignedAmount => LedgerMath.subtractAmounts(
        totalSurplus,
        allocatedTotal,
      ).clamp(0.0, double.infinity).toDouble();

  int get activeBucketCount =>
      buckets.where((b) => b.selected && b.amount > 0).length;
}

/// Deterministic priority allocator for the monthly Payday Split ritual:
/// 1. Upcoming `recurringObligation` cycles with open gaps.
/// 2. Goals with positive `GoalPulseService` monthly commitment gaps.
/// 3. Remaining incomplete active goals proportional to urgency/remaining gap.
class PaydaySplitService {
  const PaydaySplitService._();

  static PaydaySplitPlan buildPlan({
    required double totalSurplus,
    required Iterable<SavingsGoal> goals,
    required Iterable<AccountTransaction> transactions,
    required Iterable<GoalOccurrence> occurrences,
    required DateTime now,
    String? defaultAccountUuid,
  }) {
    final safeSurplus =
        (!totalSurplus.isFinite || totalSurplus < 0) ? 0.0 : totalSurplus;

    final txList =
        transactions.where((t) => t.deletedAt == null).toList(growable: false);
    final occList =
        occurrences.where((o) => o.deletedAt == null).toList(growable: false);

    final activeGoals = goals
        .where((g) => g.deletedAt == null && !g.archived && !g.completed)
        .toList(growable: false);

    if (activeGoals.isEmpty) {
      return PaydaySplitPlan(
        totalSurplus: safeSurplus,
        buckets: const <PaydaySplitBucket>[],
      );
    }

    final candidates = <_SplitCandidate>[];
    for (final goal in activeGoals) {
      final goalTx = txList.where((t) => t.goalUuid == goal.uuid).toList();
      final savedTotal = LedgerMath.goalProgress(
        goalTx.map((t) => (type: t.type, amount: t.amount)),
      );

      if (goal.isRecurringObligation) {
        final cycleInfo = _resolveOpenCycleGap(goal, goalTx, occList, now);
        final need = cycleInfo.gap > 0
            ? cycleInfo.gap
            : (goal.cycleTargetAmount ?? 0.0);
        candidates.add(_SplitCandidate(
          goal: goal,
          tier: 1,
          priorityScore: _priorityWeight(goal.priority),
          daysToDue: cycleInfo.daysLeft,
          desiredNeed: need > 0 ? need : 0.0,
          reasonLabel: cycleInfo.daysLeft <= 30 ? 'Due soon' : 'Upcoming bill',
          occurrenceKey: cycleInfo.occurrenceKey,
        ));
        continue;
      }

      if (goal.isRecurringContribution) {
        final cycleInfo = _resolveOpenCycleGap(goal, goalTx, occList, now);
        final need = cycleInfo.gap > 0
            ? cycleInfo.gap
            : (goal.cycleTargetAmount ?? goal.monthlyCommitment ?? 0.0);
        candidates.add(_SplitCandidate(
          goal: goal,
          tier: need > 0 ? 2 : 3,
          priorityScore: _priorityWeight(goal.priority),
          daysToDue: cycleInfo.daysLeft,
          desiredNeed: need > 0 ? need : 0.0,
          reasonLabel: 'Recurring habit',
          occurrenceKey: cycleInfo.occurrenceKey,
        ));
        continue;
      }

      final pulse = GoalPulseService.calculate(
        goal: goal,
        transactions: goalTx,
        now: now,
      );
      final remainingGoal =
          LedgerMath.subtractAmounts(goal.targetAmount, savedTotal)
              .clamp(0.0, double.infinity)
              .toDouble();
      if (remainingGoal <= 0) continue;

      final daysLeft = goal.targetDate == null
          ? 3650
          : math.max(0, goal.targetDate!.difference(now).inDays);

      if (pulse.gap > 0) {
        candidates.add(_SplitCandidate(
          goal: goal,
          tier: 2,
          priorityScore: _priorityWeight(goal.priority),
          daysToDue: daysLeft,
          desiredNeed: math.min(pulse.gap, remainingGoal),
          reasonLabel: 'Monthly commitment',
        ));
      } else {
        final pace = pulse.recommendedFuturePace > 0
            ? math.min(pulse.recommendedFuturePace, remainingGoal)
            : remainingGoal;
        candidates.add(_SplitCandidate(
          goal: goal,
          tier: 3,
          priorityScore: _priorityWeight(goal.priority),
          daysToDue: daysLeft,
          desiredNeed: pace,
          reasonLabel: 'Active goal',
        ));
      }
    }

    candidates.sort((a, b) {
      final tierCmp = a.tier.compareTo(b.tier);
      if (tierCmp != 0) return tierCmp;
      final priCmp = b.priorityScore.compareTo(a.priorityScore);
      if (priCmp != 0) return priCmp;
      return a.daysToDue.compareTo(b.daysToDue);
    });

    final allocated = <String, double>{
      for (final c in candidates) c.goal.uuid: 0.0,
    };

    var remainingSurplus = safeSurplus;
    for (final tier in const [1, 2, 3]) {
      if (remainingSurplus <= 0) break;
      final tierCandidates =
          candidates.where((c) => c.tier == tier && c.desiredNeed > 0).toList();
      if (tierCandidates.isEmpty) continue;

      final tierNeed = tierCandidates.fold<double>(
        0.0,
        (sum, c) => LedgerMath.addAmounts(sum, c.desiredNeed),
      );
      if (tierNeed <= 0) continue;

      if (remainingSurplus >= tierNeed) {
        for (final c in tierCandidates) {
          allocated[c.goal.uuid] = c.desiredNeed;
          remainingSurplus =
              LedgerMath.subtractAmounts(remainingSurplus, c.desiredNeed);
        }
      } else {
        // Proportional split within remaining surplus, rounded down to whole
        // currency units when >= 10, keeping exact sum <= remainingSurplus.
        var distributed = 0.0;
        for (var i = 0; i < tierCandidates.length; i++) {
          final c = tierCandidates[i];
          final share = i == tierCandidates.length - 1
              ? LedgerMath.subtractAmounts(remainingSurplus, distributed)
              : _roundShare(remainingSurplus * (c.desiredNeed / tierNeed));
          final bounded = share.clamp(0.0,
              LedgerMath.subtractAmounts(remainingSurplus, distributed));
          allocated[c.goal.uuid] = bounded.toDouble();
          distributed = LedgerMath.addAmounts(distributed, bounded.toDouble());
        }
        remainingSurplus =
            LedgerMath.subtractAmounts(remainingSurplus, distributed);
      }
    }

    final buckets = <PaydaySplitBucket>[];
    for (var i = 0; i < candidates.length; i++) {
      final c = candidates[i];
      final amt = allocated[c.goal.uuid] ?? 0.0;
      buckets.add(PaydaySplitBucket(
        goal: c.goal,
        suggestedAmount: amt,
        amount: amt,
        reasonLabel: c.reasonLabel,
        priorityRank: i + 1,
        selected: amt > 0,
        locked: false,
        occurrenceKey: c.occurrenceKey,
        targetAccountUuid: defaultAccountUuid,
      ));
    }

    return PaydaySplitPlan(
      totalSurplus: safeSurplus,
      buckets: buckets,
    );
  }

  /// Rebalances unlocked, selected buckets when total surplus or locked rows change.
  static PaydaySplitPlan rebalance({
    required double totalSurplus,
    required List<PaydaySplitBucket> currentBuckets,
  }) {
    final safeSurplus =
        (!totalSurplus.isFinite || totalSurplus < 0) ? 0.0 : totalSurplus;

    final lockedTotal = currentBuckets
        .where((b) => b.selected && b.locked)
        .fold<double>(0.0, (sum, b) => LedgerMath.addAmounts(sum, b.amount));

    final remainingForUnlocked = LedgerMath.subtractAmounts(
      safeSurplus,
      lockedTotal,
    ).clamp(0.0, double.infinity).toDouble();

    final unlockedSelected =
        currentBuckets.where((b) => b.selected && !b.locked).toList();
    if (unlockedSelected.isEmpty) {
      return PaydaySplitPlan(
        totalSurplus: safeSurplus,
        buckets: List<PaydaySplitBucket>.unmodifiable(currentBuckets),
      );
    }

    final baseWeightSum = unlockedSelected.fold<double>(
      0.0,
      (sum, b) => LedgerMath.addAmounts(
          sum, b.suggestedAmount > 0 ? b.suggestedAmount : 1.0),
    );

    final nextAmounts = <String, double>{};
    var distributed = 0.0;
    for (var i = 0; i < unlockedSelected.length; i++) {
      final bucket = unlockedSelected[i];
      final weight = bucket.suggestedAmount > 0 ? bucket.suggestedAmount : 1.0;
      final share = i == unlockedSelected.length - 1
          ? LedgerMath.subtractAmounts(remainingForUnlocked, distributed)
          : _roundShare(remainingForUnlocked * (weight / baseWeightSum));
      final bounded = share.clamp(
          0.0, LedgerMath.subtractAmounts(remainingForUnlocked, distributed));
      nextAmounts[bucket.goal.uuid] = bounded.toDouble();
      distributed = LedgerMath.addAmounts(distributed, bounded.toDouble());
    }

    final updated = currentBuckets.map((b) {
      if (!b.selected) return b.copyWith(amount: 0.0);
      if (b.locked) return b;
      return b.copyWith(amount: nextAmounts[b.goal.uuid] ?? 0.0);
    }).toList(growable: false);

    return PaydaySplitPlan(totalSurplus: safeSurplus, buckets: updated);
  }

  /// Estimates a reasonable default surplus from goal commitments & baselines.
  static double estimateSuggestedSurplus({
    required Iterable<SavingsGoal> goals,
    required Iterable<AccountTransaction> transactions,
    required Iterable<GoalOccurrence> occurrences,
    required DateTime now,
    double? lastSplitAmount,
    double? baselineIncome,
    double? baselineExpenses,
  }) {
    final commitmentPlan = buildPlan(
      totalSurplus: 1e12,
      goals: goals,
      transactions: transactions,
      occurrences: occurrences,
      now: now,
    );
    final commitmentNeed = commitmentPlan.buckets.fold<double>(
      0.0,
      (sum, b) => LedgerMath.addAmounts(sum, b.suggestedAmount),
    );
    if (lastSplitAmount != null && lastSplitAmount > 0) {
      return lastSplitAmount;
    }
    if (commitmentNeed > 0) {
      return commitmentNeed;
    }
    if (baselineIncome != null &&
        baselineExpenses != null &&
        baselineIncome > baselineExpenses) {
      return LedgerMath.subtractAmounts(baselineIncome, baselineExpenses);
    }
    return 0.0;
  }

  static double _roundShare(double raw) {
    if (!raw.isFinite || raw <= 0) return 0.0;
    if (raw >= 1000) return (raw / 100).floor() * 100.0;
    if (raw >= 100) return (raw / 10).floor() * 10.0;
    return raw.floorToDouble();
  }

  static int _priorityWeight(String? raw) {
    switch (raw) {
      case 'high':
        return 3;
      case 'medium':
        return 2;
      case 'low':
        return 1;
      default:
        return 2;
    }
  }

  static _CycleGapInfo _resolveOpenCycleGap(
    SavingsGoal goal,
    List<AccountTransaction> goalTx,
    List<GoalOccurrence> allOccurrences,
    DateTime now,
  ) {
    final openOccurrences = allOccurrences
        .where((o) =>
            o.goalUuid == goal.uuid &&
            o.scheduleVersion == goal.scheduleVersion &&
            !o.isClosed)
        .toList()
      ..sort((a, b) => a.dueDate.compareTo(b.dueDate));

    if (openOccurrences.isNotEmpty) {
      final occ = openOccurrences.first;
      final funded = LedgerMath.goalProgress(
        goalTx
            .where((t) => t.goalOccurrenceKey == occ.uuid)
            .map((t) => (type: t.type, amount: t.amount)),
      );
      final gap = LedgerMath.subtractAmounts(occ.targetAmount, funded)
          .clamp(0.0, double.infinity)
          .toDouble();
      final daysLeft = math.max(0, occ.dueDate.difference(now).inDays);
      return _CycleGapInfo(
        gap: gap,
        daysLeft: daysLeft,
        occurrenceKey: occ.uuid,
      );
    }

    final currentWindow = GoalScheduleService.currentWindow(goal, now);
    if (currentWindow != null) {
      final expected = GoalScheduleService.contributionTargetOn(
        goal,
        currentWindow.dueDate,
      );
      final funded = LedgerMath.goalProgress(
        goalTx
            .where((t) => t.goalOccurrenceKey == currentWindow.occurrenceUuid)
            .map((t) => (type: t.type, amount: t.amount)),
      );
      final gap = LedgerMath.subtractAmounts(expected, funded)
          .clamp(0.0, double.infinity)
          .toDouble();
      final daysLeft = math.max(0, currentWindow.dueDate.difference(now).inDays);
      return _CycleGapInfo(
        gap: gap,
        daysLeft: daysLeft,
        occurrenceKey: currentWindow.occurrenceUuid,
      );
    }

    return const _CycleGapInfo(gap: 0.0, daysLeft: 3650, occurrenceKey: null);
  }
}

class _SplitCandidate {
  const _SplitCandidate({
    required this.goal,
    required this.tier,
    required this.priorityScore,
    required this.daysToDue,
    required this.desiredNeed,
    required this.reasonLabel,
    this.occurrenceKey,
  });

  final SavingsGoal goal;
  final int tier;
  final int priorityScore;
  final int daysToDue;
  final double desiredNeed;
  final String reasonLabel;
  final String? occurrenceKey;
}

class _CycleGapInfo {
  const _CycleGapInfo({
    required this.gap,
    required this.daysLeft,
    required this.occurrenceKey,
  });

  final double gap;
  final int daysLeft;
  final String? occurrenceKey;
}
