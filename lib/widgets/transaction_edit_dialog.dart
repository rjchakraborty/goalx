import 'package:flutter/material.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/widgets/numeric_keyboard_actions.dart';
import 'package:goal_x/widgets/transaction_activity_selector.dart';
import 'package:goal_x/widgets/compact_amount_feedback.dart';

/// Simple, user-friendly dialog for editing transactions
/// Handles ledger management automatically
class TransactionEditDialog extends StatefulWidget {
  final AccountTransaction transaction;

  const TransactionEditDialog({
    super.key,
    required this.transaction,
  });

  @override
  State<TransactionEditDialog> createState() => _TransactionEditDialogState();
}

class _TransactionEditDialogState extends State<TransactionEditDialog> {
  late TextEditingController _amountController;
  late TextEditingController _noteController;
  late TextEditingController _dateController;
  final FocusNode _amountFocusNode = FocusNode();
  late String _selectedType;
  late DateTime _selectedDate;
  final _formKey = GlobalKey<FormState>();
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _amountController = TextEditingController(
        text: CompactAmountParser.format(widget.transaction.amount));
    _noteController =
        TextEditingController(text: widget.transaction.note ?? '');
    _selectedType = widget.transaction.type;
    _selectedDate = widget.transaction.date;
    _dateController = TextEditingController(
        text: DateTimeUtils.formatFriendlyDateTime(_selectedDate));
    _amountFocusNode.addListener(_normalizeAmountOnBlur);
  }

  @override
  void dispose() {
    _amountFocusNode.removeListener(_normalizeAmountOnBlur);
    _amountController.dispose();
    _noteController.dispose();
    _dateController.dispose();
    _amountFocusNode.dispose();
    super.dispose();
  }

  void _normalizeAmountOnBlur() {
    if (_amountFocusNode.hasFocus) return;
    final normalized = CompactAmountParser.normalize(_amountController.text);
    if (normalized != null && normalized != _amountController.text) {
      _amountController.text = normalized;
    }
  }

  Future<void> _pickDate() async {
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked != null) {
      setState(() {
        _selectedDate = picked;
        _dateController.text = DateTimeUtils.formatFriendlyDateTime(picked);
      });
    }
  }

  Future<void> _saveChanges() async {
    if (_isLoading) return;
    if (!_formKey.currentState!.validate()) {
      CommonUtils.showCommonToast(
        'Invalid Input',
        'Please check your entries',
      );
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      final newAmount = CompactAmountParser.parse(_amountController.text);
      if (newAmount == null || newAmount <= 0) {
        CommonUtils.showCommonToast(
          'Invalid Amount',
          'Please enter a valid positive number',
        );
        setState(() {
          _isLoading = false;
        });
        return;
      }

      final newNote = _noteController.text.trim();

      final success = await TransactionController.to.updateTransaction(
        oldTransaction: widget.transaction,
        newAmount: newAmount,
        newType: _selectedType,
        newDate: _selectedDate,
        newNote: newNote.isEmpty ? null : newNote,
      );

      if (success) {
        // Update goal amounts asynchronously to avoid blocking
        Future.microtask(() => GoalController.to.updateGoalsCurrentAmounts());
        if (mounted) Navigator.of(context).pop(true);
      } else {
        setState(() {
          _isLoading = false;
        });
      }
    } catch (e) {
      CommonUtils.showCommonToast(
        'Error',
        'Failed to save changes: ${e.toString()}',
        duration: const Duration(seconds: 5),
      );
      setState(() {
        _isLoading = false;
      });
    }
  }

  Future<void> _deleteTransaction() async {
    // Show confirmation dialog
    final confirm = await Get.dialog<bool>(
      AlertDialog(
        title: Text('Delete goal activity?',
            style: TextStyleManager.headerStyle(context)),
        content: Text(
          'This removes the activity from goal progress and reverses its effect on the account balance.',
          style: TextStyleManager.bodyStyle(context),
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(result: false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Get.back(result: true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      setState(() {
        _isLoading = true;
      });

      try {
        final success = await TransactionController.to
            .deleteTransaction(widget.transaction);

        if (success) {
          // Update goal amounts asynchronously to avoid blocking
          Future.microtask(() => GoalController.to.updateGoalsCurrentAmounts());
          if (mounted) Navigator.of(context).pop(true);
        } else {
          setState(() {
            _isLoading = false;
          });
        }
      } catch (e) {
        CommonUtils.showCommonToast(
          'Error',
          'Failed to delete transaction: ${e.toString()}',
          duration: const Duration(seconds: 5),
        );
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final currencySymbol =
        HomeController.to.selectedCurrency.value?.symbol ?? '\$';
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return NumericKeyboardActions(
      focusNodes: [_amountFocusNode],
      isDialog: true,
      child: Container(
        margin: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.9,
        ),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Drag handle
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 4),
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .onSurfaceVariant
                      .withOpacity(0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            // Header
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.edit_rounded,
                      color: Theme.of(context).primaryColor),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Edit Transaction',
                      style: TextStyleManager.headerStyle(context),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                    tooltip: 'Close',
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: Theme.of(context).dividerColor),
            // Scrollable content
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + bottomInset),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Account info (read-only)
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceVariant
                              .withOpacity(0.5),
                          borderRadius:
                              BorderRadius.circular(DesignTokens.radius),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.account_balance_wallet_rounded,
                                size: 16,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                widget.transaction.accountName ?? 'Account',
                                style: TextStyleManager.bodyStyle(context)
                                    .copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 16),

                      TransactionActivitySelector(
                        schemaVersion: widget.transaction.schemaVersion,
                        value: _selectedType == 'debit'
                            ? TransactionType.debit
                            : TransactionType.credit,
                        enabled: !_isLoading,
                        onChanged: (value) {
                          setState(() => _selectedType = value.name);
                        },
                      ),

                      const SizedBox(height: 16),

                      // Amount
                      Text('Amount ($currencySymbol)',
                          style: TextStyleManager.labelStyle(context)),
                      const SizedBox(height: 8),
                      TextFormField(
                        controller: _amountController,
                        focusNode: _amountFocusNode,
                        keyboardType: TextInputType.text,
                        textInputAction: TextInputAction.done,
                        autocorrect: false,
                        enableSuggestions: false,
                        onTapOutside: (_) => FocusScope.of(context).unfocus(),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                              RegExp(r'[0-9a-zA-Z.,\s-]')),
                          LengthLimitingTextInputFormatter(24),
                        ],
                        decoration: InputDecoration(
                          hintText: 'e.g. 5k or 1.2 L',
                          prefixText: '$currencySymbol ',
                          border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(DesignTokens.radius)),
                        ),
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return 'Please enter an amount';
                          }
                          if (value.trim().startsWith('-')) {
                            return 'Amount must be greater than zero';
                          }
                          final amount = CompactAmountParser.parse(value);
                          if (amount == null) {
                            return 'Use a number or shorthand like 5k or 1.2 L';
                          }
                          if (amount <= 0) {
                            return 'Amount must be greater than zero';
                          }
                          if (amount > 999999999999) {
                            return 'Amount too large';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: DesignTokens.spacingS),
                      CompactAmountFeedback(
                        controller: _amountController,
                        helperText:
                            'Shorthand converts automatically when you leave this field',
                      ),

                      const SizedBox(height: 16),

                      // Date
                      Text('Date', style: TextStyleManager.labelStyle(context)),
                      const SizedBox(height: 8),
                      TextFormField(
                        controller: _dateController,
                        readOnly: true,
                        minLines: 1,
                        maxLines: null,
                        decoration: InputDecoration(
                          hintText: 'Select date',
                          suffixIcon: const Icon(Icons.calendar_today_rounded),
                          border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(DesignTokens.radius)),
                        ),
                        onTap: _pickDate,
                      ),

                      const SizedBox(height: 16),

                      // Note
                      Text('Note (Optional)',
                          style: TextStyleManager.labelStyle(context)),
                      const SizedBox(height: 8),
                      TextFormField(
                        controller: _noteController,
                        decoration: InputDecoration(
                          hintText: 'Add a note',
                          border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(DesignTokens.radius)),
                        ),
                        maxLines: 2,
                      ),

                      const SizedBox(height: 24),

                      // Info box
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          borderRadius:
                              BorderRadius.circular(DesignTokens.radius),
                          border: Border.all(
                              color: Theme.of(context).colorScheme.outline),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.info_outline_rounded,
                                size: 16,
                                color: Theme.of(context).colorScheme.onSurface),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Your account balance will be automatically adjusted',
                                style: TextStyleManager.captionStyle(context)
                                    .copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurface
                                      .withOpacity(0.7),
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Sticky action buttons at the bottom
            Divider(height: 1, color: Theme.of(context).dividerColor),
            SafeArea(
              top: false,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: TransactionEditActionBar(
                  isLoading: _isLoading,
                  onDelete: _deleteTransaction,
                  onCancel: () => Navigator.of(context).pop(),
                  onSave: _saveChanges,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Responsive sticky actions for the transaction editor.
///
/// Equal-width actions avoid squeezing the destructive label on compact
/// phones. Narrow layouts and large text place Delete on its own row so every
/// action remains readable and keeps a full touch target.
class TransactionEditActionBar extends StatelessWidget {
  const TransactionEditActionBar({
    super.key,
    required this.isLoading,
    required this.onDelete,
    required this.onCancel,
    required this.onSave,
  });

  final bool isLoading;
  final VoidCallback onDelete;
  final VoidCallback onCancel;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final useStackedLayout = constraints.maxWidth < 300 ||
            MediaQuery.textScalerOf(context).scale(16) > 20;

        if (useStackedLayout) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: _deleteButton(),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(child: _cancelButton()),
                  const SizedBox(width: 8),
                  Expanded(child: _saveButton()),
                ],
              ),
            ],
          );
        }

        return Row(
          children: [
            Expanded(child: _deleteButton()),
            const SizedBox(width: 8),
            Expanded(child: _cancelButton()),
            const SizedBox(width: 8),
            Expanded(child: _saveButton()),
          ],
        );
      },
    );
  }

  Widget _deleteButton() {
    return TextButton.icon(
      onPressed: isLoading ? null : onDelete,
      icon: const Icon(Icons.delete_outline_rounded, size: 18),
      label: const Text('Delete', maxLines: 1),
      style: TextButton.styleFrom(
        foregroundColor: Colors.red,
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
    );
  }

  Widget _cancelButton() {
    return TextButton(
      onPressed: isLoading ? null : onCancel,
      style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
      child: const Text('Cancel', maxLines: 1),
    );
  }

  Widget _saveButton() {
    return ElevatedButton(
      onPressed: isLoading ? null : onSave,
      style: ElevatedButton.styleFrom(
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      ),
      child: isLoading
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Text('Save', maxLines: 1),
    );
  }
}
