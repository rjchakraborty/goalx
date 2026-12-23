import 'package:uuid/uuid.dart';

enum GoalType {
  emergency,
  purchase,
  loanPrepayment,
  investment,
  housing,
  education,
  insurance,
  healthcare,
  custom,
}

enum Priority { low, medium, high }

/// Defines what progress means for a goal.
///
/// [oneTime] keeps the original GoalX target-by-date behaviour.
/// [recurringContribution] tracks a repeated saving habit and can optionally
/// build towards an overall corpus.
/// [recurringObligation] tracks an amount that must be ready for every due
/// cycle, such as rent, school fees, insurance, or an EMI.
enum GoalMode { oneTime, recurringContribution, recurringObligation }

enum RecurrenceFrequency {
  daily,
  weekly,
  monthly,
  quarterly,
  halfYearly,
  yearly,
}

enum RecurrenceEndType { ongoing, occurrenceCount, endDate }

enum FundingFrequency { manual, daily, weekly, monthly }

class SavingsGoal {
  int id = 0;

  // Stable UUID for relationship mapping
  String uuid;

  String? title;
  double targetAmount = 0;
  DateTime? targetDate;
  String? priority;
  String? type;

  // New archived flag
  bool archived;

  // New completed flag
  bool completed;

  DateTime? deletedAt;
  int schemaVersion;

  // Optional saving rhythm. It never moves money automatically.
  double? monthlyCommitment;
  int? checkInDay;
  DateTime? pulseStartedAt;
  bool pulsePaused;

  // Recurring-goal schema. Existing records default to GoalMode.oneTime.
  String goalMode;
  double? cycleTargetAmount;
  double? overallTargetAmount;
  String? recurrenceFrequency;
  int recurrenceInterval;
  DateTime? recurrenceAnchorDate;
  String? recurrenceEndType;
  DateTime? recurrenceEndDate;
  int? recurrenceCount;
  String fundingFrequency;
  bool carryForward;
  bool remindersMuted;
  int scheduleVersion;

  // Null percentage disables step-up. The anchor preserves anniversaries when
  // an unrelated schedule revision changes the first due date.
  double? stepUpPercent;
  int stepUpIntervalMonths;
  DateTime? stepUpAnchorDate;

  // New timestamp fields
  final DateTime created_at;

  DateTime updated_at;

  // Transient property - not stored in database
  double _currentAmount = 0.0;

  // Getter for currentAmount
  double get currentAmount => _currentAmount;

  // Setter for currentAmount (used internally)
  set currentAmount(double value) {
    _currentAmount = value;
  }

  SavingsGoal({
    required this.title,
    required this.type,
    required this.targetAmount,
    required this.targetDate,
    required this.priority,
    String? uuid,
    this.archived = false,
    this.completed = false,
    this.deletedAt,
    this.schemaVersion = 4,
    this.monthlyCommitment,
    this.checkInDay,
    this.pulseStartedAt,
    this.pulsePaused = false,
    this.goalMode = 'oneTime',
    this.cycleTargetAmount,
    this.overallTargetAmount,
    this.recurrenceFrequency,
    this.recurrenceInterval = 1,
    this.recurrenceAnchorDate,
    this.recurrenceEndType,
    this.recurrenceEndDate,
    this.recurrenceCount,
    this.fundingFrequency = 'manual',
    this.carryForward = true,
    this.remindersMuted = false,
    this.scheduleVersion = 1,
    this.stepUpPercent,
    this.stepUpIntervalMonths = 12,
    this.stepUpAnchorDate,
    DateTime? created_at,
    DateTime? updated_at,
  })  : uuid = uuid ?? const Uuid().v4(),
        created_at = created_at ?? DateTime.now(),
        updated_at = updated_at ?? DateTime.now() {
    if (goalMode == GoalMode.recurringObligation.name) {
      carryForward = true;
    }
  }

  // Update the updated_at timestamp
  void touch() {
    updated_at = DateTime.now();
  }

  bool get isRecurring => goalMode != GoalMode.oneTime.name;

  bool get isRecurringContribution =>
      goalMode == GoalMode.recurringContribution.name;

  bool get isRecurringObligation =>
      goalMode == GoalMode.recurringObligation.name;

  GoalMode get resolvedGoalMode => GoalMode.values.firstWhere(
        (mode) => mode.name == goalMode,
        orElse: () => GoalMode.oneTime,
      );

  RecurrenceFrequency get resolvedRecurrenceFrequency =>
      RecurrenceFrequency.values.firstWhere(
        (frequency) => frequency.name == recurrenceFrequency,
        orElse: () => RecurrenceFrequency.monthly,
      );

  RecurrenceEndType get resolvedRecurrenceEndType =>
      RecurrenceEndType.values.firstWhere(
        (type) => type.name == recurrenceEndType,
        orElse: () => RecurrenceEndType.ongoing,
      );

