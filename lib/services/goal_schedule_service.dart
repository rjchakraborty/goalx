import 'dart:math' as math;
import 'ledger_math.dart';

import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';

class GoalCycleWindow {
  const GoalCycleWindow({
    required this.index,
    required this.start,
    required this.dueDate,
    required this.cycleKey,
    required this.occurrenceUuid,
    this.scheduleEnded = false,
  });

  final int index;
  final DateTime start;
  final DateTime dueDate;
  final String cycleKey;
  final String occurrenceUuid;
  final bool scheduleEnded;

  GoalCycleWindow copyWith({bool? scheduleEnded}) => GoalCycleWindow(
        index: index,
        start: start,
        dueDate: dueDate,
        cycleKey: cycleKey,
        occurrenceUuid: occurrenceUuid,
        scheduleEnded: scheduleEnded ?? this.scheduleEnded,
      );
}

class RecurringGoalSnapshot {
  const RecurringGoalSnapshot({
    required this.window,
    required this.targetAmount,
    required this.recordedAmount,
    required this.gap,
    required this.lifetimeNetContributions,
    required this.availableReserve,
    required this.status,
    required this.occurrence,
  });

  final GoalCycleWindow window;
  final double targetAmount;
  final double recordedAmount;
  final double gap;
  final double lifetimeNetContributions;
  final double availableReserve;
  final GoalOccurrenceStatus status;
  final GoalOccurrence? occurrence;

  bool get funded => recordedAmount >= targetAmount && targetAmount > 0;
  bool get fulfilled => status == GoalOccurrenceStatus.fulfilled;
}

class RecurringGoalCompletionState {
  const RecurringGoalCompletionState({
    required this.isFinalCycle,
    required this.currentCycleClosed,
    required this.hasCorpusTarget,
    required this.corpusReached,
    required this.corpusGap,
    required this.canFinish,
  });

  final bool isFinalCycle;
  final bool currentCycleClosed;
  final bool hasCorpusTarget;
  final bool corpusReached;
  final double corpusGap;
  final bool canFinish;
}

/// A conservative plan for turning a recurring cycle target into funding
/// guidance. Amounts are always rounded up to paise so displayed guidance can
/// never add up to less than the cycle target.
class RecurringFundingGuidance {
  const RecurringFundingGuidance({
    required this.firstCycleDueDate,
    required this.firstCycleSetAsideCount,
    required this.firstCycleAmountPerSetAside,
    required this.steadyStateSetAsideCount,
    required this.steadyStateAmountPerSetAside,
    this.targetsBeforeNextFundingEvent,
    this.maximumReserveBeforeNextFundingEvent,
  });

  final DateTime firstCycleDueDate;
  final int firstCycleSetAsideCount;
  final double firstCycleAmountPerSetAside;

  /// The minimum number of funding events that can safely be relied on in a
  /// normal goal cycle. Zero means the two cadences do not align safely.
  final int steadyStateSetAsideCount;
  final double steadyStateAmountPerSetAside;

  /// When funding is slower than the goal cycle, several targets can become
  /// due before the next funding event. These fields expose that obligation
  /// instead of presenting a misleading target division.
  final int? targetsBeforeNextFundingEvent;
  final double? maximumReserveBeforeNextFundingEvent;

  bool get requiresExactPerCyclePlanning => steadyStateSetAsideCount == 0;
}

/// Pure civil-calendar calculations for recurring goals.
///
/// A cycle ends on its due date. The next cycle starts on the following local
/// calendar day, so a monthly EMI due on the 5th accepts salary-day funding on
/// the 1st without relying on a calendar-month boundary.
class GoalScheduleService {
  const GoalScheduleService._();

