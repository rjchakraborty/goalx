import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/services/chatbot_action_executor.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/services/reviewed_goal_update.dart';
import 'package:goal_x/services/reviewed_preference_update.dart';
import 'package:goal_x/services/reviewed_record_update.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:collection/collection.dart';

class ActionReviewBottomSheet extends StatefulWidget {
  const ActionReviewBottomSheet({
    super.key,
    required this.actions,
    required this.onApply,
    this.rawActionIndices,
    this.goalUpdates = const {},
    this.preferenceUpdates = const {},
    this.recordUpdates = const {},
    this.alreadyAppliedActionIndices = const {},
  }) : assert(rawActionIndices == null ||
            rawActionIndices.length == actions.length);

  final List<ChatbotAction> actions;
  final Future<ChatbotActionExecutionResult> Function() onApply;
  final List<int>? rawActionIndices;
  final Map<int, ReviewedGoalUpdate> goalUpdates;
  final Map<int, ReviewedPreferenceUpdate> preferenceUpdates;
  final Map<int, ReviewedRecordUpdate> recordUpdates;
  final Set<int> alreadyAppliedActionIndices;

  @override
  State<ActionReviewBottomSheet> createState() =>
      _ActionReviewBottomSheetState();
}

class _ActionReviewBottomSheetState extends State<ActionReviewBottomSheet> {
  bool _isApplying = false;
  bool _outcomeUnknown = false;
  ChatbotActionExecutionResult? _result;

  Map? _outcome(int position) {
    final rawIndex = widget.rawActionIndices?[position] ?? position;
    final outcomes = _result?.details?['outcomes'];
    if (outcomes is List) {
      for (final outcome in outcomes) {
        if (outcome is Map && outcome['rawActionIndex'] == rawIndex) {
          return outcome;
        }
      }
    }
    return widget.alreadyAppliedActionIndices.contains(rawIndex)
        ? {'rawActionIndex': rawIndex, 'state': 'committed'}
        : null;
  }

  bool get _needsRecovery =>
      _outcomeUnknown ||
      (_result != null &&
          List.generate(widget.actions.length, _outcome)
              .any((outcome) => outcome == null)) ||
      List.generate(widget.actions.length, _outcome).any((outcome) =>
          outcome?['state'] == 'uncertain' ||
          outcome?['state'] == 'invalidated' ||
          (outcome?['state'] == 'prepared' &&
              outcome?['attemptStarted'] == true));

  int get _appliedCount => List.generate(widget.actions.length, _outcome)
      .where((outcome) => outcome?['state'] == 'committed')
      .length;

  bool get _hasUnreviewedGoalUpdate {
    for (var position = 0; position < widget.actions.length; position++) {
      final action = widget.actions[position];
      final rawIndex = widget.rawActionIndices?[position] ?? position;
      if (isReviewedRecordAction(action) &&
          _outcome(position)?['state'] != 'committed' &&
          widget.recordUpdates[rawIndex]?.actionHash !=
              ReviewedActionReceiptStore.hashAction(action)) {
        return true;
      }
      if (action.type == ChatbotActionType.updatePreferences &&
          _outcome(position)?['state'] != 'committed' &&
          widget.preferenceUpdates[rawIndex]?.actionHash !=
              ReviewedActionReceiptStore.hashAction(action)) {
        return true;
      }
      if (action.type == ChatbotActionType.updateGoal &&
          _outcome(position)?['state'] != 'committed' &&
          widget.goalUpdates[rawIndex]?.actionHash !=
              ReviewedActionReceiptStore.hashAction(action)) {
        return true;
      }
    }
    return false;
  }

  String _status(Map? outcome) => switch (outcome?['state']) {
        null => 'Not verified',
        'committed' => 'Applied',
        'uncertain' => 'Needs recovery',
        'invalidated' => 'New review required',
        'prepared' when outcome?['attemptStarted'] == true => 'Needs recovery',
        _ => 'Not applied',
      };

  String get _applyLabel => _result?.success == true
      ? 'Applied'
      : _appliedCount == widget.actions.length
          ? 'Finish saving review'
          : _appliedCount > 0
              ? 'Retry remaining'
              : _result != null
                  ? 'Try again'
                  : 'Apply';