  FundingFrequency get resolvedFundingFrequency =>
      FundingFrequency.values.firstWhere(
        (frequency) => frequency.name == fundingFrequency,
        orElse: () => FundingFrequency.manual,
      );

  double get effectiveCycleTarget =>
      isRecurring ? (cycleTargetAmount ?? targetAmount) : targetAmount;

  // JSON serialization support
  factory SavingsGoal.fromJson(Map<String, dynamic> json) => SavingsGoal(
        title: json['title'],
        type: json['type'],
        targetAmount: (json['targetAmount'] as num?)?.toDouble() ?? 0,
        targetDate: _tryParseDate(json['targetDate']),
        priority: json['priority'],
        uuid: json['uuid'],
        archived: json['archived'] ?? false,
        completed: json['completed'] ?? false,
        deletedAt: json['deletedAt'] != null
            ? DateTime.parse(json['deletedAt'])
            : null,
        schemaVersion: json['schemaVersion'] ?? 1,
        monthlyCommitment: (json['monthlyCommitment'] as num?)?.toDouble(),
        checkInDay: (json['checkInDay'] as num?)?.toInt(),
        pulseStartedAt: json['pulseStartedAt'] != null
            ? DateTime.parse(json['pulseStartedAt'])
            : null,
        pulsePaused: json['pulsePaused'] ?? false,
        goalMode: _validEnumName(
          json['goalMode'],
          GoalMode.values.map((value) => value.name),
          GoalMode.oneTime.name,
        ),
        cycleTargetAmount: (json['cycleTargetAmount'] as num?)?.toDouble(),
        overallTargetAmount: (json['overallTargetAmount'] as num?)?.toDouble(),
        recurrenceFrequency: json['recurrenceFrequency']?.toString(),
        recurrenceInterval:
            ((json['recurrenceInterval'] as num?)?.toInt() ?? 1).clamp(1, 365),
        recurrenceAnchorDate: _tryParseDate(json['recurrenceAnchorDate']),
        recurrenceEndType: json['recurrenceEndType']?.toString(),
        recurrenceEndDate: _tryParseDate(json['recurrenceEndDate']),
        recurrenceCount: (json['recurrenceCount'] as num?)?.toInt(),
        fundingFrequency: _validEnumName(
          json['fundingFrequency'],
          FundingFrequency.values.map((value) => value.name),
          FundingFrequency.manual.name,
        ),
        carryForward: json['carryForward'] ?? true,
        remindersMuted: json['remindersMuted'] ?? false,
        scheduleVersion:
            ((json['scheduleVersion'] as num?)?.toInt() ?? 1).clamp(1, 9999),
        stepUpPercent: (json['stepUpPercent'] as num?)?.toDouble(),
        stepUpIntervalMonths:
            (json['stepUpIntervalMonths'] as num?)?.toInt() ?? 12,
        stepUpAnchorDate: _tryParseDate(json['stepUpAnchorDate']),
        created_at: json['created_at'] != null
            ? DateTime.parse(json['created_at'])
            : null,
        updated_at: json['updated_at'] != null
            ? DateTime.parse(json['updated_at'])
            : null,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'uuid': uuid,
        'title': title,
        'type': type,
        'targetAmount': targetAmount,
        'targetDate': targetDate?.toIso8601String(),
        'priority': priority,
        'archived': archived,
        'completed': completed,
        'deletedAt': deletedAt?.toIso8601String(),
        'schemaVersion': schemaVersion,
        'monthlyCommitment': monthlyCommitment,
        'checkInDay': checkInDay,
        'pulseStartedAt': pulseStartedAt?.toIso8601String(),
        'pulsePaused': pulsePaused,
        'goalMode': goalMode,
        'cycleTargetAmount': cycleTargetAmount,
        'overallTargetAmount': overallTargetAmount,
        'recurrenceFrequency': recurrenceFrequency,
        'recurrenceInterval': recurrenceInterval,
        'recurrenceAnchorDate': recurrenceAnchorDate?.toIso8601String(),
        'recurrenceEndType': recurrenceEndType,
        'recurrenceEndDate': recurrenceEndDate?.toIso8601String(),
        'recurrenceCount': recurrenceCount,
        'fundingFrequency': fundingFrequency,
        'carryForward': carryForward,
        'remindersMuted': remindersMuted,
        'scheduleVersion': scheduleVersion,
        'stepUpPercent': stepUpPercent,
        'stepUpIntervalMonths': stepUpIntervalMonths,
        'stepUpAnchorDate': stepUpAnchorDate?.toIso8601String(),
        'created_at': created_at.toIso8601String(),
        'updated_at': updated_at.toIso8601String(),
      };
}

DateTime? _tryParseDate(Object? value) {
  if (value == null) return null;
  return DateTime.tryParse(value.toString());
}

String _validEnumName(
  Object? value,
  Iterable<String> allowed,
  String fallback,
) {
  final candidate = value?.toString();
  return candidate != null && allowed.contains(candidate)
      ? candidate
      : fallback;
}