  static String? validate(SavingsGoal goal) {
    if (goal.stepUpPercent != null) {
      if (!goal.isRecurringContribution) {
        return 'Step-up is available only for recurring saving goals.';
      }
      if (!goal.stepUpPercent!.isFinite ||
          goal.stepUpPercent! < 0.01 ||
          goal.stepUpPercent! > 100) {
        return 'Step-up must be between 0.01% and 100%.';
      }
      if (goal.stepUpIntervalMonths != 1 && goal.stepUpIntervalMonths != 12) {
        return 'Choose a monthly or yearly step-up.';
      }
    }
    if (!goal.isRecurring) return null;
    if (!goal.effectiveCycleTarget.isFinite || goal.effectiveCycleTarget <= 0) {
      return 'Amount per cycle must be greater than zero.';
    }
    if (goal.isRecurringContribution &&
        goal.overallTargetAmount != null &&
        (!goal.overallTargetAmount!.isFinite ||
            goal.overallTargetAmount! < goal.effectiveCycleTarget)) {
      return 'Overall corpus cannot be lower than the amount per cycle.';
    }
    if (goal.recurrenceAnchorDate == null) {
      return 'First due or contribution date is required.';
    }
    if (goal.recurrenceInterval < 1 || goal.recurrenceInterval > 365) {
      return 'Repeat interval must be between 1 and 365.';
    }
    if (goal.resolvedRecurrenceEndType == RecurrenceEndType.occurrenceCount &&
        (goal.recurrenceCount == null || goal.recurrenceCount! < 1)) {
      return 'Number of occurrences must be at least one.';
    }
    if (goal.resolvedRecurrenceEndType == RecurrenceEndType.endDate) {
      final end = goal.recurrenceEndDate;
      if (end == null) return 'Schedule end date is required.';
      if (_dateOnly(end).isBefore(_dateOnly(goal.recurrenceAnchorDate!))) {
        return 'Schedule end date cannot be before the first occurrence.';
      }
    }
    return null;
  }

  /// Builds user-facing funding math without assuming a salary date or an
  /// automatic transfer. The first cycle is calculated from [asOf], while the
  /// steady-state amount uses a conservative minimum number of funding events
  /// per goal cycle.
  ///
  /// Calendar-month funding cannot be divided safely across daily/weekly due
  /// cycles because the number of targets varies by month. In that case the
  /// result exposes both the maximum targets before the next funding event and
  /// the exact per-cycle amount the UI should tell the user to reserve.
  static RecurringFundingGuidance? fundingGuidance(
    SavingsGoal goal, {
    required DateTime asOf,
  }) {
    if (!goal.isRecurring ||
        validate(goal) != null ||
        goal.resolvedFundingFrequency == FundingFrequency.manual) {
      return null;
    }

    final today = _dateOnly(asOf);
    final window = currentWindow(goal, today);
    if (window == null) return null;
    final dueDate = window.dueDate;
    final firstSetAsideCount = _fundingEventsThrough(
      goal.resolvedFundingFrequency,
      start: today,
      dueDate: dueDate,
    );
    final target = contributionTargetOn(goal, dueDate);
    final steadySetAsideCount = _minimumFundingEventsPerCycle(goal);

    if (steadySetAsideCount == 0) {
      final targetsBeforeNextFundingEvent =
          _maximumTargetsBeforeNextFundingEvent(goal);
      return RecurringFundingGuidance(
        firstCycleDueDate: dueDate,
        firstCycleSetAsideCount: firstSetAsideCount,
        firstCycleAmountPerSetAside:
            _roundUpCurrency(target / firstSetAsideCount),
        steadyStateSetAsideCount: 0,
        // This is deliberately the exact cycle target, not a division by a
        // funding period that may contain a variable number of due cycles.
        steadyStateAmountPerSetAside: target,
        targetsBeforeNextFundingEvent: targetsBeforeNextFundingEvent,
        maximumReserveBeforeNextFundingEvent: _roundUpCurrency(
            LedgerMath.multiplyByCount(target, targetsBeforeNextFundingEvent)),
      );
    }

    return RecurringFundingGuidance(
      firstCycleDueDate: dueDate,
      firstCycleSetAsideCount: firstSetAsideCount,
      firstCycleAmountPerSetAside:
          _roundUpCurrency(target / firstSetAsideCount),
      steadyStateSetAsideCount: steadySetAsideCount,
      steadyStateAmountPerSetAside:
          _roundUpCurrency(target / steadySetAsideCount),
    );
  }