  IconData _iconForAction(ChatbotActionType type) {
    switch (type) {
      case ChatbotActionType.updateAccount:
        return Icons.account_balance_wallet_outlined;
      case ChatbotActionType.deleteTransaction:
        return Icons.delete_outline;
      case ChatbotActionType.updatePreferences:
        return Icons.settings_outlined;
      case ChatbotActionType.updateGoal:
        return Icons.edit_rounded;
      case ChatbotActionType.createGoal:
        return Icons.flag_rounded;
      case ChatbotActionType.addTransaction:
        return Icons.add_circle_outline_rounded;
      case ChatbotActionType.updateTransaction:
        return Icons.edit_rounded;
      case ChatbotActionType.createAccount:
        return Icons.account_balance_wallet_rounded;
    }
  }

  String _titleForAction(ChatbotAction action) {
    // Generated titles cannot override the kind that will actually execute.
    return action.reviewLabel;
  }

  String _subtitleForAction(ChatbotAction action) {
    final payload = action.payload;

    String money(num? value) {
      if (value == null) return '';
      final symbol = Get.isRegistered<HomeController>()
          ? HomeController.to.selectedCurrency.value?.symbol ?? '\$'
          : '\$';
      // Review must disclose the proposed value, without currency rounding.
      return '$symbol${value.toString().replaceFirst(RegExp(r'\.0$'), '')}';
    }

    switch (action.type) {
      case ChatbotActionType.updateAccount:
      case ChatbotActionType.deleteTransaction:
        final update = widget.recordUpdates.values.firstWhereOrNull((value) =>
            value.actionHash == ReviewedActionReceiptStore.hashAction(action));
        if (update == null)
          return 'Current records must be reviewed before applying.';
        final before = update.plan['accountBefore'] as Map;
        if (action.type == ChatbotActionType.deleteTransaction) {
          final transaction = update.plan['transactionBefore'] as Map;
          final balance = (before['currentBalance'] as num).toDouble();
          final amount = (transaction['amount'] as num).toDouble();
          final after = LedgerMath.reverseFromAccountBalance(
              balance: balance,
              transactionType: transaction['transactionType'] as String,
              amount: amount,
              schemaVersion: transaction['schemaVersion'] as int);
          return '${before['name']} · ${(update.plan['goalBefore'] as Map)['title']}\n'
              'Remove ${transaction['transactionType']} ${money(amount)} dated ${transaction['date']}.\n'
              'Recorded account balance: ${money(balance)} → ${money(after)}.\n'
              'Its effect on saved goal progress will be reversed once. No real money moves.';
        }
        final after = update.plan['accountAfter'] as Map;
        final rows = <String>[before['name'].toString()];
        const labels = {
          'name': 'Name',
          'accountType': 'Account type',
          'note': 'Notes'
        };
        for (final key in ['name', 'accountType', 'note']) {
          if (before[key] != after[key]) {
            final oldValue = key == 'accountType'
                ? _accountTypeLabel(before[key]?.toString())
                : '${before[key] ?? ''}';
            final newValue = key == 'accountType'
                ? _accountTypeLabel(after[key]?.toString())
                : '${after[key] ?? ''}';
            rows.add('${labels[key]}: $oldValue → $newValue');
          }
        }
        if (before['archived'] != after['archived']) {
          rows.add(after['archived'] == true
              ? 'Archive account; activity is preserved.'
              : 'Restore account to active use.');
        }
        if (after['deletedAt'] != null)
          rows.add('Remove this account. It has no linked activity.');
        rows.add(
            'Recorded balance remains ${money(before['currentBalance'] as num)}.');
        return rows.join('\n');
      case ChatbotActionType.updatePreferences:
        final update = widget.preferenceUpdates.values.firstWhereOrNull(
            (value) =>
                value.actionHash ==
                ReviewedActionReceiptStore.hashAction(action));
        if (update == null)
          return 'Current settings must be reviewed before applying.';
        final before = update.before, after = update.after;
        String label(String key, dynamic value) {
          if (key == 'selected_currency') {
            return value == null
                ? 'Not configured'
                : (jsonDecode(value as String) as Map)['name'].toString();
          }
          final enabledByDefault =
              key == 'notifications_goal_reminders_enabled' ||
                  key == 'notifications_milestones_enabled';
          return (value ?? enabledByDefault) == true ? 'On' : 'Off';
        }
        const labels = {
          'selected_currency': 'Display currency',
          'ai_suggestions_enabled': 'Smart suggestions',
          'notifications_enabled': 'Notifications',
          'notifications_goal_reminders_enabled': 'Goal reminders',
          'notifications_milestones_enabled': 'Milestone alerts'
        };
        final rows = [
          for (final key in after.keys)
            if (label(key, before[key]) != label(key, after[key]))
              '${labels[key]}: ${label(key, before[key])} → ${label(key, after[key])}'
        ];
        rows.add('These settings apply only to this device.');
        if (after['selected_currency'] != before['selected_currency']) {
          rows.add('Amounts are not converted.');
        }
        if (ReviewedPreferencePatch(action.payload)
            .values
            .keys
            .any((key) => key.endsWith('Enabled'))) {
          rows.add('Reminders also require device permission.');
        }
        return rows.isEmpty ? 'These settings already match.' : rows.join('\n');
      case ChatbotActionType.updateGoal:
        final update = widget.goalUpdates.values.firstWhereOrNull((value) =>
            value.actionHash == ReviewedActionReceiptStore.hashAction(action));
        if (update == null) {
          return 'Current goal records must be reviewed before applying.';
        }
        final before = update.before, after = update.after;
        String date(DateTime? value) => value == null
            ? 'No date'
            : '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
        String rule(double? percent, int months) => percent == null
            ? 'Off'
            : '$percent% every ${months == 1 ? 'month' : 'year'}';
        final changes = <String>[];
        if (before.archived != after.archived) {
          changes.add(after.archived
              ? 'Archive goal; saved activity and balances are preserved.'
              : 'Restore goal to active use; saved activity is preserved.');
        }
        if (after.deletedAt != null) {
          changes.add(
              'Remove this goal and its schedule. It has no linked activity; account balances are unchanged.');
        }
        void changed(String label, Object? oldValue, Object? newValue) {
          if (oldValue != newValue) {
            changes.add('$label: $oldValue → $newValue');
          }
        }

        changed(
            'Category', _goalCategory(before.type), _goalCategory(after.type));
        changed(
            'Priority', _humanize(before.priority), _humanize(after.priority));
        changed('Goal reminders', before.remindersMuted ? 'Off' : 'On',
            after.remindersMuted ? 'Off' : 'On');
        if (!before.isRecurring) {
          changed('Title', before.title, after.title);
          changed('Target', money(before.targetAmount), money(after.targetAmount));
          changed('Target date', date(before.targetDate), date(after.targetDate));
          return [before.title, ...changes].join('\n');
        }
        changed('Funding', _fundingLabel(before.fundingFrequency),
            _fundingLabel(after.fundingFrequency));
        changed(
            'Overall savings target',
            before.overallTargetAmount == null
                ? 'None'
                : money(before.overallTargetAmount),
            after.overallTargetAmount == null
                ? 'None'
                : money(after.overallTargetAmount));
        changed(
            'Extra savings carry forward',
            before.carryForward ? 'On' : 'Off',
            after.carryForward ? 'On' : 'Off');
        final oldFrequency = GoalScheduleService.frequencyLabel(
            before.resolvedRecurrenceFrequency,
            interval: before.recurrenceInterval);
        final newFrequency = GoalScheduleService.frequencyLabel(
            after.resolvedRecurrenceFrequency,
            interval: after.recurrenceInterval);
        String ending(SavingsGoal goal) => goal.recurrenceCount != null
            ? '${goal.recurrenceCount} contributions in this schedule'
            : goal.recurrenceEndDate != null
                ? 'Ends ${date(goal.recurrenceEndDate)}'
                : 'Ongoing';
        changed('Schedule ending', ending(before), ending(after));
        final asOf = DateTime.parse(update.plan['asOf'] as String);
        final currentDue =
            GoalScheduleService.currentWindow(before, asOf)?.dueDate ?? asOf;
        final boundary = after.recurrenceAnchorDate!;
        final nextIncrease = GoalScheduleService.nextStepUpWindow(
            after, boundary.isAfter(asOf) ? boundary : asOf);
        return '${before.title == after.title ? after.title : '${before.title} → ${after.title}'}\n'
            'Current contribution ${money(GoalScheduleService.contributionTargetOn(before, currentDue))}\n'
            'Proposed contribution ${money(GoalScheduleService.contributionTargetOn(after, boundary))}\n'
            '${oldFrequency == newFrequency ? newFrequency : 'Frequency: $oldFrequency → $newFrequency'}\n'
            'Annual/monthly increase: ${rule(before.stepUpPercent, before.stepUpIntervalMonths)} → ${rule(after.stepUpPercent, after.stepUpIntervalMonths)}\n'
            '${after.scheduleVersion == before.scheduleVersion ? 'Schedule unchanged' : 'Starts ${date(boundary)}'}\n'
            '${after.recurrenceCount == null ? after.recurrenceEndDate == null ? 'Ongoing' : 'Ends ${date(after.recurrenceEndDate)}' : '${after.recurrenceCount} contributions in this schedule'}'
            '${nextIncrease == null ? '' : '\nNext increase ${date(nextIncrease.dueDate)}'}'
            '${changes.isEmpty ? '' : '\n${changes.join('\n')}'}';
      case ChatbotActionType.createGoal:
        final title = (payload['title'] ?? '').toString().trim();
        final mode = (payload['goalMode'] ?? 'oneTime').toString();
        final amt = mode == 'oneTime'
            ? payload['targetAmount']
            : payload['cycleTargetAmount'];
        final targetAmount = (amt is num) ? money(amt) : '';
        final date = (payload['targetDate'] ?? '').toString().trim();
        final parts = <String>[];
        if (title.isNotEmpty) parts.add(title);
        if (mode == 'oneTime') {
          if (targetAmount.isNotEmpty) parts.add('Target $targetAmount');
          if (date.isNotEmpty) parts.add(date);
        } else {
          final isPayment = mode == 'recurringObligation';
          parts.add(isPayment ? 'Recurring payment' : 'Recurring saving');
          if (targetAmount.isNotEmpty) {
            parts.add(isPayment
                ? '$targetAmount due each cycle'
                : 'Save $targetAmount each cycle');
          }
          if (!isPayment) {
            final overall = payload['overallTargetAmount'];
            if (overall is num) parts.add('Overall corpus ${money(overall)}');
            final percent = payload['stepUpPercent'];
            if (percent is num) {
              parts.add(
                  'Increase saving amount by $percent% every ${payload['stepUpIntervalMonths'] == 1 ? 'month' : 'year'}; recorded manually');
            }
          }
          final frequency = (payload['recurrenceFrequency'] ?? '').toString();
          final intervalValue = payload['recurrenceInterval'];
          final interval = intervalValue is num
              ? intervalValue.toInt()
              : int.tryParse(intervalValue?.toString() ?? '') ?? 1;
          if (frequency.isNotEmpty) {
            parts.add(_recurrenceLabel(frequency, interval));
          }
          final anchor =
              (payload['recurrenceAnchorDate'] ?? '').toString().trim();
          if (anchor.isNotEmpty) parts.add('First $anchor');
          final count = payload['recurrenceCount'];
          final endDate =
              (payload['recurrenceEndDate'] ?? '').toString().trim();
          final endType = (payload['recurrenceEndType'] ?? '').toString();
          if (endType == 'occurrenceCount' && count is num) {
            parts.add('${count.toInt()} times');
          } else if (endType == 'endDate' && endDate.isNotEmpty) {
            parts.add('Until $endDate');
          } else if (endType == 'ongoing') {
            parts.add('Ongoing');
          }
          final funding = (payload['fundingFrequency'] ?? '').toString();
          if (funding.isNotEmpty) {
            parts.add('Funding: ${_fundingLabel(funding)}');
          }
          if (isPayment) {
            parts.add('Unused reserve stays available');
          } else {
            parts.add(payload['carryForward'] == false
                ? 'Extra savings do not carry forward'
                : 'Extra savings carry forward');
          }
          parts.add(payload['remindersEnabled'] == true
              ? 'Due-date reminders on'
              : 'Due-date reminders off');
        }
        return parts.isEmpty
            ? 'Creates a new savings goal.'
            : parts.join(' • ');

      case ChatbotActionType.addTransaction:
        final amt = payload['amount'];
        final amount = (amt is num) ? money(amt) : '';
        final type = (payload['type'] ?? '').toString().trim();
        final goalTitle = (payload['goalTitle'] ?? '').toString().trim();
        final accountName = (payload['accountName'] ?? '').toString().trim();
        final parts = <String>[];
        if (amount.isNotEmpty) parts.add(amount);
        if (type.isNotEmpty) parts.add(type);
        if (goalTitle.isNotEmpty) parts.add(goalTitle);
        if (accountName.isNotEmpty) parts.add(accountName);
        return parts.isEmpty ? 'Adds a transaction.' : parts.join(' • ');

      case ChatbotActionType.updateTransaction:
        if (isReviewedRecordAction(action)) {
          final update = widget.recordUpdates.values.firstWhereOrNull((value) =>
              value.actionHash ==
              ReviewedActionReceiptStore.hashAction(action));
          if (update == null)
            return 'Current activity must be reviewed before applying.';
          final before = update.plan['transactionBefore'] as Map;
          final after = update.plan['resolvedPayload'] as Map;
          final rows = <String>[
            '${(update.plan['accountBefore'] as Map)['name']} · '
                '${(update.plan['goalBefore'] as Map)['title']}',
          ];
          for (final key in (action.payload['patch'] as Map).keys) {
            final oldValue = before[key == 'type' ? 'transactionType' : key];
            final newValue = after[key];
            rows.add(key == 'amount'
                ? 'Amount: ${money(oldValue as num)} → ${money(newValue as num)}'
                : '$key: ${oldValue ?? ''} → ${newValue ?? ''}');
          }
          rows.add(
              'Recorded balances and goal progress will be adjusted once. No real money moves.');
          return rows.join('\n');
        }
        final uuid = (payload['transactionUuid'] ?? '').toString().trim();
        final amt = payload['amount'];
        final amount = (amt is num) ? money(amt) : '';
        final type = (payload['type'] ?? '').toString().trim();
        final parts = <String>[];
        if (uuid.isNotEmpty) parts.add('ID $uuid');
        if (amount.isNotEmpty) parts.add(amount);
        if (type.isNotEmpty) parts.add(type);
        return parts.isEmpty ? 'Updates a transaction.' : parts.join(' • ');

      case ChatbotActionType.createAccount:
        final name = (payload['name'] ?? '').toString().trim();
        final type = (payload['type'] ?? '').toString().trim();
        final bal = payload['balance'] ?? payload['initialBalance'];
        final balance = (bal is num) ? money(bal) : '';
        final parts = <String>[];
        if (name.isNotEmpty) parts.add(name);
        if (type.isNotEmpty) parts.add(_accountTypeLabel(type));
        if (balance.isNotEmpty) parts.add('Balance $balance');
        return parts.isEmpty ? 'Creates a new account.' : parts.join(' • ');
    }
  }

