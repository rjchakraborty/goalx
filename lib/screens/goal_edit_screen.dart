import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/compact_amount_feedback.dart';

class GoalEditScreen extends StatefulWidget {
  final SavingsGoal goal;

  const GoalEditScreen({Key? key, required this.goal}) : super(key: key);

  @override
  State<GoalEditScreen> createState() => _GoalEditScreenState();
}

class _GoalEditScreenState extends State<GoalEditScreen> {
  final _formKey = GlobalKey<FormState>();
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _amountController = TextEditingController();
  final FocusNode _amountFocusNode = FocusNode();
  final TextEditingController _dateController = TextEditingController();

  late DateTime _selectedDate;
  late double _originalAmount;
  late DateTime _originalDate;
  final _isFormChanged = false.obs;

  // Add observables for impact analysis
  final _newMonthlyRequired = 0.0.obs;
  final _originalMonthlyRequired = 0.0.obs;
  final _newMonthsLeft = 0.obs;
  final _originalMonthsLeft = 0.obs;

  final HomeController _homeController = HomeController.to;
  final GoalController _goalController = GoalController.to;

  @override
  void initState() {
    super.initState();
    _initializeControllers();
  }

  void _initializeControllers() {
    // Store original values for validation
    _originalAmount = widget.goal.targetAmount;
    _originalDate =
        widget.goal.targetDate ?? DateTime.now().add(const Duration(days: 30));
    _selectedDate = _originalDate;

    // Initialize text controllers
    _titleController.text = widget.goal.title ?? '';
    _amountController.text =
        CompactAmountParser.format(widget.goal.targetAmount);
    _dateController.text = DateTimeUtils.formatTargetDate(_originalDate);

    // Add listeners to detect changes
    _titleController.addListener(_checkFormChanged);
    _amountController.addListener(_checkFormChanged);

    // Calculate original monthly required
    _calculateOriginalMonthlyRequired();

    // Add listeners for impact analysis
    _amountController.addListener(_calculateImpactAnalysis);
    _amountFocusNode.addListener(() {
      if (!_amountFocusNode.hasFocus) _normalizeAmount();
    });
  }

  void _normalizeAmount() {
    final normalized = CompactAmountParser.normalize(_amountController.text);
    if (normalized == null || normalized == _amountController.text) return;
    _amountController.value = TextEditingValue(
      text: normalized,
      selection: TextSelection.collapsed(offset: normalized.length),
    );
  }

  void _checkFormChanged() {
    final titleChanged = _titleController.text != (widget.goal.title ?? '');
    final amountChanged = CompactAmountParser.parse(_amountController.text) !=
        widget.goal.targetAmount;
    final dateChanged = _selectedDate !=
        (widget.goal.targetDate ??
            DateTime.now().add(const Duration(days: 30)));

    _isFormChanged.value = titleChanged || amountChanged || dateChanged;

    // Update impact analysis when form changes
    _calculateImpactAnalysis();
  }

  void _calculateOriginalMonthlyRequired() {
    try {
      // Calculate months left for original goal
      final now = DateTime.now();
      final targetDate = _originalDate;

      if (targetDate.isAfter(now)) {
        int yearDiff = targetDate.year - now.year;
        int monthDiff = targetDate.month - now.month;
        int totalMonths = (yearDiff * 12) + monthDiff;

        if (now.day > targetDate.day) {
          totalMonths -= 1;
        }

        _originalMonthsLeft.value = totalMonths > 0 ? totalMonths : 1;

        // Calculate remaining amount (current progress from database)
        final currentAmount = _goalController.calculateGoalCurrentAmount(
            widget.goal.id, widget.goal.uuid);
        final remainingAmount = (widget.goal.targetAmount - currentAmount)
            .clamp(0.0, double.infinity);

        if (_originalMonthsLeft.value > 0 && remainingAmount > 0) {
          _originalMonthlyRequired.value =
              remainingAmount / _originalMonthsLeft.value;
        } else {
          _originalMonthlyRequired.value = 0.0;
        }
      } else {
        _originalMonthsLeft.value = 0;
        _originalMonthlyRequired.value = 0.0;
      }
    } catch (_) {
      // Handle case where controllers might not be ready yet
      CommonUtils.printLog('Original monthly requirement calculation failed.');
      _originalMonthsLeft.value = 0;
      _originalMonthlyRequired.value = 0.0;
    }
  }