  static GoalCycleWindow? currentWindow(
    SavingsGoal goal,
    DateTime now,
  ) {
    if (!goal.isRecurring || validate(goal) != null) return null;
    final today = _dateOnly(now);
    final maxOccurrences =
        goal.resolvedRecurrenceEndType == RecurrenceEndType.occurrenceCount
            ? goal.recurrenceCount!
            : 10000;

    GoalCycleWindow? last;
    for (var index = 0; index < maxOccurrences; index++) {
      final window = windowForIndex(goal, index);
      if (window == null) break;
      last = window;
      if (!today.isAfter(window.dueDate)) return window;
    }
    return last?.copyWith(scheduleEnded: true);
  }

  static GoalCycleWindow? nextWindow(SavingsGoal goal, DateTime now) {
    final current = currentWindow(goal, now);
    if (current == null || current.scheduleEnded) return null;
    return windowForIndex(goal, current.index + 1);
  }

  static GoalCycleWindow? windowForIndex(SavingsGoal goal, int index) {
    if (!goal.isRecurring || validate(goal) != null || index < 0) return null;
    if (goal.resolvedRecurrenceEndType == RecurrenceEndType.occurrenceCount &&
        index >= goal.recurrenceCount!) {
      return null;
    }
    final dueDate = dueDateForIndex(goal, index);
    if (goal.resolvedRecurrenceEndType == RecurrenceEndType.endDate &&
        dueDate.isAfter(_dateOnly(goal.recurrenceEndDate!))) {
      return null;
    }
    final anchor = _dateOnly(goal.recurrenceAnchorDate!);
    final createdDate = _dateOnly(goal.created_at);
    final previousDue = index == 0 ? null : dueDateForIndex(goal, index - 1);
    final start = index == 0
        ? (createdDate.isBefore(anchor) ? createdDate : anchor)
        : previousDue!.add(const Duration(days: 1));
    final cycleKey = _cycleKey(goal.scheduleVersion, dueDate);
    return GoalCycleWindow(
      index: index,
      start: start,
      dueDate: dueDate,
      cycleKey: cycleKey,
      occurrenceUuid: GoalOccurrence.deterministicUuid(
        goalUuid: goal.uuid,
        scheduleVersion: goal.scheduleVersion,
        cycleKey: cycleKey,
      ),
    );
  }

  static DateTime dueDateForIndex(SavingsGoal goal, int index) {
    final anchor = _dateOnly(goal.recurrenceAnchorDate!);
    final interval = goal.recurrenceInterval;
    switch (goal.resolvedRecurrenceFrequency) {
      case RecurrenceFrequency.daily:
        return anchor.add(Duration(days: index * interval));
      case RecurrenceFrequency.weekly:
        return anchor.add(Duration(days: index * interval * 7));
      case RecurrenceFrequency.monthly:
        return _addMonths(anchor, index * interval);
      case RecurrenceFrequency.quarterly:
        return _addMonths(anchor, index * interval * 3);
      case RecurrenceFrequency.halfYearly:
        return _addMonths(anchor, index * interval * 6);
      case RecurrenceFrequency.yearly:
        return _addMonths(anchor, index * interval * 12);
    }
  }

