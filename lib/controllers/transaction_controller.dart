import 'dart:async';

import 'package:get/get.dart';
import 'package:goal_x/utils/common_utils.dart';

import '../database/DBHelper.dart';
import '../models/account_transaction.dart';
import '../services/app_refresh_service.dart';
import '../services/ledger_service.dart';
import '../services/finance_owner_guard.dart';
import '../services/reviewed_action_receipt_store.dart';
import 'account_controller.dart';

enum TransactionLoadState { loading, ready, unavailable }

class TransactionController extends GetxController with AppRefreshMixin {
  static TransactionController get to => Get.find();
  final transactions = <AccountTransaction>[].obs;
  final loadState = TransactionLoadState.loading.obs;
  int _fetchGeneration = 0;

  @override
  void onInit() {
    super.onInit();
    _refreshWithoutUnhandledError();
  }

  Future<List<AccountTransaction>> fetchTransactions() async {
    final generation = ++_fetchGeneration;
    final ownerEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    loadState.value = TransactionLoadState.loading;
    try {
      final results = await DBHelper.mInstance.getAllTransactions();
      if (!_canPublishFetch(generation, ownerEpoch)) return const [];
      FinanceOwnerGuard.instance.assertActive(readOnly: true);
      transactions.assignAll(results);
      if (_canPublishFetch(generation, ownerEpoch)) {
        loadState.value = TransactionLoadState.ready;
      }
      return results;
    } catch (_) {
      if (_canPublishFetch(generation, ownerEpoch)) {
        // A failed refresh does not erase a previously valid local snapshot.
        loadState.value = TransactionLoadState.unavailable;
      }
      rethrow;
    }
  }

  bool _canPublishFetch(int generation, int ownerEpoch) =>
      generation == _fetchGeneration &&
      !FinanceOwnerGuard.instance.isTransitioning &&
      FinanceOwnerGuard.instance.sessionEpoch == ownerEpoch;

  void _refreshWithoutUnhandledError() {
    // Awaited callers still receive failures; lifecycle refreshes publish state.
    unawaited(fetchTransactions().catchError(
      (Object _, StackTrace __) => <AccountTransaction>[],
    ));
  }

  @override
  void onClose() {
    ++_fetchGeneration;
    super.onClose();
  }

  Future<void> fetchTransactionsForAccount(int accountId) =>
      fetchTransactions();

  List<AccountTransaction> getTransactionsForAccount(int accountId) =>
      transactions.where((tx) => tx.accountId == accountId).toList();
  List<AccountTransaction> getTransactionsForGoalUuid(String goalUuid) =>
      transactions.where((tx) => tx.goalUuid == goalUuid).toList();
  List<AccountTransaction> getTransactionsForAccountUuid(String accountUuid) =>
      transactions.where((tx) => tx.accountUuid == accountUuid).toList();

  bool validateTransaction(String accountUuid, double amount, String type) =>
      validateTransactionDetailed(
              accountUuid: accountUuid, amount: amount, type: type)
          .isValid;

  ValidationResult validateTransactionDetailed({
    required String accountUuid,
    required double amount,
    required String type,
    bool showMessage = false,
  }) {
    final account = AccountController.to.accounts
        .firstWhereOrNull((item) => item.uuid == accountUuid);
    String? error;
    if (account == null) {
      error = 'Account not found';
    } else if (!amount.isFinite || amount <= 0) {
      error = 'Amount must be a positive number';
    } else if (type != TransactionType.credit.name &&
        type != TransactionType.debit.name) {
      error = 'Unsupported transaction type';
    } else if (type == TransactionType.debit.name &&
        amount > account.currentBalance) {
      error = 'Withdrawal exceeds the available account balance';
    }
    if (error != null && showMessage) {
      CommonUtils.showCommonToast('Invalid transaction', error);
    }
    return ValidationResult(
        isValid: error == null,
        errorMessage: error,
        availableBalance: account?.currentBalance);
  }

  Future<void> addTransaction(AccountTransaction transaction) async {
    final account = AccountController.to.accounts
        .firstWhereOrNull((item) => item.uuid == transaction.accountUuid);
    if (account == null) {
      CommonUtils.showCommonToast(
          'Transaction not saved', 'Account not found.');
      return;
    }
    final result = await LedgerService.to.record(
      account: account,
      goalUuid: transaction.goalUuid,
      amount: transaction.amount,
      date: transaction.date,
      type: transaction.type == TransactionType.debit.name
          ? TransactionType.debit
          : TransactionType.credit,
      note: transaction.note,
    );
    if (!result.isSuccess) {
      CommonUtils.showCommonToast(
          'Transaction not saved', result.error ?? 'Please try again.');
    }
  }

  List<AccountTransaction> getTransactionsByDateRange(
          DateTime startDate, DateTime endDate) =>
      transactions
          .where(
              (tx) => !tx.date.isBefore(startDate) && !tx.date.isAfter(endDate))
          .toList();

  List<AccountTransaction> getTransactionsByMonth(int month, int year) =>
      transactions
          .where((tx) => tx.date.month == month && tx.date.year == year)
          .toList();

  List<AccountTransaction> getTransactionsByType(String type) =>
      transactions.where((tx) => tx.type == type).toList();

  Future<bool> updateTransaction({
    required AccountTransaction oldTransaction,
    required double newAmount,
    required String newType,
    required DateTime newDate,
    String? newNote,
  }) => _updateTransaction(oldTransaction: oldTransaction, newAmount: newAmount,
      newType: newType, newDate: newDate, newNote: newNote);

  Future<bool> updateReviewedTransaction({
    required AccountTransaction oldTransaction, required double newAmount,
    required String newType, required DateTime newDate,
    required ReviewedActionCommit reviewedAction, String? newNote,
  }) => _updateTransaction(oldTransaction: oldTransaction, newAmount: newAmount,
      newType: newType, newDate: newDate, newNote: newNote,
      reviewedAction: reviewedAction);

  Future<bool> _updateTransaction({
    required AccountTransaction oldTransaction, required double newAmount,
    required String newType, required DateTime newDate, String? newNote,
    ReviewedActionCommit? reviewedAction,
  }) async {
    final result = await LedgerService.to.update(
      oldTransaction: oldTransaction,
      newAmount: newAmount,
      newType: newType,
      newDate: newDate,
      newNote: newNote,
      reviewedAction: reviewedAction,
    );
    if (!result.isSuccess) {
      CommonUtils.showCommonToast(
          'Transaction not updated', result.error ?? 'Please try again.');
    } else if (result.warning != null) {
      CommonUtils.showCommonToast('Saved on this device', result.warning!);
    }
    return result.isSuccess;
  }

  Future<bool> deleteTransaction(AccountTransaction transaction) async {
    final result = await LedgerService.to.delete(transaction);
    if (!result.isSuccess) {
      CommonUtils.showCommonToast(
          'Transaction not deleted', result.error ?? 'Please try again.');
    }
    return result.isSuccess;
  }

  Future<void> fetchTransactionsWithAccount() => fetchTransactions();

  @override
  void onAppRefresh() {
    super.onAppRefresh();
    _refreshWithoutUnhandledError();
    update();
  }
}

class ValidationResult {
  const ValidationResult(
      {required this.isValid, this.errorMessage, this.availableBalance});

  final bool isValid;
  final String? errorMessage;
  final double? availableBalance;
}
