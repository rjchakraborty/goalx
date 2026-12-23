import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/widgets/empty_state_widget.dart';
import 'package:goal_x/widgets/transaction_edit_dialog.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/numeric_keyboard_actions.dart';
import 'package:goal_x/widgets/compact_amount_feedback.dart';

class AccountDetailsScreen extends StatefulWidget {
  final Account account;

  const AccountDetailsScreen({super.key, required this.account});

  @override
  State<AccountDetailsScreen> createState() => _AccountDetailsScreenState();
}

class _AccountDetailsScreenState extends State<AccountDetailsScreen> {
  final _formKey = GlobalKey<FormState>();
  late Account _account;
  late TextEditingController _nameController;
  late TextEditingController _balanceController;
  late TextEditingController _noteController;
  late TextEditingController _rateController;
  late TextEditingController _lockingPeriodController;
  late TextEditingController _penaltyController;
  final FocusNode _nameFocusNode = FocusNode();
  final FocusNode _balanceFocusNode = FocusNode();
  late GoalAvailability _availability;
  DateTime? _availableOn;
  DateTime? _maturityDate;

  bool _isEditing = false;
  bool _isSaving = false;

  bool get _usesInterestRate =>
      _account.accountType == AccountType.bankSavings.name ||
      _account.accountType == AccountType.fixedDeposit.name;

  bool get _supportsMaturity =>
      _account.accountType == AccountType.fixedDeposit.name ||
      _account.accountType == AccountType.other.name;

  bool get _supportsLockIn =>
      _account.accountType == AccountType.mutualFund.name ||
      _account.accountType == AccountType.fixedDeposit.name;

  bool get _supportsPenalty =>
      _account.accountType == AccountType.fixedDeposit.name;

  @override
  void initState() {
    super.initState();
    _account = widget.account;
    _nameController = TextEditingController(text: _account.name);
    _balanceController =
        TextEditingController(text: _account.currentBalance.toString());
    _noteController = TextEditingController(text: _account.note ?? '');
    final initialRate = _usesInterestRate
        ? (_account.interestRate ?? _account.averageReturn)
        : (_account.averageReturn ?? _account.interestRate);
    _rateController = TextEditingController(
      text: initialRate != null ? initialRate.toString() : '',
    );
    _lockingPeriodController = TextEditingController(
      text: _account.lockingPeriod != null
          ? _account.lockingPeriod.toString()
          : '',
    );
    _penaltyController = TextEditingController(
      text: _account.penalty != null ? _account.penalty.toString() : '',
    );
    _maturityDate = _account.maturityDate;
    _availability = GoalAvailability.values.firstWhereOrNull(
            (value) => value.name == _account.goalAvailability) ??
        GoalAvailability.availableNow;
    _availableOn = _account.availableOn;
    _balanceFocusNode.addListener(_normalizeBalanceOnBlur);

    // Load transactions for this account
    WidgetsBinding.instance.addPostFrameCallback((_) {
      TransactionController.to.fetchTransactionsForAccount(_account.id);
    });
  }

  @override
  void dispose() {
    _balanceFocusNode.removeListener(_normalizeBalanceOnBlur);
    _nameController.dispose();
    _balanceController.dispose();
    _noteController.dispose();
    _rateController.dispose();
    _lockingPeriodController.dispose();
    _penaltyController.dispose();
    _nameFocusNode.dispose();
    _balanceFocusNode.dispose();
    super.dispose();
  }

  void _normalizeBalanceOnBlur() {
    if (_balanceFocusNode.hasFocus) return;
    _normalizeBalance();
  }

  void _normalizeBalance() {
    final normalized = CompactAmountParser.normalize(_balanceController.text);
    if (normalized != null && normalized != _balanceController.text) {
      _balanceController.text = normalized;
    }
  }