  static RecurringGoalSnapshot? calculate({
    required SavingsGoal goal,
    required Iterable<AccountTransaction> transactions,
    required Iterable<GoalOccurrence> occurrences,
    required DateTime now,
    GoalCycleWindow? windowOverride,
  }) {
    final window = windowOverride ?? currentWindow(goal, now);
    if (window == null) return null;
    final occurrenceItems = occurrences
        .where((item) => item.goalUuid == goal.uuid && item.deletedAt == null)
        .toList(growable: false);
    final supersededOpenOccurrenceUuids = occurrenceItems
        .where((item) =>
            item.scheduleVersion < goal.scheduleVersion &&
            !item.isClosed &&
            _dateOnly(item.dueDate) == _dateOnly(window.dueDate))
        .map((item) => item.uuid)
        .toSet();
    final relevantTransactions = transactions.where(
      (transaction) =>
          transaction.goalUuid == goal.uuid &&
          transaction.deletedAt == null &&
          !transaction.date.isAfter(now),
    );
    var lifetimeNet = 0.0;
    var cycleNet = 0.0;
    for (final transaction in relevantTransactions) {
      final effect = transaction.type == TransactionType.credit.name
          ? transaction.amount
          : -transaction.amount;
      lifetimeNet = LedgerMath.addAmounts(lifetimeNet, effect);
      final explicitlyAssigned = transaction.goalOccurrenceKey ==
              window.occurrenceUuid ||
          supersededOpenOccurrenceUuids.contains(transaction.goalOccurrenceKey);
      final dateAssigned = transaction.goalOccurrenceKey == null &&
          !_dateOnly(transaction.date).isBefore(window.start) &&
          !_dateOnly(transaction.date).isAfter(window.dueDate);
      if (explicitlyAssigned || dateAssigned) {
        cycleNet = LedgerMath.addAmounts(cycleNet, effect);
      }
    }

    GoalOccurrence? occurrence;
    var consumed = 0.0;
    var plannedContributionBefore = 0.0;
    final storedPriorCycles = <String>{};
    for (final item in occurrenceItems) {
      if (item.uuid == window.occurrenceUuid) occurrence = item;
      if (item.resolvedStatus == GoalOccurrenceStatus.fulfilled) {
        consumed = LedgerMath.addAmounts(consumed, item.fulfilledAmount);
      }
      final belongsToCurrentPlan = item.scheduleVersion == goal.scheduleVersion;
      if ((belongsToCurrentPlan || item.isClosed) &&
          _dateOnly(item.dueDate).isBefore(_dateOnly(window.dueDate))) {
        if (belongsToCurrentPlan) storedPriorCycles.add(item.uuid);
        if (item.resolvedStatus != GoalOccurrenceStatus.skipped) {
          plannedContributionBefore = LedgerMath.addAmounts(
              plannedContributionBefore, item.targetAmount);
        }
      }
    }

    for (var index = 0; index < window.index; index++) {
      final prior = windowForIndex(goal, index);
      if (prior != null && !storedPriorCycles.contains(prior.occurrenceUuid)) {
        plannedContributionBefore = LedgerMath.addAmounts(
            plannedContributionBefore,
            contributionTargetOn(goal, prior.dueDate));
      }
    }
    final target =
        occurrence?.targetAmount ?? contributionTargetOn(goal, window.dueDate);
    final availableReserve =
        math.max(0.0, LedgerMath.subtractAmounts(lifetimeNet, consumed));
    final carriedContribution = math.max(
      0.0,
      LedgerMath.subtractAmounts(lifetimeNet, plannedContributionBefore),
    );
    final recorded =
        occurrence?.resolvedStatus == GoalOccurrenceStatus.fulfilled
            ? occurrence!.fulfilledAmount
            : goal.isRecurringObligation
                ? availableReserve
                : goal.carryForward
                    ? carriedContribution
                    : math.max(0.0, cycleNet);
    final gap = math.max(0.0, target - recorded);
    final isPastDue = _dateOnly(now).isAfter(window.dueDate);
    final status = occurrence?.resolvedStatus == GoalOccurrenceStatus.fulfilled
        ? GoalOccurrenceStatus.fulfilled
        : occurrence?.resolvedStatus == GoalOccurrenceStatus.skipped
            ? GoalOccurrenceStatus.skipped
            : goal.isRecurringObligation && isPastDue
                ? GoalOccurrenceStatus.overdue
                : recorded >= target
                    ? GoalOccurrenceStatus.funded
                    : isPastDue
                        ? GoalOccurrenceStatus.overdue
                        : recorded > 0
                            ? GoalOccurrenceStatus.partial
                            : GoalOccurrenceStatus.open;

    return RecurringGoalSnapshot(
      window: window,
      targetAmount: target,
      recordedAmount: recorded,
      gap: gap,
      lifetimeNetContributions: lifetimeNet,
      availableReserve: availableReserve,
      status: status,
      occurrence: occurrence,
    );
  }

