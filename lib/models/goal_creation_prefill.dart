import 'package:goal_x/models/savings_goal.dart';

/// Structured initial values for launching [GoalCreationScreen] from a
/// Simulate Lab calculation or Bills Radar quick-add action.
class GoalCreationPrefill {
  const GoalCreationPrefill({
    this.title,
    this.targetAmount,
    this.targetDate,
    this.goalType,
    this.priority,
    this.goalMode,
    this.recurrenceFrequency,
    this.cycleTargetAmount,
    this.monthlyCommitment,
    this.stepUpPercent,
  });

  final String? title;
  final double? targetAmount;
  final DateTime? targetDate;
  final GoalType? goalType;
  final Priority? priority;
  final GoalMode? goalMode;
  final RecurrenceFrequency? recurrenceFrequency;
  final double? cycleTargetAmount;
  final double? monthlyCommitment;
  final double? stepUpPercent;
}
