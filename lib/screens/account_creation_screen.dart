import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../controllers/account_controller.dart';
import '../controllers/home_controller.dart';
import '../models/account.dart';
import '../services/form_draft_store.dart';
import '../theme/design_tokens.dart';
import '../utils/compact_amount_parser.dart';
import '../utils/common_utils.dart';
import '../utils/responsive_utils.dart';
import '../widgets/draft_restored_notice.dart';
import '../widgets/compact_amount_feedback.dart';
import '../widgets/numeric_keyboard_actions.dart';
import '../widgets/premium/premium_button.dart';
import '../widgets/responsive_page_frame.dart';

class AccountCreationScreen extends StatefulWidget {
  const AccountCreationScreen({super.key});

  @override
  State<AccountCreationScreen> createState() => _AccountCreationScreenState();
}

class _AccountCreationScreenState extends State<AccountCreationScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _balanceController = TextEditingController();
  final _noteController = TextEditingController();
  final _rateController = TextEditingController();
  final _lockingPeriodController = TextEditingController();
  final _penaltyController = TextEditingController();
  final _nameFocusNode = FocusNode();
  final _balanceFocusNode = FocusNode();
  final _isCreating = false.obs;
  final _draftStore = FormDraftStore.instance;
  final DraftRestoredNoticeController _draftNoticeController =
      DraftRestoredNoticeController();

  Timer? _draftTimer;
  bool _restoringDraft = false;

  AccountType? _selectedType;
  GoalAvailability _availability = GoalAvailability.availableNow;
  DateTime? _availableOn;
  DateTime? _maturityDate;
  bool _showAvailability = false;
  bool _showReturnsSection = false;

  @override
  void initState() {
    super.initState();
    _nameController.addListener(_scheduleDraftSave);
    _balanceController.addListener(_scheduleDraftSave);
    _noteController.addListener(_scheduleDraftSave);
    _rateController.addListener(_scheduleDraftSave);
    _lockingPeriodController.addListener(_scheduleDraftSave);
    _penaltyController.addListener(_scheduleDraftSave);
    _balanceFocusNode.addListener(_normalizeBalanceOnBlur);
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreDraft());
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _draftNoticeController.dispose();
    _nameController.removeListener(_scheduleDraftSave);
    _balanceController.removeListener(_scheduleDraftSave);
    _noteController.removeListener(_scheduleDraftSave);
    _rateController.removeListener(_scheduleDraftSave);
    _lockingPeriodController.removeListener(_scheduleDraftSave);
    _penaltyController.removeListener(_scheduleDraftSave);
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

  void _scheduleDraftSave() {
    if (_restoringDraft || _isCreating.value) return;
    _draftNoticeController.dismiss();
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 350), _saveDraft);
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

  Future<void> _saveDraft() async {
    await _draftStore.save(
      profileKey: FormDraftStore.currentProfileKey(),
      type: FormDraftType.accountCreation,
      fields: <String, Object?>{
        'name': _nameController.text,
        'balance': _balanceController.text,
        'note': _noteController.text,
        'accountType': _selectedType?.name,
        'availability': _availability.name,
        'availableOn': _availableOn?.toUtc().toIso8601String(),
        'rate': _rateController.text,
        'lockingPeriod': _lockingPeriodController.text,
        'penalty': _penaltyController.text,
        'maturityDate': _maturityDate?.toUtc().toIso8601String(),
      },
    );
  }

  Future<void> _restoreDraft() async {
    final draft = await _draftStore.restore(
      profileKey: FormDraftStore.currentProfileKey(),
      type: FormDraftType.accountCreation,
    );
    if (!mounted || draft == null) return;

    _restoringDraft = true;
    final fields = draft.fields;
    _nameController.text = fields['name']?.toString() ?? '';
    _balanceController.text = fields['balance']?.toString() ?? '';
    _noteController.text = fields['note']?.toString() ?? '';
    _rateController.text = fields['rate']?.toString() ?? '';
    _lockingPeriodController.text =
        fields['lockingPeriod']?.toString() ?? '';
    _penaltyController.text = fields['penalty']?.toString() ?? '';
    setState(() {
      _selectedType = _accountType(fields['accountType']?.toString());
      _availability = _goalAvailability(fields['availability']?.toString()) ??
          GoalAvailability.availableNow;
      _availableOn = DateTime.tryParse(fields['availableOn']?.toString() ?? '');
      _maturityDate =
          DateTime.tryParse(fields['maturityDate']?.toString() ?? '');
      _showAvailability = _availability != GoalAvailability.availableNow ||
          _noteController.text.trim().isNotEmpty;
      _showReturnsSection = _rateController.text.trim().isNotEmpty ||
          _lockingPeriodController.text.trim().isNotEmpty ||
          _penaltyController.text.trim().isNotEmpty ||
          _maturityDate != null;
    });
    _restoringDraft = false;

    _draftNoticeController.show(onClear: _clearDraftAndForm);
  }

  AccountType? _accountType(String? name) {
    for (final type in AccountType.values) {
      if (type.name == name) return type;
    }
    return null;
  }

  GoalAvailability? _goalAvailability(String? name) {
    for (final value in GoalAvailability.values) {
      if (value.name == name) return value;
    }
    return null;
  }

  void _clearDraftAndForm() {
    _draftNoticeController.dismiss();
    _draftTimer?.cancel();
    _restoringDraft = true;
    _nameController.clear();
    _balanceController.clear();
    _noteController.clear();
    _rateController.clear();
    _lockingPeriodController.clear();
    _penaltyController.clear();
    setState(() {
      _selectedType = null;
      _availability = GoalAvailability.availableNow;
      _availableOn = null;
      _maturityDate = null;
      _showAvailability = false;
      _showReturnsSection = false;
    });
    _restoringDraft = false;
    _draftStore.clear(
      profileKey: FormDraftStore.currentProfileKey(),
      type: FormDraftType.accountCreation,
    );
  }

  String _typeLabel(AccountType type) {
    switch (type) {
      case AccountType.bankSavings:
        return 'Bank account';
      case AccountType.mutualFund:
        return 'Mutual fund';
      case AccountType.fixedDeposit:
        return 'Fixed deposit';
      case AccountType.piggyBank:
        return 'Cash / Piggy bank';
      case AccountType.other:
        return 'Other';
    }
  }

  String get _valueLabel {
    switch (_selectedType) {
      case AccountType.mutualFund:
        return 'Current value';
      case AccountType.fixedDeposit:
        return 'Deposit value';
      case AccountType.bankSavings:
        return 'Available balance';
      default:
        return 'Current amount';
    }
  }

  String get _nameHint {
    switch (_selectedType) {
      case AccountType.mutualFund:
        return 'e.g. My equity fund';
      case AccountType.fixedDeposit:
        return 'e.g. Family FD';
      case AccountType.bankSavings:
        return 'e.g. Salary account';
      case AccountType.piggyBank:
        return 'e.g. Home cash';
      default:
        return 'e.g. My savings';
    }
  }

  Future<void> _pickAvailableDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _availableOn ?? DateTime.now().add(const Duration(days: 30)),
      firstDate: DateTime.now(),
      lastDate: DateTime(2100),
    );
    if (picked != null) setState(() => _availableOn = picked);
    if (picked != null) _scheduleDraftSave();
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
    if (picked != null) _scheduleDraftSave();
  }

  bool get _usesInterestRate =>
      _selectedType == AccountType.bankSavings ||
      _selectedType == AccountType.fixedDeposit;

  bool get _supportsMaturity =>
      _selectedType == AccountType.fixedDeposit ||
      _selectedType == AccountType.other;

  bool get _supportsLockIn =>
      _selectedType == AccountType.mutualFund ||
      _selectedType == AccountType.fixedDeposit;

  bool get _supportsPenalty => _selectedType == AccountType.fixedDeposit;

  Future<void> _createAccount() async {
    _draftNoticeController.dismiss();
    if (_isCreating.value || !_formKey.currentState!.validate()) return;
    if (_selectedType == null) return;
    if (_availability == GoalAvailability.availableFromDate &&
        _availableOn == null) {
      CommonUtils.showCommonToast('Available date required',
          'Choose when this money becomes available for goals.');
      return;
    }

    final name = _nameController.text.trim();
    final type = _selectedType!.name;
    if (AccountController.to.isDuplicateAccount(name, type)) {
      CommonUtils.showCommonToast('Account already exists',
          'Use a different nickname for this ${_typeLabel(_selectedType!).toLowerCase()}.');
      return;
    }

    final balance = CompactAmountParser.parse(_balanceController.text);
    if (balance == null) return;

    final rate = double.tryParse(_rateController.text.trim());
    final lockingPeriod = _supportsLockIn
        ? int.tryParse(_lockingPeriodController.text.trim())
        : null;
    final penalty = _supportsPenalty
        ? double.tryParse(_penaltyController.text.trim())
        : null;

    _isCreating.value = true;
    try {
      final account = Account(
        name: name,
        accountType: type,
        currentBalance: balance,
        goalAvailability: _availability.name,
        availableOn: _availability == GoalAvailability.availableFromDate
            ? _availableOn
            : null,
        note: _noteController.text.trim().isEmpty
            ? null
            : _noteController.text.trim(),
        interestRate: _usesInterestRate ? rate : null,
        averageReturn: !_usesInterestRate ? rate : null,
        maturityDate: _supportsMaturity ? _maturityDate : null,
        lockingPeriod: lockingPeriod,
        penalty: penalty,
      );
      await AccountController.to.addAccount(account);
      await _draftStore.clear(
        profileKey: FormDraftStore.currentProfileKey(),
        type: FormDraftType.accountCreation,
      );
      if (!mounted) return;
      Navigator.pop(context, true);
      CommonUtils.showCommonToast(
          'Account created', '${account.name} is ready for goal tracking.');
    } catch (error) {
      CommonUtils.showCommonToast('Could not create account', error.toString(),
          duration: const Duration(seconds: 5));
    } finally {
      _isCreating.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final currency = HomeController.to.selectedCurrency.value?.symbol ?? '₹';
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _draftNoticeController.dismiss();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Add account')),
        body: NumericKeyboardActions(
          focusNodes: [_balanceFocusNode],
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: ResponsiveUtils.maxFormContentWidth,
                ),
                child: Form(
                  key: _formKey,
                  child: ListView(
                    padding: const EdgeInsets.all(DesignTokens.spacingL),
                    children: [
                      const FormPageIntro(
                        title: 'What are you tracking?',
                        description:
                            'GoalX records the value you enter. It does not connect to or move money from this account.',
                      ),
                      const SizedBox(height: DesignTokens.spacingXl),
                      Semantics(
                        identifier: 'account-type',
                        child: DropdownButtonFormField<AccountType>(
                          value: _selectedType,
                          decoration:
                              const InputDecoration(labelText: 'Account type'),
                          items: AccountType.values
                              .map((type) => DropdownMenuItem(
                                  value: type, child: Text(_typeLabel(type))))
                              .toList(),
                          onChanged: (type) {
                            setState(() => _selectedType = type);
                            _scheduleDraftSave();
                          },
                          validator: (type) =>
                              type == null ? 'Choose an account type' : null,
                        ),
                      ),
                      const SizedBox(height: DesignTokens.spacingL),
                      TextFormField(
                        controller: _nameController,
                        focusNode: _nameFocusNode,
                        decoration: InputDecoration(
                            labelText: 'Nickname', hintText: _nameHint),
                        textInputAction: TextInputAction.next,
                        onFieldSubmitted: (_) =>
                            _balanceFocusNode.requestFocus(),
                        onTapOutside: (_) => FocusScope.of(context).unfocus(),
                        maxLength: 200,
                        validator: (value) =>
                            value == null || value.trim().isEmpty
                                ? 'Enter a nickname'
                                : null,
                      ),
                      const SizedBox(height: DesignTokens.spacingM),
                      Semantics(
                        identifier: 'account-current-amount',
                        textField: true,
                        child: TextFormField(
                          key: const ValueKey('account-current-amount'),
                          controller: _balanceController,
                          focusNode: _balanceFocusNode,
                          decoration: InputDecoration(
                            labelText: _valueLabel,
                            prefixText: '$currency ',
                            hintText: 'e.g. 45k or 1.2 L',
                          ),
                          keyboardType: TextInputType.text,
                          textInputAction: TextInputAction.done,
                          autocorrect: false,
                          enableSuggestions: false,
                          onFieldSubmitted: (_) => _normalizeBalance(),
                          onTapOutside: (_) => FocusScope.of(context).unfocus(),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                                RegExp(r'[0-9a-zA-Z.,\s]')),
                            LengthLimitingTextInputFormatter(24),
                          ],
                          validator: (value) {
                            final amount =
                                CompactAmountParser.parse(value ?? '');
                            if (amount == null) {
                              return 'Use a number or shorthand like 45k or 1.2 L';
                            }
                            if (!amount.isFinite || amount < 0) {
                              return 'Amount must be zero or more';
                            }
                            if (amount > CompactAmountParser.maximumAmount) {
                              return 'Amount is too large';
                            }
                            return null;
                          },
                        ),
                      ),
                      const SizedBox(height: DesignTokens.spacingS),
                      CompactAmountFeedback(
                        controller: _balanceController,
                        helperText:
                            'Shorthand converts automatically, for example 45k → 45,000',
                        semanticsIdentifier: 'account-current-amount-feedback',
                      ),
                      const SizedBox(height: DesignTokens.spacingL),
                      Card(
                        child: ExpansionTile(
                          initiallyExpanded: _showAvailability,
                          onExpansionChanged: (value) =>
                              setState(() => _showAvailability = value),
                          title: const Text('Goal availability'),
                          subtitle: const Text(
                              'Optional — helps GoalX warn before using unavailable money'),
                          childrenPadding: const EdgeInsets.fromLTRB(
                            DesignTokens.spacingL,
                            DesignTokens.spacingL,
                            DesignTokens.spacingL,
                            DesignTokens.spacingL,
                          ),
                          children: [
                            DropdownButtonFormField<GoalAvailability>(
                              value: _availability,
                              decoration: const InputDecoration(
                                  labelText: 'Availability'),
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
                              onChanged: (value) {
                                setState(() {
                                  _availability =
                                      value ?? GoalAvailability.availableNow;
                                  if (_availability !=
                                      GoalAvailability.availableFromDate) {
                                    _availableOn = null;
                                  }
                                });
                                _scheduleDraftSave();
                              },
                            ),
                            if (_availability ==
                                GoalAvailability.availableFromDate) ...[
                              const SizedBox(height: DesignTokens.spacingM),
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(_availableOn == null
                                    ? 'Choose available date'
                                    : '${_availableOn!.day}/${_availableOn!.month}/${_availableOn!.year}'),
                                trailing:
                                    const Icon(Icons.calendar_today_outlined),
                                onTap: _pickAvailableDate,
                              ),
                            ],
                            const SizedBox(height: DesignTokens.spacingM),
                            TextFormField(
                              controller: _noteController,
                              decoration: const InputDecoration(
                                  labelText: 'Note (optional)'),
                              maxLength: 500,
                              maxLines: 2,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: DesignTokens.spacingM),
                      Card(
                        child: ExpansionTile(
                          key: const ValueKey('account-returns-expansion'),
                          initiallyExpanded: _showReturnsSection,
                          onExpansionChanged: (value) =>
                              setState(() => _showReturnsSection = value),
                          title: const Text('Returns & maturity (optional)'),
                          subtitle: const Text(
                              'Powers illustrative goal forecasts and FD maturity reminders'),
                          childrenPadding: const EdgeInsets.all(
                            DesignTokens.spacingL,
                          ),
                          children: [
                            TextFormField(
                              key: const ValueKey('account-rate-input'),
                              controller: _rateController,
                              decoration: InputDecoration(
                                labelText: _usesInterestRate
                                    ? 'Annual interest rate (% p.a.)'
                                    : 'Expected annual return (% p.a.)',
                                hintText: _usesInterestRate
                                    ? 'e.g. 7.1'
                                    : 'e.g. 11.5',
                                suffixText: '%',
                              ),
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                      decimal: true),
                              inputFormatters: [
                                FilteringTextInputFormatter.allow(
                                    RegExp(r'[0-9.]')),
                              ],
                              validator: (v) {
                                final text = v?.trim() ?? '';
                                if (text.isEmpty) return null;
                                final parsed = double.tryParse(text);
                                if (parsed == null ||
                                    parsed < 0 ||
                                    parsed > 50) {
                                  return 'Enter a rate between 0 and 50%';
                                }
                                return null;
                              },
                            ),
                            if (_supportsMaturity) ...[
                              const SizedBox(height: DesignTokens.spacingM),
                              ListTile(
                                key: const ValueKey('account-maturity-picker'),
                                contentPadding: EdgeInsets.zero,
                                title: Text(_maturityDate == null
                                    ? 'Maturity date (optional)'
                                    : 'Matures on ${_maturityDate!.day}/${_maturityDate!.month}/${_maturityDate!.year}'),
                                subtitle: const Text(
                                    'Sends 30-day & 7-day reminders when enabled'),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_maturityDate != null)
                                      IconButton(
                                        icon: const Icon(Icons.close, size: 18),
                                        tooltip: 'Clear maturity date',
                                        onPressed: () {
                                          setState(() => _maturityDate = null);
                                          _scheduleDraftSave();
                                        },
                                      ),
                                    const Icon(Icons.calendar_today_outlined),
                                  ],
                                ),
                                onTap: _pickMaturityDate,
                              ),
                            ],
                            if (_supportsLockIn) ...[
                              const SizedBox(height: DesignTokens.spacingM),
                              TextFormField(
                                key: const ValueKey('account-lockin-input'),
                                controller: _lockingPeriodController,
                                decoration: const InputDecoration(
                                  labelText: 'Lock-in period (months, optional)',
                                  hintText: 'e.g. 36 for ELSS / FD lock',
                                  suffixText: 'mo',
                                ),
                                keyboardType: TextInputType.number,
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                ],
                                validator: (v) {
                                  final text = v?.trim() ?? '';
                                  if (text.isEmpty) return null;
                                  final parsed = int.tryParse(text);
                                  if (parsed == null ||
                                      parsed < 0 ||
                                      parsed > 360) {
                                    return 'Enter months between 0 and 360';
                                  }
                                  return null;
                                },
                              ),
                            ],
                            if (_supportsPenalty) ...[
                              const SizedBox(height: DesignTokens.spacingM),
                              TextFormField(
                                key: const ValueKey('account-penalty-input'),
                                controller: _penaltyController,
                                decoration: const InputDecoration(
                                  labelText: 'Early withdrawal penalty (% optional)',
                                  hintText: 'e.g. 1.0',
                                  suffixText: '%',
                                ),
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                        decimal: true),
                                inputFormatters: [
                                  FilteringTextInputFormatter.allow(
                                      RegExp(r'[0-9.]')),
                                ],
                                validator: (v) {
                                  final text = v?.trim() ?? '';
                                  if (text.isEmpty) return null;
                                  final parsed = double.tryParse(text);
                                  if (parsed == null ||
                                      parsed < 0 ||
                                      parsed > 25) {
                                    return 'Enter penalty between 0 and 25%';
                                  }
                                  return null;
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: DesignTokens.spacingXl),
                      Semantics(
                        identifier: 'account-create-submit',
                        button: true,
                        child: Obx(() => PremiumButton(
                              label: 'Add account',
                              onPressed:
                                  _isCreating.value ? null : _createAccount,
                              isLoading: _isCreating.value,
                            )),
                      ),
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
