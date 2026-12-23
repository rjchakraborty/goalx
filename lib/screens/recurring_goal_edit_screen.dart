import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/services/recurring_goal_revision_planner.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/widgets/recurrence_interval_field.dart';
import 'package:goal_x/widgets/compact_amount_feedback.dart';
import 'package:goal_x/widgets/goal_step_up_field.dart';

/// Edits the future plan for an existing recurring goal.
///
/// The supplied [SavingsGoal] is treated as an immutable snapshot. A new model
/// is persisted on save, so a failed write cannot leave the details screen with
/// values that were never stored.
class RecurringGoalEditScreen extends StatefulWidget {
  RecurringGoalEditScreen({super.key, required this.goal})
      : assert(goal.isRecurring);

  final SavingsGoal goal;

  @override
  State<RecurringGoalEditScreen> createState() =>
      _RecurringGoalEditScreenState();
}

class _RecurringGoalEditScreenState extends State<RecurringGoalEditScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _cycleAmountController = TextEditingController();
  final _overallTargetController = TextEditingController();
  final _intervalController = TextEditingController();
  final _occurrenceCountController = TextEditingController();
  final _cycleAmountFocusNode = FocusNode();
  final _overallTargetFocusNode = FocusNode();

  late RecurrenceFrequency _frequency;
  late RecurrenceEndType _endType;
  late FundingFrequency _fundingFrequency;
  late GoalType _goalType;
  late Priority _priority;
  late DateTime _anchorDate;
  late DateTime _initialEditableAnchor;
  late DateTime _revisionAsOf;
  DateTime? _endDate;
  DateTime? _initialEditableEndDate;
  int? _initialEditableCount;
  DateTime? _minimumRevisionAnchor;
  late bool _trackOverallTarget;
  late bool _carryForward;
  late bool _remindersEnabled;
  double? _stepUpPercent;
  late int _stepUpIntervalMonths;

  bool _saving = false;
  bool _discardApproved = false;
  bool _discardDialogOpen = false;
  bool _revisionBoundaryLoading = true;
  String? _scheduleRevisionBlock;

  @override
  void initState() {
    super.initState();
    final goal = widget.goal;
    _stepUpPercent = goal.stepUpPercent;
    _stepUpIntervalMonths = goal.stepUpIntervalMonths;
    _nameController.text = goal.title ?? '';
    _cycleAmountController.text =
        CompactAmountParser.format(goal.effectiveCycleTarget);
    _overallTargetController.text = goal.overallTargetAmount == null
        ? ''
        : CompactAmountParser.format(goal.overallTargetAmount!);
    _intervalController.text = goal.recurrenceInterval.toString();

    _frequency = goal.resolvedRecurrenceFrequency;
    _endType = goal.resolvedRecurrenceEndType;
    _fundingFrequency = goal.resolvedFundingFrequency;
    _goalType = GoalType.values.firstWhere(
      (value) => value.name == goal.type,
      orElse: () => GoalType.custom,
    );
    _priority = Priority.values.firstWhere(
      (value) => value.name == goal.priority,
      orElse: () => Priority.medium,
    );
    _trackOverallTarget =
        goal.isRecurringContribution && goal.overallTargetAmount != null;
    // Obligation reserves must retain unused money; otherwise marking one EMI
    // paid could make real recorded funds disappear from the next cycle.
    _carryForward = goal.isRecurringObligation ? true : goal.carryForward;
    _remindersEnabled = !goal.remindersMuted;

    final today = _dateOnly(DateTime.now());
    _revisionAsOf = today;
    final currentWindow = GoalScheduleService.currentWindow(goal, today);
    final baseline = RecurringGoalRevisionBaseline.initial(goal, asOf: today);
    _initialEditableAnchor = baseline.anchor;
    _anchorDate = _initialEditableAnchor;

    if (_endType == RecurrenceEndType.endDate) {
      _initialEditableEndDate = baseline.endDate;
      _endDate = _initialEditableEndDate;
    }

    if (_endType == RecurrenceEndType.occurrenceCount) {
      _initialEditableCount = baseline.count;
      _occurrenceCountController.text = _initialEditableCount.toString();
    }

    for (final controller in <TextEditingController>[
      _nameController,
      _cycleAmountController,
      _overallTargetController,
      _intervalController,
      _occurrenceCountController,
    ]) {
      controller.addListener(_onFormChanged);
    }
    _cycleAmountFocusNode.addListener(_normalizeCycleAmountOnBlur);
    _overallTargetFocusNode.addListener(_normalizeOverallTargetOnBlur);
    unawaited(_resolveRevisionBoundary(currentWindow, today));
  }

  @override
  void dispose() {
    for (final controller in <TextEditingController>[
      _nameController,
      _cycleAmountController,
      _overallTargetController,
      _intervalController,
      _occurrenceCountController,
    ]) {
      controller.removeListener(_onFormChanged);
      controller.dispose();
    }
    _cycleAmountFocusNode
      ..removeListener(_normalizeCycleAmountOnBlur)
      ..dispose();
    _overallTargetFocusNode
      ..removeListener(_normalizeOverallTargetOnBlur)
      ..dispose();
    super.dispose();
  }

  void _onFormChanged() {
    if (mounted) setState(() {});
  }

  void _normalizeCycleAmountOnBlur() {
    if (!_cycleAmountFocusNode.hasFocus) {
      _normalizeAmount(_cycleAmountController);
    }
  }

  void _normalizeOverallTargetOnBlur() {
    if (!_overallTargetFocusNode.hasFocus) {
      _normalizeAmount(_overallTargetController);
    }
  }

  void _normalizeAmount(TextEditingController controller) {
    final normalized = CompactAmountParser.normalize(controller.text);
    if (normalized == null || normalized == controller.text) return;
    controller.value = TextEditingValue(
      text: normalized,
      selection: TextSelection.collapsed(offset: normalized.length),
    );
  }

  DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  DateTime _addOneYear(DateTime value) {
    final lastDay = DateTime(value.year + 1, value.month + 1, 0).day;
    return DateTime(
      value.year + 1,
      value.month,
      value.day.clamp(1, lastDay),
    );
  }

  bool _sameDate(DateTime? left, DateTime? right) {
    if (left == null || right == null) return left == right;
    return _dateOnly(left) == _dateOnly(right);
  }

  Future<void> _resolveRevisionBoundary(
    GoalCycleWindow? currentWindow,
    DateTime today,
  ) async {
    if (currentWindow == null || !Get.isRegistered<RecurringGoalService>()) {
      if (!mounted) return;
      setState(() {
        _revisionBoundaryLoading = false;
        _scheduleRevisionBlock =
            'Current cycle status could not be verified. Retry before changing the schedule.';
      });
      return;
    }

    try {
      final revision = await RecurringGoalService.to.inspectScheduleRevision(
        widget.goal,
        now: today,
      );
      if (!mounted) return;
      if (!revision.canRevise || revision.nextAnchor == null) {
        setState(() {
          _revisionBoundaryLoading = false;
          _scheduleRevisionBlock = revision.message;
        });
        return;
      }

      final previousBaseline = _initialEditableAnchor;
      final nextAnchor = _dateOnly(revision.nextAnchor!);
      final anchorWasUnedited = _sameDate(_anchorDate, previousBaseline);
      final countWasUnedited = _endType == RecurrenceEndType.occurrenceCount &&
          _parsedOccurrenceCount == _initialEditableCount;
      final remainingCount = _endType == RecurrenceEndType.occurrenceCount
          ? revision.preservesFirstCycle ? _initialEditableCount :
              RecurringGoalRevisionBaseline.remainingAfterCurrent(
              widget.goal, currentWindow.index)
          : null;

      setState(() {
        _revisionBoundaryLoading = false;
        _initialEditableAnchor = nextAnchor;
        _minimumRevisionAnchor = nextAnchor;
        if (anchorWasUnedited || _anchorDate.isBefore(nextAnchor)) {
          _anchorDate = nextAnchor;
        }
        if (_endDate != null && _endDate!.isBefore(_anchorDate)) {
          _endDate = _anchorDate;
        }
        if (remainingCount != null) {
          _initialEditableCount = remainingCount;
          if (countWasUnedited) {
            _occurrenceCountController.removeListener(_onFormChanged);
            _occurrenceCountController.text = remainingCount.toString();
            _occurrenceCountController.addListener(_onFormChanged);
          }
        }
      });
    } catch (error, stackTrace) {
      CommonUtils.printLog(
        'RecurringGoalEditScreen: Failed to resolve the revision boundary for '
        '${widget.goal.uuid}: $error\n$stackTrace',
      );
      if (!mounted) return;
      setState(() {
        _revisionBoundaryLoading = false;
        _scheduleRevisionBlock =
            'Current cycle status could not be verified. Retry before changing the schedule.';
      });
    }
  }

  bool _sameAmount(double? left, double? right) {
    return RecurringGoalRevisionPlanner.sameAmount(left, right);
  }

  double? get _parsedCycleAmount =>
      CompactAmountParser.parse(_cycleAmountController.text);

  double? get _parsedOverallTarget => _trackOverallTarget
      ? CompactAmountParser.parse(_overallTargetController.text)
      : null;

  int? get _parsedInterval => int.tryParse(_intervalController.text.trim());

  int? get _parsedOccurrenceCount =>
      int.tryParse(_occurrenceCountController.text.trim());

  RecurringGoalRevisionBaseline get _revisionBaseline =>
      RecurringGoalRevisionBaseline(
        asOf: _revisionAsOf,
        anchor: _initialEditableAnchor,
        endDate: _initialEditableEndDate,
        count: _initialEditableCount,
        minimumAnchor: _minimumRevisionAnchor,
        readiness: _revisionBoundaryLoading
            ? RecurringRevisionReadiness.pending
            : _scheduleRevisionBlock == null
                ? RecurringRevisionReadiness.ready
                : RecurringRevisionReadiness.unavailable,
        blockMessage: _scheduleRevisionBlock,
      );

  RecurringGoalRevisionDraft get _revisionDraft => RecurringGoalRevisionDraft(
        title: _nameController.text,
        type: _goalType.name,
        priority: _priority.name,
        cycleAmount: _parsedCycleAmount,
        overallTarget: _parsedOverallTarget,
        trackOverallTarget: _trackOverallTarget,
        frequency: _frequency,
        interval: _parsedInterval,
        anchor: _anchorDate,
        endType: _endType,
        endDate: _endDate,
        count: _parsedOccurrenceCount,
        fundingFrequency: _fundingFrequency,
        carryForward: _carryForward,
        remindersEnabled: _remindersEnabled,
        stepUpPercent: _stepUpPercent,
        stepUpIntervalMonths: _stepUpIntervalMonths,
      );

  bool get _scheduleChanged => RecurringGoalRevisionPlanner.scheduleChanged(
      widget.goal, _revisionBaseline, _revisionDraft);

  bool get _hasChanges => RecurringGoalRevisionPlanner.hasChanges(
      widget.goal, _revisionBaseline, _revisionDraft);

  bool get _completedPlanChanged =>
      RecurringGoalRevisionPlanner.completedPlanChanged(
          widget.goal, _revisionBaseline, _revisionDraft);

  String? _validateAmount(String? value, {required String label}) {
    final parsed = CompactAmountParser.parse(value);
    if (value == null || value.trim().isEmpty) return '$label is required.';
    if (parsed == null) return 'Use a number or shorthand like 30k or 1.2 L.';
    if (parsed <= 0) return '$label must be greater than zero.';
    if (parsed > CompactAmountParser.maximumAmount) {
      return '$label is too large.';
    }
    return null;
  }

  SavingsGoal _candidateGoal() => RecurringGoalRevisionPlanner.candidate(
      widget.goal, _revisionBaseline, _revisionDraft);

  SavingsGoal _stepUpPreviewGoal() {
    final copy = SavingsGoal.fromJson(widget.goal.toJson())
      ..cycleTargetAmount = _parsedCycleAmount ?? 0
      ..stepUpPercent = _stepUpPercent
      ..stepUpIntervalMonths = _stepUpIntervalMonths
      ..recurrenceAnchorDate = _anchorDate
      ..stepUpAnchorDate = (_stepUpPercent != widget.goal.stepUpPercent ||
              _stepUpIntervalMonths != widget.goal.stepUpIntervalMonths ||
              !_sameAmount(
                  _parsedCycleAmount, widget.goal.effectiveCycleTarget))
          ? _anchorDate
          : widget.goal.stepUpAnchorDate ?? widget.goal.recurrenceAnchorDate
      ..recurrenceFrequency = _frequency.name
      ..recurrenceInterval = _parsedInterval ?? 1
      ..recurrenceEndType = _endType.name
      ..recurrenceEndDate = _endDate
      ..recurrenceCount = _parsedOccurrenceCount;
    return copy;
  }

  void _applyPersistedCopyToSource(SavingsGoal persisted) {
    final source = widget.goal;
    source
      ..id = persisted.id
      ..title = persisted.title
      ..type = persisted.type
      ..targetAmount = persisted.targetAmount
      ..targetDate = persisted.targetDate
      ..priority = persisted.priority
      ..archived = persisted.archived
      ..completed = persisted.completed
      ..deletedAt = persisted.deletedAt
      ..schemaVersion = persisted.schemaVersion
      ..monthlyCommitment = persisted.monthlyCommitment
      ..checkInDay = persisted.checkInDay
      ..pulseStartedAt = persisted.pulseStartedAt
      ..pulsePaused = persisted.pulsePaused
      ..goalMode = persisted.goalMode
      ..cycleTargetAmount = persisted.cycleTargetAmount
      ..overallTargetAmount = persisted.overallTargetAmount
      ..recurrenceFrequency = persisted.recurrenceFrequency
      ..recurrenceInterval = persisted.recurrenceInterval
      ..recurrenceAnchorDate = persisted.recurrenceAnchorDate
      ..recurrenceEndType = persisted.recurrenceEndType
      ..recurrenceEndDate = persisted.recurrenceEndDate
      ..recurrenceCount = persisted.recurrenceCount
      ..fundingFrequency = persisted.fundingFrequency
      ..carryForward = persisted.carryForward
      ..remindersMuted = persisted.remindersMuted
      ..scheduleVersion = persisted.scheduleVersion
      ..stepUpPercent = persisted.stepUpPercent
      ..stepUpIntervalMonths = persisted.stepUpIntervalMonths
      ..stepUpAnchorDate = persisted.stepUpAnchorDate
      ..updated_at = persisted.updated_at
      ..currentAmount = persisted.currentAmount;
  }

  Future<void> _save() async {
    if (_saving || !_hasChanges) return;
    FocusScope.of(context).unfocus();
    if (!(_formKey.currentState?.validate() ?? false)) {
      CommonUtils.showCommonToast(
        'Check your plan',
        'Fix the highlighted fields before saving.',
      );
      return;
    }

    if (_trackOverallTarget && _parsedOverallTarget! < _parsedCycleAmount!) {
      CommonUtils.showCommonToast(
        'Check overall corpus',
        'Overall corpus cannot be lower than the amount per cycle.',
      );
      return;
    }
    final scheduleChanged = _scheduleChanged;
    if (_completedPlanChanged) {
      CommonUtils.showCommonToast(
        'Reopen this plan first',
        'A finished plan keeps its schedule, corpus, and funding rules locked. Reopen it from Goal details before changing them.',
      );
      return;
    }
    if (scheduleChanged && _revisionBoundaryLoading) {
      CommonUtils.showCommonToast(
        'Checking current cycle',
        'Wait a moment while GoalX verifies where the revised schedule should start.',
      );
      return;
    }
    if (scheduleChanged && _scheduleRevisionBlock != null) {
      CommonUtils.showCommonToast(
        'Schedule cannot be changed',
        _scheduleRevisionBlock!,
      );
      return;
    }
    if (scheduleChanged &&
        _minimumRevisionAnchor != null &&
        _anchorDate.isBefore(_minimumRevisionAnchor!)) {
      CommonUtils.showCommonToast(
        'Choose a later due date',
        'Past cycle history is preserved. The revised schedule must start on or after ${DateTimeUtils.formatTargetDate(_minimumRevisionAnchor!)}.',
      );
      return;
    }
    if (scheduleChanged && widget.goal.scheduleVersion >= 9999) {
      CommonUtils.showCommonToast(
        'Schedule cannot be changed',
        'This plan has reached its schedule revision limit.',
      );
      return;
    }

    final candidate = _candidateGoal();
    final scheduleError = GoalScheduleService.validate(candidate);
    if (scheduleError != null) {
      CommonUtils.showCommonToast('Check your schedule', scheduleError);
      return;
    }

    setState(() => _saving = true);
    try {
      final result = await GoalController.to.updateGoal(candidate);
      if (!mounted) return;
      // The write has succeeded, so the details route may now safely reflect
      // the persisted copy without waiting for a second database read.
      _applyPersistedCopyToSource(candidate);
      _discardApproved = true;
      CommonUtils.showCommonToast(
        result == GoalUpdateResult.refreshPending
            ? 'Saved on this device'
            : 'Goal updated',
        result == GoalUpdateResult.refreshPending
            ? 'Goal list refresh is pending. Pull down on Goals to retry.'
            : scheduleChanged
                ? 'Your new schedule starts from ${DateTimeUtils.formatTargetDate(_anchorDate)}. Past cycles were kept.'
                : 'Your recurring goal was updated.',
      );
      Navigator.of(context).pop(true);
    } catch (error, stackTrace) {
      CommonUtils.printLog(
        'RecurringGoalEditScreen: Failed to update ${widget.goal.uuid}: '
        '$error\n$stackTrace',
      );
      if (mounted) {
        CommonUtils.showCommonToast(
          'Goal not updated',
          'Your existing plan was kept. Please try again.',
          duration: const Duration(seconds: 5),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _confirmDiscard() async {
    if (_discardDialogOpen || _saving || !_hasChanges) return;
    _discardDialogOpen = true;
    final discard = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Discard changes?'),
            content: const Text(
              'Your recurring plan has unsaved changes.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Keep editing'),
              ),
              FilledButton(
                key: const ValueKey('recurring-goal-discard-button'),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Discard'),
              ),
            ],
          ),
        ) ??
        false;
    _discardDialogOpen = false;
    if (!discard || !mounted) return;
    setState(() => _discardApproved = true);
    Navigator.of(context).pop();
  }

  Future<void> _pickAnchorDate() async {
    final today = _dateOnly(DateTime.now());
    final firstDate =
        _minimumRevisionAnchor != null && _minimumRevisionAnchor!.isAfter(today)
            ? _minimumRevisionAnchor!
            : today;
    final picked = await showDatePicker(
      context: context,
      initialDate: _anchorDate.isBefore(firstDate) ? firstDate : _anchorDate,
      firstDate: firstDate,
      lastDate: DateTime(2100),
      helpText: 'SELECT NEXT DUE DATE',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _anchorDate = _dateOnly(picked);
      if (_endDate != null && _endDate!.isBefore(_anchorDate)) {
        _endDate = _addOneYear(_anchorDate);
      }
    });
  }

  Future<void> _pickEndDate() async {
    final initial = _endDate ?? _addOneYear(_anchorDate);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(_anchorDate) ? _anchorDate : initial,
      firstDate: _anchorDate,
      lastDate: DateTime(2100),
      helpText: 'SELECT LAST DUE DATE',
    );
    if (picked == null || !mounted) return;
    setState(() => _endDate = _dateOnly(picked));
  }

  void _setEndType(RecurrenceEndType value) {
    setState(() {
      _endType = value;
      if (value == RecurrenceEndType.occurrenceCount &&
          _occurrenceCountController.text.trim().isEmpty) {
        _initialEditableCount ??= 12;
        _occurrenceCountController.text = _initialEditableCount.toString();
      }
      if (value == RecurrenceEndType.endDate) {
        _initialEditableEndDate ??= _addOneYear(_anchorDate);
        _endDate ??= _initialEditableEndDate;
      }
    });
  }

  String _frequencyName(RecurrenceFrequency value) => switch (value) {
        RecurrenceFrequency.daily => 'Daily',
        RecurrenceFrequency.weekly => 'Weekly',
        RecurrenceFrequency.monthly => 'Monthly',
        RecurrenceFrequency.quarterly => 'Quarterly',
        RecurrenceFrequency.halfYearly => 'Every 6 months',
        RecurrenceFrequency.yearly => 'Yearly',
      };

  String _fundingName(FundingFrequency value) => switch (value) {
        FundingFrequency.manual => 'Whenever I add funds',
        FundingFrequency.daily => 'Daily',
        FundingFrequency.weekly => 'Weekly',
        FundingFrequency.monthly => 'Monthly / salary day',
      };

  String _goalTypeName(GoalType value) => switch (value) {
        GoalType.emergency => 'Emergency fund',
        GoalType.purchase => 'Purchase',
        GoalType.loanPrepayment => 'Loan / EMI',
        GoalType.investment => 'Investment',
        GoalType.housing => 'Rent & household',
        GoalType.education => 'School & education',
        GoalType.insurance => 'Insurance premium',
        GoalType.healthcare => 'Healthcare',
        GoalType.custom => 'Custom',
      };

  String _priorityName(Priority value) => switch (value) {
        Priority.low => 'Low',
        Priority.medium => 'Medium',
        Priority.high => 'High',
      };

  String _endTypeName(RecurrenceEndType value) => switch (value) {
        RecurrenceEndType.ongoing => 'Ongoing',
        RecurrenceEndType.occurrenceCount => 'After a number of cycles',
        RecurrenceEndType.endDate => 'On a specific date',
      };

  String get _modeTitle => widget.goal.isRecurringObligation
      ? 'Recurring obligation'
      : 'Recurring contribution';

  String get _cycleAmountLabel => widget.goal.isRecurringObligation
      ? 'Amount due each cycle'
      : 'Amount to save each cycle';

  String get _cycleNoun => switch (_frequency) {
        RecurrenceFrequency.daily => 'day',
        RecurrenceFrequency.weekly => 'week',
        RecurrenceFrequency.monthly => 'month',
        RecurrenceFrequency.quarterly => 'quarter',
        RecurrenceFrequency.halfYearly => 'half-year',
        RecurrenceFrequency.yearly => 'year',
      };

  String get _currencySymbol =>
      HomeController.to.selectedCurrency.value?.symbol ?? '₹';

  InputDecoration _decoration({
    required String label,
    required IconData icon,
    String? helper,
    String? prefixText,
  }) {
    return InputDecoration(
      labelText: label,
      helperText: helper,
      prefixIcon: Icon(icon),
      prefixText: prefixText,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DesignTokens.radius),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, String title, String subtitle) {
    return Padding(
      padding: const EdgeInsets.only(bottom: DesignTokens.spacingM),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: DesignTokens.spacingXs),
          Text(
            subtitle,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
        ],
      ),
    );
  }

  Widget _dateField({
    required String identifier,
    required String label,
    required DateTime date,
    required VoidCallback onTap,
    String? helper,
    bool enabled = true,
  }) {
    return Semantics(
      identifier: identifier,
      button: true,
      enabled: enabled,
      label: '$label, ${DateTimeUtils.formatTargetDate(date)}',
      hint: helper,
      child: InkWell(
        key: ValueKey(identifier),
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(DesignTokens.radius),
        child: InputDecorator(
          decoration: _decoration(
            label: label,
            icon: Icons.calendar_today_rounded,
            helper: helper,
          ).copyWith(
            suffixIcon: const Icon(Icons.arrow_drop_down_circle_outlined),
          ),
          child: Text(DateTimeUtils.formatTargetDate(date)),
        ),
      ),
    );
  }

  Widget _buildPlanSummary(BuildContext context) {
    final amount = _parsedCycleAmount;
    final interval = _parsedInterval;
    final scheduleLabel = interval == null || interval < 1
        ? 'Check repeat interval'
        : GoalScheduleService.frequencyLabel(_frequency, interval: interval);
    final endLabel = switch (_endType) {
      RecurrenceEndType.ongoing => 'No end date',
      RecurrenceEndType.occurrenceCount =>
        '${_parsedOccurrenceCount ?? 0} cycles',
      RecurrenceEndType.endDate => _endDate == null
          ? 'Choose an end date'
          : 'Until ${DateTimeUtils.formatTargetDate(_endDate!)}',
    };
    final interactionColors = InteractionStateColors.of(context);

    return Semantics(
      identifier: 'recurring-goal-edit-summary',
      container: true,
      child: Container(
        width: double.infinity,
        padding: DesignTokens.cardPadding,
        decoration: BoxDecoration(
          color: interactionColors.informationBackground,
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          border: Border.all(
            color: interactionColors.informationBorder,
            width: DesignTokens.borderWidthMedium,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.event_repeat_rounded,
                    color: interactionColors.informationForeground),
                const SizedBox(width: DesignTokens.spacingS),
                Text(
                  'Updated plan',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: interactionColors.informationForeground,
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ],
            ),
            const SizedBox(height: DesignTokens.spacingS),
            Text(
              amount == null
                  ? 'Enter an amount per cycle.'
                  : '$_currencySymbol${CompactAmountParser.format(amount)} every ${interval == 1 ? _cycleNoun : '$interval ${_cycleNoun}s'}.',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: interactionColors.informationForeground,
                    fontWeight: FontWeight.w600,
                  ),
            ),
            const SizedBox(height: DesignTokens.spacingXs),
            Text(
              '$scheduleLabel • Next due ${DateTimeUtils.formatTargetDate(_anchorDate)} • $endLabel',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: interactionColors.informationSecondaryForeground,
                    fontWeight: FontWeight.w500,
                  ),
            ),
            if (_stepUpPercent != null) ...[
              const SizedBox(height: DesignTokens.spacingS),
              Text(
                  '+$_stepUpPercent% ${_stepUpIntervalMonths == 1 ? 'monthly' : 'yearly'}. ${stepUpPreview(_stepUpPreviewGoal(), _currencySymbol)}'),
            ],
            if (_scheduleChanged) ...[
              const SizedBox(height: DesignTokens.spacingS),
              Text(
                _revisionBoundaryLoading
                    ? 'Checking the saved current cycle before this schedule can be revised.'
                    : _scheduleRevisionBlock ??
                        'Saving creates schedule revision ${widget.goal.scheduleVersion + 1}. Past cycles and their transactions stay unchanged.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: _scheduleRevisionBlock == null
                          ? interactionColors.informationSecondaryForeground
                          : interactionColors.informationErrorForeground,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canSave = _hasChanges && !_saving;

    return PopScope(
      canPop: _discardApproved || (!_saving && !_hasChanges),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving) unawaited(_confirmDiscard());
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Edit recurring goal'),
          actions: [
            Semantics(
              identifier: 'recurring-goal-edit-save-action',
              button: true,
              child: TextButton(
                onPressed: canSave ? _save : null,
                child: const Text('SAVE'),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Form(
            key: _formKey,
            autovalidateMode: AutovalidateMode.onUserInteraction,
            child: ListView(
              padding: const EdgeInsets.all(DesignTokens.spacingL),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                Container(
                  padding: DesignTokens.cardPadding,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(DesignTokens.radius),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        widget.goal.isRecurringObligation
                            ? Icons.receipt_long_rounded
                            : Icons.savings_outlined,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: DesignTokens.spacingM),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _modeTitle,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: DesignTokens.spacingXs),
                            Text(
                              widget.goal.completed
                                  ? 'This plan is finished. Reopen it from Goal details to change its schedule, corpus, or funding rules. Name, category, priority, and reminders remain editable.'
                                  : 'Resolve the current cycle before revising the next one. Existing cycle history and funding records are never rewritten.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: DesignTokens.spacingXl),
                _sectionTitle(
                  context,
                  'Goal details',
                  'Keep the amount aligned with what you actually need each cycle.',
                ),
                Semantics(
                  identifier: 'recurring-goal-name-input',
                  textField: true,
                  child: TextFormField(
                    key: const ValueKey('recurring-goal-name-input'),
                    controller: _nameController,
                    textInputAction: TextInputAction.next,
                    maxLength: 80,
                    decoration: _decoration(
                      label: 'Goal name',
                      icon: Icons.flag_rounded,
                    ),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'Goal name is required.';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(height: DesignTokens.spacingL),
                Semantics(
                  identifier: 'recurring-goal-category-dropdown',
                  child: DropdownButtonFormField<GoalType>(
                    key: const ValueKey('recurring-goal-category-dropdown'),
                    initialValue: _goalType,
                    isExpanded: true,
                    decoration: _decoration(
                      label: 'Category',
                      icon: Icons.category_rounded,
                    ),
                    items: GoalType.values
                        .map(
                          (type) => DropdownMenuItem(
                            value: type,
                            child: Text(_goalTypeName(type)),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: (value) {
                      if (value != null) setState(() => _goalType = value);
                    },
                  ),
                ),
                const SizedBox(height: DesignTokens.spacingL),
                Semantics(
                  identifier: 'recurring-goal-priority-dropdown',
                  child: DropdownButtonFormField<Priority>(
                    key: const ValueKey('recurring-goal-priority-dropdown'),
                    initialValue: _priority,
                    isExpanded: true,
                    decoration: _decoration(
                      label: 'Priority',
                      icon: Icons.low_priority_rounded,
                    ),
                    items: Priority.values
                        .map(
                          (priority) => DropdownMenuItem(
                            value: priority,
                            child: Text(_priorityName(priority)),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: (value) {
                      if (value != null) setState(() => _priority = value);
                    },
                  ),
                ),
                const SizedBox(height: DesignTokens.spacingL),
                Semantics(
                  identifier: 'recurring-goal-cycle-amount-input',
                  textField: true,
                  child: TextFormField(
                    key: const ValueKey('recurring-goal-cycle-amount-input'),
                    controller: _cycleAmountController,
                    enabled: !widget.goal.completed,
                    focusNode: _cycleAmountFocusNode,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.next,
                    autocorrect: false,
                    enableSuggestions: false,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                        RegExp(r'[0-9a-zA-Z.,\s]'),
                      ),
                      LengthLimitingTextInputFormatter(24),
                    ],
                    onFieldSubmitted: (_) =>
                        _normalizeAmount(_cycleAmountController),
                    decoration: _decoration(
                      label: _cycleAmountLabel,
                      icon: Icons.currency_rupee_rounded,
                      prefixText: '$_currencySymbol ',
                    ),
                    validator: (value) =>
                        _validateAmount(value, label: 'Cycle amount'),
                  ),
                ),
                const SizedBox(height: DesignTokens.spacingS),
                CompactAmountFeedback(
                  controller: _cycleAmountController,
                  helperText: 'Examples: 30k, 1.2 L, 1.2 cr',
                  semanticsIdentifier: 'recurring-goal-cycle-amount-feedback',
                ),
                if (widget.goal.isRecurringContribution) ...[
                  GoalStepUpField(
                    goal: _stepUpPreviewGoal(),
                    currencySymbol: _currencySymbol,
                    enabled: !widget.goal.completed && !_saving,
                    onChanged: (percent, months) {
                      setState(() {
                        // Rebase a changed/removed rule at the next cycle so
                        // disabling growth never silently drops past increases.
                        final amount = RecurringGoalRevisionPlanner
                            .amountAfterStepUpChange(
                          source: widget.goal,
                          currentAmount: _parsedCycleAmount,
                          amountExplicitlyOverridden: !_sameAmount(
                              _parsedCycleAmount, widget.goal.effectiveCycleTarget),
                          currentPercent: _stepUpPercent,
                          currentIntervalMonths: _stepUpIntervalMonths,
                          nextPercent: percent,
                          nextIntervalMonths: months,
                          anchor: _anchorDate,
                        );
                        if (amount != _parsedCycleAmount && amount != null) {
                          _cycleAmountController.text =
                              CompactAmountParser.format(amount);
                        }
                        _stepUpPercent = percent;
                        _stepUpIntervalMonths = months;
                      });
                    },
                  ),
                  const SizedBox(height: DesignTokens.spacingM),
                  Semantics(
                    identifier: 'recurring-goal-overall-target-toggle',
                    child: SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Track an overall corpus'),
                      subtitle: const Text(
                        'Optional: also show progress toward a long-term total.',
                      ),
                      value: _trackOverallTarget,
                      onChanged: widget.goal.completed
                          ? null
                          : (value) {
                              setState(() {
                                _trackOverallTarget = value;
                                if (value &&
                                    _overallTargetController.text
                                        .trim()
                                        .isEmpty) {
                                  _overallTargetController.text =
                                      _cycleAmountController.text;
                                }
                              });
                            },
                    ),
                  ),
                  if (_trackOverallTarget) ...[
                    const SizedBox(height: DesignTokens.spacingS),
                    Semantics(
                      identifier: 'recurring-goal-overall-target-input',
                      textField: true,
                      child: TextFormField(
                        key: const ValueKey(
                          'recurring-goal-overall-target-input',
                        ),
                        controller: _overallTargetController,
                        enabled: !widget.goal.completed,
                        focusNode: _overallTargetFocusNode,
                        keyboardType: TextInputType.text,
                        autocorrect: false,
                        enableSuggestions: false,
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                            RegExp(r'[0-9a-zA-Z.,\s]'),
                          ),
                          LengthLimitingTextInputFormatter(24),
                        ],
                        onFieldSubmitted: (_) =>
                            _normalizeAmount(_overallTargetController),
                        decoration: _decoration(
                          label: 'Overall corpus',
                          icon: Icons.track_changes_rounded,
                          prefixText: '$_currencySymbol ',
                        ),
                        validator: (value) => _validateAmount(
                          value,
                          label: 'Overall corpus',
                        ),
                      ),
                    ),
                    const SizedBox(height: DesignTokens.spacingS),
                    CompactAmountFeedback(
                      controller: _overallTargetController,
                      semanticsIdentifier:
                          'recurring-goal-overall-target-feedback',
                    ),
                  ],
                ],
                const SizedBox(height: DesignTokens.spacingXl),
                _sectionTitle(
                  context,
                  'Repeat schedule',
                  'Choose when the next cycle is due. Previous cycles stay in history.',
                ),
                Semantics(
                  identifier: 'recurring-goal-frequency-dropdown',
                  child: DropdownButtonFormField<RecurrenceFrequency>(
                    key: const ValueKey('recurring-goal-frequency-dropdown'),
                    initialValue: _frequency,
                    isExpanded: true,
                    decoration: _decoration(
                      label: 'Frequency',
                      icon: Icons.repeat_rounded,
                    ),
                    items: RecurrenceFrequency.values
                        .map(
                          (frequency) => DropdownMenuItem(
                            value: frequency,
                            child: Text(_frequencyName(frequency)),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: widget.goal.completed
                        ? null
                        : (value) {
                            if (value != null) {
                              setState(() => _frequency = value);
                            }
                          },
                  ),
                ),
                const SizedBox(height: DesignTokens.spacingL),
                RecurrenceIntervalField(
                  controller: _intervalController,
                  frequency: _frequency,
                  semanticsIdentifier: 'recurring-goal-interval-input',
                  fieldKey: const ValueKey('recurring-goal-interval-input'),
                  enabled: !widget.goal.completed,
                  label: 'Repeat every',
                  validator: (value) {
                    final interval = int.tryParse(value?.trim() ?? '');
                    if (interval == null || interval < 1 || interval > 365) {
                      return 'Enter a number from 1 to 365.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: DesignTokens.spacingL),
                _dateField(
                  identifier: 'recurring-goal-anchor-date',
                  label: 'Next due date',
                  date: _anchorDate,
                  helper: _minimumRevisionAnchor == null
                      ? 'A revised schedule starts on this cycle.'
                      : 'Past cycle history stays unchanged. Revision starts here or later.',
                  onTap: _pickAnchorDate,
                  enabled: !widget.goal.completed,
                ),
                const SizedBox(height: DesignTokens.spacingL),
                Semantics(
                  identifier: 'recurring-goal-end-policy-dropdown',
                  child: DropdownButtonFormField<RecurrenceEndType>(
                    key: const ValueKey('recurring-goal-end-policy-dropdown'),
                    initialValue: _endType,
                    isExpanded: true,
                    decoration: _decoration(
                      label: 'Plan ends',
                      icon: Icons.flag_circle_outlined,
                    ),
                    items: RecurrenceEndType.values
                        .map(
                          (type) => DropdownMenuItem(
                            value: type,
                            child: Text(_endTypeName(type)),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: widget.goal.completed
                        ? null
                        : (value) {
                            if (value != null) _setEndType(value);
                          },
                  ),
                ),
                if (_endType == RecurrenceEndType.occurrenceCount) ...[
                  const SizedBox(height: DesignTokens.spacingL),
                  Semantics(
                    identifier: 'recurring-goal-occurrence-count-input',
                    textField: true,
                    child: TextFormField(
                      key: const ValueKey(
                        'recurring-goal-occurrence-count-input',
                      ),
                      controller: _occurrenceCountController,
                      enabled: !widget.goal.completed,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: _decoration(
                        label: 'Remaining cycles',
                        icon: Icons.format_list_numbered_rounded,
                        helper: 'Count starts from the next due cycle.',
                      ),
                      validator: (value) {
                        final count = int.tryParse(value?.trim() ?? '');
                        if (count == null || count < 1 || count > 10000) {
                          return 'Enter a number from 1 to 10,000.';
                        }
                        return null;
                      },
                    ),
                  ),
                ],
                if (_endType == RecurrenceEndType.endDate) ...[
                  const SizedBox(height: DesignTokens.spacingL),
                  _dateField(
                    identifier: 'recurring-goal-end-date',
                    label: 'Last due date',
                    date: _endDate ?? _addOneYear(_anchorDate),
                    onTap: _pickEndDate,
                    enabled: !widget.goal.completed,
                  ),
                ],
                const SizedBox(height: DesignTokens.spacingXl),
                _sectionTitle(
                  context,
                  'Funding and reminders',
                  'These are planning preferences. GoalX never moves money automatically.',
                ),
                Semantics(
                  identifier: 'recurring-goal-funding-dropdown',
                  child: DropdownButtonFormField<FundingFrequency>(
                    key: const ValueKey('recurring-goal-funding-dropdown'),
                    initialValue: _fundingFrequency,
                    isExpanded: true,
                    decoration: _decoration(
                      label: 'How often will you add funds?',
                      icon: Icons.savings_rounded,
                    ),
                    items: FundingFrequency.values
                        .map(
                          (frequency) => DropdownMenuItem(
                            value: frequency,
                            child: Text(_fundingName(frequency)),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: widget.goal.completed
                        ? null
                        : (value) {
                            if (value != null) {
                              setState(() => _fundingFrequency = value);
                            }
                          },
                  ),
                ),
                const SizedBox(height: DesignTokens.spacingS),
                if (widget.goal.isRecurringContribution)
                  Semantics(
                    identifier: 'recurring-goal-carry-forward-toggle',
                    child: SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Carry extra funds forward'),
                      subtitle: const Text(
                        'Let extra savings help the following cycle.',
                      ),
                      value: _carryForward,
                      onChanged: widget.goal.completed
                          ? null
                          : (value) => setState(() => _carryForward = value),
                    ),
                  )
                else
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.account_balance_wallet_outlined),
                    title: Text('Unused reserve stays available'),
                    subtitle: Text(
                      'Extra funds remain ready for the next bill or EMI.',
                    ),
                  ),
                Semantics(
                  identifier: 'recurring-goal-reminders-toggle',
                  child: SwitchListTile.adaptive(
                    key: const ValueKey('recurring-goal-reminders-toggle'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Due-date reminders'),
                    subtitle: const Text(
                      'Get a reminder before each due cycle.',
                    ),
                    value: _remindersEnabled,
                    onChanged: (value) =>
                        setState(() => _remindersEnabled = value),
                  ),
                ),
                const SizedBox(height: DesignTokens.spacingL),
                _buildPlanSummary(context),
                const SizedBox(height: DesignTokens.spacingXl),
                Semantics(
                  identifier: 'recurring-goal-edit-save-button',
                  button: true,
                  child: SizedBox(
                    width: double.infinity,
                    height: DesignTokens.buttonHeightLarge,
                    child: FilledButton(
                      key: const ValueKey('recurring-goal-edit-save-button'),
                      onPressed: canSave ? _save : null,
                      child: _saving
                          ? const SizedBox.square(
                              dimension: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Save changes'),
                    ),
                  ),
                ),
                const SizedBox(height: DesignTokens.spacingL),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