  void _calculateImpactAnalysis() {
    try {
      final newAmount = CompactAmountParser.parse(_amountController.text);
      if (newAmount == null) {
        _newMonthlyRequired.value = 0.0;
        _newMonthsLeft.value = 0;
        return;
      }

      // Calculate months left for new target date
      final now = DateTime.now();
      final newTargetDate = _selectedDate;

      if (newTargetDate.isAfter(now)) {
        int yearDiff = newTargetDate.year - now.year;
        int monthDiff = newTargetDate.month - now.month;
        int totalMonths = (yearDiff * 12) + monthDiff;

        if (now.day > newTargetDate.day) {
          totalMonths -= 1;
        }

        _newMonthsLeft.value = totalMonths > 0 ? totalMonths : 1;

        // Calculate remaining amount with new target
        final currentAmount = _goalController.calculateGoalCurrentAmount(
            widget.goal.id, widget.goal.uuid);
        final remainingAmount =
            (newAmount - currentAmount).clamp(0.0, double.infinity);

        if (_newMonthsLeft.value > 0 && remainingAmount > 0) {
          _newMonthlyRequired.value = remainingAmount / _newMonthsLeft.value;
        } else {
          _newMonthlyRequired.value = 0.0;
        }
      } else {
        _newMonthsLeft.value = 0;
        _newMonthlyRequired.value = 0.0;
      }
    } catch (_) {
      // Handle case where controllers might not be ready yet
      CommonUtils.printLog('Goal impact calculation failed.');
      _newMonthlyRequired.value = 0.0;
      _newMonthsLeft.value = 0;
    }
  }

  Future<void> _selectDate(BuildContext context) async {
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime.now(),
      // The latest date is the original date, can't extend beyond that
      lastDate: _originalDate,
    );

