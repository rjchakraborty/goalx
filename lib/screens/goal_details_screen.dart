import 'package:flutter/material.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/screens/account_creation_screen.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/empty_state_widget.dart';
import 'package:goal_x/widgets/transaction_activity_selector.dart';
import '../controllers/account_controller.dart';
import '../controllers/goal_controller.dart';
import '../models/savings_goal.dart';
import '../models/goal_occurrence.dart';
import '../models/account.dart';
import '../models/account_transaction.dart';
import '../theme/text_style_manager.dart';
import '../widgets/premium/premium_button.dart';
import '../theme/design_tokens.dart';
import '../theme/interaction_state_colors.dart';
import '../theme/app_icons.dart';
import '../widgets/transaction_edit_dialog.dart';
import '../widgets/compact_amount_feedback.dart';
import '../widgets/goal_forecast_card.dart';
import '../widgets/goal_state_backdrop.dart';
import 'package:goal_x/services/account_allocation_service.dart';
import 'package:goal_x/services/feature_flags_service.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/services/goal_pulse_service.dart';
import '../services/goal_schedule_service.dart';
import '../services/recurring_goal_service.dart';
import '../services/local_search_service.dart';
import 'goal_activity_screen.dart';

// Import the new edit screen
import 'goal_edit_screen.dart';
import 'recurring_goal_edit_screen.dart';

class GoalDetailsScreen extends StatefulWidget {
  final SavingsGoal goal;
  final bool startRecordSavingOnOpen;

  const GoalDetailsScreen({
    super.key,
    required this.goal,
    this.startRecordSavingOnOpen = false,
  });

  @override
  State<GoalDetailsScreen> createState() => _GoalDetailsScreenState();
}

class _GoalDetailsScreenState extends State<GoalDetailsScreen> {
  final TextEditingController _txAmountController = TextEditingController();
  final TextEditingController _txDateController = TextEditingController();
  final TextEditingController _noteController = TextEditingController();
  final FocusNode _txAmountFocusNode = FocusNode();
  final FocusNode _noteFocusNode = FocusNode();

  // Create observable variables
  final _selectedTxType = Rx<TransactionType>(TransactionType.credit);
  final _selectedAccount = Rxn<Account>();
  final _showTrackingOnlyAccounts = false.obs;
  final _isFormValid = false.obs;
  final _isSavingTransaction = false.obs;
  final _formKey = GlobalKey<FormState>();

  // Get controllers
  final AccountController _accountController = AccountController.to;
  final HomeController _homeController = HomeController.to;
  final GoalController _goalController = GoalController.to;
  // Use lazy getter to avoid dependency injection issues
  TransactionController get _transactionController =>
      Get.find<TransactionController>();

  // Computed values
  final _currentAmount = 0.0.obs;
  final _progressPercentage = 0.0.obs;

  // New: store full selected datetime (default current)
  DateTime _selectedDateTime = DateTime.now();

  // Track if "now" is selected (use submission time)
  bool _isNowSelected = true;

  // Add a new field to track validation errors
  final _transactionError = RxnString();

  // Add new observables for calculated values
  final _effectiveAmount = RxnDouble();
  final _withdrawalRestriction = Rxn<String>();
  final _availableForWithdrawal = RxnDouble();
  final _recurringAvailableReserve = RxnDouble();

  // Add new observables for goal analytics
  final _remainingAmount = 0.0.obs;
  final _monthsLeft = 0.obs;
  final _monthlyRequired = 0.0.obs;
  final _isTargetDatePassed = false.obs;
  late final RxBool _isCompleted;
  late final RxBool _canComplete;
  final List<Worker> _workers = [];
  Future<RecurringGoalSnapshot?>? _recurringSnapshotFuture;
  Future<List<GoalOccurrence>>? _recurringHistoryFuture;
  String? _activeRecurringOccurrenceKey;
  bool _isUpdatingCycle = false;
  bool _isUpdatingGoalCompletion = false;
  bool _usedQuickLogChip = false;