  static RecurringGoalCompletionState completionState({
    required SavingsGoal goal,
    required RecurringGoalSnapshot snapshot,
    required DateTime now,
  }) {
    final scheduledCurrent = currentWindow(goal, now);
    final scheduledNext = nextWindow(goal, now);
    final isFinalCycle =
        scheduledCurrent?.occurrenceUuid == snapshot.window.occurrenceUuid &&
            scheduledNext == null;
    final currentCycleClosed = snapshot.occurrence?.isClosed ??
        (snapshot.status == GoalOccurrenceStatus.fulfilled ||
            snapshot.status == GoalOccurrenceStatus.skipped);
    final corpusTarget =
        goal.isRecurringContribution ? goal.overallTargetAmount : null;
    final hasCorpusTarget = corpusTarget != null && corpusTarget > 0;
    final corpusGap = hasCorpusTarget
        ? math.max(0.0, corpusTarget - snapshot.lifetimeNetContributions)
        : 0.0;
    final corpusReached = hasCorpusTarget && corpusGap <= 0.000001;
    // Reaching a corpus is not enough on its own. The active cycle must be
    // explicitly closed so finishing the plan cannot strand an open cycle or
    // make its funding immutable without the user's acknowledgement.
    final canFinish = hasCorpusTarget
        ? corpusReached && currentCycleClosed
        : isFinalCycle && currentCycleClosed;
    return RecurringGoalCompletionState(
      isFinalCycle: isFinalCycle,
      currentCycleClosed: currentCycleClosed,
      hasCorpusTarget: hasCorpusTarget,
      corpusReached: corpusReached,
      corpusGap: corpusGap,
      canFinish: canFinish,
    );
  }

  static GoalOccurrence occurrenceForWindow(
    SavingsGoal goal,
    GoalCycleWindow window,
  ) =>
      GoalOccurrence(
        uuid: window.occurrenceUuid,
        goalUuid: goal.uuid,
        cycleKey: window.cycleKey,
        windowStart: window.start,
        dueDate: window.dueDate,
        targetAmount: contributionTargetOn(goal, window.dueDate),
        scheduleVersion: goal.scheduleVersion,
      );

  /// Checks the part of an occurrence identity that is owned by its parent
  /// schedule. Older versions remain valid history because the prior schedule
  /// is no longer present on the goal; a future version is never valid.
  static bool isOccurrenceCompatibleWithGoal(
    SavingsGoal goal,
    GoalOccurrence occurrence,
  ) {
    if (!goal.isRecurring ||
        occurrence.goalUuid != goal.uuid ||
        occurrence.scheduleVersion > goal.scheduleVersion) {
      return false;
    }
    if (occurrence.scheduleVersion < goal.scheduleVersion) return true;
    if (validate(goal) != null) return false;

    final maxWindows =
        goal.resolvedRecurrenceEndType == RecurrenceEndType.occurrenceCount
            ? goal.recurrenceCount!
            : 10000;
    for (var index = 0; index < maxWindows; index++) {
      final window = windowForIndex(goal, index);
      if (window == null) return false;
      if (window.dueDate.isAfter(occurrence.dueDate)) return false;
      if (!window.dueDate.isAtSameMomentAs(occurrence.dueDate)) continue;
      return occurrence.uuid == window.occurrenceUuid &&
          occurrence.cycleKey == window.cycleKey &&
          occurrence.windowStart.isAtSameMomentAs(window.start) &&
          occurrence.targetAmount == contributionTargetOn(goal, window.dueDate);
    }
    return false;
  }

  static String describe(SavingsGoal goal) {
    if (!goal.isRecurring) {
      final date = goal.targetDate;
      return date == null
          ? 'One-time target'
          : 'One-time target by ${_shortDate(date)}';
    }
    final frequency = frequencyLabel(goal.resolvedRecurrenceFrequency,
        interval: goal.recurrenceInterval);
    final anchor = goal.recurrenceAnchorDate;
    final due = anchor == null ? '' : ' • first ${_shortDate(anchor)}';
    final ending = switch (goal.resolvedRecurrenceEndType) {
      RecurrenceEndType.ongoing => ' • ongoing',
      RecurrenceEndType.occurrenceCount =>
        ' • ${goal.recurrenceCount ?? 0} times',
      RecurrenceEndType.endDate => goal.recurrenceEndDate == null
          ? ''
          : ' • until ${_shortDate(goal.recurrenceEndDate!)}',
    };
    final step = goal.stepUpPercent == null
        ? ''
        : ' • +${goal.stepUpPercent}% ${goal.stepUpIntervalMonths == 1 ? 'monthly' : 'yearly'}';
    return '$frequency$due$ending$step';
  }

  /// Applies increases on civil-calendar anniversaries, never by mutating the
  /// base amount or creating a transaction. Monetary targets round to cents at
  /// each increase and stop at the application's supported amount ceiling.
  static double contributionTargetOn(SavingsGoal goal, DateTime dueDate) {
    return _compoundTarget(goal.effectiveCycleTarget, goal.stepUpPercent ?? 0,
        _stepUpCountOn(goal, dueDate));
  }

