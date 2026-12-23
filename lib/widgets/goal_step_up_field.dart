import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:intl/intl.dart';

/// Compact entry point; configuration stays in a separately reviewed sheet.
class GoalStepUpField extends StatelessWidget {
  const GoalStepUpField(
      {super.key,
      required this.goal,
      required this.currencySymbol,
      required this.onChanged,
      this.enabled = true});

  final SavingsGoal goal;
  final String currencySymbol;
  final void Function(double? percent, int months) onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) => ListTile(
        key: const ValueKey('goal-step-up-entry'),
        contentPadding: EdgeInsets.zero,
        enabled: enabled,
        leading: const Icon(Icons.trending_up_rounded),
        title: const Text('Increase saving amount'),
        subtitle: Text(goal.stepUpPercent == null
            ? 'Optional step-up · Off'
            : '${_percent(goal.stepUpPercent!)}% ${goal.stepUpIntervalMonths == 1 ? 'monthly' : 'yearly'} · Tap to edit'),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: !enabled
            ? null
            : () async {
                FocusScope.of(context).unfocus();
                final result = await showModalBottomSheet<(double?, int)>(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (_) =>
                      _StepUpSheet(goal: goal, currencySymbol: currencySymbol),
                );
                if (result != null) onChanged(result.$1, result.$2);
              },
      );
}

String _percent(double value) =>
    value.toString().replaceFirst(RegExp(r'\.0$'), '');

String stepUpPreview(SavingsGoal goal, String currencySymbol) {
  final anchor = goal.recurrenceAnchorDate;
  if (anchor == null || goal.effectiveCycleTarget <= 0) {
    return 'Enter a contribution amount and first date to see the preview.';
  }
  final next = GoalScheduleService.nextStepUpWindow(goal, anchor);
  if (next == null) {
    return goal.resolvedRecurrenceEndType == RecurrenceEndType.ongoing
        ? 'No further increase at currency precision or the supported amount limit.'
        : 'This plan ends before the next increase.';
  }
  final amount = NumberFormat.currency(
          locale: 'en_IN', symbol: currencySymbol, decimalDigits: 2)
      .format(GoalScheduleService.contributionTargetOn(goal, next.dueDate));
  return 'Your contribution becomes $amount for the cycle due ${DateFormat('d MMM yyyy').format(next.dueDate)}.';
}

class _StepUpSheet extends StatefulWidget {
  const _StepUpSheet({required this.goal, required this.currencySymbol});
  final SavingsGoal goal;
  final String currencySymbol;
  @override
  State<_StepUpSheet> createState() => _StepUpSheetState();
}

class _StepUpSheetState extends State<_StepUpSheet> {
  late final TextEditingController _percentController;
  late int _months;
  String? _error;

  @override
  void initState() {
    super.initState();
    _percentController =
        TextEditingController(text: _percent(widget.goal.stepUpPercent ?? 10));
    _months = widget.goal.stepUpIntervalMonths;
  }

  @override
  void dispose() {
    _percentController.dispose();
    super.dispose();
  }

  double? get _value => double.tryParse(_percentController.text);
  bool get _valid =>
      _value != null && _value!.isFinite && _value! >= .01 && _value! <= 100;

  @override
  Widget build(BuildContext context) {
    final preview = SavingsGoal.fromJson(widget.goal.toJson())
      ..stepUpPercent = _value
      ..stepUpIntervalMonths = _months;
    final anchor = widget.goal.recurrenceAnchorDate;
    if (anchor != null &&
        (widget.goal.stepUpPercent == null ||
            _value != widget.goal.stepUpPercent ||
            _months != widget.goal.stepUpIntervalMonths)) {
      preview
        ..cycleTargetAmount =
            GoalScheduleService.contributionTargetOn(widget.goal, anchor)
        ..stepUpAnchorDate = anchor;
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
          DesignTokens.spacingM,
          DesignTokens.spacingM,
          DesignTokens.spacingM,
          MediaQuery.viewInsetsOf(context).bottom + DesignTokens.spacingM),
      child: SingleChildScrollView(
          child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Increase saving amount',
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: DesignTokens.spacingS),
          const Text(
              'Grow your planned contribution as your income grows. Your overall goal target stays the same.'),
          const SizedBox(height: DesignTokens.spacingM),
          TextField(
            key: const ValueKey('goal-step-up-percent'),
            controller: _percentController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              LengthLimitingTextInputFormatter(6)
            ],
            decoration: InputDecoration(
                labelText: 'Increase by',
                suffixText: '%',
                helperText: '0.01% to 100%',
                errorText: _error),
            onChanged: (_) => setState(() => _error = null),
          ),
          const SizedBox(height: DesignTokens.spacingS),
          Wrap(spacing: DesignTokens.spacingS, children: [
            for (final value in [5, 10, 15])
              ChoiceChip(
                  label: Text('$value%'),
                  selected: _value == value,
                  onSelected: (_) => setState(() {
                        _percentController.text = '$value';
                        _error = null;
                      })),
          ]),
          const SizedBox(height: DesignTokens.spacingM),
          const Text('Increase after every'),
          Wrap(spacing: DesignTokens.spacingS, children: [
            ChoiceChip(
                label: const Text('Year'),
                selected: _months == 12,
                onSelected: (_) => setState(() => _months = 12)),
            ChoiceChip(
                label: const Text('Month'),
                selected: _months == 1,
                onSelected: (_) => setState(() => _months = 1)),
          ]),
          const SizedBox(height: DesignTokens.spacingM),
          if (_valid)
            Text(stepUpPreview(preview, widget.currencySymbol),
                key: const ValueKey('goal-step-up-preview')),
          const SizedBox(height: DesignTokens.spacingS),
          const Text(
              'Each increase builds on the previous amount, rounded to two decimals. You still record savings manually; no money moves automatically.'),
          const SizedBox(height: DesignTokens.spacingM),
          SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('goal-step-up-save'),
                onPressed: () {
                  if (!_valid) {
                    setState(
                        () => _error = 'Enter a percentage from 0.01 to 100.');
                    return;
                  }
                  Navigator.of(context).pop((_value, _months));
                },
                child: Text(widget.goal.stepUpPercent == null
                    ? 'Enable step-up'
                    : 'Save step-up'),
              )),
          if (widget.goal.stepUpPercent != null)
            SizedBox(
                width: double.infinity,
                child: TextButton(
                  key: const ValueKey('goal-step-up-remove'),
                  onPressed: () => Navigator.of(context).pop((null, 12)),
                  child: const Text('Turn off step-up'),
                )),
          SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              )),
        ],
      )),
    );
  }
}