  @override
  void initState() {
    super.initState();
    _isCompleted = widget.goal.completed.obs;
    _canComplete = _canCompleteGoal().obs;
    _refreshRecurringSnapshot();
    _updateDateTimeDisplay();

    // Add listeners to form fields for validation
    _txAmountController.addListener(_validateForm);
    _txAmountFocusNode.addListener(() {
      if (!_txAmountFocusNode.hasFocus) _normalizeTransactionAmount();
    });

    // Setup additional listeners for validation
    _setupListeners();

    _workers.add(
      ever(_currentAmount, (_) {
        _canComplete.value = _canCompleteGoal();
      }),
    );

    // Calculate initial goal amount from transactions
    _updateGoalAmount();

    // Listen for changes in transactions
    _workers.add(
      ever(_transactionController.transactions, (_) {
        _updateGoalAmount();
        _refreshRecurringSnapshot(rebuild: true);
      }),
    );

    // Add listener for transaction amount to calculate effective amount
    _txAmountController.addListener(_calculateEffectiveAmount);

    if (widget.startRecordSavingOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showRecordSavingGuide();
      });
    }
  }

  String _formatAccountBalanceHelper(Account account) {
    final symbol = _homeController.selectedCurrency.value?.symbol ?? '\$';
    final base = 'Balance: $symbol${account.currentBalance.toStringAsFixed(2)}';
    if (!GoalXFeatureFlags.isEnabled(GoalXFeatureFlag.freeCashGuard) ||
        !Get.isRegistered<GoalController>() ||
        !Get.isRegistered<TransactionController>()) {
      return base;
    }
    final summary = AccountAllocationService.summarize(
      accounts: [account],
      goals: _goalController.goals,
      transactions: _transactionController.transactions,
    ).byAccountUuid[account.uuid];
    if (summary == null) return base;
    return '$base · Free: $symbol${summary.unallocatedFreeCash.toStringAsFixed(0)}';
  }

  Widget _buildQuickLogPresetChips(BuildContext context) {
    final currency = _homeController.selectedCurrency.value;
    final symbol = currency?.symbol ?? '\$';
    final code = currency?.name ?? 'USD';
    final largeUnit = const {'INR', 'JPY', 'KRW', 'IDR', 'VND'}.contains(code);
    final presets = <double>[
      if (widget.goal.monthlyCommitment != null &&
          widget.goal.monthlyCommitment! > 0)
        widget.goal.monthlyCommitment!,
      if (largeUnit) ...[1000, 5000] else ...[50, 200],
    ];
    final seen = <int>{};
    final unique = <double>[
      for (final p in presets)
        if (seen.add(p.round())) p,
    ];

    return Padding(
      padding: const EdgeInsets.only(top: DesignTokens.spacingS),
      child: Wrap(
        spacing: DesignTokens.spacingS,
        runSpacing: DesignTokens.spacingXs,
        children: unique.map((amount) {
          final text = amount == amount.roundToDouble()
              ? amount.round().toString()
              : amount.toStringAsFixed(2);
          return ActionChip(
            label: Text('+$symbol$text'),
            onPressed: () {
              _usedQuickLogChip = true;
              _txAmountController.text = text;
              _txAmountController.selection = TextSelection.collapsed(
                offset: text.length,
              );
              _validateForm();
            },
          );
        }).toList(growable: false),
      ),
    );
  }

  @override
  void dispose() {
    for (final worker in _workers) {
      worker.dispose();
    }
    _workers.clear();
    _txAmountController.removeListener(_validateForm);
    _txAmountController.removeListener(_calculateEffectiveAmount);
    _txAmountController.dispose();
    _txDateController.dispose();
    _noteController.dispose();
    _txAmountFocusNode.dispose();
    _noteFocusNode.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant GoalDetailsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _isCompleted.value = widget.goal.completed;
    _updateGoalAmount();
    _refreshRecurringSnapshot();
  }

  void _refreshRecurringSnapshot({bool rebuild = false}) {
    if (!widget.goal.isRecurring || !Get.isRegistered<RecurringGoalService>()) {
      _recurringSnapshotFuture = null;
      _recurringHistoryFuture = null;
      _recurringAvailableReserve.value = null;
      _activeRecurringOccurrenceKey = null;
      return;
    }

    _activeRecurringOccurrenceKey = null;
    // Controller notifications can arrive inside a ledger commit. These
    // unawaited presentation reads must acquire their own financial lease;
    // borrowing the commit's lease lets queued work outlive its owner.
    final guard = FinanceOwnerGuard.instance;
    final next = guard.detachedFinancial(
        () => RecurringGoalService.to.snapshot(widget.goal));
    final nextHistory = next.then((_) => guard.detachedFinancial(
        () => RecurringGoalService.to.history(widget.goal)));
    if (rebuild && mounted) {
      setState(() {
        _recurringSnapshotFuture = next;
        _recurringHistoryFuture = nextHistory;
      });
    } else {
      _recurringSnapshotFuture = next;
      _recurringHistoryFuture = nextHistory;
    }
    next.then((snapshot) async {
      if (!mounted || !identical(_recurringSnapshotFuture, next)) return;
      final occurrenceKey = await guard.detachedFinancial(
          () => _fundingOccurrenceKey(snapshot));
      if (!mounted || !identical(_recurringSnapshotFuture, next)) return;
      _recurringAvailableReserve.value = snapshot?.availableReserve;
      _activeRecurringOccurrenceKey = occurrenceKey;
      _validateForm();
    }).catchError((Object _) {
      if (!mounted || !identical(_recurringSnapshotFuture, next)) return;
      _recurringAvailableReserve.value = null;
      _activeRecurringOccurrenceKey = null;
      _validateForm();
    });
  }

  Future<String?> _fundingOccurrenceKey(
    RecurringGoalSnapshot? snapshot,
  ) async {
    if (snapshot == null || widget.goal.completed) return null;
    if (snapshot.occurrence?.isClosed != true) {
      return snapshot.window.occurrenceUuid;
    }
    return (await RecurringGoalService.to.ensureNextOpenOccurrence(widget.goal))
        ?.uuid;
  }

  void _calculateEffectiveAmount() {
    _effectiveAmount.value = null;
    _withdrawalRestriction.value = null;
    _availableForWithdrawal.value = null;
    if (_selectedAccount.value == null) return;
    final account = _selectedAccount.value!;
    if (account.goalAvailability == GoalAvailability.trackingOnly.name) {
      _withdrawalRestriction.value =
          'This account is marked for tracking only. Confirm that you want to use it for this goal.';
    } else if (account.goalAvailability ==
            GoalAvailability.availableFromDate.name &&
        account.availableOn != null &&
        account.availableOn!.isAfter(DateTime.now())) {
      _withdrawalRestriction.value =
          'You marked this money available from ${DateTimeUtils.formatTargetDate(account.availableOn!)}. You can continue if the real account is now accessible.';
    }
  }

  void _validateForm() {
    // Clear any previous transaction errors
    _transactionError.value = null;

    final input = _txAmountController.text.trim();
    final parsedAmount = CompactAmountParser.parse(input);
    final hasValidAmount = parsedAmount != null &&
        parsedAmount > 0 &&
        parsedAmount <= CompactAmountParser.maximumAmount;

    if (input.isNotEmpty && !hasValidAmount) {
      _transactionError.value = input.startsWith('-') || parsedAmount == 0
          ? 'Amount must be greater than zero.'
          : parsedAmount != null &&
                  parsedAmount > CompactAmountParser.maximumAmount
              ? 'Amount too large.'
              : 'Use a number or shorthand like 5k or 1.2 L.';
      _isFormValid.value = false;
      return;
    }

    if (hasValidAmount && _selectedTxType.value == TransactionType.debit) {
      final amount = parsedAmount;
      final withdrawable = widget.goal.isRecurringObligation
          ? (_recurringAvailableReserve.value ?? _currentAmount.value)
          : _currentAmount.value;
      if (amount > withdrawable) {
        _transactionError.value =
            'Withdrawal exceeds the amount currently available for this goal.';
        _isFormValid.value = false;
        return;
      }
    }

    // Savings are deposits; only withdrawals need an existing account balance.
    if (hasValidAmount &&
        _selectedTxType.value == TransactionType.debit &&
        _selectedAccount.value != null) {
      final amount = parsedAmount;
      final account = _selectedAccount.value!;

      if (amount > account.currentBalance) {
        _transactionError.value =
            'Insufficient account balance. Available: ${_homeController.selectedCurrency.value?.symbol ?? "\$"}${account.currentBalance.toStringAsFixed(2)}';
        _isFormValid.value = false;
        return;
      }
    }

    // All validations passed
    _isFormValid.value = hasValidAmount;
  }

  void _normalizeTransactionAmount() {
    final normalized =
        CompactAmountParser.normalize(_txAmountController.text.trim());
    if (normalized == null || normalized == _txAmountController.text) return;
    _txAmountController.value = TextEditingValue(
      text: normalized,
      selection: TextSelection.collapsed(offset: normalized.length),
    );
  }

  Future<void> _saveTransaction(BuildContext sheetContext) async {
    if (_isSavingTransaction.value || _selectedAccount.value == null) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final amount = CompactAmountParser.parse(_txAmountController.text.trim());
    if (amount == null ||
        amount <= 0 ||
        amount > CompactAmountParser.maximumAmount) {
      _validateForm();
      return;
    }

    _isSavingTransaction.value = true;
    try {
      final account = _selectedAccount.value!;
      final transactionDateTime =
          _isNowSelected ? DateTime.now() : _selectedDateTime;
      var occurrenceKey = _activeRecurringOccurrenceKey;
      if (widget.goal.isRecurring && occurrenceKey == null) {
        final recurringSnapshot =
            await RecurringGoalService.to.snapshot(widget.goal);
        occurrenceKey = await _fundingOccurrenceKey(recurringSnapshot);
      }
      if (widget.goal.isRecurring && occurrenceKey == null) {
        CommonUtils.showCommonToast(
          'No open cycle',
          'Reopen or extend this recurring plan before adding funds.',
        );
        return;
      }
      final saved = await _goalController.recordTransaction(
        account,
        amount,
        transactionDateTime,
        _selectedTxType.value,
        goalUuid: widget.goal.uuid,
        goalOccurrenceKey: widget.goal.isRecurring ? occurrenceKey : null,
        note: _noteController.text.trim().isEmpty
            ? null
            : _noteController.text.trim(),
      );
      if (!saved || !mounted || !sheetContext.mounted) return;
      if (_usedQuickLogChip) {
        FunnelTelemetryService.instance.track(
          FunnelEvent.quickLogCommitted,
          properties: {'source': 'goal_details_chip'},
        );
        _usedQuickLogChip = false;
      }
      _updateGoalAmount();
      _refreshRecurringSnapshot(rebuild: true);
      Navigator.of(sheetContext).pop();
    } catch (_) {
      CommonUtils.showCommonToast(
        'Transaction not saved',
        'Please review the details and try again.',
      );
    } finally {
      _isSavingTransaction.value = false;
    }
  }

  // New helper to format and update the date field
  void _updateDateTimeDisplay() {
    _txDateController.text =
        _isNowSelected ? 'now' : _formatDate(_selectedDateTime);
  }

  void _pickTxDate() async {
    // Pick a date first, starting from the stored datetime
    final DateTime? pickedDate = await showDatePicker(
      context: context,
      initialDate: _selectedDateTime,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (pickedDate != null) {
      // After picking the date, pick a time
      if (!mounted) return;
      final TimeOfDay? pickedTime = await showTimePicker(
        context: context,
        initialTime: TimeOfDay.fromDateTime(_selectedDateTime),
      );
      if (pickedTime != null) {
        setState(() {
          _selectedDateTime = DateTime(
            pickedDate.year,
            pickedDate.month,
            pickedDate.day,
            pickedTime.hour,
            pickedTime.minute,
          );
          _isNowSelected = false; // User manually picked a date/time
          _updateDateTimeDisplay();
        });
      }
    }
  }

  // Opens bottomsheet for account transaction entry.
  void _openTransactionSheet(Account account) {
    _selectedAccount.value = account;
    _txAmountController.clear();
    _noteController.clear();
    _transactionError.value = null; // Reset error state
    _effectiveAmount.value = null; // Reset calculated amount
    _withdrawalRestriction.value = null; // Reset restriction message
    _availableForWithdrawal.value = null; // Reset available amount

    // Reset datetime to "now" (will use submission time)
    _selectedDateTime = DateTime.now();
    _isNowSelected = true;
    _updateDateTimeDisplay();
    _selectedTxType.value = TransactionType.credit;
    _isSavingTransaction.value = false;
    _validateForm(); // Reset form validation

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Drag handle
                          Center(
                            child: Container(
                              width: 40,
                              height: 4,
                              margin: const EdgeInsets.only(bottom: 16),
                              decoration: BoxDecoration(
                                color: Theme.of(context).colorScheme.outline,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),

                          // Title with account name, type, and balance
                          Obx(() => Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Match icon height with subtitle font size (18)
                                  const SizedBox(
                                    height:
                                        26, // Matches subtitle text line height
                                    child: Icon(
                                        Icons.account_balance_wallet_rounded,
                                        size: 18),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _selectedAccount.value?.name ?? '',
                                          style: TextStyleManager.subtitleStyle(
                                              context),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        if (_selectedAccount.value != null) ...[
                                          Text(
                                            _accountController.getNameFromType(
                                                _selectedAccount
                                                    .value!.accountType),
                                            style:
                                                TextStyleManager.captionStyle(
                                                        context)
                                                    .copyWith(
                                              fontSize: 12,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .primary
                                                  .withOpacity(0.8),
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            _formatAccountBalanceHelper(
                                              _selectedAccount.value!,
                                            ),
                                            style:
                                                TextStyleManager.captionStyle(
                                                        context)
                                                    .copyWith(
                                              fontSize: 12,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurface
                                                  .withOpacity(0.7),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              )),

                          const Divider(height: 24),

                          Obx(
                            () => TransactionActivitySelector(
                              value: _selectedTxType.value,
                              onChanged: (value) =>
                                  _selectedTxType.value = value,
                            ),
                          ),

                          const SizedBox(height: 16),

                          // Amount field - more compact
                          Text(
                            'Amount',
                            style: TextStyleManager.labelStyle(context)
                                .copyWith(fontSize: 13),
                          ),
                          const SizedBox(height: 4),
                          Semantics(
                            identifier: 'goal-transaction-amount',
                            textField: true,
                            child: TextFormField(
                              controller: _txAmountController,
                              focusNode: _txAmountFocusNode,
                              autofocus: true,
                              decoration: InputDecoration(
                                hintText: 'e.g. 5k or 1.2 L',
                                prefixText:
                                    '${_homeController.selectedCurrency.value?.symbol ?? "\$"} ',
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 12),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(
                                      DesignTokens.radius),
                                  borderSide: BorderSide(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .outline),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(
                                      DesignTokens.radius),
                                  borderSide: BorderSide(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .outline),
                                ),
                              ),
                              keyboardType: TextInputType.text,
                              inputFormatters: [
                                FilteringTextInputFormatter.allow(
                                    RegExp(r'[0-9a-zA-Z.,\s-]')),
                                LengthLimitingTextInputFormatter(24),
                              ],
                              scrollPadding: const EdgeInsets.only(bottom: 104),
                              textInputAction: TextInputAction.next,
                              autocorrect: false,
                              enableSuggestions: false,
                              onFieldSubmitted: (_) =>
                                  _noteFocusNode.requestFocus(),
                              onTapOutside: (_) =>
                                  FocusScope.of(context).unfocus(),
                              validator: (value) {
                                if (value == null || value.isEmpty) {
                                  return 'Please enter an amount';
                                }
                                final parsed = CompactAmountParser.parse(value);
                                if (parsed == null) {
                                  return 'Use a number or shorthand like 5k or 1.2 L';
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

                          Obx(() {
                            final error = _transactionError.value;
                            if (error == null) {
                              return const SizedBox.shrink();
                            }
                            return Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                error,
                                style: const TextStyle(
                                  color: Colors.red,
                                  fontSize: 12,
                                ),
                              ),
                            );
                          }),

                          const SizedBox(height: DesignTokens.spacingS),
                          CompactAmountFeedback(
                            controller: _txAmountController,
                            helperText:
                                'Shorthand converts automatically when you continue',
                            semanticsIdentifier:
                                'goal-transaction-amount-feedback',
                          ),
                          if (GoalXFeatureFlags.isEnabled(
                              GoalXFeatureFlag.quickLogChips))
                            _buildQuickLogPresetChips(context),

                          const SizedBox(height: 16),

                          // Date field - more compact
                          Text(
                            'Date',
                            style: TextStyleManager.labelStyle(context)
                                .copyWith(fontSize: 13),
                          ),
                          const SizedBox(height: 4),
                          GestureDetector(
                            onTap: _pickTxDate,
                            child: AbsorbPointer(
                              child: TextFormField(
                                controller: _txDateController,
                                decoration: InputDecoration(
                                  hintText: 'Select date',
                                  suffixIcon: Icon(
                                    Icons.calendar_today_outlined,
                                    color: Theme.of(context).primaryColor,
                                    size: 18,
                                  ),
                                  contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 12),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(
                                        DesignTokens.radius),
                                    borderSide: BorderSide(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .outline),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(
                                        DesignTokens.radius),
                                    borderSide: BorderSide(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .outline),
                                  ),
                                ),
                              ),
                            ),
                          ),

                          const SizedBox(height: 16),

                          // Note field - more compact
                          Text(
                            'Note (Optional)',
                            style: TextStyleManager.labelStyle(context)
                                .copyWith(fontSize: 13),
                          ),
                          const SizedBox(height: 4),
                          Semantics(
                            identifier: 'goal-transaction-note',
                            textField: true,
                            child: TextFormField(
                              key: const ValueKey('goal-transaction-note'),
                              controller: _noteController,
                              focusNode: _noteFocusNode,
                              scrollPadding: const EdgeInsets.only(bottom: 104),
                              decoration: InputDecoration(
                                hintText: 'Add a note',
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 12),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(
                                      DesignTokens.radius),
                                  borderSide: BorderSide(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .outline),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(
                                      DesignTokens.radius),
                                  borderSide: BorderSide(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .outline),
                                ),
                              ),
                              maxLines: 2,
                              textInputAction: TextInputAction.done,
                              onTapOutside: (_) =>
                                  FocusScope.of(context).unfocus(),
                            ),
                          ),

                          const SizedBox(height: 16),

                          // Reactive validation and account consequence feedback.
                          Obx(() => Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Show effective amount calculation for mutual funds
                                  if (_effectiveAmount.value != null)
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(bottom: 8.0),
                                      child: Text(
                                        'Effective amount after expense ratio: ${_homeController.selectedCurrency.value?.symbol ?? "\$"}${_effectiveAmount.value!.toStringAsFixed(2)}',
                                        style: TextStyle(
                                          color: Theme.of(context).brightness ==
                                                  Brightness.dark
                                              ? Colors.lightBlue[
                                                  300] // Light blue for dark mode
                                              : Colors.blue[
                                                  800], // Dark blue for light mode
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),

                                  // Show withdrawal restrictions
                                  if (_withdrawalRestriction.value != null)
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(bottom: 8.0),
                                      child: Text(
                                        _withdrawalRestriction.value!,
                                        style: TextStyle(
                                          color: Colors.orange.shade800,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),

                                  // Show available withdrawal amount
                                  if (_availableForWithdrawal.value != null)
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(bottom: 8.0),
                                      child: Text(
                                        'Available for withdrawal: ${_homeController.selectedCurrency.value?.symbol ?? "\$"}${_availableForWithdrawal.value!.toStringAsFixed(2)}',
                                        style: TextStyle(
                                          color: Colors.green.shade800,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                ],
                              )),
                        ],
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  SafeArea(
                    key: const ValueKey('goal-transaction-footer'),
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                      child: Obx(
                        () {
                          final canSave = _isFormValid.value &&
                              _transactionError.value == null &&
                              !_isSavingTransaction.value;
                          return Semantics(
                            identifier: 'goal-transaction-save',
                            button: true,
                            enabled: canSave,
                            child: SizedBox(
                              width: double.infinity,
                              child: PremiumButton(
                                label: 'SAVE TRANSACTION',
                                isLoading: _isSavingTransaction.value,
                                onPressed: canSave
                                    ? () => _saveTransaction(context)
                                    : null,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _updateGoalAmount() {
    // Calculate goal's current amount using UUID
    _currentAmount.value = _goalController.calculateGoalCurrentAmount(
        widget.goal.id, widget.goal.uuid);

    // Calculate progress percentage (avoid division by zero)
    if (widget.goal.targetAmount > 0) {
      _progressPercentage.value =
          (_currentAmount.value / widget.goal.targetAmount).clamp(0.0, 1.0);
    } else {
      _progressPercentage.value = 0.0;
    }

    // Calculate remaining amount
    _remainingAmount.value = (widget.goal.targetAmount - _currentAmount.value)
        .clamp(0.0, double.infinity);

    // Calculate months left
    if (widget.goal.targetDate != null) {
      final now = DateTime.now();
      final targetDate = widget.goal.targetDate!;

      if (targetDate.isBefore(now)) {
        _isTargetDatePassed.value = true;
        _monthsLeft.value = 0;
        _monthlyRequired.value = 0.0;
      } else {
        _isTargetDatePassed.value = false;
        // Calculate months between now and target date
        int yearDiff = targetDate.year - now.year;
        int monthDiff = targetDate.month - now.month;
        int totalMonths = (yearDiff * 12) + monthDiff;

        // If we're past the target day in the current month, don't count current month
        if (now.day > targetDate.day) {
          totalMonths -= 1;
        }

        // Ensure at least 1 month if target date is in future
        _monthsLeft.value = totalMonths > 0 ? totalMonths : 1;

        // Calculate monthly required amount
        if (_monthsLeft.value > 0 && _remainingAmount.value > 0) {
          _monthlyRequired.value = _remainingAmount.value / _monthsLeft.value;
        } else {
          _monthlyRequired.value = 0.0;
        }
      }
    } else {
      _monthsLeft.value = 0;
      _monthlyRequired.value = 0.0;
      _isTargetDatePassed.value = false;
    }

    // Target changes can affect completion eligibility even when the saved
    // amount itself has not changed, so keep this derived value in sync here.
    _canComplete.value = _canCompleteGoal();
  }

  Widget _buildGoalPulseCard(String currencySymbol) {
    return Obx(() {
      final transactions =
          _transactionController.transactions.toList(growable: false);
      final pulse = GoalPulseService.calculate(
        goal: widget.goal,
        transactions: transactions,
        now: DateTime.now(),
      );
      final enabled =
          widget.goal.monthlyCommitment != null && !widget.goal.pulsePaused;
      final theme = Theme.of(context);

      return Card(
        key: const ValueKey('goal-pulse-card'),
        elevation: 0,
        margin: const EdgeInsets.only(top: 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radius),
          side: BorderSide(color: theme.colorScheme.outline),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.track_changes_rounded,
                      color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Goal Pulse',
                        style: TextStyleManager.subtitleStyle(context)
                            .copyWith(fontWeight: FontWeight.bold)),
                  ),
                  if (widget.goal.monthlyCommitment != null)
                    TextButton(
                      key: const ValueKey('goal-pulse-adjust'),
                      onPressed: _showGoalPulseSheet,
                      child: const Text('Adjust'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (widget.goal.monthlyCommitment == null) ...[
                Text(
                  'Turn the monthly amount into a saving rhythm that is checked against your recorded activity.',
                  style: TextStyleManager.bodyStyle(context),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  key: const ValueKey('goal-pulse-setup'),
                  onPressed: _showGoalPulseSheet,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Set a saving rhythm'),
                ),
              ] else if (!enabled) ...[
                Text(
                  'Your saving rhythm is paused. Existing records and balances are unchanged.',
                  style: TextStyleManager.bodyStyle(context),
                ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: _showGoalPulseSheet,
                  child: const Text('Resume rhythm'),
                ),
              ] else ...[
                Text(
                  '$currencySymbol ${pulse.currentMonthActual.toStringAsFixed(2)} recorded of '
                  '$currencySymbol ${pulse.monthTarget.toStringAsFixed(2)} this month',
                  key: const ValueKey('goal-pulse-progress'),
                  style: TextStyleManager.bodyStyle(context).copyWith(
                    color: theme.colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  pulse.achieved
                      ? 'Rhythm met for this month. Keep the pace comfortable.'
                      : '$currencySymbol ${pulse.gap.toStringAsFixed(2)} left in this month\'s rhythm.',
                  style: TextStyleManager.captionStyle(context).copyWith(
                    color: pulse.achieved
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (widget.goal.checkInDay != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Check-in day: ${widget.goal.checkInDay}',
                    style: TextStyleManager.captionStyle(context),
                  ),
                ],
                if (_transactionController
                    .getTransactionsForGoalUuid(widget.goal.uuid)
                    .isNotEmpty) ...[
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    key: const ValueKey('goal-pulse-record-saving'),
                    onPressed: _showRecordSavingGuide,
                    icon: const Icon(Icons.savings_outlined),
                    label: const Text('Record saving'),
                  ),
                ],
              ],
              const SizedBox(height: 8),
              Text(
                'GoalX validates records only. It never moves or auto-debits money.',
                style: TextStyleManager.captionStyle(context),
              ),
            ],
          ),
        ),
      );
    });
  }

  bool _recordSavingGuideActive = false;

  Future<void> _showRecordSavingGuide() async {
    if (_recordSavingGuideActive) return;
    _recordSavingGuideActive = true;
    try {
      await _showRecordSavingGuideStep();
    } finally {
      _recordSavingGuideActive = false;
    }
  }

  Future<void> _showRecordSavingGuideStep(
      {bool resumeAfterCreation = true}) async {
    var createAccountRequested = false;
    final selectedAccount = await showModalBottomSheet<Account>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final interactionColors = InteractionStateColors.of(sheetContext);
        return SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      'Record a saving',
                      key: const ValueKey('record-saving-guide-title'),
                      style: TextStyleManager.subtitleStyle(sheetContext)
                          .copyWith(fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Choose the account you saved into. Next, you\'ll enter the money added towards ${widget.goal.title ?? 'this goal'}.',
                    style: TextStyleManager.bodyStyle(sheetContext),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: interactionColors.informationBackground,
                      borderRadius: BorderRadius.circular(DesignTokens.radius),
                      border: Border.all(
                        color: interactionColors.informationBorder,
                        width: DesignTokens.borderWidthMedium,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          size: 20,
                          color: interactionColors.informationForeground,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'No money moves. GoalX only updates your recorded goal progress and account balance.',
                            key: const ValueKey('record-saving-guide-note'),
                            style: TextStyleManager.captionStyle(sheetContext)
                                .copyWith(
                              color: interactionColors
                                  .informationSecondaryForeground,
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Which account did you save into?',
                    style: TextStyleManager.labelStyle(sheetContext),
                  ),
                  const SizedBox(height: 8),
                  Obx(() {
                    final accounts = _accountController.accounts
                        .where((account) =>
                            account.goalAvailability !=
                            GoalAvailability.trackingOnly.name)
                        .toList()
                      ..sort((a, b) => b.created_at.compareTo(a.created_at));

                    if (accounts.isEmpty) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Add an account first so GoalX can keep the saving and account balance in sync.',
                            key: const ValueKey('record-saving-no-accounts'),
                            style: TextStyleManager.bodyStyle(sheetContext),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            key: const ValueKey('record-saving-add-account'),
                            onPressed: () {
                              createAccountRequested = true;
                              Navigator.of(sheetContext).pop();
                            },
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('Add an account'),
                          ),
                        ],
                      );
                    }

                    return ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 320),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: accounts.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final account = accounts[index];
                          return Card(
                            margin: EdgeInsets.zero,
                            child: ListTile(
                              key: ValueKey(
                                  'record-saving-account-${account.uuid}'),
                              onTap: () =>
                                  Navigator.of(sheetContext).pop(account),
                              leading: Icon(
                                GoalXIcons.accountType(account.accountType),
                                color:
                                    Theme.of(sheetContext).colorScheme.primary,
                              ),
                              title: Text(account.name),
                              subtitle: Text(
                                _accountController
                                    .getNameFromType(account.accountType),
                              ),
                              trailing: Text(
                                '${_homeController.selectedCurrency.value?.symbol ?? "\$"}${account.currentBalance.toStringAsFixed(2)}',
                                style: TextStyleManager.bodyStyle(sheetContext)
                                    .copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                          );
                        },
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (!mounted) return;
    if (createAccountRequested) {
      final created = await Get.to<bool>(() => const AccountCreationScreen());
      if (mounted && created == true && resumeAfterCreation) {
        await _showRecordSavingGuideStep(resumeAfterCreation: false);
      }
    } else if (selectedAccount != null) {
      _openTransactionSheet(selectedAccount);
    }
  }

  Future<void> _showGoalPulseSheet() async {
    final currencySymbol =
        _homeController.selectedCurrency.value?.symbol ?? '\$';
    final savedCommitment = widget.goal.monthlyCommitment;
    var amountText = savedCommitment == null
        ? ''
        : CompactAmountParser.format(savedCommitment);
    var selectedDay = widget.goal.checkInDay ?? 0;
    var active = !widget.goal.pulsePaused;
    var isSaving = false;
    String? error;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      builder: (_) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            Future<void> saveRhythm() async {
              if (isSaving) return;
              final amount = CompactAmountParser.parse(amountText.trim());
              if (amount == null ||
                  !amount.isFinite ||
                  amount <= 0 ||
                  amount > CompactAmountParser.maximumAmount) {
                setSheetState(() => error = 'Enter a valid monthly amount');
                return;
              }
              setSheetState(() => isSaving = true);
              var saved = false;
              try {
                final updatedGoal = _copyGoal(widget.goal)
                  ..monthlyCommitment = amount
                  ..checkInDay = selectedDay == 0 ? null : selectedDay
                  ..pulseStartedAt ??= DateTime.now()
                  ..pulsePaused = !active
                  ..schemaVersion = 4;
                final result = await _goalController.updateGoal(updatedGoal);
                _applyGoalPulse(updatedGoal);
                saved = true;
                if (context.mounted) Navigator.of(context).pop();
                if (result == GoalUpdateResult.refreshPending && mounted) {
                  CommonUtils.showCommonToast(
                    'Saved on this device',
                    'Goal list refresh is pending. Pull down on Goals to retry.',
                  );
                }
              } catch (_) {
                if (context.mounted) {
                  setSheetState(() => error =
                      'Could not save the rhythm. Previous settings were kept.');
                }
              } finally {
                if (!saved && context.mounted) {
                  setSheetState(() => isSaving = false);
                }
              }
            }

            Future<void> removeRhythm() async {
              if (isSaving) return;
              setSheetState(() => isSaving = true);
              var removed = false;
              try {
                final updatedGoal = _copyGoal(widget.goal)
                  ..monthlyCommitment = null
                  ..checkInDay = null
                  ..pulseStartedAt = null
                  ..pulsePaused = false
                  ..schemaVersion = 4;
                final result = await _goalController.updateGoal(updatedGoal);
                _applyGoalPulse(updatedGoal);
                removed = true;
                if (context.mounted) Navigator.of(context).pop();
                if (result == GoalUpdateResult.refreshPending && mounted) {
                  CommonUtils.showCommonToast(
                    'Saved on this device',
                    'Goal list refresh is pending. Pull down on Goals to retry.',
                  );
                }
              } catch (_) {
                if (context.mounted) {
                  setSheetState(() => error =
                      'Could not remove the rhythm. Previous settings were kept.');
                }
              } finally {
                if (!removed && context.mounted) {
                  setSheetState(() => isSaving = false);
                }
              }
            }

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Semantics(
                                    header: true,
                                    child: Text(
                                      widget.goal.monthlyCommitment == null
                                          ? 'Set a saving rhythm'
                                          : 'Adjust saving rhythm',
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineSmall,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  key: const ValueKey('goal-pulse-close'),
                                  tooltip: 'Close saving rhythm',
                                  onPressed: isSaving
                                      ? null
                                      : () => Navigator.of(context).pop(),
                                  icon: const Icon(Icons.close_rounded),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Choose your monthly commitment and an optional check-in day.',
                              style: TextStyleManager.bodyStyle(context),
                            ),
                            const SizedBox(height: 24),
                            _GoalPulseAmountEntry(
                              initialValue: amountText,
                              currencySymbol: currencySymbol,
                              errorText: error,
                              onChanged: (value) {
                                amountText = value;
                                if (error != null) {
                                  setSheetState(() => error = null);
                                }
                              },
                            ),
                            const SizedBox(height: 20),
                            DropdownButtonFormField<int>(
                              key: const ValueKey('goal-pulse-check-in-day'),
                              value: selectedDay,
                              decoration: const InputDecoration(
                                  labelText: 'Monthly check-in day'),
                              items: [
                                const DropdownMenuItem(
                                    value: 0, child: Text('No fixed day')),
                                ...List.generate(28, (index) {
                                  final day = index + 1;
                                  return DropdownMenuItem(
                                      value: day, child: Text('Day $day'));
                                }),
                              ],
                              onChanged: (value) =>
                                  setSheetState(() => selectedDay = value ?? 0),
                            ),
                            if (widget.goal.monthlyCommitment != null)
                              SwitchListTile.adaptive(
                                contentPadding: EdgeInsets.zero,
                                title: const Text('Rhythm active'),
                                subtitle: const Text(
                                    'Pause without deleting your history'),
                                value: active,
                                onChanged: (value) =>
                                    setSheetState(() => active = value),
                              ),
                            if (_monthlyRequired.value > 0) ...[
                              const SizedBox(height: 16),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .secondaryContainer,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Calculated pace to target date: $currencySymbol ${_monthlyRequired.value.toStringAsFixed(2)} per month',
                                      key: const ValueKey(
                                          'goal-pulse-calculated-pace'),
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelLarge,
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      'Remaining target divided by months left. It is arithmetic, not an affordability recommendation.',
                                      style: TextStyleManager.captionStyle(
                                          context),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            Text(
                              'Planning and reminders only. No money moves automatically.',
                              style: TextStyleManager.captionStyle(context),
                            ),
                            if (widget.goal.monthlyCommitment != null) ...[
                              const SizedBox(height: 8),
                              TextButton(
                                onPressed: isSaving ? null : removeRhythm,
                                child: const Text('Remove saving rhythm'),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                      child: SizedBox(
                        width: double.infinity,
                        child: Semantics(
                          identifier: 'goal-pulse-save',
                          button: true,
                          label: 'Save rhythm',
                          enabled: !isSaving,
                          excludeSemantics: true,
                          onTap: isSaving ? null : saveRhythm,
                          child: FilledButton(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                            ),
                            onPressed: isSaving ? null : saveRhythm,
                            child: isSaving
                                ? const SizedBox.square(
                                    dimension: 20,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : const Text('Save rhythm'),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    if (mounted) setState(() {});
  }

  SavingsGoal _copyGoal(SavingsGoal source) {
    final copy = SavingsGoal(
      uuid: source.uuid,
      title: source.title,
      type: source.type,
      targetAmount: source.targetAmount,
      targetDate: source.targetDate,
      priority: source.priority,
      archived: source.archived,
      completed: source.completed,
      deletedAt: source.deletedAt,
      schemaVersion: source.schemaVersion,
      monthlyCommitment: source.monthlyCommitment,
      checkInDay: source.checkInDay,
      pulseStartedAt: source.pulseStartedAt,
      pulsePaused: source.pulsePaused,
      goalMode: source.goalMode,
      cycleTargetAmount: source.cycleTargetAmount,
      overallTargetAmount: source.overallTargetAmount,
      recurrenceFrequency: source.recurrenceFrequency,
      recurrenceInterval: source.recurrenceInterval,
      recurrenceAnchorDate: source.recurrenceAnchorDate,
      recurrenceEndType: source.recurrenceEndType,
      recurrenceEndDate: source.recurrenceEndDate,
      recurrenceCount: source.recurrenceCount,
      fundingFrequency: source.fundingFrequency,
      carryForward: source.carryForward,
      remindersMuted: source.remindersMuted,
      scheduleVersion: source.scheduleVersion,
      stepUpPercent: source.stepUpPercent,
      stepUpIntervalMonths: source.stepUpIntervalMonths,
      stepUpAnchorDate: source.stepUpAnchorDate,
      created_at: source.created_at,
      updated_at: source.updated_at,
    );
    copy.id = source.id;
    copy.currentAmount = source.currentAmount;
    return copy;
  }

  void _applyGoalPulse(SavingsGoal source) {
    widget.goal
      ..monthlyCommitment = source.monthlyCommitment
      ..checkInDay = source.checkInDay
      ..pulseStartedAt = source.pulseStartedAt
      ..pulsePaused = source.pulsePaused
      ..schemaVersion = source.schemaVersion
      ..updated_at = source.updated_at;
  }

  Widget _buildTransactionList() {
    return Obx(() {
      // Get transactions using UUID instead of ID
      final goalTransactions = _transactionController
          .getTransactionsForGoalUuid(widget.goal.uuid)
          .where((tx) => tx.deletedAt == null)
          .toList();

      if (goalTransactions.isEmpty) {
        return Center(
          child: EmptyStateWidget(
            title: 'No transactions yet',
            artwork: EmptyStateArtwork.transactions,
            animateArtwork: Get.isRegistered<UserProfileController>() &&
                UserProfileController.to.initialFinancePresentationState ==
                    InitialFinanceSyncState.idle &&
                _transactionController.loadState.value ==
                    TransactionLoadState.ready,
            message:
                'Record your first saving to start tracking progress. GoalX will guide you step by step.',
            icon: Icons.account_balance_wallet_outlined,
            iconSize: 40,
            actionKey: const ValueKey('goal-details-empty-record-saving'),
            actionLabel: 'Record saving',
            actionIcon: Icons.savings_outlined,
            onActionPressed: _showRecordSavingGuide,
            showQuote: false,
          ),
        );
      }

      // Sort by most recent
      goalTransactions.sort(LocalSearchService.compareTransactions);
      // Take only the 5 most recent
      final recentTransactions = goalTransactions.take(5).toList();

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (goalTransactions.length > 5)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const ValueKey('goal-view-all-activity'),
                onPressed: () async {
                  await Get.to(() => GoalActivityScreen(
                        goalUuid: widget.goal.uuid,
                        goalTitle: widget.goal.title ?? 'Goal',
                      ));
                  if (mounted) _updateGoalAmount();
                },
                child: const Text('View all activity'),
              ),
            ),
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: recentTransactions.length,
            separatorBuilder: (context, index) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final tx = recentTransactions[index];
              final isCredit = tx.type == 'credit';

              // Theme-aware colors
              final isDarkMode =
                  Theme.of(context).brightness == Brightness.dark;
              final txColor = isCredit
                  ? (isDarkMode ? Colors.green.shade400 : Colors.green.shade700)
                  : (isDarkMode ? Colors.red.shade400 : Colors.red.shade700);
              final iconBgColor = txColor.withOpacity(0.15);

              return Card(
                margin: EdgeInsets.zero,
                child: InkWell(
                  onTap: () async {
                    // Import the dialog at the top of the file
                    final result = await Get.bottomSheet(
                      TransactionEditDialog(transaction: tx),
                      isScrollControlled: true,
                      ignoreSafeArea: false,
                    );
                    // If transaction was edited/deleted, refresh the UI
                    if (result == true) {
                      _updateGoalAmount();
                    }
                  },
                  borderRadius: BorderRadius.circular(DesignTokens.radius),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: LayoutBuilder(builder: (context, constraints) {
                      final titleStyle = TextStyleManager.bodyStyle(context)
                          .copyWith(fontWeight: FontWeight.w600);
                      final amountStyle =
                          TextStyleManager.bodyStyle(context).copyWith(
                        color: isCredit && !isDarkMode
                            ? Colors.green.shade800
                            : txColor,
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      );
                      final amountLabel =
                          '${isCredit ? '+' : '-'}${_homeController.selectedCurrency.value?.symbol ?? '\$'}${tx.amount.toStringAsFixed(2)}';
                      double textWidth(String text, TextStyle style) {
                        final painter = TextPainter(
                          text: TextSpan(text: text, style: style),
                          textDirection: Directionality.of(context),
                          textScaler: MediaQuery.textScalerOf(context),
                        )..layout();
                        final width = painter.width;
                        painter.dispose();
                        return width;
                      }

                      final stackAmount = textWidth(
                                  tx.accountName ?? 'Unknown Account',
                                  titleStyle) +
                              textWidth(amountLabel, amountStyle) +
                              64 >
                          constraints.maxWidth;
                      // Icon badge
                      final badge = Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: iconBgColor,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          isCredit
                              ? Icons.arrow_upward_rounded
                              : Icons.arrow_downward_rounded,
                          color: txColor,
                          size: 20,
                        ),
                      );
                      // Transaction details
                      final details = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tx.accountName ?? 'Unknown Account',
                            style: titleStyle,
                          ),
                          const SizedBox(height: 2),
                          Wrap(
                            spacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                _formatDate(tx.date),
                                style: TextStyleManager.captionStyle(context)
                                    .copyWith(
                                  fontSize: 12,
                                ),
                              ),
                              if (tx.note != null && tx.note!.isNotEmpty) ...[
                                Icon(
                                  Icons.note_rounded,
                                  size: 12,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurface
                                      .withOpacity(0.5),
                                ),
                              ],
                            ],
                          ),
                        ],
                      );
                      // Amount and edit indicator
                      final amountAndEdit = Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            amountLabel,
                            style: amountStyle,
                          ),
                          const SizedBox(height: 2),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.edit_rounded,
                                size: 12,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                'Tap to edit',
                                style: TextStyleManager.captionStyle(context)
                                    .copyWith(
                                  fontSize: 10,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ],
                      );
                      if (stackAmount) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                badge,
                                const SizedBox(width: 12),
                                Expanded(child: details),
                              ],
                            ),
                            const SizedBox(height: 8),
                            amountAndEdit,
                          ],
                        );
                      }
                      return Row(
                        children: [
                          badge,
                          const SizedBox(width: 12),
                          Expanded(child: details),
                          const SizedBox(width: 12),
                          amountAndEdit,
                        ],
                      );
                    }),
                  ),
                ),
              );
            },
          ),
        ],
      );
    });
  }

  Widget _buildAccountsList() {
    return Obx(() {
      final allAccounts = _accountController.accounts.toList()
        ..sort((a, b) => b.created_at.compareTo(a.created_at));
      final accounts = _showTrackingOnlyAccounts.value
          ? allAccounts
          : allAccounts
              .where((account) =>
                  account.goalAvailability !=
                  GoalAvailability.trackingOnly.name)
              .toList();
      final hasHiddenAccounts = accounts.length != allAccounts.length;

      if (accounts.isEmpty) {
        return Center(
          child: EmptyStateWidget(
            title: 'No Accounts Available',
            artwork: EmptyStateArtwork.accounts,
            animateArtwork: Get.isRegistered<UserProfileController>() &&
                UserProfileController.to.initialFinancePresentationState ==
                    InitialFinanceSyncState.idle,
            message: 'Create an account to start tracking your savings',
            icon: Icons.account_balance_wallet_outlined,
            iconSize: 40,
            actionLabel: 'Add Account',
            onActionPressed: () => Get.to(() => const AccountCreationScreen()),
            showQuote: false,
          ),
        );
      }

      return ListView.separated(
        itemCount: accounts.length + (hasHiddenAccounts ? 1 : 0),
        separatorBuilder: (context, index) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          if (index == accounts.length) {
            return TextButton(
              onPressed: () => _showTrackingOnlyAccounts.value = true,
              child: const Text('Show tracking-only accounts'),
            );
          }
          final acc = accounts[index];
          final iconBgColor = Theme.of(context).colorScheme.surface;

          return Card(
            margin: EdgeInsets.zero,
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => _openTransactionSheet(acc),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    // Account icon
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: iconBgColor,
                        borderRadius:
                            BorderRadius.circular(DesignTokens.radius),
                      ),
                      child: Icon(
                        GoalXIcons.accountType(acc.accountType),
                        size: 22,
                        color: Theme.of(context).primaryColor,
                      ),
                    ),
                    const SizedBox(width: 12),
                    // Account details
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            acc.name,
                            style: TextStyleManager.bodyStyle(context).copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _accountController.getNameFromType(acc.accountType),
                            style:
                                TextStyleManager.captionStyle(context).copyWith(
                              fontSize: 12,
                              color: Theme.of(context)
                                  .colorScheme
                                  .primary
                                  .withOpacity(0.8),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${_homeController.selectedCurrency.value?.symbol ?? "\$"}${acc.currentBalance.toStringAsFixed(2)}',
                            style:
                                TextStyleManager.captionStyle(context).copyWith(
                              fontSize: 13,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withOpacity(0.7),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Add button
                    Container(
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                            color: Theme.of(context).colorScheme.outline),
                      ),
                      child: IconButton(
                        icon: Icon(
                          Icons.add_circle_outline_rounded,
                          color: Theme.of(context).primaryColor,
                        ),
                        onPressed: () => _openTransactionSheet(acc),
                        tooltip: 'Add transaction from ${acc.name}',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    });
  }

  Widget _buildRecurringCycleCard(String currencySymbol) {
    final theme = Theme.of(context);
    final future = _recurringSnapshotFuture;
    return Card(
      key: const ValueKey('recurring-goal-cycle-card'),
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DesignTokens.radius),
        side: BorderSide(color: theme.colorScheme.outline),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: FutureBuilder<RecurringGoalSnapshot?>(
          future: future,
          builder: (context, snapshotState) {
            if (snapshotState.connectionState == ConnectionState.waiting) {
              return const SizedBox(
                height: 132,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            if (snapshotState.hasError || snapshotState.data == null) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Cycle details unavailable',
                    style: TextStyleManager.subtitleStyle(context),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Review the recurring schedule, then try again.',
                    style: TextStyleManager.captionStyle(context),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => _refreshRecurringSnapshot(rebuild: true),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Retry'),
                  ),
                ],
              );
            }

            final snapshot = snapshotState.data!;
            final progress = snapshot.targetAmount <= 0
                ? 0.0
                : (snapshot.recordedAmount / snapshot.targetAmount)
                    .clamp(0.0, 1.0);
            final statusColor = _cycleStatusColor(snapshot.status, theme);
            final statusLabel = _cycleStatusLabel(snapshot.status);
            final modeLabel = widget.goal.isRecurringObligation
                ? 'Recurring payment'
                : 'Recurring savings';
            final now = DateTime.now();
            final completionState = GoalScheduleService.completionState(
              goal: widget.goal,
              snapshot: snapshot,
              now: now,
            );
            final nextWindow = snapshot.occurrence?.isClosed == true
                ? GoalScheduleService.windowForIndex(
                    widget.goal,
                    snapshot.window.index + 1,
                  )
                : null;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      widget.goal.isRecurringObligation
                          ? Icons.event_repeat_rounded
                          : Icons.savings_outlined,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'This cycle',
                        style: TextStyleManager.subtitleStyle(context)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.12),
                        borderRadius:
                            BorderRadius.circular(DesignTokens.radiusFull),
                      ),
                      child: Text(
                        statusLabel,
                        key: const ValueKey('recurring-cycle-status'),
                        style: TextStyleManager.captionStyle(context).copyWith(
                          color: statusColor,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '$modeLabel · ${GoalScheduleService.frequencyLabel(widget.goal.resolvedRecurrenceFrequency, interval: widget.goal.recurrenceInterval)}',
                  style: TextStyleManager.captionStyle(context),
                ),
                const SizedBox(height: 16),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    Text(
                      widget.goal.isRecurringObligation
                          ? 'Ready for this cycle'
                          : 'Saved this cycle',
                      style: TextStyleManager.labelStyle(context),
                    ),
                    Text(
                      '$currencySymbol ${snapshot.recordedAmount.toStringAsFixed(2)} / '
                      '$currencySymbol ${snapshot.targetAmount.toStringAsFixed(2)}',
                      key: const ValueKey('recurring-cycle-amount'),
                      style: TextStyleManager.labelStyle(context)
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: progress,
                  minHeight: 8,
                  borderRadius: BorderRadius.circular(4),
                  backgroundColor:
                      theme.colorScheme.outline.withValues(alpha: 0.2),
                  valueColor: AlwaysStoppedAnimation<Color>(statusColor),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    const Icon(Icons.calendar_today_outlined, size: 16),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${snapshot.status == GoalOccurrenceStatus.overdue ? 'Was due' : 'Due'} '
                        '${DateTimeUtils.formatTargetDate(snapshot.window.dueDate)}',
                        style: TextStyleManager.captionStyle(context),
                      ),
                    ),
                    if (!snapshot.fulfilled && snapshot.gap > 0)
                      Text(
                        '$currencySymbol ${snapshot.gap.toStringAsFixed(2)} left',
                        style: TextStyleManager.captionStyle(context).copyWith(
                          color: theme.colorScheme.error,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
                if (widget.goal.isRecurringContribution &&
                    widget.goal.overallTargetAmount != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Overall: $currencySymbol ${snapshot.lifetimeNetContributions.toStringAsFixed(2)} of '
                    '$currencySymbol ${widget.goal.overallTargetAmount!.toStringAsFixed(2)}',
                    style: TextStyleManager.captionStyle(context),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    completionState.corpusReached
                        ? completionState.currentCycleClosed
                            ? 'Corpus target reached. This goal can now be finished.'
                            : 'Corpus target reached. Close this cycle before finishing the goal.'
                        : '$currencySymbol ${completionState.corpusGap.toStringAsFixed(2)} left to reach the corpus.',
                    style: TextStyleManager.captionStyle(context).copyWith(
                      color: completionState.corpusReached
                          ? Colors.green.shade700
                          : theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (nextWindow != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Next due ${DateTimeUtils.formatTargetDate(nextWindow.dueDate)}',
                    style: TextStyleManager.captionStyle(context).copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
                if (completionState.isFinalCycle) ...[
                  const SizedBox(height: 8),
                  Text(
                    'This is the final cycle in the plan.',
                    style: TextStyleManager.captionStyle(context),
                  ),
                ],
                if (completionState.isFinalCycle &&
                    completionState.currentCycleClosed &&
                    completionState.hasCorpusTarget &&
                    !completionState.corpusReached) ...[
                  const SizedBox(height: 8),
                  Text(
                    'The corpus is still $currencySymbol ${completionState.corpusGap.toStringAsFixed(2)} short. '
                    'Extend the schedule or add funds before finishing.',
                    style: TextStyleManager.captionStyle(context).copyWith(
                      color: theme.colorScheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                if (widget.goal.completed)
                  OutlinedButton.icon(
                    key: const ValueKey('recurring-plan-reopen'),
                    onPressed: _isUpdatingCycle
                        ? null
                        : () => _setRecurringPlanCompleted(false),
                    icon: const Icon(Icons.restart_alt_rounded),
                    label: const Text('Reopen plan'),
                  )
                else if (snapshot.fulfilled ||
                    snapshot.status == GoalOccurrenceStatus.skipped)
                  OutlinedButton.icon(
                    key: const ValueKey('recurring-cycle-reopen'),
                    onPressed: _isUpdatingCycle
                        ? null
                        : () => _performCycleAction(
                              () => RecurringGoalService.to
                                  .reopenCurrent(widget.goal),
                            ),
                    icon: const Icon(Icons.undo_rounded),
                    label: const Text('Reopen cycle'),
                  )
                else ...[
                  if (widget.goal.isRecurringObligation)
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        key: const ValueKey('recurring-cycle-fulfill'),
                        onPressed: snapshot.funded && !_isUpdatingCycle
                            ? () => _performCycleAction(
                                  () => RecurringGoalService.to
                                      .fulfillCurrent(widget.goal),
                                )
                            : null,
                        icon: const Icon(Icons.done_rounded),
                        label: Text(snapshot.funded
                            ? 'Mark as paid'
                            : 'Add funds to mark as paid'),
                      ),
                    )
                  else if (snapshot.funded)
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        key: const ValueKey('recurring-cycle-complete'),
                        onPressed: _isUpdatingCycle
                            ? null
                            : () => _performCycleAction(
                                  () => RecurringGoalService.to
                                      .fulfillCurrent(widget.goal),
                                ),
                        icon: const Icon(Icons.done_rounded),
                        label: const Text('Mark cycle complete'),
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      key: const ValueKey('recurring-cycle-skip'),
                      onPressed: _isUpdatingCycle
                          ? null
                          : () => _confirmSkipCurrentCycle(snapshot),
                      child: const Text('Skip this cycle'),
                    ),
                  ),
                ],
                if (!widget.goal.completed && completionState.canFinish) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      key: const ValueKey('recurring-plan-finish'),
                      onPressed: _isUpdatingCycle
                          ? null
                          : () => _setRecurringPlanCompleted(true),
                      icon: const Icon(Icons.flag_rounded),
                      label: Text(completionState.hasCorpusTarget
                          ? 'Finish corpus goal'
                          : 'Finish plan'),
                    ),
                  ),
                ],
                if (widget.goal.isRecurringObligation) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Marking a cycle paid updates this plan only. GoalX never transfers money.',
                    style: TextStyleManager.captionStyle(context),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildRecurringHistoryCard(String currencySymbol) {
    return FutureBuilder<List<GoalOccurrence>>(
      future: _recurringHistoryFuture,
      builder: (context, state) {
        final historyItems = (state.data ?? const <GoalOccurrence>[])
            .where((occurrence) =>
                occurrence.isClosed ||
                occurrence.scheduleVersion < widget.goal.scheduleVersion)
            .take(6)
            .toList(growable: false);
        if (historyItems.isEmpty) return const SizedBox.shrink();
        final hasUnresolvedPrevious = historyItems.any((occurrence) =>
            !occurrence.isClosed &&
            occurrence.scheduleVersion < widget.goal.scheduleVersion);
        final theme = Theme.of(context);
        return Card(
          key: const ValueKey('recurring-cycle-history'),
          elevation: 0,
          margin: const EdgeInsets.only(top: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DesignTokens.radius),
            side: BorderSide(color: theme.colorScheme.outline),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hasUnresolvedPrevious
                      ? 'Cycles needing review'
                      : 'Recent cycles',
                  style: TextStyleManager.subtitleStyle(context)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  hasUnresolvedPrevious
                      ? 'Resolve previous-schedule cycles before changing this plan again. Funding records stay unchanged.'
                      : 'Completed and skipped cycles are kept as history.',
                  style: TextStyleManager.captionStyle(context),
                ),
                const SizedBox(height: 8),
                ...historyItems.map((occurrence) {
                  final needsResolution = !occurrence.isClosed;
                  final fulfilled = occurrence.resolvedStatus ==
                      GoalOccurrenceStatus.fulfilled;
                  final color = needsResolution
                      ? theme.colorScheme.error
                      : fulfilled
                          ? Colors.green.shade700
                          : theme.colorScheme.onSurfaceVariant;
                  final fulfilledLabel =
                      widget.goal.isRecurringObligation ? 'Paid' : 'Met';
                  final historyLabel = needsResolution
                      ? 'Needs resolution'
                      : fulfilled
                          ? fulfilledLabel
                          : 'Skipped';
                  final isPreviousPlan =
                      occurrence.scheduleVersion != widget.goal.scheduleVersion;
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(
                      needsResolution
                          ? Icons.error_outline_rounded
                          : fulfilled
                              ? Icons.check_circle_rounded
                              : Icons.skip_next_rounded,
                      color: color,
                    ),
                    title: Text(
                      '$historyLabel · Due ${DateTimeUtils.formatTargetDate(occurrence.dueDate)}',
                    ),
                    subtitle: Text(
                      needsResolution
                          ? 'Previous schedule · $currencySymbol ${occurrence.targetAmount.toStringAsFixed(2)} target'
                          : fulfilled
                              ? '$currencySymbol ${occurrence.fulfilledAmount.toStringAsFixed(2)} ${fulfilledLabel.toLowerCase()}'
                              : '$currencySymbol ${occurrence.targetAmount.toStringAsFixed(2)} cycle skipped',
                    ),
                    trailing: needsResolution
                        ? TextButton(
                            key: ValueKey(
                                'recurring-history-resolve-${occurrence.uuid}'),
                            onPressed: widget.goal.completed || _isUpdatingCycle
                                ? null
                                : () => _confirmResolvePreviousCycle(
                                      occurrence,
                                    ),
                            child: Text(widget.goal.completed
                                ? 'Reopen first'
                                : 'Resolve'),
                          )
                        : isPreviousPlan
                            ? Text(
                                'Previous plan',
                                style: TextStyleManager.captionStyle(context),
                              )
                            : TextButton(
                                key: ValueKey(
                                    'recurring-history-reopen-${occurrence.uuid}'),
                                onPressed:
                                    widget.goal.completed || _isUpdatingCycle
                                        ? null
                                        : () => _performCycleAction(
                                              () => RecurringGoalService.to
                                                  .reopenOccurrence(
                                                widget.goal,
                                                occurrence.uuid,
                                              ),
                                            ),
                                child: const Text('Reopen'),
                              ),
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _confirmResolvePreviousCycle(
    GoalOccurrence occurrence,
  ) async {
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Resolve previous cycle'),
        content: Text(
          'This cycle was due ${DateTimeUtils.formatTargetDate(occurrence.dueDate)} under an earlier schedule. '
          'Choose what actually happened. This updates planning status only; transactions and account balances do not change.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: ValueKey('skip-previous-cycle-${occurrence.uuid}'),
            onPressed: () => Navigator.of(dialogContext).pop('skip'),
            child: const Text('Mark skipped'),
          ),
          FilledButton(
            key: ValueKey('fulfill-previous-cycle-${occurrence.uuid}'),
            onPressed: () => Navigator.of(dialogContext).pop('fulfill'),
            child: Text(widget.goal.isRecurringObligation
                ? 'Mark paid'
                : 'Mark complete'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    await _performCycleAction(
      action == 'fulfill'
          ? () => RecurringGoalService.to.fulfillOccurrence(
                widget.goal,
                occurrence.uuid,
              )
          : () => RecurringGoalService.to.skipOccurrence(
                widget.goal,
                occurrence.uuid,
              ),
    );
  }

  String _cycleStatusLabel(GoalOccurrenceStatus status) => switch (status) {
        GoalOccurrenceStatus.open => 'Not started',
        GoalOccurrenceStatus.partial => 'In progress',
        GoalOccurrenceStatus.funded => 'Ready',
        GoalOccurrenceStatus.fulfilled =>
          widget.goal.isRecurringObligation ? 'Paid' : 'Met',
        GoalOccurrenceStatus.skipped => 'Skipped',
        GoalOccurrenceStatus.overdue => 'Overdue',
      };

  Color _cycleStatusColor(GoalOccurrenceStatus status, ThemeData theme) =>
      switch (status) {
        GoalOccurrenceStatus.fulfilled ||
        GoalOccurrenceStatus.funded =>
          Colors.green.shade700,
        GoalOccurrenceStatus.overdue => theme.colorScheme.error,
        GoalOccurrenceStatus.skipped => theme.colorScheme.onSurfaceVariant,
        GoalOccurrenceStatus.partial => Colors.orange.shade800,
        GoalOccurrenceStatus.open => theme.colorScheme.primary,
      };

  Future<void> _performCycleAction(
    Future<RecurringGoalResult> Function() action,
  ) async {
    if (_isUpdatingCycle) return;
    setState(() => _isUpdatingCycle = true);
    try {
      final result = await action();
      if (!mounted) return;
      CommonUtils.showCommonToast(
        result.isSuccess ? 'Cycle updated' : 'Cycle not updated',
        result.message,
      );
      if (result.isSuccess) {
        _refreshRecurringSnapshot(rebuild: true);
      }
    } catch (_) {
      if (mounted) {
        CommonUtils.showCommonToast(
          'Cycle status not changed',
          'Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _isUpdatingCycle = false);
    }
  }

  Future<void> _confirmSkipCurrentCycle(
    RecurringGoalSnapshot snapshot,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Skip this cycle?'),
        content: Text(
          'The cycle due ${DateTimeUtils.formatTargetDate(snapshot.window.dueDate)} '
          'will be recorded as skipped. No transactions or account balances will change.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('confirm-recurring-cycle-skip'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Skip cycle'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _performCycleAction(
        () => RecurringGoalService.to.skipCurrent(widget.goal),
      );
    }
  }

  SavingsGoal _goalWithCompleted(bool completed) {
    final source = widget.goal;
    final copy = SavingsGoal(
      uuid: source.uuid,
      title: source.title,
      type: source.type,
      targetAmount: source.targetAmount,
      targetDate: source.targetDate,
      priority: source.priority,
      archived: source.archived,
      completed: completed,
      deletedAt: source.deletedAt,
      schemaVersion: source.schemaVersion,
      monthlyCommitment: source.monthlyCommitment,
      checkInDay: source.checkInDay,
      pulseStartedAt: source.pulseStartedAt,
      pulsePaused: source.pulsePaused,
      goalMode: source.goalMode,
      cycleTargetAmount: source.cycleTargetAmount,
      overallTargetAmount: source.overallTargetAmount,
      recurrenceFrequency: source.recurrenceFrequency,
      recurrenceInterval: source.recurrenceInterval,
      recurrenceAnchorDate: source.recurrenceAnchorDate,
      recurrenceEndType: source.recurrenceEndType,
      recurrenceEndDate: source.recurrenceEndDate,
      recurrenceCount: source.recurrenceCount,
      fundingFrequency: source.fundingFrequency,
      carryForward: source.carryForward,
      remindersMuted: source.remindersMuted,
      scheduleVersion: source.scheduleVersion,
      stepUpPercent: source.stepUpPercent,
      stepUpIntervalMonths: source.stepUpIntervalMonths,
      stepUpAnchorDate: source.stepUpAnchorDate,
      created_at: source.created_at,
      updated_at: source.updated_at,
    )
      ..id = source.id
      ..currentAmount = source.currentAmount;
    return copy;
  }

  Future<void> _setRecurringPlanCompleted(bool completed) async {
    if (_isUpdatingCycle) return;
    setState(() => _isUpdatingCycle = true);
    try {
      if (completed && Get.isRegistered<RecurringGoalService>()) {
        final revision =
            await RecurringGoalService.to.inspectScheduleRevision(widget.goal);
        if (revision.unresolvedOccurrences.isNotEmpty) {
          if (!mounted) return;
          CommonUtils.showCommonToast(
            'Plan needs attention',
            revision.message,
          );
          return;
        }
        final latest = await RecurringGoalService.to.snapshot(widget.goal);
        final completionState = latest == null
            ? null
            : GoalScheduleService.completionState(
                goal: widget.goal,
                snapshot: latest,
                now: DateTime.now(),
              );
        if (completionState?.canFinish != true) {
          if (!mounted) return;
          CommonUtils.showCommonToast(
            'Plan cannot finish yet',
            completionState?.hasCorpusTarget == true &&
                    completionState?.corpusReached != true
                ? 'Reach the overall corpus before finishing this goal.'
                : 'Close the current cycle before finishing this plan.',
          );
          return;
        }
      }
      final candidate = _goalWithCompleted(completed);
      final result = await _goalController.updateGoal(candidate);
      if (!mounted) return;
      widget.goal
        ..completed = completed
        ..updated_at = candidate.updated_at;
      _isCompleted.value = completed;
      setState(() {});
      CommonUtils.showCommonToast(
        completed ? 'Plan finished' : 'Plan reopened',
        result == GoalUpdateResult.refreshPending
            ? 'Saved on this device. Goal list refresh is pending.'
            : completed
                ? 'Its history is preserved.'
                : 'Recurring activity can continue.',
      );
    } catch (_) {
      if (mounted) {
        CommonUtils.showCommonToast(
          'Plan status not changed',
          'Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _isUpdatingCycle = false);
    }
  }

  Future<void> _setOneTimeGoalCompleted() async {
    if (_isUpdatingGoalCompletion) return;
    final completed = !widget.goal.completed;
    setState(() => _isUpdatingGoalCompletion = true);
    try {
      final candidate = _goalWithCompleted(completed);
      final result = await _goalController.updateGoal(candidate);
      if (!mounted) return;
      widget.goal
        ..completed = completed
        ..updated_at = candidate.updated_at;
      _isCompleted.value = completed;
      _canComplete.value = _canCompleteGoal();
      CommonUtils.showCommonToast(
        completed ? 'Goal completed' : 'Goal reopened',
        result == GoalUpdateResult.refreshPending
            ? 'Saved on this device. Goal list refresh is pending.'
            : completed
                ? 'Goal marked as completed.'
                : 'Goal marked as incomplete.',
        duration: const Duration(seconds: 2),
      );
    } catch (_) {
      if (mounted) {
        CommonUtils.showCommonToast(
          'Goal status not confirmed',
          'Reopen this goal to check its saved status before trying again.',
        );
      }
    } finally {
      if (mounted) setState(() => _isUpdatingGoalCompletion = false);
    }
  }

  // New methods for goal completion validation
  bool _canCompleteGoal() {
    if (widget.goal.isRecurring) return false;
    final currentAmount = _currentAmount.value;
    final targetAmount = widget.goal.targetAmount;

    // If goal is already completed, allow unmarking it
    if (widget.goal.completed) return true;

    return currentAmount >= targetAmount;
  }

  String _getCompletionRequirementMessage() {
    final currentAmount = _currentAmount.value;
    final targetAmount = widget.goal.targetAmount;
    final currencySymbol =
        _homeController.selectedCurrency.value?.symbol ?? '\$';

    final amountNeeded = targetAmount - currentAmount;
    return amountNeeded > 0
        ? 'You need to reach the full target amount.\nStill needed: $currencySymbol${amountNeeded.toStringAsFixed(2)}'
        : 'Goal achievement requirements met!';
  }

  double _goalStatePace(double progress, {DateTime? now}) {
    if (widget.goal.isRecurring || widget.goal.targetDate == null) return 0;

    final targetDate = widget.goal.targetDate!;
    final total = targetDate.difference(widget.goal.created_at).inMicroseconds;
    if (total <= 0) return progress >= 1 ? 1 : -1;

    final current = now ?? DateTime.now();
    final elapsed = current.difference(widget.goal.created_at).inMicroseconds;
    final expectedProgress = (elapsed / total).clamp(0.0, 1.0).toDouble();
    final difference = progress.clamp(0.0, 1.0) - expectedProgress;
    const quietBand = 0.05;
    if (difference.abs() <= quietBand) return 0;

    final directionalPace =
        difference.sign * ((difference.abs() - quietBand) / (1 - quietBand));
    return directionalPace.clamp(-1.0, 1.0).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final currencySymbol =
        _homeController.selectedCurrency.value?.symbol ?? '\$';
    final isCompleted = _isCompleted;
    final canComplete = _canComplete;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.goal.title ?? 'Goal Details',
            style: TextStyleManager.headerStyle(context)),
        elevation: 0,
        actions: [
          // Add edit button
          IconButton(
            icon: const Icon(Icons.edit_rounded),
            onPressed: () async {
              // Navigate to edit screen and wait for result
              // Use standard Navigator for reliability in integration tests
              final result = await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (context) => widget.goal.isRecurring
                      ? RecurringGoalEditScreen(goal: widget.goal)
                      : GoalEditScreen(goal: widget.goal),
                ),
              );
              // If we got a result (updated goal), refresh the current screen
              if (result == true) {
                // Recalculate all analytics (remaining, monthly required, progress)
                // after target amount or date change
                _updateGoalAmount();
                _refreshRecurringSnapshot();
                setState(() {
                  // The goal reference has already been updated
                });
              }
            },
            tooltip: 'Edit Goal',
          ),
          // Add button to mark goal as completed/uncompleted
          if (!widget.goal.isRecurring)
            Obx(() => IconButton(
                  icon: Icon(
                    isCompleted.value
                        ? Icons.check_circle_rounded
                        : Icons.check_circle_outline_rounded,
                    color: isCompleted.value
                        ? Colors.green
                        : (canComplete.value
                            ? Colors.grey
                            : Colors.grey.withOpacity(0.3)),
                  ),
                  onPressed: _isUpdatingGoalCompletion
                      ? null
                      : canComplete.value
                          ? _setOneTimeGoalCompleted
                          : () {
                              // Show message explaining why completion is not available
                              CommonUtils.showCommonToast(
                                'Goal cannot finish yet',
                                _getCompletionRequirementMessage(),
                                duration: const Duration(seconds: 4),
                              );
                            },
                  tooltip: _isUpdatingGoalCompletion
                      ? 'Saving goal status'
                      : isCompleted.value
                          ? 'Mark as incomplete'
                          : 'Mark as completed',
                )),
        ],
      ),
      body: Obx(() {
        final progress = _progressPercentage.value;
        return GoalStateBackdrop(
          key: const ValueKey('goal-state-backdrop'),
          progress: progress,
          pace: _goalStatePace(progress),
          isComplete: isCompleted.value,
          child: SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: ResponsiveUtils.maxDetailContentWidth,
                ),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Goal status indicator when goal is completed
                        if (!widget.goal.isRecurring)
                          Obx(() => isCompleted.value
                              ? Container(
                                  margin: const EdgeInsets.only(bottom: 16),
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 8, horizontal: 12),
                                  decoration: BoxDecoration(
                                    color:
                                        Theme.of(context).colorScheme.surface,
                                    borderRadius: BorderRadius.circular(
                                        DesignTokens.radius),
                                    border: Border.all(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .outline),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.check_circle_rounded,
                                          color: Colors.green, size: 20),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          'This goal has been completed. Congratulations!',
                                          style: TextStyle(
                                              color: Colors.green[800]),
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              // Show goal readiness prompt when progress >= 100% but not manually completed
                              : (canComplete.value && _currentAmount.value > 0)
                                  ? Container(
                                      margin: const EdgeInsets.only(bottom: 16),
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 12, horizontal: 16),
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
                                          Icon(Icons.celebration_rounded,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurface,
                                              size: 24),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  '🎉 Goal target reached!',
                                                  style: TextStyleManager
                                                          .subtitleStyle(
                                                              context)
                                                      .copyWith(
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .onSurface,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                                const SizedBox(height: 4),
                                                Text(
                                                  'Tap the ✓ button in the top bar to mark this goal as completed.',
                                                  style: TextStyleManager
                                                          .captionStyle(context)
                                                      .copyWith(
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .onSurface,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  // Show completion requirements info when not complete but has progress
                                  : (_currentAmount.value > 0 &&
                                          !canComplete.value)
                                      ? Container(
                                          margin:
                                              const EdgeInsets.only(bottom: 16),
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 8, horizontal: 12),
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
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Icon(Icons.info_outline_rounded,
                                                  color: Colors.orange[800],
                                                  size: 20),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  _getCompletionRequirementMessage(),
                                                  style: TextStyle(
                                                      color: Theme.of(context)
                                                          .colorScheme
                                                          .onSurface),
                                                ),
                                              ),
                                            ],
                                          ),
                                        )
                                      : const SizedBox.shrink()),

                        // Recurring plans are cycle-based; one-time goals retain
                        // their original target-by-date analytics.
                        if (widget.goal.isRecurring)
                          _buildRecurringCycleCard(currencySymbol)
                        else
                          Card(
                            elevation: 0,
                            margin: EdgeInsets.zero,
                            shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(DesignTokens.radius),
                              side: BorderSide(
                                  color: Theme.of(context).colorScheme.outline),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Header with goal title and completion status
                                  Row(
                                    children: [
                                      Icon(
                                        GoalXIcons.goalType(widget.goal.type),
                                        size: 20,
                                        color: Theme.of(context).primaryColor,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          widget.goal.title ?? 'Goal',
                                          style: TextStyleManager.subtitleStyle(
                                                  context)
                                              .copyWith(
                                            fontWeight: FontWeight.bold,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      Obx(() => isCompleted.value
                                          ? Icon(Icons.check_circle_rounded,
                                              color: Colors.green, size: 20)
                                          : const SizedBox.shrink()),
                                    ],
                                  ),
                                  const SizedBox(height: 16),

                                  // Financial Summary Section
                                  Container(
                                    key: const ValueKey(
                                        'goal-details-financial-summary'),
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color:
                                          Theme.of(context).colorScheme.surface,
                                      borderRadius: BorderRadius.circular(
                                          DesignTokens.radius),
                                      border: Border.all(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .outline,
                                      ),
                                    ),
                                    child: Column(
                                      children: [
                                        // Target Amount
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Expanded(
                                              child: Text(
                                                'Target Amount:',
                                                style:
                                                    TextStyleManager.labelStyle(
                                                            context)
                                                        .copyWith(
                                                  color: Theme.of(context)
                                                              .brightness ==
                                                          Brightness.dark
                                                      ? Colors.white
                                                          .withOpacity(0.87)
                                                      : Colors.black
                                                          .withOpacity(0.87),
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              '$currencySymbol ${widget.goal.targetAmount.toStringAsFixed(2)}',
                                              style:
                                                  TextStyleManager.titleStyle(
                                                          context)
                                                      .copyWith(
                                                color: Theme.of(context)
                                                            .brightness ==
                                                        Brightness.dark
                                                    ? Colors.white
                                                    : Colors.black,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 16,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),

                                        // Current Progress
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Expanded(
                                              child: Text(
                                                'Contributed So Far:',
                                                style:
                                                    TextStyleManager.labelStyle(
                                                            context)
                                                        .copyWith(
                                                  color: Theme.of(context)
                                                              .brightness ==
                                                          Brightness.dark
                                                      ? Colors.white
                                                          .withOpacity(0.87)
                                                      : Colors.black
                                                          .withOpacity(0.87),
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Obx(() => Text(
                                                  '$currencySymbol ${_currentAmount.value.toStringAsFixed(2)}',
                                                  style: TextStyleManager
                                                          .titleStyle(context)
                                                      .copyWith(
                                                    color: isCompleted.value
                                                        ? Colors.green[700]
                                                        : (Theme.of(context)
                                                                    .brightness ==
                                                                Brightness.dark
                                                            ? Colors.white
                                                            : Colors.black),
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 16,
                                                  ),
                                                )),
                                          ],
                                        ),
                                        const SizedBox(height: 8),

                                        // Remaining Amount
                                        Obx(() => Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    'Remaining:',
                                                    style: TextStyleManager
                                                            .labelStyle(context)
                                                        .copyWith(
                                                      color: Theme.of(context)
                                                                  .brightness ==
                                                              Brightness.dark
                                                          ? Colors.white
                                                              .withOpacity(0.87)
                                                          : Colors.black
                                                              .withOpacity(
                                                                  0.87),
                                                      fontWeight:
                                                          FontWeight.w500,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Text(
                                                  '$currencySymbol ${_remainingAmount.value.toStringAsFixed(2)}',
                                                  style: TextStyleManager
                                                          .titleStyle(context)
                                                      .copyWith(
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .onSurface,
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 16,
                                                  ),
                                                ),
                                              ],
                                            )),
                                      ],
                                    ),
                                  ),

                                  const SizedBox(height: 12),

                                  // Progress bar
                                  Obx(() => LinearProgressIndicator(
                                        value: _progressPercentage.value,
                                        backgroundColor: isCompleted.value
                                            ? Colors.green.shade100
                                            : Theme.of(context)
                                                .colorScheme
                                                .outline
                                                .withOpacity(0.3),
                                        valueColor:
                                            AlwaysStoppedAnimation<Color>(
                                          isCompleted.value
                                              ? Colors.green
                                              : Theme.of(context).primaryColor,
                                        ),
                                        borderRadius: BorderRadius.circular(4),
                                        minHeight: 8,
                                      )),
                                  const SizedBox(height: 8),

                                  // Percentage and Target Date
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        'Target Date: ${widget.goal.targetDate != null ? DateTimeUtils.formatTargetDate(widget.goal.targetDate!) : 'Not set'}',
                                        style: TextStyleManager.captionStyle(
                                            context),
                                      ),
                                      Obx(() => Text(
                                            '${(_progressPercentage.value * 100).toStringAsFixed(1)}%',
                                            style:
                                                TextStyleManager.captionStyle(
                                                        context)
                                                    .copyWith(
                                              color: isCompleted.value
                                                  ? Colors.green[800]
                                                  : Theme.of(context)
                                                      .primaryColor,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          )),
                                    ],
                                  ),

                                  // Time and Monthly Required Analysis
                                  if (widget.goal.targetDate != null) ...[
                                    const SizedBox(height: 16),
                                    Container(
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
                                      child: Obx(() => Column(
                                            children: [
                                              // Time Analysis
                                              Row(
                                                children: [
                                                  Icon(
                                                    isCompleted.value
                                                        ? Icons
                                                            .check_circle_rounded
                                                        : _isTargetDatePassed
                                                                .value
                                                            ? Icons
                                                                .warning_amber_rounded
                                                            : Icons
                                                                .schedule_rounded,
                                                    size: 16,
                                                    color: !isCompleted.value &&
                                                            _isTargetDatePassed
                                                                .value
                                                        ? Colors.orange[800]
                                                        : Theme.of(context)
                                                            .primaryColor,
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Expanded(
                                                    child: Text(
                                                      isCompleted.value
                                                          ? 'Goal completed'
                                                          : _isTargetDatePassed
                                                                  .value
                                                              ? 'Target date has passed'
                                                              : 'Months Left: ${_monthsLeft.value} ${_monthsLeft.value == 1 ? 'month' : 'months'}',
                                                      style: TextStyleManager
                                                              .labelStyle(
                                                                  context)
                                                          .copyWith(
                                                        color: !isCompleted
                                                                    .value &&
                                                                _isTargetDatePassed
                                                                    .value
                                                            ? Colors.orange[800]
                                                            : null,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),

                                              // Monthly Required (only if goal is not completed and date hasn't passed)
                                              if (!isCompleted.value &&
                                                  !_isTargetDatePassed.value &&
                                                  _remainingAmount.value >
                                                      0) ...[
                                                const SizedBox(height: 8),
                                                Container(
                                                  padding:
                                                      const EdgeInsets.all(8),
                                                  decoration: BoxDecoration(
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .surface,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            6),
                                                  ),
                                                  child: Row(
                                                    children: [
                                                      Icon(
                                                        Icons
                                                            .trending_up_rounded,
                                                        size: 16,
                                                        color: Theme.of(context)
                                                            .primaryColor,
                                                      ),
                                                      const SizedBox(width: 8),
                                                      Expanded(
                                                        child: RichText(
                                                          key: const ValueKey(
                                                            'goal-details-calculated-pace',
                                                          ),
                                                          text: TextSpan(
                                                            style:
                                                                TextStyleManager
                                                                    .labelStyle(
                                                                        context),
                                                            children: [
                                                              const TextSpan(
                                                                  text:
                                                                      'Calculated pace to target date: '),
                                                              TextSpan(
                                                                text:
                                                                    '$currencySymbol\u00A0${_monthlyRequired.value.toStringAsFixed(2)}',
                                                                style: TextStyleManager
                                                                        .labelStyle(
                                                                            context)
                                                                    .copyWith(
                                                                  color: Theme.of(context)
                                                                              .brightness ==
                                                                          Brightness
                                                                              .dark
                                                                      ? Colors
                                                                          .white
                                                                      : Colors
                                                                          .black,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  fontSize: 15,
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ],
                                          )),
                                    ),
                                  ],

                                  // Emergency Fund Specific Guidance
                                  if (widget.goal.type == 'emergency') ...[
                                    const SizedBox(height: 16),
                                    Container(
                                      key: const ValueKey(
                                          'goal-details-emergency-guidance'),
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
                                          Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Icon(
                                                Icons.info_outline_rounded,
                                                size: 16,
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onSurface,
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  'Emergency fund planning',
                                                  style: TextStyleManager
                                                          .labelStyle(context)
                                                      .copyWith(
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Text(
                                            'Choose a target that fits the unexpected costs you want to prepare for and what you can set aside. You can revise the amount and date as your circumstances change.\n\n'
                                            'GoalX records your progress. It does not move money or decide where you should keep it.',
                                            style:
                                                TextStyleManager.captionStyle(
                                                        context)
                                                    .copyWith(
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
                                  ],
                                ],
                              ),
                            ),
                          ),

                        if (widget.goal.isRecurring)
                          _buildRecurringHistoryCard(currencySymbol),
                        if (!widget.goal.isRecurring)
                          _buildGoalPulseCard(currencySymbol),
                        if (GoalXFeatureFlags.isEnabled(
                                GoalXFeatureFlag.forecastLayer) &&
                            !widget.goal.completed &&
                            !widget.goal.archived)
                          GoalForecastCard(
                            goal: widget.goal,
                            cashTruthSaved: _currentAmount.value,
                            accounts: Get.isRegistered<AccountController>()
                                ? AccountController.to.accounts
                                    .toList(growable: false)
                                : const <Account>[],
                            transactions: _transactionController.transactions
                                .toList(growable: false),
                            currencySymbol: currencySymbol,
                          ),

                        // Transaction history section
                        const SizedBox(height: 16),
                        Text(
                            widget.goal.isRecurring
                                ? 'Funding activity'
                                : 'Transaction History',
                            style: TextStyleManager.subtitleStyle(context)),
                        const SizedBox(height: 12),

                        // Transaction list - display recent transactions for this goal
                        _buildTransactionList(),

                        const SizedBox(height: 24),

                        // Accounts Section Header
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                widget.goal.isRecurring
                                    ? 'Add or withdraw funds'
                                    : 'Select Account',
                                style: TextStyleManager.subtitleStyle(context),
                              ),
                            ),
                            const SizedBox(width: 8),
                            TextButton.icon(
                              onPressed: () =>
                                  Get.to(() => const AccountCreationScreen()),
                              icon: const Icon(Icons.add_rounded, size: 18),
                              label: const Text('New'),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 2),
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          ],
                        ),

                        const Divider(height: 8),

                        // List of accounts - bounded height within scroll container
                        SizedBox(
                          height: 280,
                          child: _buildAccountsList(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  // Helper method to format date using a friendly format.
  String _formatDate(DateTime date) {
    return DateTimeUtils.formatFriendlyDateTime(date);
  }

  // Update method to listen for transaction type changes
  void _setupListeners() {
    // Add listener to transaction type
    _workers.add(
      ever(_selectedTxType, (_) {
        _validateForm();
        _calculateEffectiveAmount();
      }),
    );

    // Add listener to selected account
    _workers.add(
      ever(_selectedAccount, (_) {
        _validateForm();
        _calculateEffectiveAmount();
      }),
    );
  }
}

class _GoalPulseAmountEntry extends StatefulWidget {
  const _GoalPulseAmountEntry({
    required this.initialValue,
    required this.currencySymbol,
    required this.onChanged,
    this.errorText,
  });

  final String initialValue;
  final String currencySymbol;
  final ValueChanged<String> onChanged;
  final String? errorText;

  @override
  State<_GoalPulseAmountEntry> createState() => _GoalPulseAmountEntryState();
}

class _GoalPulseAmountEntryState extends State<_GoalPulseAmountEntry> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
    _focusNode = FocusNode()..addListener(_normalizeOnBlur);
  }

  void _normalizeOnBlur() {
    if (!_focusNode.hasFocus) _normalize();
    setState(() {});
  }

  void _normalize() {
    final normalized = CompactAmountParser.normalize(_controller.text.trim());
    if (normalized == null || normalized == _controller.text) return;
    _controller.value = TextEditingValue(
      text: normalized,
      selection: TextSelection.collapsed(offset: normalized.length),
    );
    widget.onChanged(normalized);
  }

  @override
  void dispose() {
    _focusNode
      ..removeListener(_normalizeOnBlur)
      ..dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          identifier: 'goal-pulse-monthly-commitment',
          textField: true,
          child: TextFormField(
            controller: _controller,
            focusNode: _focusNode,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.done,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: widget.onChanged,
            onFieldSubmitted: (_) => _normalize(),
            onTapOutside: (_) => FocusScope.of(context).unfocus(),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9a-zA-Z.,\s]')),
              LengthLimitingTextInputFormatter(24),
            ],
            decoration: InputDecoration(
              labelText: 'Monthly commitment',
              prefixText: '${widget.currencySymbol} ',
              hintText: 'e.g. 6k or 1.2 L',
              errorText: widget.errorText,
              errorStyle: TextStyle(
                color: InteractionStateColors.of(context)
                    .informationErrorForeground,
              ),
            ),
          ),
        ),
        if (_focusNode.hasFocus) ...[
          const SizedBox(height: DesignTokens.spacingS),
          CompactAmountFeedback(
            controller: _controller,
            helperText: 'Shorthand: 6k → 6,000',
            semanticsIdentifier: 'goal-pulse-monthly-commitment-feedback',
          ),
        ],
      ],
    );
  }
}