  Future<void> _saveChanges() async {
    if (_isSaving) return;
    if (!_isEditing) {
      setState(() => _isEditing = true);
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final updatedName = _nameController.text.trim();
    final updatedBalance = CompactAmountParser.parse(_balanceController.text);
    if (updatedBalance == null) return;
    if (AccountController.to.isDuplicateAccount(
      updatedName,
      _account.accountType,
      excludeId: _account.id,
    )) {
      Get.dialog(
        AlertDialog(
          title: const Text('Duplicate Account'),
          content: Text(
            'An account with the name "$updatedName" and type "${AccountController.to.getNameFromType(_account.accountType)}" already exists.\\n\\nPlease choose a different name.',
          ),
          actions: [
            TextButton(
              onPressed: () => Get.back(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    if (_availability == GoalAvailability.availableFromDate &&
        _availableOn == null) {
      CommonUtils.showCommonToast('Available date required',
          'Choose when this money becomes available for goals.');
      return;
    }

    final parsedRate = double.tryParse(_rateController.text.trim());
    final parsedLock = _supportsLockIn
        ? int.tryParse(_lockingPeriodController.text.trim())
        : _account.lockingPeriod;
    final parsedPenalty = _supportsPenalty
        ? double.tryParse(_penaltyController.text.trim())
        : _account.penalty;

    final updated = _copyAccount(
      _account,
      name: updatedName,
      currentBalance: updatedBalance,
      goalAvailability: _availability.name,
      availableOn: _availability == GoalAvailability.availableFromDate
          ? _availableOn
          : null,
      replaceAvailableOn: true,
      note: _noteController.text.trim().isEmpty
          ? null
          : _noteController.text.trim(),
      replaceNote: true,
      interestRate: _usesInterestRate ? parsedRate : null,
      averageReturn: !_usesInterestRate ? parsedRate : null,
      maturityDate: _supportsMaturity ? _maturityDate : _account.maturityDate,
      lockingPeriod: parsedLock,
      penalty: parsedPenalty,
      replaceYieldMetadata: true,
    );

    setState(() => _isSaving = true);
    try {
      CommonUtils.printLog(
          'AccountDetailsScreen: Updating account ${updated.uuid}');
      await AccountController.to.updateAccount(updated);

      if (!mounted) return;
      setState(() {
        _account = updated;
        _isEditing = false;
      });
      CommonUtils.showCommonToast(
        'Success',
        'Account updated successfully',
      );
    } catch (e) {
      CommonUtils.printLog('AccountDetailsScreen: Error updating account: $e');
      if (mounted) {
        CommonUtils.showCommonToast(
          'Account not updated',
          'Reopen the account to check its saved state before trying again.',
          duration: const Duration(seconds: 5),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Account _copyAccount(
    Account source, {
    String? name,
    double? currentBalance,
    String? goalAvailability,
    DateTime? availableOn,
    bool replaceAvailableOn = false,
    String? note,
    bool replaceNote = false,
    double? interestRate,
    double? averageReturn,
    DateTime? maturityDate,
    int? lockingPeriod,
    double? penalty,
    bool replaceYieldMetadata = false,
  }) {
    final copy = Account(
      uuid: source.uuid,
      name: name ?? source.name,
      accountType: source.accountType,
      currentBalance: currentBalance ?? source.currentBalance,
      goalAvailability: goalAvailability ?? source.goalAvailability,
      availableOn: replaceAvailableOn ? availableOn : source.availableOn,
      note: replaceNote ? note : source.note,
      archived: source.archived,
      deletedAt: source.deletedAt,
      schemaVersion: source.schemaVersion,
      syncGeneration: source.syncGeneration,
      lockingPeriod:
          replaceYieldMetadata ? lockingPeriod : source.lockingPeriod,
      maturityDate: replaceYieldMetadata ? maturityDate : source.maturityDate,
      schemeCode: source.schemeCode,
      averageReturn:
          replaceYieldMetadata ? averageReturn : source.averageReturn,
      expenseRatio: source.expenseRatio,
      interestRate: replaceYieldMetadata ? interestRate : source.interestRate,
      penalty: replaceYieldMetadata ? penalty : source.penalty,
      created_at: source.created_at,
      updated_at: source.updated_at,
    );
    copy.id = source.id;
    return copy;
  }

  Future<void> _pickAvailableDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _availableOn ?? DateTime.now().add(const Duration(days: 30)),
      firstDate: DateTime.now(),
      lastDate: DateTime(2100),
    );
    if (picked != null) setState(() => _availableOn = picked);
  }

  Future<void> _pickMaturityDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate:
          _maturityDate ?? DateTime.now().add(const Duration(days: 365)),
      firstDate: DateTime.now(),
      lastDate: DateTime(2100),
    );
    if (picked != null) setState(() => _maturityDate = picked);
  }

  Future<void> _deleteAccount() async {
    final hasActivity = TransactionController.to
        .getTransactionsForAccountUuid(_account.uuid)
        .isNotEmpty;
    if (hasActivity) {
      Get.defaultDialog(
        title: 'Archive account?',
        middleText:
            'This account has goal activity, so it cannot be deleted without breaking history. Archiving keeps that history intact.',
        textConfirm: 'Archive',
        textCancel: 'Cancel',
        onConfirm: () async {
          if (_isSaving) return;
          setState(() => _isSaving = true);
          try {
            await AccountController.to.archiveAccount(_account);
            if (!mounted) return;
            Get.back();
            Get.back();
            CommonUtils.showCommonToast('Account archived',
                'Goal activity remains available in history.');
          } catch (error) {
            CommonUtils.printLog(
                'AccountDetailsScreen: Error archiving account: $error');
            CommonUtils.showCommonToast('Account not archived',
                'Your account was kept active. Please try again.');
          } finally {
            if (mounted) setState(() => _isSaving = false);
          }
        },
      );
      return;
    }
    Get.defaultDialog(
        title: 'Delete Account',
        content: Text(
            'Are you sure you want to delete "${_account.name}"? This action cannot be undone.'),
        textConfirm: 'Delete',
        textCancel: 'Cancel',
        confirmTextColor: Colors.white,
        onConfirm: () async {
          if (_isSaving) return;
          setState(() => _isSaving = true);
          try {
            CommonUtils.printLog(
                'AccountDetailsScreen: Deleting account: ${_account.name}');

            // Delete from database FIRST
            await AccountController.to.deleteAccount(_account.id);
            CommonUtils.printLog(
                'AccountDetailsScreen: Account deleted from database');

            Get.back(); // Close dialog
            Get.back(); // Return to accounts list

            CommonUtils.showCommonToast(
              'Success',
              'Account deleted successfully',
            );
          } catch (e) {
            CommonUtils.printLog(
                'AccountDetailsScreen: Error deleting account: $e');
            Get.back(); // Close dialog
            CommonUtils.showCommonToast(
              'Account not deleted',
              'The account was kept. Please try again.',
              duration: const Duration(seconds: 5),
            );
          } finally {
            if (mounted) setState(() => _isSaving = false);
          }
        });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_isSaving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isEditing ? 'Edit Account' : 'Account Details'),
          elevation: 0,
          actions: [
            IconButton(
              icon: _isSaving
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(_isEditing ? Icons.check_rounded : Icons.edit_rounded),
              onPressed: _isSaving ? null : _saveChanges,
              tooltip: _isEditing ? 'Save account' : 'Edit account',
            ),
            if (!_isEditing)
              IconButton(
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: _isSaving ? null : _deleteAccount,
                tooltip: 'Delete account',
              ),
          ],
        ),
        body: NumericKeyboardActions(
          focusNodes: [_balanceFocusNode],
          child: SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: ResponsiveUtils.maxReadableContentWidth,
                ),
                child: Form(
                  key: _formKey,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Account basics
                        Card(
                          elevation: 2,
                          margin: const EdgeInsets.only(bottom: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(DesignTokens.radius),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Account Information',
                                  style:
                                      TextStyleManager.subtitleStyle(context),
                                ),
                                const SizedBox(height: 16),
                                if (_isEditing) ...[
                                  _buildTextField(
                                    label: 'Account Name',
                                    controller: _nameController,
                                    focusNode: _nameFocusNode,
                                    textInputAction: TextInputAction.next,
                                    onFieldSubmitted: (_) =>
                                        _balanceFocusNode.requestFocus(),
                                    maxLength: 200,
                                    validator: (value) =>
                                        value == null || value.trim().isEmpty
                                            ? 'Enter an account name'
                                            : null,
                                  ),
                                  const SizedBox(height: 12),
                                  _buildTextField(
                                    label: 'Current Balance',
                                    controller: _balanceController,
                                    focusNode: _balanceFocusNode,
                                    prefixText:
                                        '${HomeController.to.selectedCurrency.value?.symbol ?? "₹"} ',
                                    hintText: 'e.g. 45k or 1.2 L',
                                    keyboardType: TextInputType.text,
                                    textInputAction: TextInputAction.done,
                                    onFieldSubmitted: (_) =>
                                        _normalizeBalance(),
                                    autocorrect: false,
                                    enableSuggestions: false,
                                    inputFormatters: [
                                      FilteringTextInputFormatter.allow(
                                          RegExp(r'[0-9a-zA-Z.,\s]')),
                                      LengthLimitingTextInputFormatter(24),
                                    ],
                                    validator: (value) {
                                      if (value == null || value.isEmpty) {
                                        return 'Enter balance';
                                      }
                                      final parsed =
                                          CompactAmountParser.parse(value);
                                      if (parsed == null) {
                                        return 'Use a number or shorthand like 45k or 1.2 L';
                                      }
                                      if (parsed < 0) {
                                        return 'Balance cannot be negative';
                                      }
                                      if (parsed > 999999999999) {
                                        return 'Balance too large';
                                      }
                                      return null;
                                    },
                                  ),
                                  const SizedBox(height: DesignTokens.spacingS),
                                  CompactAmountFeedback(
                                    controller: _balanceController,
                                    helperText:
                                        'Shorthand converts automatically, for example 45k → 45,000',
                                  ),
                                  ..._buildTypeSpecificFields(),
                                ] else
                                  _buildAccountSummary(),
                              ],
                            ),
                          ),
                        ),

                        // Transaction history
                        Card(
                          elevation: 2,
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(DesignTokens.radius),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Transaction History',
                                  style:
                                      TextStyleManager.subtitleStyle(context),
                                ),
                                const SizedBox(height: 16),
                                _buildTransactionList(),
                              ],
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
    );
  }

  Widget _buildTextField({
    required String label,
    required TextEditingController controller,
    bool enabled = true,
    TextInputType keyboardType = TextInputType.text,
    List<TextInputFormatter>? inputFormatters,
    String? Function(String?)? validator,
    TextInputAction? textInputAction,
    FocusNode? focusNode,
    ValueChanged<String>? onFieldSubmitted,
    int? maxLength,
    bool autocorrect = true,
    bool enableSuggestions = true,
    String? prefixText,
    String? hintText,
  }) {
    return TextFormField(
      controller: controller,
      focusNode: focusNode,
      enabled: enabled,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      textInputAction: textInputAction,
      onFieldSubmitted: onFieldSubmitted,
      onTapOutside: (_) => FocusScope.of(context).unfocus(),
      maxLength: maxLength,
      autocorrect: autocorrect,
      enableSuggestions: enableSuggestions,
      decoration: InputDecoration(
        labelText: label,
        prefixText: prefixText,
        hintText: hintText,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(DesignTokens.radius)),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      ),
      style: TextStyleManager.bodyStyle(context),
      validator: validator,
    );
  }