  static int _stepUpCountOn(SavingsGoal goal, DateTime dueDate) {
    final percent = goal.stepUpPercent;
    final anchor = goal.stepUpAnchorDate ?? goal.recurrenceAnchorDate;
    if (!goal.isRecurringContribution ||
        percent == null ||
        anchor == null ||
        !percent.isFinite ||
        percent < 0.01 ||
        percent > 100 ||
        (goal.stepUpIntervalMonths != 1 && goal.stepUpIntervalMonths != 12)) {
      return 0;
    }
    final date = _dateOnly(dueDate);
    var months = (date.year - anchor.year) * 12 + date.month - anchor.month;
    if (months < 0) return 0;
    if (_addMonths(anchor, months).isAfter(date)) months--;
    return math.max(0, months ~/ goal.stepUpIntervalMonths);
  }

  static double _compoundTarget(double amount, double percent, int steps) {
    for (var i = 0; i < steps; i++) {
      final increased = LedgerMath.increasePercentRounded(amount, percent);
      if (increased == amount) return amount;
      amount = increased;
      if (amount >= 999999999999) return 999999999999;
    }
    return amount;
  }

  static double plannedContributionsBefore(SavingsGoal goal, int index) {
    if (goal.stepUpPercent == null) {
      return LedgerMath.multiplyByCount(goal.effectiveCycleTarget, index);
    }
    var total = 0.0;
    var amount = goal.effectiveCycleTarget;
    var completedSteps = 0;
    for (var i = 0; i < index; i++) {
      final steps = _stepUpCountOn(goal, dueDateForIndex(goal, i));
      amount =
          _compoundTarget(amount, goal.stepUpPercent!, steps - completedSteps);
      completedSteps = steps;
      total = LedgerMath.addAmounts(total, amount);
    }
    return total;
  }

  /// First scheduled cycle with an increase after the supplied date. A finite
  /// plan may end before another increase; callers must not promise one then.
  static GoalCycleWindow? nextStepUpWindow(SavingsGoal goal, DateTime after) {
    if (goal.stepUpPercent == null || validate(goal) != null) return null;
    final current = contributionTargetOn(goal, after);
    if (current >= 999999999999 ||
        LedgerMath.increasePercentRounded(current, goal.stepUpPercent!) ==
            current) {
      return null;
    }
    for (var i = 0; i < 10000; i++) {
      final window = windowForIndex(goal, i);
      if (window == null) return null;
      if (window.dueDate.isAfter(_dateOnly(after)) &&
          contributionTargetOn(goal, window.dueDate) > current) {
        return window;
      }
    }
    return null;
  }

  static String frequencyLabel(RecurrenceFrequency frequency,
      {int interval = 1}) {
    final base = switch (frequency) {
      RecurrenceFrequency.daily => interval == 1 ? 'Daily' : 'days',
      RecurrenceFrequency.weekly => interval == 1 ? 'Weekly' : 'weeks',
      RecurrenceFrequency.monthly => interval == 1 ? 'Monthly' : 'months',
      RecurrenceFrequency.quarterly => interval == 1 ? 'Quarterly' : 'quarters',
      RecurrenceFrequency.halfYearly =>
        interval == 1 ? 'Half-yearly' : 'half-years',
      RecurrenceFrequency.yearly => interval == 1 ? 'Yearly' : 'years',
    };
    return interval == 1 ? base : 'Every $interval $base';
  }

  static int? plannedOccurrenceCount(SavingsGoal goal) {
    if (!goal.isRecurring || validate(goal) != null) return null;
    switch (goal.resolvedRecurrenceEndType) {
      case RecurrenceEndType.ongoing:
        return null;
      case RecurrenceEndType.occurrenceCount:
        return goal.recurrenceCount;
      case RecurrenceEndType.endDate:
        final end = _dateOnly(goal.recurrenceEndDate!);
        for (var index = 0; index < 10000; index++) {
          if (dueDateForIndex(goal, index).isAfter(end)) return index;
        }
        return 10000;
    }
  }

