import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';

enum RecurringRevisionReadiness { pending, ready, unavailable }

/// Detached editing baseline. Reading it never materializes a cycle.
class RecurringGoalRevisionBaseline {
  const RecurringGoalRevisionBaseline({
    required this.asOf,
    required this.anchor,
    this.endDate,
    this.count,
    this.minimumAnchor,
    this.readiness = RecurringRevisionReadiness.pending,
    this.blockMessage,
  });

  factory RecurringGoalRevisionBaseline.initial(
    SavingsGoal source, {
    required DateTime asOf,
  }) {
    final today = RecurringGoalRevisionPlanner.dateOnly(asOf);
    final window = GoalScheduleService.currentWindow(source, today);
    final due = window?.dueDate ?? source.recurrenceAnchorDate;
    final anchor = due == null || due.isBefore(today)
        ? today
        : RecurringGoalRevisionPlanner.dateOnly(due);
    final storedEnd = source.recurrenceEndDate;
    final end = source.resolvedRecurrenceEndType == RecurrenceEndType.endDate
        ? storedEnd == null ||
                RecurringGoalRevisionPlanner.dateOnly(storedEnd)
                    .isBefore(anchor)
            ? RecurringGoalRevisionPlanner.addOneYear(anchor)
            : RecurringGoalRevisionPlanner.dateOnly(storedEnd)
        : null;
    return RecurringGoalRevisionBaseline(
      asOf: today,
      anchor: anchor,
      endDate: end,
      count:
          source.resolvedRecurrenceEndType == RecurrenceEndType.occurrenceCount
              ? ((source.recurrenceCount ?? 1) - (window?.index ?? 0))
                  .clamp(1, 10000)
                  .toInt()
              : null,
    );
  }

  final DateTime asOf;
  final DateTime anchor;
  final DateTime? endDate;
  final int? count;
  final DateTime? minimumAnchor;
  final RecurringRevisionReadiness readiness;
  final String? blockMessage;

  static int remainingAfterCurrent(SavingsGoal source, int currentIndex) =>
      ((source.recurrenceCount ?? 1) - (currentIndex + 1))
          .clamp(1, 10000)
          .toInt();
}

/// Nullable parsed values retain incomplete form states for change detection.
class RecurringGoalRevisionDraft {
  const RecurringGoalRevisionDraft({
    required this.title,
    required this.type,
    required this.priority,
    required this.cycleAmount,
    required this.overallTarget,
    required this.trackOverallTarget,
    required this.frequency,
    required this.interval,
    required this.anchor,
    required this.endType,
    required this.endDate,
    required this.count,
    required this.fundingFrequency,
    required this.carryForward,
    required this.remindersEnabled,
    required this.stepUpPercent,
    required this.stepUpIntervalMonths,
  });

  final String title;
  final String type;
  final String priority;
  final double? cycleAmount;
  final double? overallTarget;
  final bool trackOverallTarget;
  final RecurrenceFrequency frequency;
  final int? interval;
  final DateTime anchor;
  final RecurrenceEndType endType;
  final DateTime? endDate;
  final int? count;
  final FundingFrequency fundingFrequency;
  final bool carryForward;
  final bool remindersEnabled;
  final double? stepUpPercent;
  final int stepUpIntervalMonths;
}

/// Pure future-plan decisions shared by the editor and reviewed callers.
class RecurringGoalRevisionPlanner {
  static DateTime dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  static DateTime addOneYear(DateTime value) => DateTime(
        value.year + 1,
        value.month,
        value.day.clamp(1, DateTime(value.year + 1, value.month + 1, 0).day),
      );

  static bool sameDate(DateTime? left, DateTime? right) =>
      left == null || right == null
          ? left == right
          : dateOnly(left) == dateOnly(right);

  static bool sameAmount(double? left, double? right) =>
      left == null || right == null
          ? left == right
          : (left - right).abs() < 0.005;

  static bool scheduleChanged(
          SavingsGoal source,
          RecurringGoalRevisionBaseline baseline,
          RecurringGoalRevisionDraft draft) =>
      draft.stepUpPercent != source.stepUpPercent ||
      draft.stepUpIntervalMonths != source.stepUpIntervalMonths ||
      !sameAmount(draft.cycleAmount, source.effectiveCycleTarget) ||
      draft.frequency != source.resolvedRecurrenceFrequency ||
      draft.interval != source.recurrenceInterval ||
      !sameDate(draft.anchor, baseline.anchor) ||
      draft.endType != source.resolvedRecurrenceEndType ||
      (draft.endType == RecurrenceEndType.occurrenceCount &&
          draft.count != baseline.count) ||
      (draft.endType == RecurrenceEndType.endDate &&
          !sameDate(draft.endDate, baseline.endDate));

  static bool _overallChanged(
          SavingsGoal source, RecurringGoalRevisionDraft draft) =>
      source.isRecurringContribution &&
      (!sameAmount(draft.overallTarget, source.overallTargetAmount) ||
          draft.trackOverallTarget != (source.overallTargetAmount != null));

  static bool completedPlanChanged(
          SavingsGoal source,
          RecurringGoalRevisionBaseline baseline,
          RecurringGoalRevisionDraft draft) =>
      source.completed &&
      (scheduleChanged(source, baseline, draft) ||
          _overallChanged(source, draft) ||
          draft.fundingFrequency != source.resolvedFundingFrequency ||
          draft.carryForward != source.carryForward);