  Widget _buildAccountSummary() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final accountType =
        AccountController.to.getNameFromType(_account.accountType);
    final parsedBalance = CompactAmountParser.parse(_balanceController.text) ??
        _account.currentBalance;
    final balance =
        '${HomeController.to.selectedCurrency.value?.symbol ?? "\$"}${CompactAmountParser.format(parsedBalance)}';
    final note = _noteController.text.trim();

    return LayoutBuilder(
      builder: (context, constraints) {
        final useTwoColumnMetadata = !ResponsiveUtils.isMobile(context) &&
            constraints.maxWidth >= ResponsiveUtils.mobileBreakpoint;
        final metadata = [
          _buildSummaryMetadataRow(
            label: 'Account type',
            value: accountType,
          ),
          _buildSummaryMetadataRow(
            label: 'Available for goals',
            value: _goalAvailabilityLabel(),
          ),
        ];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              container: true,
              header: true,
              label: 'Account name',
              value: _account.name,
              child: ExcludeSemantics(
                child: Text(
                  _account.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              accountType,
              style: TextStyleManager.bodyStyle(context).copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'CURRENT BALANCE',
              style: TextStyleManager.captionStyle(context).copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            Semantics(
              container: true,
              label: 'Current balance',
              value: balance,
              child: ExcludeSemantics(
                child: Text(
                  balance,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 20),
            const Divider(height: 1),
            if (useTwoColumnMetadata)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: metadata[0]),
                  const SizedBox(height: 56, child: VerticalDivider()),
                  Expanded(child: metadata[1]),
                ],
              )
            else
              Column(
                children: [
                  metadata[0],
                  const Divider(height: 1),
                  metadata[1],
                ],
              ),
            if (note.isNotEmpty) ...[
              const Divider(height: 1),
              _buildSummaryMetadataRow(label: 'Note', value: note),
            ],
            if (_account.interestRate != null ||
                _account.averageReturn != null) ...[
              const Divider(height: 1),
              _buildSummaryMetadataRow(
                label: _usesInterestRate
                    ? 'Interest rate'
                    : 'Expected return',
                value:
                    '${(_account.interestRate ?? _account.averageReturn)!.toStringAsFixed(1)}% p.a.',
              ),
            ],
            if (_account.maturityDate != null) ...[
              const Divider(height: 1),
              _buildSummaryMetadataRow(
                label: 'Maturity date',
                value: DateTimeUtils.formatTargetDate(_account.maturityDate!),
              ),
            ],
            if (_account.lockingPeriod != null &&
                _account.lockingPeriod! > 0) ...[
              const Divider(height: 1),
              _buildSummaryMetadataRow(
                label: 'Lock-in period',
                value: '${_account.lockingPeriod} months',
              ),
            ],
            if (_account.penalty != null && _account.penalty! > 0) ...[
              const Divider(height: 1),
              _buildSummaryMetadataRow(
                label: 'Early withdrawal penalty',
                value: '${_account.penalty!.toStringAsFixed(1)}%',
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildSummaryMetadataRow({
    required String label,
    required String value,
  }) {
    final theme = Theme.of(context);
    return Semantics(
      container: true,
      label: label,
      value: value,
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyleManager.bodyStyle(context).copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Flexible(
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  style: TextStyleManager.bodyStyle(context).copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildTypeSpecificFields() {
    return [
      const SizedBox(height: 12),
      DropdownButtonFormField<GoalAvailability>(
        initialValue: _availability,
        decoration: const InputDecoration(labelText: 'Goal availability'),
        items: const [
          DropdownMenuItem(
              value: GoalAvailability.availableNow,
              child: Text('Available now')),
          DropdownMenuItem(
              value: GoalAvailability.availableFromDate,
              child: Text('Available from a date')),
          DropdownMenuItem(
              value: GoalAvailability.trackingOnly,
              child: Text('Track only — not for goals')),
        ],
        onChanged: (value) => setState(
            () => _availability = value ?? GoalAvailability.availableNow),
      ),
      if (_availability == GoalAvailability.availableFromDate) ...[
        const SizedBox(height: 12),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(_availableOn == null
              ? 'Choose available date'
              : DateTimeUtils.formatTargetDate(_availableOn!)),
          trailing: const Icon(Icons.calendar_today_outlined),
          onTap: _pickAvailableDate,
        ),
      ],
      const SizedBox(height: 12),
      _buildTextField(label: 'Note', controller: _noteController),
      const SizedBox(height: 12),
      _buildTextField(
        label: _usesInterestRate
            ? 'Annual interest rate (% p.a., optional)'
            : 'Expected annual return (% p.a., optional)',
        controller: _rateController,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
        ],
        validator: (value) {
          final text = value?.trim() ?? '';
          if (text.isEmpty) return null;
          final parsed = double.tryParse(text);
          if (parsed == null || parsed < 0 || parsed > 50) {
            return 'Enter a rate between 0 and 50%';
          }
          return null;
        },
      ),
      if (_supportsMaturity) ...[
        const SizedBox(height: 12),
        ListTile(
          key: const ValueKey('account-details-maturity-picker'),
          contentPadding: EdgeInsets.zero,
          title: Text(_maturityDate == null
              ? 'Maturity date (optional)'
              : 'Matures ${DateTimeUtils.formatTargetDate(_maturityDate!)}'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_maturityDate != null)
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: 'Clear maturity date',
                  onPressed: () => setState(() => _maturityDate = null),
                ),
              const Icon(Icons.calendar_today_outlined),
            ],
          ),
          onTap: _pickMaturityDate,
        ),
      ],
      if (_supportsLockIn) ...[
        const SizedBox(height: 12),
        _buildTextField(
          label: 'Lock-in period (months, optional)',
          controller: _lockingPeriodController,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          validator: (value) {
            final text = value?.trim() ?? '';
            if (text.isEmpty) return null;
            final parsed = int.tryParse(text);
            if (parsed == null || parsed < 0 || parsed > 360) {
              return 'Enter months between 0 and 360';
            }
            return null;
          },
        ),
      ],
      if (_supportsPenalty) ...[
        const SizedBox(height: 12),
        _buildTextField(
          label: 'Early withdrawal penalty (% optional)',
          controller: _penaltyController,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          ],
          validator: (value) {
            final text = value?.trim() ?? '';
            if (text.isEmpty) return null;
            final parsed = double.tryParse(text);
            if (parsed == null || parsed < 0 || parsed > 25) {
              return 'Enter penalty between 0 and 25%';
            }
            return null;
          },
        ),
      ],
    ];
  }

  String _goalAvailabilityLabel() {
    if (_account.archived) return 'Archived — not for goals';
    return switch (_availability) {
      GoalAvailability.availableNow => 'Available now',
      GoalAvailability.availableFromDate => _availableOn == null
          ? 'Available from a date'
          : 'Available from ${DateTimeUtils.formatTargetDate(_availableOn!)}',
      GoalAvailability.trackingOnly => 'Track only — not for goals',
    };
  }

  Widget _buildTransactionList() {
    return Obx(() {
      final transactions =
          TransactionController.to.getTransactionsForAccountUuid(_account.uuid);

      if (transactions.isEmpty) {
        return _buildEmptyTransactionState();
      }

      return ListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: transactions.length,
        itemBuilder: (context, index) {
          final tx = transactions[index];
          final isCredit = tx.type.toLowerCase() == 'credit';
          final isDarkMode = Theme.of(context).brightness == Brightness.dark;
          final amountColor = isCredit
              ? (isDarkMode ? Colors.green.shade400 : Colors.green.shade800)
              : (isDarkMode ? Colors.red.shade400 : Colors.red.shade700);
          final title = CommonUtils.checkIfNotNull(tx.note)
              ? tx.note!
              : (isCredit ? 'Deposit' : 'Withdrawal');
          final amount = Text(
            '${isCredit ? '+' : '-'}${HomeController.to.selectedCurrency.value?.symbol}${tx.amount.toStringAsFixed(2)}',
            style: TextStyleManager.bodyStyle(context).copyWith(
              color: amountColor,
              fontWeight: FontWeight.bold,
            ),
          );

          return Card(
            elevation: 0,
            margin: const EdgeInsets.symmetric(vertical: 4),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(DesignTokens.radius),
              side: BorderSide(color: Theme.of(context).colorScheme.outline),
            ),
            child: LayoutBuilder(builder: (context, constraints) {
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

              // Preserve native text scaling instead of squeezing the label
              // beside the avatar and a full-precision financial amount.
              final stackAmount =
                  textWidth(title, TextStyleManager.bodyStyle(context)) +
                          textWidth(amount.data!, amount.style!) +
                          112 >
                      constraints.maxWidth;
              final date = Text(
                DateTimeUtils.formatTransactionDate(tx.date),
                style: TextStyleManager.captionStyle(context),
              );
              return ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                leading: CircleAvatar(
                  backgroundColor:
                      isCredit ? Colors.green.shade100 : Colors.red.shade100,
                  child: Icon(
                    isCredit
                        ? Icons.arrow_downward_rounded
                        : Icons.arrow_upward_rounded,
                    color: isCredit ? Colors.green : Colors.red,
                    size: 20,
                  ),
                ),
                title: Text(
                  title,
                  style: TextStyleManager.bodyStyle(context),
                ),
                subtitle: stackAmount
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [date, const SizedBox(height: 4), amount],
                      )
                    : date,
                trailing: stackAmount ? null : amount,
                onTap: () async {
                  // Open edit dialog
                  final result = await Get.bottomSheet(
                    TransactionEditDialog(transaction: tx),
                    isScrollControlled: true,
                    ignoreSafeArea: false,
                  );
                  // Refresh if transaction was edited/deleted
                  if (result == true) {
                    setState(() {});
                  }
                },
              );
            }),
          );
        },
      );
    });
  }

  Widget _buildEmptyTransactionState() {
    return Container(
      constraints: const BoxConstraints(minHeight: 200),
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: EmptyStateWidget(
        title: 'No Transactions',
        titleFontSize: 18,
        artwork: EmptyStateArtwork.transactions,
        message: 'Transactions for this account will appear here',
        icon: Icons.receipt_long_outlined,
        iconSize: 40,
        showQuote: false,
      ),
    );
  }
}
