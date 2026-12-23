import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/services/form_draft_store.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/widgets/draft_restored_notice.dart';
import 'package:goal_x/widgets/goal_plan_summary.dart';
import 'package:goal_x/widgets/recurrence_interval_field.dart';
import 'package:goal_x/widgets/compact_amount_feedback.dart';
import 'package:goal_x/widgets/goal_step_up_field.dart';
import 'package:goal_x/widgets/responsive_page_frame.dart';
import '../controllers/goal_controller.dart';
import '../controllers/home_controller.dart';
import '../models/goal_creation_prefill.dart';
import '../models/savings_goal.dart';
import 'package:flutter/services.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/utils/responsive_utils.dart';

class GoalCreationScreen extends StatefulWidget {
  const GoalCreationScreen({super.key, this.draftStore, this.prefill});

  /// Test seam for deterministic draft-recovery validation. Production uses
  /// [FormDraftStore.instance].
  final FormDraftStore? draftStore;

  /// Optional prefill from Bills Radar or Simulate Lab actions.
  final GoalCreationPrefill? prefill;

  @override
  State<GoalCreationScreen> createState() => _GoalCreationScreenState();
}

class _GoalCreationScreenState extends State<GoalCreationScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _formKey = GlobalKey<FormState>();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _overallTargetController =
      TextEditingController();
  final TextEditingController _intervalController =
      TextEditingController(text: '1');
  final TextEditingController _occurrenceCountController =
      TextEditingController();
  final FocusNode _nameFocusNode = FocusNode();
  final FocusNode _amountFocusNode = FocusNode();
  final FocusNode _overallTargetFocusNode = FocusNode();
  late AnimationController _animationController;
  late Animation<double> _fadeAnimation;
  late Animation<Offset> _slideAnimation;
  final RxBool _isCreating = false.obs;
  late final FormDraftStore _draftStore;
  Timer? _draftTimer;
  bool _restoringDraft = false;
  bool _draftDirty = false;
  bool _draftCleared = false;
  final DraftRestoredNoticeController _draftNoticeController =
      DraftRestoredNoticeController();
  int _draftEditRevision = 0;

  GoalMode _goalMode = GoalMode.oneTime;
  RecurrenceFrequency _recurrenceFrequency = RecurrenceFrequency.monthly;
  double? _stepUpPercent;
  int _stepUpIntervalMonths = 12;
  RecurrenceEndType _recurrenceEndType = RecurrenceEndType.ongoing;
  FundingFrequency _fundingFrequency = FundingFrequency.manual;
  late DateTime _recurrenceAnchorDate;
  DateTime? _recurrenceEndDate;
  bool _trackOverallTarget = false;
  bool _carryForward = true;
  bool _remindersEnabled = true;
  String? _targetDateError;

  @override
  void initState() {
    super.initState();
    _draftStore = widget.draftStore ?? FormDraftStore.instance;
    WidgetsBinding.instance.addObserver(this);
    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeOut),
    );
    _slideAnimation =
        Tween<Offset>(begin: const Offset(0, 0.1), end: Offset.zero).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeOut),
    );

    // Reset controller state for fresh goal creation
    GoalController.to.resetFormState();
    _recurrenceAnchorDate = _defaultRecurringAnchor();
    _applyPrefillIfPresent();

    _nameController.addListener(_onDraftTextChanged);
    _amountController.addListener(_onDraftTextChanged);
    _overallTargetController.addListener(_onDraftTextChanged);
    _intervalController.addListener(_onDraftTextChanged);
    _occurrenceCountController.addListener(_onDraftTextChanged);
    _amountFocusNode.addListener(() {
      if (!_amountFocusNode.hasFocus) _normalizeAmount();
    });
    _overallTargetFocusNode.addListener(() {
      if (!_overallTargetFocusNode.hasFocus) {
        _normalizeAmountController(_overallTargetController);
      }
    });

    _animationController.forward();
    if (widget.prefill == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _restoreDraft());
    }
  }

  void _applyPrefillIfPresent() {
    final prefill = widget.prefill;
    if (prefill == null) return;
    _restoringDraft = true;
    if (prefill.title != null && prefill.title!.trim().isNotEmpty) {
      _nameController.text = prefill.title!.trim();
    }
    if (prefill.goalMode != null) {
      _goalMode = prefill.goalMode!;
    }
    if (prefill.recurrenceFrequency != null) {
      _recurrenceFrequency = prefill.recurrenceFrequency!;
    }
    final prefillAmount = prefill.cycleTargetAmount ?? prefill.targetAmount;
    if (prefillAmount != null && prefillAmount > 0) {
      _amountController.text = prefillAmount == prefillAmount.roundToDouble()
          ? prefillAmount.round().toString()
          : prefillAmount.toStringAsFixed(2);
    }
    if (prefill.goalMode == GoalMode.recurringContribution &&
        prefill.targetAmount != null &&
        prefill.targetAmount! > 0 &&
        prefill.cycleTargetAmount != null) {
      _trackOverallTarget = true;
      _overallTargetController.text =
          prefill.targetAmount! == prefill.targetAmount!.roundToDouble()
              ? prefill.targetAmount!.round().toString()
              : prefill.targetAmount!.toStringAsFixed(2);
    }
    if (prefill.stepUpPercent != null && prefill.stepUpPercent! > 0) {
      _stepUpPercent = prefill.stepUpPercent;
    }
    if (prefill.goalType != null) {
      GoalController.to.setSelectedType(prefill.goalType!);
    }
    if (prefill.priority != null) {
      GoalController.to.setSelectedPriority(prefill.priority!);
    }
    if (prefill.targetDate != null) {
      if (_goalMode == GoalMode.oneTime) {
        GoalController.to
            .setDate(DateTimeUtils.formatDateForInput(prefill.targetDate!));
      } else {
        _recurrenceAnchorDate = prefill.targetDate!;
      }
    }
    _restoringDraft = false;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _draftNoticeController.dispose();
    _animationController.dispose();
    _nameController.dispose();
    _amountController.dispose();
    _overallTargetController.dispose();
    _intervalController.dispose();
    _occurrenceCountController.dispose();
    _nameFocusNode.dispose();
    _amountFocusNode.dispose();
    _overallTargetFocusNode.dispose();
    _draftTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_flushDraft());
    }
  }

  void _onDraftTextChanged() {
    if (_restoringDraft) return;
    _scheduleDraftSave();
    if (mounted) setState(() {});
  }

  void _normalizeAmount() {
    _normalizeAmountController(_amountController);
  }

  void _normalizeAmountController(TextEditingController controller) {
    final normalized = CompactAmountParser.normalize(controller.text);
    if (normalized == null || normalized == controller.text) return;
    controller.value = TextEditingValue(
      text: normalized,
      selection: TextSelection.collapsed(offset: normalized.length),
    );
  }

  void _scheduleDraftSave() {
    if (_restoringDraft || _isCreating.value) return;
    _draftEditRevision++;
    _dismissDraftRestoredNotice();
    _draftDirty = true;
    _draftCleared = false;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 350), _saveDraft);
  }

  Future<void> _flushDraft() async {
    _draftTimer?.cancel();
    await _saveDraft();
  }

  Future<void> _saveDraft() async {
    if (!_draftDirty || _draftCleared || _isCreating.value) return;
    await _draftStore.save(
      profileKey: FormDraftStore.currentProfileKey(),
      type: FormDraftType.goalCreation,
      fields: <String, Object?>{
        'name': _nameController.text,
        'amount': _amountController.text,
        'goalType': GoalController.to.selectedType.value?.name,
        'priority': GoalController.to.selectedPriority.value?.name,
        'targetDate': GoalController.to.date.value,
        'goalMode': _goalMode.name,
        'overallTargetEnabled': _trackOverallTarget,
        'overallTargetAmount': _overallTargetController.text,
        'recurrenceFrequency': _recurrenceFrequency.name,
        'recurrenceInterval': _intervalController.text,
        'recurrenceAnchorDate':
            DateTimeUtils.formatDateForInput(_recurrenceAnchorDate),
        'recurrenceEndType': _recurrenceEndType.name,
        'recurrenceEndDate': _recurrenceEndDate == null
            ? null
            : DateTimeUtils.formatDateForInput(_recurrenceEndDate!),
        'recurrenceCount': _occurrenceCountController.text,
        'fundingFrequency': _fundingFrequency.name,
        'carryForward': _carryForward,
        'stepUpPercent': _stepUpPercent,
        'stepUpIntervalMonths': _stepUpIntervalMonths,
        'remindersEnabled': _remindersEnabled,
      },
    );
  }

  Future<void> _restoreDraft() async {
    final editRevisionAtStart = _draftEditRevision;
    final draft = await _draftStore.restore(
      profileKey: FormDraftStore.currentProfileKey(),
      type: FormDraftType.goalCreation,
    );
    if (!mounted || draft == null) return;

    // Storage recovery can complete after the first frame. Never let an older
    // snapshot replace information the user has already entered on this visit.
    if (_draftEditRevision != editRevisionAtStart || _isCreating.value) return;

    _restoringDraft = true;
    final fields = draft.fields;
    _nameController.text = fields['name']?.toString() ?? '';
    _amountController.text = fields['amount']?.toString() ?? '';
    _stepUpPercent = (fields['stepUpPercent'] as num?)?.toDouble();
    _stepUpIntervalMonths = fields['stepUpIntervalMonths'] == 1 ? 1 : 12;
    _overallTargetController.text =
        fields['overallTargetAmount']?.toString() ?? '';
    _intervalController.text =
        _validPositiveInteger(fields['recurrenceInterval'], fallback: 1)
            .toString();
    final restoredCount =
        _validPositiveInteger(fields['recurrenceCount'], fallback: 0);
    _occurrenceCountController.text =
        restoredCount > 0 ? restoredCount.toString() : '';
    GoalController.to.selectedType.value =
        _goalType(fields['goalType']?.toString());
    GoalController.to.selectedPriority.value =
        _priority(fields['priority']?.toString());
    _goalMode = _parseGoalMode(fields['goalMode']);
    _recurrenceFrequency =
        _parseRecurrenceFrequency(fields['recurrenceFrequency']);
    _recurrenceEndType = _parseRecurrenceEndType(fields['recurrenceEndType']);
    _fundingFrequency = _parseFundingFrequency(fields['fundingFrequency']);
    final storedOverallTargetEnabled = fields['overallTargetEnabled'];
    _trackOverallTarget = storedOverallTargetEnabled is bool
        ? storedOverallTargetEnabled
        : _overallTargetController.text.trim().isNotEmpty;
    if (!_trackOverallTarget) {
      // A previously entered hidden value must not silently turn the corpus
      // back on during a later draft restore.
      _overallTargetController.clear();
    }
    _carryForward =
        fields['carryForward'] is bool ? fields['carryForward']! as bool : true;
    _remindersEnabled = fields['remindersEnabled'] is bool
        ? fields['remindersEnabled']! as bool
        : true;
    final storedDate =
        DateTime.tryParse(fields['targetDate']?.toString() ?? '');
    if (storedDate != null) {
      GoalController.to.date.value =
          DateTimeUtils.formatDateForInput(storedDate);
    }
    final today = _dateOnly(DateTime.now());
    final storedAnchor =
        DateTime.tryParse(fields['recurrenceAnchorDate']?.toString() ?? '');
    _recurrenceAnchorDate =
        storedAnchor == null || _dateOnly(storedAnchor).isBefore(today)
            ? _defaultRecurringAnchor()
            : _clampSelectableDate(storedAnchor, minimum: today);
    final storedEnd =
        DateTime.tryParse(fields['recurrenceEndDate']?.toString() ?? '');
    _recurrenceEndDate = storedEnd == null
        ? null
        : _clampSelectableDate(
            storedEnd,
            minimum: _recurrenceAnchorDate,
          );
    _restoringDraft = false;
    _draftDirty = false;
    setState(() {});

    _draftNoticeController.show(onClear: _clearDraftAndForm);
  }

  void _dismissDraftRestoredNotice() {
    _draftNoticeController.dismiss();
  }

  GoalType? _goalType(String? name) {
    for (final type in GoalType.values) {
      if (type.name == name) return type;
    }
    return null;
  }

  Priority? _priority(String? name) {
    for (final priority in Priority.values) {
      if (priority.name == name) return priority;
    }
    return null;
  }

  GoalMode _parseGoalMode(Object? value) => GoalMode.values.firstWhere(
        (mode) => mode.name == value?.toString(),
        orElse: () => GoalMode.oneTime,
      );

  RecurrenceFrequency _parseRecurrenceFrequency(Object? value) =>
      RecurrenceFrequency.values.firstWhere(
        (frequency) => frequency.name == value?.toString(),
        orElse: () => RecurrenceFrequency.monthly,
      );

  RecurrenceEndType _parseRecurrenceEndType(Object? value) =>
      RecurrenceEndType.values.firstWhere(
        (type) => type.name == value?.toString(),
        orElse: () => RecurrenceEndType.ongoing,
      );

  FundingFrequency _parseFundingFrequency(Object? value) =>
      FundingFrequency.values.firstWhere(
        (frequency) => frequency.name == value?.toString(),
        orElse: () => FundingFrequency.manual,
      );

  int _validPositiveInteger(Object? value, {required int fallback}) {
    final parsed = int.tryParse(value?.toString() ?? '');
    return parsed != null && parsed > 0 ? parsed : fallback;
  }

  void _clearDraftAndForm() {
    _dismissDraftRestoredNotice();
    _draftTimer?.cancel();
    _restoringDraft = true;
    _nameController.clear();
    _amountController.clear();
    _overallTargetController.clear();
    _intervalController.text = '1';
    _occurrenceCountController.clear();
    GoalController.to.resetFormState();
    setState(() {
      _goalMode = GoalMode.oneTime;
      _recurrenceFrequency = RecurrenceFrequency.monthly;
      _stepUpPercent = null;
      _stepUpIntervalMonths = 12;
      _recurrenceEndType = RecurrenceEndType.ongoing;
      _fundingFrequency = FundingFrequency.manual;
      _recurrenceAnchorDate = _defaultRecurringAnchor();
      _recurrenceEndDate = null;
      _trackOverallTarget = false;
      _carryForward = true;
      _remindersEnabled = true;
      _targetDateError = null;
    });
    _restoringDraft = false;
    _draftDirty = false;
    _draftCleared = true;
    unawaited(
      _draftStore.clear(
        profileKey: FormDraftStore.currentProfileKey(),
        type: FormDraftType.goalCreation,
      ),
    );
  }

  DateTime _dateOnly(DateTime value) {
    return DateTime(value.year, value.month, value.day);
  }

  DateTime get _lastSelectableDate => DateTime(2100, 12, 31);

  DateTime _clampSelectableDate(
    DateTime value, {
    required DateTime minimum,
  }) {
    final date = _dateOnly(value);
    if (date.isBefore(minimum)) return minimum;
    if (date.isAfter(_lastSelectableDate)) return _lastSelectableDate;
    return date;
  }

  DateTime _defaultRecurringAnchor() {
    final controllerDate = DateTime.tryParse(GoalController.to.date.value);
    final today = _dateOnly(DateTime.now());
    return _clampSelectableDate(
      controllerDate ?? today.add(const Duration(days: 30)),
      minimum: today,
    );
  }

  void _showError(String title, String message, {Duration? duration}) {
    CommonUtils.showCommonToast(title, message, duration: duration);
  }

  Future<void> _pickDate() async {
    final selectedDate = DateTime.tryParse(GoalController.to.date.value);
    final today = _dateOnly(DateTime.now());
    final initial = selectedDate ?? today.add(const Duration(days: 30));
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: _clampSelectableDate(initial, minimum: today),
      firstDate: today,
      lastDate: _lastSelectableDate,
    );
    if (picked != null) {
      GoalController.to.setDate(DateTimeUtils.formatDateForInput(picked));
      if (mounted) setState(() => _targetDateError = null);
      _scheduleDraftSave();
    }
  }

  Future<void> _pickRecurrenceAnchorDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _recurrenceAnchorDate,
      firstDate: _dateOnly(DateTime.now()),
      lastDate: _lastSelectableDate,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _recurrenceAnchorDate = _dateOnly(picked);
      if (_recurrenceEndDate != null &&
          _recurrenceEndDate!.isBefore(_recurrenceAnchorDate)) {
        _recurrenceEndDate = _recurrenceAnchorDate;
      }
    });
    _scheduleDraftSave();
  }

  Future<void> _pickRecurrenceEndDate() async {
    final initial = _recurrenceEndDate ?? _oneYearAfter(_recurrenceAnchorDate);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(_recurrenceAnchorDate)
          ? _recurrenceAnchorDate
          : initial,
      firstDate: _recurrenceAnchorDate,
      lastDate: _lastSelectableDate,
    );
    if (picked == null || !mounted) return;
    setState(() => _recurrenceEndDate = _dateOnly(picked));
    _scheduleDraftSave();
  }

  void _selectGoalMode(GoalMode mode) {
    if (_goalMode == mode) return;
    setState(() {
      _goalMode = mode;
      if (mode == GoalMode.recurringObligation) _carryForward = true;
    });
    _scheduleDraftSave();
  }

  void _selectRecurrenceEndType(RecurrenceEndType type) {
    if (_recurrenceEndType == type) return;
    setState(() {
      _recurrenceEndType = type;
      if (type == RecurrenceEndType.endDate) {
        _recurrenceEndDate ??= _oneYearAfter(_recurrenceAnchorDate);
      }
      if (type == RecurrenceEndType.occurrenceCount &&
          _occurrenceCountController.text.trim().isEmpty) {
        _occurrenceCountController.text = '12';
      }
    });
    _scheduleDraftSave();
  }

  DateTime _oneYearAfter(DateTime date) {
    final lastDay = DateTime(date.year + 1, date.month + 1, 0).day;
    return _clampSelectableDate(
      DateTime(date.year + 1, date.month, date.day.clamp(1, lastDay)),
      minimum: date,
    );
  }

  Future<void> _createGoal() async {
    if (_isCreating.value) return; // Prevent double submission

    // A recovery notice must never cover the primary action, and this edit
    // revision invalidates any restore that is still waiting on storage.
    _draftEditRevision++;
    _dismissDraftRestoredNotice();

    if (!_formKey.currentState!.validate()) {
      _showError(
        'Invalid Input',
        'Please fill in all required fields',
      );
      return;
    }

    _isCreating.value = true;

    try {
      final amount = CompactAmountParser.parse(_amountController.text);
      if (amount == null || amount <= 0) {
        _showError(
          'Invalid Amount',
          'Please enter a valid positive amount',
        );
        return;
      }

      DateTime? targetDate;
      if (_goalMode == GoalMode.oneTime) {
        targetDate = DateTime.tryParse(GoalController.to.date.value);
        if (targetDate == null) {
          setState(
              () => _targetDateError = 'Choose a target date before saving');
          _showError('Invalid Date', 'Please select a valid target date');
          return;
        }
        if (_dateOnly(targetDate).isBefore(_dateOnly(DateTime.now()))) {
          setState(
              () => _targetDateError = 'Target date cannot be in the past');
          _showError('Invalid Date', 'Target date cannot be in the past');
          return;
        }
      } else if (_recurrenceAnchorDate.isBefore(_dateOnly(DateTime.now()))) {
        _showError(
          'Invalid First Date',
          'First due or contribution date cannot be in the past',
        );
        return;
      }

      final overallTarget =
          _goalMode == GoalMode.recurringContribution && _trackOverallTarget
              ? CompactAmountParser.parse(_overallTargetController.text)
              : null;
      final goal = _buildGoal(
        amount: amount,
        overallTarget: overallTarget,
        oneTimeTargetDate: targetDate,
      );
      final scheduleError = GoalScheduleService.validate(goal);
      if (scheduleError != null) {
        _showError('Check Schedule', scheduleError);
        return;
      }

      CommonUtils.printLog('GoalCreationScreen: Creating goal: ${goal.title}');
      await GoalController.to.addGoal(goal);
      await _draftStore.clear(
        profileKey: FormDraftStore.currentProfileKey(),
        type: FormDraftType.goalCreation,
      );
      _draftDirty = false;
      _draftCleared = true;

      CommonUtils.showCommonToast(
        'Success',
        'Goal created successfully',
      );

      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      CommonUtils.printLog('GoalCreationScreen: Error creating goal: $e');
      _showError(
        'Error',
        'Failed to create goal. Please try again.',
        duration: const Duration(seconds: 5),
      );
    } finally {
      // Also unlock after validation exits inside the try block.
      _isCreating.value = false;
    }
  }

  SavingsGoal _buildGoal({
    required double amount,
    required double? overallTarget,
    required DateTime? oneTimeTargetDate,
  }) {
    final recurring = _goalMode != GoalMode.oneTime;
    final count = _recurrenceEndType == RecurrenceEndType.occurrenceCount
        ? int.tryParse(_occurrenceCountController.text.trim())
        : null;
    final interval = int.tryParse(_intervalController.text.trim()) ?? 1;
    final storedTarget = recurring
        ? (_goalMode == GoalMode.recurringContribution && overallTarget != null
            ? overallTarget
            : amount)
        : amount;

    return SavingsGoal(
      title: _nameController.text.trim(),
      type:
          GoalController.to.selectedType.value?.name ?? GoalType.purchase.name,
      targetAmount: storedTarget,
      targetDate: recurring ? null : oneTimeTargetDate,
      priority:
          GoalController.to.selectedPriority.value?.name ?? Priority.low.name,
      goalMode: _goalMode.name,
      cycleTargetAmount: recurring ? amount : null,
      stepUpPercent:
          _goalMode == GoalMode.recurringContribution ? _stepUpPercent : null,
      stepUpIntervalMonths: _stepUpIntervalMonths,
      stepUpAnchorDate:
          _goalMode == GoalMode.recurringContribution && _stepUpPercent != null
              ? _recurrenceAnchorDate
              : null,
      overallTargetAmount:
          _goalMode == GoalMode.recurringContribution ? overallTarget : null,
      recurrenceFrequency: recurring ? _recurrenceFrequency.name : null,
      recurrenceInterval: recurring ? interval : 1,
      recurrenceAnchorDate: recurring ? _recurrenceAnchorDate : null,
      recurrenceEndType: recurring ? _recurrenceEndType.name : null,
      recurrenceEndDate:
          recurring && _recurrenceEndType == RecurrenceEndType.endDate
              ? _recurrenceEndDate
              : null,
      recurrenceCount:
          recurring && _recurrenceEndType == RecurrenceEndType.occurrenceCount
              ? count
              : null,
      fundingFrequency:
          recurring ? _fundingFrequency.name : FundingFrequency.manual.name,
      carryForward: recurring ? _carryForward : true,
      remindersMuted: recurring ? !_remindersEnabled : false,
      schemaVersion: 4,
    );
  }

  SavingsGoal _previewGoal() {
    final amount = CompactAmountParser.parse(_amountController.text) ?? 0;
    final overall = _trackOverallTarget
        ? CompactAmountParser.parse(_overallTargetController.text)
        : null;
    final oneTimeDate = DateTime.tryParse(GoalController.to.date.value);
    return _buildGoal(
      amount: amount,
      overallTarget: overall,
      oneTimeTargetDate: oneTimeDate,
    );
  }

  // Helper method to create a styled dropdown with DropdownButton2
  Widget _buildDropdown<T>({
    required String labelText,
    required List<T> items,
    required T? value,
    required Function(T?) onChanged,
    required String Function(T) itemToString,
    required String? Function(T?)? validator,
    required IconData icon,
    required String semanticsIdentifier,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Semantics(
      identifier: semanticsIdentifier,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButtonFormField<T>(
            key: ValueKey('$semanticsIdentifier-${value?.hashCode}'),
            initialValue: value,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: labelText,
              prefixIcon:
                  Icon(icon, color: colorScheme.primary.withValues(alpha: 0.7)),
              contentPadding:
                  const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(DesignTokens.radius),
              ),
            ),
            hint: Text(
              'Select $labelText',
              style: TextStyle(fontSize: 14, color: theme.hintColor),
            ),
            items: items
                .map((item) => DropdownMenuItem<T>(
                      value: item,
                      child: Text(
                        itemToString(item),
                        style: const TextStyle(fontSize: 14),
                      ),
                    ))
                .toList(),
            validator: validator,
            onChanged: onChanged,
            icon: Icon(
              Icons.arrow_drop_down_rounded,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            dropdownColor: theme.cardColor,
            borderRadius: BorderRadius.circular(DesignTokens.radius),
          ),
        ],
      ),
    );
  }

  Widget _buildGoalModeSelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'How does this goal work?',
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        const SizedBox(height: 8),
        _buildModeCard(
          mode: GoalMode.oneTime,
          icon: Icons.flag_outlined,
          title: 'Save once',
          description: 'Build one total amount by a target date.',
        ),
        const SizedBox(height: 8),
        _buildModeCard(
          mode: GoalMode.recurringContribution,
          icon: Icons.savings_outlined,
          title: 'Save regularly',
          description:
              'Set aside an amount every cycle, with an optional corpus.',
        ),
        const SizedBox(height: 8),
        _buildModeCard(
          mode: GoalMode.recurringObligation,
          icon: Icons.receipt_long_outlined,
          title: 'Prepare for recurring payment',
          description: 'Keep money ready for each EMI, rent, fee, or premium.',
        ),
      ],
    );
  }

  Widget _buildModeCard({
    required GoalMode mode,
    required IconData icon,
    required String title,
    required String description,
  }) {
    final theme = Theme.of(context);
    final interactionColors = InteractionStateColors.of(context);
    final selected = _goalMode == mode;
    return Semantics(
      identifier: 'goal-create-mode-${mode.name}',
      button: true,
      selected: selected,
      label: '$title. $description',
      onTap: () => _selectGoalMode(mode),
      child: ExcludeSemantics(
        child: Material(
          color: selected
              ? interactionColors.selectedBackground
              : interactionColors.unselectedBackground,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DesignTokens.radius),
            side: BorderSide(
              color: selected
                  ? interactionColors.selectedBorder
                  : interactionColors.unselectedBorder,
              width: selected ? 2 : 1,
            ),
          ),
          child: InkWell(
            onTap: () => _selectGoalMode(mode),
            borderRadius: BorderRadius.circular(DesignTokens.radius),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    icon,
                    color: selected
                        ? interactionColors.selectedForeground
                        : interactionColors.unselectedForeground,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: selected
                                ? interactionColors.selectedForeground
                                : interactionColors.unselectedForeground,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          description,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: selected
                                ? interactionColors.selectedSecondaryForeground
                                : interactionColors
                                    .unselectedSecondaryForeground,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.circle_outlined,
                    color: selected
                        ? interactionColors.selectedForeground
                        : interactionColors.unselectedBorder,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDateSelector({
    required String semanticsIdentifier,
    required String label,
    required DateTime? date,
    required VoidCallback onTap,
    String? errorText,
  }) {
    final theme = Theme.of(context);
    final formatted = date == null
        ? 'Choose target date'
        : DateTimeUtils.formatDateForInput(date);
    return Semantics(
      identifier: semanticsIdentifier,
      button: true,
      label: errorText == null ? label : '$label. $errorText',
      value: formatted,
      liveRegion: errorText != null,
      onTap: onTap,
      child: ExcludeSemantics(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: label,
              errorText: errorText,
              prefixIcon: Icon(
                Icons.calendar_today_rounded,
                color: theme.colorScheme.primary.withValues(alpha: 0.75),
              ),
              suffixIcon: const Icon(Icons.arrow_drop_down_circle_outlined),
            ),
            child: Text(formatted, style: theme.textTheme.bodyLarge),
          ),
        ),
      ),
    );
  }

  Widget _buildEndPolicySelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'When does it end?',
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: RecurrenceEndType.values.map((type) {
            final label = switch (type) {
              RecurrenceEndType.ongoing => 'Ongoing',
              RecurrenceEndType.occurrenceCount => 'Number of times',
              RecurrenceEndType.endDate => 'End date',
            };
            return Semantics(
              identifier: 'goal-create-end-policy-${type.name}',
              selected: _recurrenceEndType == type,
              child: ChoiceChip(
                label: Text(label),
                selected: _recurrenceEndType == type,
                onSelected: (_) => _selectRecurrenceEndType(type),
                materialTapTargetSize: MaterialTapTargetSize.padded,
              ),
            );
          }).toList(growable: false),
        ),
      ],
    );
  }

  Widget _buildRecurringFields(String currencySymbol) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Schedule',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 12),
        _buildDropdown<RecurrenceFrequency>(
          labelText: 'Frequency',
          items: RecurrenceFrequency.values,
          value: _recurrenceFrequency,
          onChanged: (value) {
            if (value == null) return;
            setState(() => _recurrenceFrequency = value);
            _scheduleDraftSave();
          },
          itemToString: GoalScheduleService.frequencyLabel,
          validator: (value) => value == null ? 'Select frequency' : null,
          icon: Icons.repeat_rounded,
          semanticsIdentifier: 'goal-create-frequency',
        ),
        const SizedBox(height: 12),
        RecurrenceIntervalField(
          controller: _intervalController,
          frequency: _recurrenceFrequency,
          semanticsIdentifier: 'goal-create-frequency-interval',
          fieldKey: const ValueKey('goal-create-frequency-interval'),
        ),
        const SizedBox(height: 16),
        _buildDateSelector(
          semanticsIdentifier: 'goal-create-start-date',
          label: _goalMode == GoalMode.recurringObligation
              ? 'First due date'
              : 'First contribution date',
          date: _recurrenceAnchorDate,
          onTap: _pickRecurrenceAnchorDate,
        ),
        const SizedBox(height: 20),
        _buildEndPolicySelector(),
        if (_recurrenceEndType == RecurrenceEndType.occurrenceCount) ...[
          const SizedBox(height: 12),
          Semantics(
            identifier: 'goal-create-occurrence-count',
            textField: true,
            child: TextFormField(
              key: const ValueKey('goal-create-occurrence-count'),
              controller: _occurrenceCountController,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(5),
              ],
              decoration: const InputDecoration(
                labelText: 'Number of times',
                hintText: 'e.g. 12 or 180',
              ),
              validator: (value) {
                final count = int.tryParse(value?.trim() ?? '');
                if (count == null || count < 1 || count > 10000) {
                  return 'Enter a number from 1 to 10,000';
                }
                return null;
              },
            ),
          ),
        ],
        if (_recurrenceEndType == RecurrenceEndType.endDate) ...[
          const SizedBox(height: 12),
          _buildDateSelector(
            semanticsIdentifier: 'goal-create-end-date',
            label: 'Schedule end date',
            date: _recurrenceEndDate ?? _recurrenceAnchorDate,
            onTap: _pickRecurrenceEndDate,
          ),
        ],
        if (_goalMode == GoalMode.recurringContribution) ...[
          GoalStepUpField(
            goal: _previewGoal(),
            currencySymbol: currencySymbol,
            onChanged: (percent, months) {
              setState(() {
                _stepUpPercent = percent;
                _stepUpIntervalMonths = months;
              });
              _scheduleDraftSave();
            },
          ),
          const SizedBox(height: 20),
          Semantics(
            identifier: 'goal-create-corpus-toggle',
            child: SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Also track an overall corpus'),
              subtitle: const Text(
                'Useful for a SIP, education fund, or long-term savings target.',
              ),
              value: _trackOverallTarget,
              onChanged: (value) {
                setState(() {
                  _trackOverallTarget = value;
                  if (!value) {
                    _overallTargetController.clear();
                  }
                });
                _scheduleDraftSave();
              },
            ),
          ),
          if (_trackOverallTarget) ...[
            const SizedBox(height: 8),
            Semantics(
              identifier: 'goal-create-corpus-amount',
              textField: true,
              child: TextFormField(
                key: const ValueKey('goal-create-corpus-amount'),
                controller: _overallTargetController,
                focusNode: _overallTargetFocusNode,
                keyboardType: TextInputType.text,
                autocorrect: false,
                enableSuggestions: false,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9a-zA-Z.,\s]')),
                  LengthLimitingTextInputFormatter(24),
                ],
                decoration: InputDecoration(
                  labelText: 'Overall corpus',
                  hintText: 'e.g. 10 L or 1 cr',
                  prefixText: '$currencySymbol ',
                ),
                validator: (value) {
                  final parsed = CompactAmountParser.parse(value ?? '');
                  if (parsed == null || parsed <= 0) {
                    return 'Enter a valid overall corpus';
                  }
                  if (parsed > CompactAmountParser.maximumAmount) {
                    return 'Amount too large';
                  }
                  final cycle =
                      CompactAmountParser.parse(_amountController.text) ?? 0;
                  if (parsed < cycle) {
                    return 'Corpus cannot be less than one contribution';
                  }
                  return null;
                },
              ),
            ),
            const SizedBox(height: DesignTokens.spacingS),
            CompactAmountFeedback(
              controller: _overallTargetController,
              semanticsIdentifier: 'goal-create-corpus-amount-feedback',
            ),
          ],
        ],
        const SizedBox(height: 20),
        _buildDropdown<FundingFrequency>(
          labelText: 'Funding guidance',
          items: FundingFrequency.values,
          value: _fundingFrequency,
          onChanged: (value) {
            if (value == null) return;
            setState(() => _fundingFrequency = value);
            _scheduleDraftSave();
          },
          itemToString: _fundingFrequencyLabel,
          validator: (value) =>
              value == null ? 'Select funding guidance' : null,
          icon: Icons.account_balance_wallet_outlined,
          semanticsIdentifier: 'goal-create-funding-frequency',
        ),
        const SizedBox(height: 8),
        Text(
          'This controls guidance only. GoalX never transfers money.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        if (_goalMode == GoalMode.recurringContribution)
          Semantics(
            identifier: 'goal-create-carry-forward',
            child: SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Carry extra funds forward'),
              subtitle: const Text(
                'Extra recorded funds can support the next cycle.',
              ),
              value: _carryForward,
              onChanged: (value) {
                setState(() => _carryForward = value);
                _scheduleDraftSave();
              },
            ),
          )
        else
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.account_balance_wallet_outlined),
            title: const Text('Unused reserve stays available'),
            subtitle: const Text(
              'After a payment is marked paid, any extra remains for the next cycle.',
            ),
          ),
        Semantics(
          identifier: 'goal-create-reminders-toggle',
          child: SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Due-date reminders'),
            subtitle: const Text('Get reminders for each upcoming cycle.'),
            value: _remindersEnabled,
            onChanged: (value) {
              setState(() => _remindersEnabled = value);
              _scheduleDraftSave();
            },
          ),
        ),
      ],
    );
  }

  String _fundingFrequencyLabel(FundingFrequency frequency) =>
      switch (frequency) {
        FundingFrequency.manual => 'Record manually',
        FundingFrequency.daily => 'Set aside daily',
        FundingFrequency.weekly => 'Set aside weekly',
        FundingFrequency.monthly => 'Set aside monthly',
      };

  String _goalTypeLabel(GoalType type) => switch (type) {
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

  Future<void> _handleBack() async {
    _dismissDraftRestoredNotice();
    await _flushDraft();
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currencySymbol =
        HomeController.to.selectedCurrency.value?.symbol ?? '\$';

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _dismissDraftRestoredNotice();
          unawaited(_flushDraft());
        }
      },
      child: Scaffold(
        backgroundColor: theme.scaffoldBackgroundColor,
        appBar: AppBar(
          title: const Text('Create New Goal'),
          backgroundColor: Colors.transparent,
          elevation: 0,
          leading: Semantics(
            identifier: 'goal-create-back',
            button: true,
            child: IconButton(
              tooltip: 'Back',
              icon: Icon(
                Icons.arrow_back_ios_new_rounded,
                color: theme.iconTheme.color,
              ),
              onPressed: _handleBack,
            ),
          ),
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: ResponsiveUtils.maxFormContentWidth,
              ),
              child: SingleChildScrollView(
                padding: ResponsiveUtils.getResponsivePadding(context),
                child: FadeTransition(
                  opacity: _fadeAnimation,
                  child: SlideTransition(
                    position: _slideAnimation,
                    child: ResponsiveFormLayout(
                      title: "Let's set a target.",
                      description:
                          "Define your financial goal and we'll help you achieve it.",
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Goal Name
                            Semantics(
                              identifier: 'goal-create-name',
                              textField: true,
                              child: TextFormField(
                                key: const ValueKey('goal-create-name'),
                                controller: _nameController,
                                focusNode: _nameFocusNode,
                                style: theme.textTheme.bodyLarge,
                                decoration: InputDecoration(
                                  labelText: 'Goal Name',
                                  hintText:
                                      'e.g., Home EMI, School fees, Vacation',
                                  prefixIcon: Icon(
                                    Icons.flag_rounded,
                                    color: theme.primaryColor
                                        .withValues(alpha: 0.7),
                                  ),
                                ),
                                textInputAction: TextInputAction.next,
                                onFieldSubmitted: (_) =>
                                    _amountFocusNode.requestFocus(),
                                onTapOutside: (_) =>
                                    FocusScope.of(context).unfocus(),
                                validator: (value) =>
                                    value == null || value.trim().isEmpty
                                        ? 'Please enter a name'
                                        : null,
                              ),
                            ),
                            const SizedBox(height: 20),

                            _buildGoalModeSelector(),
                            const SizedBox(height: 20),

                            // Amount
                            Semantics(
                              identifier: _goalMode == GoalMode.oneTime
                                  ? 'goal-create-target-amount'
                                  : 'goal-create-cycle-amount',
                              textField: true,
                              child: TextFormField(
                                key: ValueKey(
                                  _goalMode == GoalMode.oneTime
                                      ? 'goal-create-target-amount'
                                      : 'goal-create-cycle-amount',
                                ),
                                controller: _amountController,
                                focusNode: _amountFocusNode,
                                style: theme.textTheme.bodyLarge,
                                decoration: InputDecoration(
                                  labelText: switch (_goalMode) {
                                    GoalMode.oneTime => 'Target Amount',
                                    GoalMode.recurringContribution =>
                                      'Amount each cycle',
                                    GoalMode.recurringObligation =>
                                      'Amount due each cycle',
                                  },
                                  hintText: 'e.g., 50k, 1.2 lakh, 1.2 cr',
                                  prefixText: '$currencySymbol ',
                                ),
                                keyboardType: TextInputType.text,
                                textInputAction: TextInputAction.done,
                                autocorrect: false,
                                enableSuggestions: false,
                                onFieldSubmitted: (_) => _normalizeAmount(),
                                onTapOutside: (_) =>
                                    FocusScope.of(context).unfocus(),
                                inputFormatters: [
                                  FilteringTextInputFormatter.allow(
                                    RegExp(r'[0-9a-zA-Z.,\s]'),
                                  ),
                                  LengthLimitingTextInputFormatter(24),
                                ],
                                validator: (value) {
                                  if (value == null || value.isEmpty) {
                                    return 'Please enter an amount';
                                  }
                                  final parsed =
                                      CompactAmountParser.parse(value);
                                  if (parsed == null) {
                                    return 'Use a number or shorthand like 50k or 1.2 cr';
                                  }
                                  if (parsed <= 0) {
                                    return 'Amount must be greater than zero';
                                  }
                                  if (parsed >
                                      CompactAmountParser.maximumAmount) {
                                    return 'Amount too large';
                                  }
                                  return null;
                                },
                              ),
                            ),

                            const SizedBox(height: DesignTokens.spacingS),
                            CompactAmountFeedback(
                              controller: _amountController,
                              helperText: 'Try 50k, 1.2 L, or 1.2 cr',
                              semanticsIdentifier:
                                  'goal-create-amount-feedback',
                            ),
                            const SizedBox(height: 20),

                            // Goal Type
                            Obx(() => _buildDropdown<GoalType>(
                                  labelText: 'Category',
                                  items: GoalType.values,
                                  value: GoalController.to.selectedType.value,
                                  onChanged: (value) {
                                    GoalController.to.selectedType.value =
                                        value;
                                    _scheduleDraftSave();
                                  },
                                  itemToString: _goalTypeLabel,
                                  validator: (value) =>
                                      value == null ? 'Select category' : null,
                                  icon: Icons.category_rounded,
                                  semanticsIdentifier: 'goal-create-category',
                                )),
                            const SizedBox(height: 20),

                            // Priority
                            Obx(() => _buildDropdown<Priority>(
                                  labelText: 'Priority',
                                  items: Priority.values,
                                  value:
                                      GoalController.to.selectedPriority.value,
                                  onChanged: (value) {
                                    GoalController.to.selectedPriority.value =
                                        value;
                                    _scheduleDraftSave();
                                  },
                                  itemToString: (priority) =>
                                      CommonUtils.convertToTitleCase(
                                          priority.toString().split('.').last),
                                  validator: (value) =>
                                      value == null ? 'Select priority' : null,
                                  icon: Icons.low_priority_rounded,
                                  semanticsIdentifier: 'goal-create-priority',
                                )),
                            const SizedBox(height: 20),

                            if (_goalMode == GoalMode.oneTime)
                              Obx(
                                () => _buildDateSelector(
                                  semanticsIdentifier:
                                      'goal-create-target-date',
                                  label: 'Target Date',
                                  date: DateTime.tryParse(
                                    GoalController.to.date.value,
                                  ),
                                  errorText: _targetDateError,
                                  onTap: _pickDate,
                                ),
                              )
                            else
                              _buildRecurringFields(currencySymbol),
                            const SizedBox(height: 24),

                            GoalPlanSummary(
                              goal: _previewGoal(),
                              currencySymbol: currencySymbol,
                            ),
                            const SizedBox(height: 24),

                            // Submit Button
                            Obx(
                              () => Semantics(
                                identifier: 'goal-create-submit',
                                button: true,
                                enabled: !_isCreating.value,
                                child: SizedBox(
                                  width: double.infinity,
                                  height: 56,
                                  child: ElevatedButton(
                                    key: const ValueKey('goal-create-submit'),
                                    onPressed:
                                        _isCreating.value ? null : _createGoal,
                                    style: ElevatedButton.styleFrom(
                                      elevation: 8,
                                      shadowColor: theme.primaryColor
                                          .withValues(alpha: 0.4),
                                    ),
                                    child: _isCreating.value
                                        ? SizedBox(
                                            height: 24,
                                            width: 24,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2.5,
                                              color:
                                                  theme.colorScheme.onPrimary,
                                            ),
                                          )
                                        : const Text(
                                            'Create Goal',
                                            style: TextStyle(
                                              fontSize: 18,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