    if (picked != null && picked != _selectedDate) {
      setState(() {
        _selectedDate = picked;
        _dateController.text = DateTimeUtils.formatTargetDate(_selectedDate);
        _checkFormChanged();
      });
    }
  }

  Future<void> _saveChanges() async {
    if (!_formKey.currentState!.validate()) {
      CommonUtils.showCommonToast(
        'Invalid Input',
        'Please check all fields',
      );
      return;
    }

    try {
      // Validate amount is positive
      final newAmount = CompactAmountParser.parse(_amountController.text);
      if (newAmount == null || newAmount <= 0) {
        CommonUtils.showCommonToast(
          'Invalid Amount',
          'Please enter a valid positive amount',
        );
        return;
      }

      // Keep the displayed goal unchanged until persistence succeeds.
      final candidate = SavingsGoal.fromJson(widget.goal.toJson())
        ..id = widget.goal.id
        ..currentAmount = widget.goal.currentAmount
        ..title = _titleController.text.trim()
        ..targetAmount = newAmount
        ..targetDate = _selectedDate;

      // Update the goal in database
      CommonUtils.printLog('GoalEditScreen: Updating goal ${candidate.uuid}');
      final result = await _goalController.updateGoal(candidate);
      widget.goal
        ..id = candidate.id
        ..title = candidate.title
        ..targetAmount = candidate.targetAmount
        ..targetDate = candidate.targetDate
        ..updated_at = candidate.updated_at;

      // Show success message
      CommonUtils.showCommonToast(
        result == GoalUpdateResult.refreshPending
            ? 'Saved on this device'
            : 'Success',
        result == GoalUpdateResult.refreshPending
            ? 'Goal list refresh is pending. Pull down on Goals to retry.'
            : 'Goal updated successfully',
      );

      // Return to previous screen with result
      // Use Navigator.pop for reliability in both normal use and integration tests
      CommonUtils.printLog(
          'GoalEditScreen: Calling Navigator.pop(result: true)');
      if (mounted) {
        Navigator.of(context).pop(true);
      }
      CommonUtils.printLog('GoalEditScreen: Navigator.pop completed');
    } catch (e) {
      CommonUtils.printLog('GoalEditScreen: Error updating goal: $e');
      CommonUtils.showCommonToast(
        'Error',
        'Failed to update goal: ${e.toString()}',
        duration: const Duration(seconds: 5),
      );
    }
  }

  @override
  void dispose() {
    _titleController.removeListener(_checkFormChanged);
    _amountController.removeListener(_checkFormChanged);
    _amountController.removeListener(_calculateImpactAnalysis);
    _titleController.dispose();
    _amountController.dispose();
    _amountFocusNode.dispose();
    _dateController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currencySymbol =
        _homeController.selectedCurrency.value?.symbol ?? '\$';

    return Scaffold(
      appBar: AppBar(
        title: Text('Edit Goal', style: TextStyleManager.headerStyle(context)),
        actions: [
          // Save button - enabled only if form has changed
          Obx(() => TextButton(
                onPressed: _isFormChanged.value ? _saveChanges : null,
                child: Text(
                  'SAVE',
                  style: TextStyle(
                    color: _isFormChanged.value
                        ? Theme.of(context).primaryColor
                        : Colors.grey,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              )),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ResponsiveUtils.maxFormContentWidth,
            ),
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Restrictions notice
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          borderRadius:
                              BorderRadius.circular(DesignTokens.radius),
                          border: Border.all(
                            color: Theme.of(context).colorScheme.outline,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.info_outline_rounded,
                                  size: 20,
                                  color:
                                      Theme.of(context).colorScheme.onSurface,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'Editing Restrictions',
                                  style: TextStyleManager.subtitleStyle(context)
                                      .copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '• You can change the goal name\n'
                              '• You can only increase the target amount\n'
                              '• You can only reduce the target date',
                              style:
                                  TextStyleManager.bodyStyle(context).copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurface
                                    .withOpacity(0.7),
                                height: 1.4,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 24),

                      // Title field
                      ExcludeSemantics(
                        child: Text(
                          'Goal Name',
                          style: TextStyleManager.labelStyle(context),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Semantics(
                        label: 'Goal Name',
                        child: TextFormField(
                          controller: _titleController,
                          decoration: InputDecoration(
                            hintText: 'Enter goal name',
                            border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(DesignTokens.radius),
                            ),
                          ),
                          validator: (value) {
                            if (value == null || value.trim().isEmpty) {
                              return 'Please enter a name for your goal';
                            }
                            return null;
                          },
                        ),
                      ),
                      const SizedBox(height: 16),

                      // Amount field - can only increase from original
                      ExcludeSemantics(
                        child: Text(
                          'Target Amount',
                          style: TextStyleManager.labelStyle(context),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Semantics(
                        label: 'Target Amount',
                        child: TextFormField(
                          controller: _amountController,
                          focusNode: _amountFocusNode,
                          decoration: InputDecoration(
                            hintText: 'e.g., 50k, 1.2 lakh, 1.2 cr',
                            prefixText: currencySymbol + ' ',
                            border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(DesignTokens.radius),
                            ),
                          ),
                          keyboardType: TextInputType.text,
                          textInputAction: TextInputAction.done,
                          autocorrect: false,
                          enableSuggestions: false,
                          onFieldSubmitted: (_) => _normalizeAmount(),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                                RegExp(r'[0-9a-zA-Z.,\s]')),
                            LengthLimitingTextInputFormatter(24),
                          ],
                          validator: (value) {
                            if (value == null || value.isEmpty) {
                              return 'Please enter a target amount';
                            }

                            final amount = CompactAmountParser.parse(value);
                            if (amount == null) {
                              return 'Use a number or shorthand like 50k or 1.2 cr';
                            }

                            if (amount < _originalAmount) {
                              return 'Amount cannot be less than original: $currencySymbol${_originalAmount.toStringAsFixed(2)}';
                            }

                            if (amount > CompactAmountParser.maximumAmount) {
                              return 'Amount too large';
                            }

                            return null;
                          },
                        ),
                      ),
                      const SizedBox(height: DesignTokens.spacingS),
                      CompactAmountFeedback(
                        controller: _amountController,
                        semanticsIdentifier: 'goal-edit-amount-feedback',
                      ),

                      const SizedBox(height: 4),
                      Text(
                        'Original amount: $currencySymbol${_originalAmount.toStringAsFixed(2)}',
                        style: TextStyleManager.captionStyle(context),
                      ),
                      const SizedBox(height: 16),

                      // Date field - can only reduce from original
                      ExcludeSemantics(
                        child: Text(
                          'Target Date',
                          style: TextStyleManager.labelStyle(context),
                        ),
                      ),
                      const SizedBox(height: 8),
                      InkWell(
                        onTap: () => _selectDate(context),
                        child: IgnorePointer(
                          child: Semantics(
                            label: 'Target Date',
                            child: TextFormField(
                              controller: _dateController,
                              decoration: InputDecoration(
                                hintText: 'Select target date',
                                suffixIcon:
                                    const Icon(Icons.calendar_today_rounded),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(
                                      DesignTokens.radius),
                                ),
                              ),
                              validator: (value) {
                                if (value == null || value.isEmpty) {
                                  return 'Please select a target date';
                                }
                                return null;
                              },
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Original date: ${DateTimeUtils.formatTargetDate(_originalDate)}',
                        style: TextStyleManager.captionStyle(context),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Note: You can only choose an earlier or the same target date',
                        style: TextStyleManager.captionStyle(context).copyWith(
                          color: Colors.orange[700],
                          fontStyle: FontStyle.italic,
                        ),
                      ),

                      const SizedBox(height: 24),

                      // Impact Analysis Section (only show if changes are made)
                      Obx(() => _isFormChanged.value
                          ? Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Theme.of(context).colorScheme.surface,
                                borderRadius:
                                    BorderRadius.circular(DesignTokens.radius),
                                border: Border.all(
                                  color: Theme.of(context).colorScheme.outline,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.analytics_outlined,
                                        size: 20,
                                        color: Theme.of(context).primaryColor,
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        'Impact Analysis',
                                        style: TextStyleManager.subtitleStyle(
                                                context)
                                            .copyWith(
                                          fontWeight: FontWeight.bold,
                                          color: Theme.of(context).primaryColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),

                                  // Original vs New comparison
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .surface,
                                            borderRadius: BorderRadius.circular(
                                                DesignTokens.radius),
                                            border: Border.all(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .outline,
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                'Current Plan',
                                                style:
                                                    TextStyleManager.labelStyle(
                                                            context)
                                                        .copyWith(
                                                  fontWeight: FontWeight.bold,
                                                  color: Theme.of(context)
                                                              .brightness ==
                                                          Brightness.dark
                                                      ? Colors.grey[300]
                                                      : Colors.grey[700],
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                'Monthly Required:',
                                                style: TextStyleManager
                                                    .captionStyle(context),
                                              ),
                                              Text(
                                                '${_homeController.selectedCurrency.value?.symbol ?? '\$'}${_originalMonthlyRequired.value.toStringAsFixed(2)}',
                                                style:
                                                    TextStyleManager.labelStyle(
                                                            context)
                                                        .copyWith(
                                                  fontWeight: FontWeight.bold,
                                                  color: Theme.of(context)
                                                              .brightness ==
                                                          Brightness.dark
                                                      ? Colors.grey[300]
                                                      : Colors.grey[700],
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                'Months Left: ${_originalMonthsLeft.value}',
                                                style: TextStyleManager
                                                    .captionStyle(context),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Icon(
                                        Icons.arrow_forward_rounded,
                                        color: Theme.of(context).primaryColor,
                                        size: 20,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .surface,
                                            borderRadius: BorderRadius.circular(
                                                DesignTokens.radius),
                                            border: Border.all(
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .outline),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                'Updated Plan',
                                                style:
                                                    TextStyleManager.labelStyle(
                                                            context)
                                                        .copyWith(
                                                  fontWeight: FontWeight.bold,
                                                  color: Theme.of(context)
                                                      .primaryColor,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                'Monthly Required:',
                                                style: TextStyleManager
                                                    .captionStyle(context),
                                              ),
                                              Text(
                                                '${_homeController.selectedCurrency.value?.symbol ?? '\$'}${_newMonthlyRequired.value.toStringAsFixed(2)}',
                                                style:
                                                    TextStyleManager.labelStyle(
                                                            context)
                                                        .copyWith(
                                                  fontWeight: FontWeight.bold,
                                                  color: Theme.of(context)
                                                      .primaryColor,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                'Months Left: ${_newMonthsLeft.value}',
                                                style: TextStyleManager
                                                    .captionStyle(context),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),

                                  const SizedBox(height: 12),

                                  // Impact indicator
                                  if (_originalMonthlyRequired.value > 0 &&
                                      _newMonthlyRequired.value > 0) ...[
                                    Container(
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .surface,
                                        borderRadius: BorderRadius.circular(
                                            DesignTokens.radius),
                                        border: Border.all(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .outline),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            _newMonthlyRequired.value >
                                                    _originalMonthlyRequired
                                                        .value
                                                ? Icons.trending_up_rounded
                                                : Icons.trending_down_rounded,
                                            size: 16,
                                            color: _newMonthlyRequired.value >
                                                    _originalMonthlyRequired
                                                        .value
                                                ? Colors.orange[800]
                                                : Colors.green[800],
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              _newMonthlyRequired.value >
                                                      _originalMonthlyRequired
                                                          .value
                                                  ? 'Monthly requirement will increase by ${_homeController.selectedCurrency.value?.symbol ?? '\$'}${(_newMonthlyRequired.value - _originalMonthlyRequired.value).toStringAsFixed(2)}'
                                                  : 'Monthly requirement will decrease by ${_homeController.selectedCurrency.value?.symbol ?? '\$'}${(_originalMonthlyRequired.value - _newMonthlyRequired.value).toStringAsFixed(2)}',
                                              style:
                                                  TextStyleManager.captionStyle(
                                                          context)
                                                      .copyWith(
                                                color: _newMonthlyRequired
                                                            .value >
                                                        _originalMonthlyRequired
                                                            .value
                                                    ? Colors.orange[800]
                                                    : Colors.green[800],
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            )
                          : const SizedBox.shrink()),

                      const SizedBox(height: 24),

                      // Save button - full width
                      Obx(() => SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              onPressed:
                                  _isFormChanged.value ? _saveChanges : null,
                              style: ElevatedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 16),
                                elevation: _isFormChanged.value ? 2 : 0,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                      DesignTokens.radius),
                                ),
                              ),
                              child: Text(
                                'SAVE CHANGES',
                                style: TextStyleManager.buttonStyle(context),
                              ),
                            ),
                          )),
                    ],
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