  String _accountTypeLabel(String? value) => switch (value) {
        'bankSavings' => 'Bank account',
        'fixedDeposit' => 'Fixed deposit',
        'mutualFund' => 'Mutual fund',
        'piggyBank' => 'Cash / Piggy bank',
        _ => _humanize(value),
      };

  String _humanize(String? value) {
    if (value == null || value.isEmpty) return 'Not set';
    final spaced = value.replaceAllMapped(
      RegExp(r'([a-z])([A-Z])'),
      (match) => '${match.group(1)} ${match.group(2)}',
    );
    return '${spaced[0].toUpperCase()}${spaced.substring(1)}';
  }

  String _goalCategory(String? value) => switch (value) {
        'emergency' => 'Emergency fund',
        'purchase' => 'Purchase',
        'loanPrepayment' => 'Loan / EMI',
        'investment' => 'Investment',
        'housing' => 'Rent & household',
        'education' => 'School & education',
        'insurance' => 'Insurance premium',
        'healthcare' => 'Healthcare',
        _ => _humanize(value),
      };

  String _recurrenceLabel(String frequency, int interval) {
    if (interval <= 1) return _humanize(frequency);
    final unit = switch (frequency) {
      'daily' => 'days',
      'weekly' => 'weeks',
      'monthly' => 'months',
      'quarterly' => 'quarters',
      'halfYearly' => 'half-years',
      'yearly' => 'years',
      _ => '${_humanize(frequency).toLowerCase()} periods',
    };
    return 'Every $interval $unit';
  }