  static int _fundingEventsThrough(
    FundingFrequency funding, {
    required DateTime start,
    required DateTime dueDate,
  }) {
    if (dueDate.isBefore(start)) return 1;
    switch (funding) {
      case FundingFrequency.manual:
        return 1;
      case FundingFrequency.daily:
        return math.max(1, dueDate.difference(start).inDays);
      case FundingFrequency.weekly:
        final days = dueDate.difference(start).inDays;
        return days <= 0 ? 1 : (days / 7).ceil();
      case FundingFrequency.monthly:
        final monthDistance =
            (dueDate.year - start.year) * 12 + dueDate.month - start.month;
        if (monthDistance <= 0) return 1;
        final lastCandidate = _addMonths(start, monthDistance);
        return monthDistance + (lastCandidate.isBefore(dueDate) ? 1 : 0);
    }
  }

  static int _minimumFundingEventsPerCycle(SavingsGoal goal) {
    final funding = goal.resolvedFundingFrequency;
    final recurrence = goal.resolvedRecurrenceFrequency;
    final interval = goal.recurrenceInterval;

    if (funding == FundingFrequency.manual) return 0;

    final calendarMonths = switch (recurrence) {
      RecurrenceFrequency.monthly => interval,
      RecurrenceFrequency.quarterly => interval * 3,
      RecurrenceFrequency.halfYearly => interval * 6,
      RecurrenceFrequency.yearly => interval * 12,
      RecurrenceFrequency.daily || RecurrenceFrequency.weekly => null,
    };

    if (funding == FundingFrequency.monthly) {
      // Daily and weekly schedules do not have a stable whole-month divisor.
      return calendarMonths ?? 0;
    }

    final minimumCycleDays = switch (recurrence) {
      RecurrenceFrequency.daily => interval,
      RecurrenceFrequency.weekly => interval * 7,
      // Twenty-eight days per calendar month is intentionally conservative.
      // Fewer assumed funding events produce a higher, never-lower pace.
      RecurrenceFrequency.monthly ||
      RecurrenceFrequency.quarterly ||
      RecurrenceFrequency.halfYearly ||
      RecurrenceFrequency.yearly =>
        calendarMonths! * 28,
    };

    return switch (funding) {
      FundingFrequency.daily => minimumCycleDays,
      FundingFrequency.weekly => minimumCycleDays ~/ 7,
      FundingFrequency.manual || FundingFrequency.monthly => 0,
    };
  }

  static int _maximumTargetsBeforeNextFundingEvent(SavingsGoal goal) {
    final maximumFundingWindowDays = switch (goal.resolvedFundingFrequency) {
      FundingFrequency.daily => 1,
      FundingFrequency.weekly => 7,
      FundingFrequency.monthly => 31,
      FundingFrequency.manual => 1,
    };
    final minimumCycleDays = switch (goal.resolvedRecurrenceFrequency) {
      RecurrenceFrequency.daily => goal.recurrenceInterval,
      RecurrenceFrequency.weekly => goal.recurrenceInterval * 7,
      RecurrenceFrequency.monthly => goal.recurrenceInterval * 28,
      RecurrenceFrequency.quarterly => goal.recurrenceInterval * 84,
      RecurrenceFrequency.halfYearly => goal.recurrenceInterval * 168,
      RecurrenceFrequency.yearly => goal.recurrenceInterval * 336,
    };
    return math.max(1, (maximumFundingWindowDays / minimumCycleDays).ceil());
  }

  static double _roundUpCurrency(double value) =>
      (value * 100).ceilToDouble() / 100;

  static DateTime _addMonths(DateTime anchor, int months) {
    final zeroBased = anchor.month - 1 + months;
    final year = anchor.year + zeroBased ~/ 12;
    final month = zeroBased % 12 + 1;
    final lastDay = DateTime(year, month + 1, 0).day;
    return DateTime(year, month, math.min(anchor.day, lastDay));
  }

  static DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  static String _cycleKey(int version, DateTime dueDate) =>
      'v$version:${dueDate.year.toString().padLeft(4, '0')}-'
      '${dueDate.month.toString().padLeft(2, '0')}-'
      '${dueDate.day.toString().padLeft(2, '0')}';

  static String _shortDate(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}/'
      '${date.month.toString().padLeft(2, '0')}/${date.year}';
}