  static bool hasChanges(
          SavingsGoal source,
          RecurringGoalRevisionBaseline baseline,
          RecurringGoalRevisionDraft draft) =>
      draft.title.trim() != (source.title ?? '').trim() ||
      draft.type != source.type ||
      draft.priority != source.priority ||
      scheduleChanged(source, baseline, draft) ||
      _overallChanged(source, draft) ||
      draft.fundingFrequency != source.resolvedFundingFrequency ||
      draft.carryForward != source.carryForward ||
      draft.remindersEnabled == source.remindersMuted;

  /// Explicit overrides win even when the requested amount equals the old base.
  /// The editor retains its existing equality-based override decision.
  static double? amountAfterStepUpChange({
    required SavingsGoal source,
    required double? currentAmount,
    required bool amountExplicitlyOverridden,
    required double? currentPercent,
    required int currentIntervalMonths,
    required double? nextPercent,
    required int nextIntervalMonths,
    required DateTime anchor,
  }) {
    if (!amountExplicitlyOverridden &&
        sameAmount(currentAmount, source.effectiveCycleTarget) &&
        source.stepUpPercent != null &&
        (nextPercent != currentPercent ||
            nextIntervalMonths != currentIntervalMonths)) {
      return GoalScheduleService.contributionTargetOn(source, anchor);
    }
    return currentAmount;
  }

  static DateTime? stepUpAnchor(
      SavingsGoal source, RecurringGoalRevisionDraft draft,
      {required bool changed}) {
    if (!changed) return source.stepUpAnchorDate;
    if (draft.stepUpPercent == null) return null;
    if (draft.stepUpPercent != source.stepUpPercent ||
        draft.stepUpIntervalMonths != source.stepUpIntervalMonths ||
        !sameAmount(draft.cycleAmount, source.effectiveCycleTarget)) {
      return draft.anchor;
    }
    return source.stepUpAnchorDate ?? source.recurrenceAnchorDate;
  }

  /// Builds a detached candidate after readiness checks. Form callers must run
  /// [GoalScheduleService.validate] before persistence, preserving their error
  /// presentation. Non-form callers should use [validatedCandidate].
  static SavingsGoal candidate(
      SavingsGoal source,
      RecurringGoalRevisionBaseline baseline,
      RecurringGoalRevisionDraft draft) {
    if (!source.isRecurring) {
      throw ArgumentError('A recurring goal is required.');
    }
    final changed = scheduleChanged(source, baseline, draft);
    if (completedPlanChanged(source, baseline, draft)) {
      throw StateError(
          'Reopen this finished plan before changing its schedule.');
    }
    if (changed) {
      if (baseline.readiness != RecurringRevisionReadiness.ready) {
        throw StateError(baseline.blockMessage ??
            'Current cycle status could not be verified. Retry before changing the schedule.');
      }
      if (baseline.minimumAnchor != null &&
          dateOnly(draft.anchor).isBefore(dateOnly(baseline.minimumAnchor!))) {
        throw StateError(
            'The revised schedule starts before the preserved cycle.');
      }
      if (source.scheduleVersion >= 9999) {
        throw StateError('This plan has reached its schedule revision limit.');
      }
    }
    final amount = draft.cycleAmount;
    if (amount == null || !amount.isFinite || amount <= 0) {
      throw ArgumentError('A positive finite cycle amount is required.');
    }
    if (changed && draft.interval == null) {
      throw ArgumentError('A recurrence interval is required.');
    }
    final overall = source.isRecurringContribution ? draft.overallTarget : null;
    return SavingsGoal(
      title: draft.title.trim(),
      type: draft.type,
      targetAmount: overall ?? amount,
      targetDate: source.targetDate,
      priority: draft.priority,
      uuid: source.uuid,
      archived: source.archived,
      completed: source.completed,
      deletedAt: source.deletedAt,
      schemaVersion: source.schemaVersion < 4 ? 4 : source.schemaVersion,
      monthlyCommitment: source.monthlyCommitment,
      checkInDay: source.checkInDay,
      pulseStartedAt: source.pulseStartedAt,
      pulsePaused: source.pulsePaused,
      goalMode: source.goalMode,
      cycleTargetAmount: amount,
      stepUpPercent: draft.stepUpPercent,
      stepUpIntervalMonths: draft.stepUpIntervalMonths,
      stepUpAnchorDate: stepUpAnchor(source, draft, changed: changed),
      overallTargetAmount: overall,
      recurrenceFrequency:
          changed ? draft.frequency.name : source.recurrenceFrequency,
      recurrenceInterval: changed ? draft.interval! : source.recurrenceInterval,
      recurrenceAnchorDate:
          changed ? draft.anchor : source.recurrenceAnchorDate,
      recurrenceEndType:
          changed ? draft.endType.name : source.recurrenceEndType,
      recurrenceEndDate: changed
          ? draft.endType == RecurrenceEndType.endDate
              ? draft.endDate
              : null
          : source.recurrenceEndDate,
      recurrenceCount: changed
          ? draft.endType == RecurrenceEndType.occurrenceCount
              ? draft.count
              : null
          : source.recurrenceCount,
      fundingFrequency: draft.fundingFrequency.name,
      carryForward: draft.carryForward,
      remindersMuted: !draft.remindersEnabled,
      scheduleVersion:
          changed ? source.scheduleVersion + 1 : source.scheduleVersion,
      created_at: source.created_at,
      updated_at: source.updated_at,
    )
      ..id = source.id
      ..currentAmount = source.currentAmount;
  }

  static SavingsGoal validatedCandidate(
      SavingsGoal source,
      RecurringGoalRevisionBaseline baseline,
      RecurringGoalRevisionDraft draft) {
    final result = candidate(source, baseline, draft);
    final error = GoalScheduleService.validate(result);
    if (error != null) throw StateError(error);
    return result;
  }
}