  String _fundingLabel(String frequency) => switch (frequency) {
        'manual' => 'record manually',
        'daily' => 'daily',
        'weekly' => 'weekly',
        'monthly' => 'monthly / salary day',
        _ => _humanize(frequency).toLowerCase(),
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return PopScope(
      canPop: !_isApplying,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Review & Apply',
                  style: TextStyleManager.titleStyle(context)),
              if (widget.alreadyAppliedActionIndices.isNotEmpty)
                Text(
                    '${widget.alreadyAppliedActionIndices.length} '
                    '${widget.alreadyAppliedActionIndices.length == 1 ? 'change' : 'changes'} already saved',
                    style: TextStyleManager.bodyStyle(context)),
              const SizedBox(height: 6),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                          _result?.message ??
                              'Sara is proposing these GoalX record changes. Nothing will be applied until you confirm.',
                          style: TextStyleManager.bodyStyle(context)),
                      if (_result != null) ...[
                        const SizedBox(height: 8),
                        Semantics(
                            liveRegion: true,
                            child: Text(
                                _outcomeUnknown ||
                                        List.generate(
                                                widget.actions.length, _outcome)
                                            .any((outcome) => outcome == null)
                                    ? '$_appliedCount confirmed applied; remaining outcomes not verified.'
                                    : '$_appliedCount of ${widget.actions.length} changes applied.',
                                style:
                                    TextStyleManager.subtitleStyle(context))),
                      ],
                      const SizedBox(height: 12),
                      for (var position = 0;
                          position < widget.actions.length;
                          position++)
                        Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: Icon(
                                _iconForAction(widget.actions[position].type),
                                color: theme.colorScheme.primary),
                            title: Text(
                                _titleForAction(widget.actions[position]),
                                style: TextStyleManager.subtitleStyle(context)),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                    widget.alreadyAppliedActionIndices.contains(
                                            widget.rawActionIndices?[
                                                    position] ??
                                                position)
                                        ? 'Already saved'
                                        : _subtitleForAction(
                                            widget.actions[position]),
                                    style: TextStyleManager.bodyStyle(context)),
                                if (_result != null ||
                                    widget.alreadyAppliedActionIndices.contains(
                                        widget.rawActionIndices?[position] ??
                                            position)) ...[
                                  const SizedBox(height: 6),
                                  Semantics(
                                      identifier:
                                          'action-review-status-${widget.rawActionIndices?[position] ?? position}',
                                      liveRegion: true,
                                      child: Text(_status(_outcome(position)),
                                          style: TextStyleManager.subtitleStyle(
                                              context))),
                                ],
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _isApplying ? null : () => Get.back(),
                      child: Text(_result == null ? 'Cancel' : 'Close'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Semantics(
                      identifier: 'action-review-apply',
                      button: true,
                      child: ElevatedButton(
                        onPressed: _isApplying ||
                                _hasUnreviewedGoalUpdate ||
                                _needsRecovery ||
                                _result?.success == true
                            ? null
                            : () async {
                                final reviewRoute = ModalRoute.of(context);
                                final navigator = Navigator.of(context);
                                setState(() => _isApplying = true);
                                try {
                                  final result = await widget.onApply();
                                  if (mounted) {
                                    setState(() => _result = result);
                                    // Native ingress can add another route while
                                    // saving. Close only this completed review.
                                    if (result.success &&
                                        reviewRoute is PopupRoute &&
                                        reviewRoute.isActive) {
                                      if (reviewRoute.isCurrent) {
                                        navigator.pop();
                                      } else {
                                        navigator.removeRoute(reviewRoute);
                                      }
                                    }
                                  }
                                } catch (_) {
                                  if (mounted) {
                                    setState(() {
                                      _outcomeUnknown = true;
                                      _result =
                                          ChatbotActionExecutionResult.failure(
                                              'Could not verify saved outcomes. Close and reopen this review.');
                                    });
                                  }
                                } finally {
                                  if (mounted) {
                                    setState(() => _isApplying = false);
                                  }
                                }
                              },
                        child: _isApplying
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : Text(_applyLabel),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
