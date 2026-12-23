import 'dart:async';

import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

import '../controllers/account_controller.dart';
import '../controllers/goal_controller.dart';
import '../controllers/transaction_controller.dart';
import 'sync_outbox_service.dart';
import '../database/DBHelper.dart';
import '../models/account.dart';
import '../models/account_transaction.dart';
import '../models/goal_occurrence.dart';
import '../models/savings_goal.dart';
import 'ledger_math.dart';
import 'financial_sync_operation.dart';
import 'flow_diagnostics.dart';
import 'goal_schedule_service.dart';
import 'recurring_goal_service.dart';
import 'finance_owner_guard.dart';
import 'finance_restore_journal.dart';
import 'reviewed_action_receipt_store.dart';
import '../utils/common_utils.dart';
import '../modules/ai_chatbot/models/chatbot_action.dart';

class LedgerResult {
  const LedgerResult._(
      {required this.isSuccess, this.transaction, this.error, this.warning});

  final bool isSuccess;
  final AccountTransaction? transaction;
  final String? error;
  final String? warning;

  factory LedgerResult.success(AccountTransaction transaction,
          {String? warning}) =>
      LedgerResult._(
          isSuccess: true, transaction: transaction, warning: warning);
  factory LedgerResult.failure(String error) =>
      LedgerResult._(isSuccess: false, error: error);
}

class LedgerValidationResult {
  const LedgerValidationResult._({required this.isValid, this.error});

  final bool isValid;
  final String? error;

  const LedgerValidationResult.success() : this._(isValid: true);
  const LedgerValidationResult.failure(String error)
      : this._(isValid: false, error: error);
}

class LedgerBatchItem {
  const LedgerBatchItem({
    required this.account,
    required this.goalUuid,
    required this.amount,
    required this.type,
    this.note,
    this.goalOccurrenceKey,
  });

  final Account account;
  final String goalUuid;
  final double amount;
  final TransactionType type;
  final String? note;
  final String? goalOccurrenceKey;
}

class LedgerBatchResult {
  const LedgerBatchResult._({
    required this.isSuccess,
    this.transactions = const <AccountTransaction>[],
    this.error,
  });

  final bool isSuccess;
  final List<AccountTransaction> transactions;
  final String? error;

  factory LedgerBatchResult.success(List<AccountTransaction> transactions) =>
      LedgerBatchResult._(
        isSuccess: true,
        transactions: List<AccountTransaction>.unmodifiable(transactions),
      );

  factory LedgerBatchResult.failure(String error) =>
      LedgerBatchResult._(isSuccess: false, error: error);
}

class _LedgerRecordPlan {
  const _LedgerRecordPlan.success({
    required this.account,
    required this.newBalance,
  }) : error = null;

  const _LedgerRecordPlan.failure(this.error)
      : account = null,
        newBalance = null;

  final Account? account;
  final double? newBalance;
  final String? error;
}

class _LedgerUpdatePlan {
  const _LedgerUpdatePlan.success({
    required this.account,
    required this.updatedTransaction,
    required this.oldTransaction,
    required this.newBalance,
  }) : error = null;

  const _LedgerUpdatePlan.failure(this.error)
      : account = null,
        updatedTransaction = null,
        oldTransaction = null,
        newBalance = null;

  final Account? account;
  final AccountTransaction? updatedTransaction;
  final AccountTransaction? oldTransaction;
  final double? newBalance;
  final String? error;
}

class _RecurringOccurrenceResolution {
  const _RecurringOccurrenceResolution.success(this.occurrenceKey)
      : error = null;
  const _RecurringOccurrenceResolution.failure(this.error)
      : occurrenceKey = null;

  final String? occurrenceKey;
  final String? error;
}

class LedgerService extends GetxService {
  LedgerService({ReviewedActionReceiptStore? receiptStore})
      : _receiptStore = receiptStore;

  static LedgerService get to => Get.find();

  final DBHelper _db = DBHelper.mInstance;
  bool _mutationInProgress = false;
  bool _requestInProgress = false;
  bool _recovered = false;
  Future<void>? _recovery;
  final ReviewedActionReceiptStore? _receiptStore;

  Future<void> recoverPendingMutations() =>
      FinanceOwnerGuard.instance.runFinancial(
          () => _recovery ??= _recoverPendingMutations().whenComplete(() {
                _recovery = null;
              }));

  Future<LedgerResult> _runMutation(Future<LedgerResult> Function() operation) {
    if (_requestInProgress) {
      return Future.value(
          LedgerResult.failure('Another transaction is still being saved.'));
    }
    _requestInProgress = true;
    return FinanceOwnerGuard.instance
        .runFinancial(operation)
        .whenComplete(() => _requestInProgress = false);
  }

  /// Atomically pre-validates every item in [items] (including cumulative
  /// account balances and recurring occurrences) and commits each via the
  /// crash-safe ledger journal under a single financial lock.
  Future<LedgerBatchResult> recordBatch({
    required List<LedgerBatchItem> items,
    required DateTime date,
  }) async {
    if (items.isEmpty) {
      return LedgerBatchResult.failure('Add at least one goal allocation.');
    }
    if (_requestInProgress) {
      return LedgerBatchResult.failure(
          'Another transaction is still being saved.');
    }
    _requestInProgress = true;
    try {
      return await FinanceOwnerGuard.instance.runFinancial(() async {
        if (_mutationInProgress) {
          return LedgerBatchResult.failure(
              'Another transaction is still being saved.');
        }
        await recoverPendingMutations();

        // Pre-validate every item and track cumulative per-account balances.
        final projectedBalances = <String, double>{};
        final prepared = <({
          String accountUuid,
          String goalUuid,
          double amount,
          TransactionType type,
          String? note,
          String? occurrenceKey,
        })>[];

        for (final item in items) {
          final plan = await _planRecord(
            accountUuid: item.account.uuid,
            goalUuid: item.goalUuid,
            amount: item.amount,
            type: item.type,
            goalOccurrenceKey: item.goalOccurrenceKey,
          );
          if (plan.error != null) {
            return LedgerBatchResult.failure(plan.error!);
          }
          final currentAccount = plan.account!;
          final baseBalance =
              projectedBalances[currentAccount.uuid] ?? currentAccount.currentBalance;
          final nextBalance = LedgerMath.applyToAccountBalance(
            balance: baseBalance,
            transactionType: item.type.name,
            amount: item.amount,
          );
          if (nextBalance < 0 || !nextBalance.isFinite) {
            return LedgerBatchResult.failure(
                'One or more allocations exceed the available account balance.');
          }
          projectedBalances[currentAccount.uuid] = nextBalance;

          final goal = await _db.getGoalByUuid(item.goalUuid);
          final occ = goal == null
              ? const _RecurringOccurrenceResolution.success(null)
              : await _resolveOpenOccurrence(
                  goal,
                  date,
                  requestedKey: item.goalOccurrenceKey,
                );
          if (occ.error != null) {
            return LedgerBatchResult.failure(occ.error!);
          }
          prepared.add((
            accountUuid: currentAccount.uuid,
            goalUuid: item.goalUuid,
            amount: item.amount,
            type: item.type,
            note: item.note,
            occurrenceKey: occ.occurrenceKey,
          ));
        }

        final committed = <AccountTransaction>[];
        for (final entry in prepared) {
          final freshAccount = await _db.getAccountByUuid(entry.accountUuid);
          if (freshAccount == null || freshAccount.deletedAt != null) {
            await _refreshAfterCommit();
            return LedgerBatchResult.failure('Account no longer available.');
          }
          final nextBalance = LedgerMath.applyToAccountBalance(
            balance: freshAccount.currentBalance,
            transactionType: entry.type.name,
            amount: entry.amount,
          );
          final tx = AccountTransaction(
            accountId: freshAccount.id,
            accountUuid: freshAccount.uuid,
            accountName: freshAccount.name,
            amount: entry.amount,
            date: date,
            type: entry.type.name,
            note: entry.note,
            goalUuid: entry.goalUuid,
            goalOccurrenceKey: entry.occurrenceKey,
          );
          final result = await _commit(
            account: freshAccount,
            transaction: tx,
            newBalance: nextBalance,
            refreshAndDrain: false,
          );
          if (!result.isSuccess || result.transaction == null) {
            await _refreshAfterCommit();
            _requestSyncDrain();
            return LedgerBatchResult.failure(
                result.error ?? 'Could not save all split transactions.');
          }
          committed.add(result.transaction!);
        }

        await _refreshAfterCommit();
        _requestSyncDrain();
        return LedgerBatchResult.success(committed);
      });
    } finally {
      _requestInProgress = false;
    }
  }

  Future<void> _recoverPendingMutations() async {
    await FinanceOwnerGuard.instance.runActive(() async {
      await FinanceRestoreJournal.recover();
      await SyncOutboxService.recoverFinancialResolutions();
      if (_mutationInProgress) {
        throw StateError('A transaction is still being saved.');
      }
      final pending = await _db.getLedgerMutations();
      // Owner restoration can introduce a journal while this service survives.
      if (_recovered && pending.isEmpty) return;
      for (final entry in pending.entries) {
        final mutation = entry.value;
        final phase = mutation['phase'];
        if (phase != null && phase != 'prepared' && phase != 'committed') {
          throw StateError('The transaction journal needs recovery.');
        }
        if (mutation['kind'] == 'account') {
          final receipt = await _verifyJournalAction(mutation);
          if (phase != 'committed' && receipt?.state == ReviewedActionState.committed) {
            throw StateError('A committed account action cannot be rolled back.');
          }
          final data =
              mutation[phase == 'committed' ? 'afterAccount' : 'beforeAccount'];
          if (data is! Map || data['uuid'] != mutation['accountUuid']) {
            throw StateError('The account journal is incomplete.');
          }
          final current = await _db.getAccountByUuid(mutation['accountUuid']);
          if (phase == 'committed' &&
              !FinancialSyncOperation.same(current?.toJson(), data)) {
            throw StateError('The committed account revision changed.');
          }
          await _db.putAccount(
              Account.fromJson(Map<String, dynamic>.from(data)),
              bumpTimestamp: false);
          await _db.flushLedgerRecords();
          await _settleJournalAction(mutation, phase == 'committed'
              ? ReviewedActionState.committed : ReviewedActionState.notApplied);
          if (phase == 'committed') await _queueCommittedJournal(mutation);
          await _db.deleteLedgerMutation(entry.key);
          continue;
        }
        final actionReceipt = await _verifyJournalAction(mutation);
        if (phase != 'committed' &&
            actionReceipt?.state == ReviewedActionState.committed) {
          throw StateError('A committed action cannot be rolled back.');
        }
        if (phase == 'committed') {
          final after = mutation['afterTransaction'];
          if (after is! Map ||
              after['uuid'] != mutation['transactionUuid'] ||
              after['accountUuid'] != mutation['accountUuid'] ||
              mutation['operationId'] is! String ||
              (mutation['operationId'] as String).isEmpty) {
            throw StateError(
                'The committed transaction journal is incomplete.');
          }
          final storedAccount =
              await _db.getAccountByUuid(mutation['accountUuid'] as String);
          final storedTransaction = await _db
              .getTransactionByUuid(mutation['transactionUuid'] as String);
          if (storedAccount == null ||
              storedTransaction == null ||
              storedTransaction.accountUuid != storedAccount.uuid) {
            throw StateError('Committed finance records are missing.');
          }
          if (mutation['afterAccount'] is Map &&
              (!FinancialSyncOperation.same(
                      storedAccount.toJson(), mutation['afterAccount']) ||
                  !FinancialSyncOperation.same(
                      storedTransaction.toJson(), after))) {
            throw StateError('The committed financial revision changed.');
          }
          // Both finance writes preceded the durable commit phase. Never roll
          // them back because receipt, sync or presentation acknowledgment failed.
          await _settleJournalAction(mutation, ReviewedActionState.committed);
          await _queueCommittedJournal(mutation);
          await _db.deleteLedgerMutation(entry.key);
          continue;
        }
        final accountUuid = mutation['accountUuid'] as String?;
        final beforeBalance = (mutation['beforeBalance'] as num?)?.toDouble();
        if (accountUuid == null ||
            beforeBalance == null ||
            !beforeBalance.isFinite ||
            beforeBalance < 0 ||
            mutation['transactionUuid'] is! String) {
          throw StateError('The transaction rollback journal is incomplete.');
        }
        final account = await _db.getAccountByUuid(accountUuid);
        if (account == null) {
          throw StateError('The account rollback preimage is missing.');
        }
        final beforeTransaction = mutation['beforeTransaction'];
        final beforeTransactionId = mutation['beforeTransactionId'] as int?;
        final transactionUuid = mutation['transactionUuid'] as String?;
        AccountTransaction? restored;
        if (beforeTransaction is Map) {
          restored = AccountTransaction.fromJson(
              Map<String, dynamic>.from(beforeTransaction));
          if (restored.uuid != transactionUuid ||
              restored.accountUuid != accountUuid ||
              !restored.amount.isFinite ||
              restored.amount <= 0 ||
              (restored.type != 'credit' && restored.type != 'debit')) {
            throw StateError('The transaction rollback preimage is invalid.');
          }
        }
        account.currentBalance = beforeBalance;
        if (mutation['beforeAccount'] is Map) {
          account.updated_at =
              DateTime.parse(mutation['beforeAccount']['updated_at']);
        }
        await _db.putAccount(account, bumpTimestamp: false);
        if (restored != null) {
          restored.id = beforeTransactionId ?? 0;
          await _db.putTransaction(
            restored,
            bumpTimestamp: false,
          );
        } else if (transactionUuid != null) {
          await _db.deleteTransactionByUuid(transactionUuid);
        }
        await _settleJournalAction(mutation, ReviewedActionState.notApplied);
        await _db.flushLedgerRecords();
        await _db.deleteLedgerMutation(entry.key);
      }
      _recovered = true;
      if (pending.isNotEmpty) _requestSyncDrain();
      await _refreshAfterCommit();
    });
  }

  Future<LedgerResult> record({
    required Account account,
    required String goalUuid,
    required double amount,
    required DateTime date,
    required TransactionType type,
    String? note,
    String? goalOccurrenceKey,
    ReviewedActionCommit? reviewedAction,
  }) =>
      _runMutation(() async {
        if (_mutationInProgress) {
          return LedgerResult.failure(
              'Another transaction is still being saved.');
        }
        await recoverPendingMutations();
        await reviewedAction
            ?.verifyBeforeMutation(ChatbotActionType.addTransaction);

        final plan = await _planRecord(
          accountUuid: account.uuid,
          goalUuid: goalUuid,
          amount: amount,
          type: type,
          goalOccurrenceKey: goalOccurrenceKey,
        );
        if (plan.error != null) return LedgerResult.failure(plan.error!);

        final currentAccount = plan.account!;

        final goal = await _db.getGoalByUuid(goalUuid);
        final occurrenceResolution = goal == null
            ? const _RecurringOccurrenceResolution.success(null)
            : await _resolveOpenOccurrence(
                goal,
                date,
                requestedKey: goalOccurrenceKey,
              );
        if (occurrenceResolution.error != null) {
          return LedgerResult.failure(occurrenceResolution.error!);
        }
        final transaction = AccountTransaction(
          uuid: reviewedAction?.targetUuid,
          accountId: currentAccount.id,
          accountUuid: currentAccount.uuid,
          accountName: currentAccount.name,
          amount: amount,
          date: date,
          type: type.name,
          note: note,
          goalUuid: goalUuid,
          goalOccurrenceKey: occurrenceResolution.occurrenceKey,
        );
        return _commit(
          account: currentAccount,
          transaction: transaction,
          newBalance: plan.newBalance!,
          reviewedAction: reviewedAction,
        );
      });

  Future<LedgerValidationResult> validateRecord({
    required Account account,
    required String goalUuid,
    required double amount,
    required TransactionType type,
    String? goalOccurrenceKey,
  }) async {
    if (_mutationInProgress) {
      return const LedgerValidationResult.failure(
          'Another transaction is still being saved.');
    }
    await recoverPendingMutations();
    final plan = await _planRecord(
      accountUuid: account.uuid,
      goalUuid: goalUuid,
      amount: amount,
      type: type,
      goalOccurrenceKey: goalOccurrenceKey,
    );
    return plan.error == null
        ? const LedgerValidationResult.success()
        : LedgerValidationResult.failure(plan.error!);
  }

  Future<LedgerResult> update({
    required AccountTransaction oldTransaction,
    required double newAmount,
    required String newType,
    required DateTime newDate,
    String? newNote,
    ReviewedActionCommit? reviewedAction,
  }) =>
      _runMutation(() async {
        if (_mutationInProgress) {
          return LedgerResult.failure(
              'Another transaction is still being saved.');
        }
        await recoverPendingMutations();
        await reviewedAction
            ?.verifyBeforeMutation(ChatbotActionType.updateTransaction);

        final plan = await _planUpdate(
          transactionUuid: oldTransaction.uuid,
          newAmount: newAmount,
          newType: newType,
          newDate: newDate,
          newNote: newNote,
        );
        if (plan.error != null) return LedgerResult.failure(plan.error!);

        final updated = plan.updatedTransaction!;
        final goal = await _db.getGoalByUuid(updated.goalUuid);
        if (goal != null) {
          final occurrenceResolution = await _resolveOpenOccurrence(
            goal,
            updated.date,
            requestedKey: updated.goalOccurrenceKey,
          );
          if (occurrenceResolution.error != null) {
            return LedgerResult.failure(occurrenceResolution.error!);
          }
        }

        return _commit(
          account: plan.account!,
          transaction: updated,
          newBalance: plan.newBalance!,
          beforeTransaction: plan.oldTransaction!,
          reviewedAction: reviewedAction,
        );
      });

  Future<LedgerValidationResult> validateUpdate({
    required AccountTransaction oldTransaction,
    required double newAmount,
    required String newType,
    required DateTime newDate,
    String? newNote,
  }) async {
    if (_mutationInProgress) {
      return const LedgerValidationResult.failure(
          'Another transaction is still being saved.');
    }
    await recoverPendingMutations();
    final plan = await _planUpdate(
      transactionUuid: oldTransaction.uuid,
      newAmount: newAmount,
      newType: newType,
      newDate: newDate,
      newNote: newNote,
    );
    return plan.error == null
        ? const LedgerValidationResult.success()
        : LedgerValidationResult.failure(plan.error!);
  }

  Future<_LedgerRecordPlan> _planRecord({
    required String accountUuid,
    required String goalUuid,
    required double amount,
    required TransactionType type,
    String? goalOccurrenceKey,
  }) async {
    if (!amount.isFinite || amount <= 0) {
      return const _LedgerRecordPlan.failure(
          'Amount must be a positive number.');
    }

    final account = await _db.getAccountByUuid(accountUuid);
    if (account == null || account.deletedAt != null) {
      return const _LedgerRecordPlan.failure('Account not found.');
    }

    final goal = await _db.getGoalByUuid(goalUuid);
    if (goal == null || goal.deletedAt != null) {
      return const _LedgerRecordPlan.failure('Goal not found.');
    }
    if (goal.isRecurring && goal.completed) {
      return const _LedgerRecordPlan.failure(
        'Reopen this recurring plan before changing its funds.',
      );
    }
    if (goalOccurrenceKey != null) {
      final occurrence = await _db.getGoalOccurrenceByUuid(goalOccurrenceKey);
      if (occurrence == null ||
          occurrence.deletedAt != null ||
          occurrence.goalUuid != goalUuid ||
          occurrence.scheduleVersion != goal.scheduleVersion) {
        return const _LedgerRecordPlan.failure(
            'The selected recurring cycle is invalid.');
      }
      if (occurrence.isClosed) {
        return const _LedgerRecordPlan.failure(
            'Reopen this cycle before changing its funds.');
      }
    }

    final progress = await _withdrawableProgress(goalUuid);
    if (type == TransactionType.debit && amount > account.currentBalance) {
      return const _LedgerRecordPlan.failure(
          'Withdrawal exceeds the available account balance.');
    }
    if (type == TransactionType.debit && amount > progress) {
      return const _LedgerRecordPlan.failure(
          'Withdrawal exceeds the amount currently saved for this goal.');
    }
    if (type == TransactionType.debit &&
        amount > await _accountGoalProgress(goalUuid, accountUuid)) {
      return const _LedgerRecordPlan.failure(
          'Withdrawal exceeds the amount saved for this goal in this account.');
    }

    final newBalance = LedgerMath.applyToAccountBalance(
      balance: account.currentBalance,
      transactionType: type.name,
      amount: amount,
    );
    if (newBalance < 0 || !newBalance.isFinite) {
      return const _LedgerRecordPlan.failure(
          'This change would make the account balance invalid.');
    }
    return _LedgerRecordPlan.success(
      account: account,
      newBalance: newBalance,
    );
  }

  Future<_LedgerUpdatePlan> _planUpdate({
    required String transactionUuid,
    required double newAmount,
    required String newType,
    required DateTime newDate,
    String? newNote,
  }) async {
    if (!newAmount.isFinite || newAmount <= 0) {
      return const _LedgerUpdatePlan.failure(
          'Amount must be a positive number.');
    }
    if (newType != TransactionType.credit.name &&
        newType != TransactionType.debit.name) {
      return const _LedgerUpdatePlan.failure('Unsupported transaction type.');
    }

    final oldTransaction = await _db.getTransactionByUuid(transactionUuid);
    if (oldTransaction == null || oldTransaction.deletedAt != null) {
      return const _LedgerUpdatePlan.failure('Transaction not found.');
    }
    if (oldTransaction.type != TransactionType.credit.name &&
        oldTransaction.type != TransactionType.debit.name) {
      return const _LedgerUpdatePlan.failure(
          'The existing transaction type is invalid.');
    }

    final account = await _db.getAccountByUuid(oldTransaction.accountUuid);
    if (account == null || account.deletedAt != null) {
      return const _LedgerUpdatePlan.failure('Account not found.');
    }
    final goal = await _db.getGoalByUuid(oldTransaction.goalUuid);
    if (goal == null || goal.deletedAt != null) {
      return const _LedgerUpdatePlan.failure('Goal not found.');
    }
    if (goal.isRecurring && goal.completed) {
      return const _LedgerUpdatePlan.failure(
        'Reopen this recurring plan before editing its funding.',
      );
    }
    if (await _isTransactionCycleClosed(oldTransaction)) {
      return const _LedgerUpdatePlan.failure(
          'Reopen this recurring cycle before editing its transaction.');
    }

    final balanceWithoutOld = LedgerMath.reverseFromAccountBalance(
      balance: account.currentBalance,
      transactionType: oldTransaction.type,
      amount: oldTransaction.amount,
      schemaVersion: oldTransaction.schemaVersion,
    );
    final goalWithoutOld = LedgerMath.subtractAmounts(
        await _withdrawableProgress(oldTransaction.goalUuid),
        LedgerMath.effectOnGoalProgress(
          transactionType: oldTransaction.type,
          amount: oldTransaction.amount,
        ));

    if (oldTransaction.schemaVersion < 4 &&
        newType == TransactionType.credit.name &&
        newAmount > balanceWithoutOld) {
      return const _LedgerUpdatePlan.failure(
          'Contribution exceeds the available account balance.');
    }
    if (newType == TransactionType.debit.name && newAmount > goalWithoutOld) {
      return const _LedgerUpdatePlan.failure(
          'Withdrawal exceeds the amount currently saved for this goal.');
    }
    final accountGoalWithoutOld = LedgerMath.subtractAmounts(
        await _accountGoalProgress(
            oldTransaction.goalUuid, oldTransaction.accountUuid),
        LedgerMath.effectOnGoalProgress(
            transactionType: oldTransaction.type,
            amount: oldTransaction.amount));
    final remainingAccountGoal = LedgerMath.addAmounts(
        accountGoalWithoutOld,
        LedgerMath.effectOnGoalProgress(
            transactionType: newType, amount: newAmount));
    final remainingGoal = LedgerMath.addAmounts(
        goalWithoutOld,
        LedgerMath.effectOnGoalProgress(
            transactionType: newType, amount: newAmount));
    if (remainingAccountGoal < 0 || remainingGoal < 0) {
      return const _LedgerUpdatePlan.failure(
          'This change would remove savings already taken out or used for this goal.');
    }

    final newBalance = LedgerMath.replaceOnAccountBalance(
      balance: account.currentBalance,
      oldTransactionType: oldTransaction.type,
      oldAmount: oldTransaction.amount,
      newTransactionType: newType,
      newAmount: newAmount,
      schemaVersion: oldTransaction.schemaVersion,
    );
    if (newBalance < 0 || !newBalance.isFinite) {
      return const _LedgerUpdatePlan.failure(
          'This change would make the account balance invalid.');
    }

    String? updatedOccurrenceKey = oldTransaction.goalOccurrenceKey;
    if (goal.isRecurring) {
      final dateChanged = !_sameCivilDate(oldTransaction.date, newDate);
      if (dateChanged || updatedOccurrenceKey == null) {
        final window = GoalScheduleService.currentWindow(goal, newDate);
        if (window == null ||
            (window.scheduleEnded && newDate.isAfter(window.dueDate))) {
          return const _LedgerUpdatePlan.failure(
              'The selected date is outside this recurring schedule.');
        }
        updatedOccurrenceKey = window.occurrenceUuid;
      }
      var destination = await _db.getGoalOccurrenceByUuid(updatedOccurrenceKey);
      if (!dateChanged &&
          oldTransaction.goalOccurrenceKey != null &&
          (destination == null ||
              destination.scheduleVersion != goal.scheduleVersion)) {
        final revisedWindow = GoalScheduleService.currentWindow(goal, newDate);
        if (revisedWindow == null) {
          return const _LedgerUpdatePlan.failure(
              'The revised recurring cycle could not be resolved.');
        }
        updatedOccurrenceKey = revisedWindow.occurrenceUuid;
        destination = await _db.getGoalOccurrenceByUuid(updatedOccurrenceKey);
      }
      if (destination != null &&
          (destination.deletedAt != null ||
              destination.goalUuid != goal.uuid ||
              destination.scheduleVersion != goal.scheduleVersion)) {
        return const _LedgerUpdatePlan.failure(
            'The selected recurring cycle is invalid.');
      }
      if (destination?.isClosed == true) {
        return const _LedgerUpdatePlan.failure(
            'Reopen the destination cycle before moving this transaction.');
      }
    }
    final updated = AccountTransaction(
      id: oldTransaction.id,
      uuid: oldTransaction.uuid,
      accountId: oldTransaction.accountId,
      accountUuid: oldTransaction.accountUuid,
      accountName: account.name,
      amount: newAmount,
      date: newDate,
      type: newType,
      note: newNote,
      goalUuid: oldTransaction.goalUuid,
      goalOccurrenceKey: updatedOccurrenceKey,
      created_at: oldTransaction.created_at,
      schemaVersion: oldTransaction.schemaVersion,
    );
    return _LedgerUpdatePlan.success(
      account: account,
      updatedTransaction: updated,
      oldTransaction: oldTransaction,
      newBalance: newBalance,
    );
  }

  Future<LedgerResult> delete(AccountTransaction transaction, {ReviewedActionCommit? reviewedAction}) =>
      _runMutation(() async {
        if (_mutationInProgress) {
          return LedgerResult.failure(
              'Another transaction is still being saved.');
        }
        await recoverPendingMutations();
        await reviewedAction?.verifyBeforeMutation(ChatbotActionType.deleteTransaction);
        final stored = await _db.getTransactionByUuid(transaction.uuid);
        if (stored == null || stored.deletedAt != null) {
          return LedgerResult.failure('Transaction not found.');
        }
        // Reverse the persisted preimage once, never a stale caller copy.
        transaction = stored;
        final goal = await _db.getGoalByUuid(transaction.goalUuid);
        if (goal?.isRecurring == true && goal?.completed == true) {
          return LedgerResult.failure(
            'Reopen this recurring plan before deleting its funding.',
          );
        }
        if (await _isTransactionCycleClosed(transaction)) {
          return LedgerResult.failure(
              'Reopen this recurring cycle before deleting its transaction.');
        }
        final account = await _db.getAccountByUuid(transaction.accountUuid);
        if (account == null) return LedgerResult.failure('Account not found.');
        final effect = LedgerMath.effectOnGoalProgress(
            transactionType: transaction.type, amount: transaction.amount);
        if (LedgerMath.subtractAmounts(
                    await _withdrawableProgress(transaction.goalUuid), effect) <
                0 ||
            LedgerMath.subtractAmounts(
                    await _accountGoalProgress(
                        transaction.goalUuid, transaction.accountUuid),
                    effect) <
                0) {
          return LedgerResult.failure(
              'This change would remove savings already taken out or used for this goal.');
        }

        final deleted = AccountTransaction.fromJson(transaction.toJson())
          ..id = transaction.id
          ..deletedAt = DateTime.now();
        return _commit(
          account: account,
          transaction: deleted,
          newBalance: LedgerMath.reverseFromAccountBalance(
            balance: account.currentBalance,
            transactionType: transaction.type,
            amount: transaction.amount,
            schemaVersion: transaction.schemaVersion,
          ),
          beforeTransaction: transaction,
          reviewedAction: reviewedAction,
        );
      });

  Future<LedgerResult> _commit({
    required Account account,
    required AccountTransaction transaction,
    required double newBalance,
    AccountTransaction? beforeTransaction,
    ReviewedActionCommit? reviewedAction,
    bool refreshAndDrain = true,
  }) async {
    return FinanceOwnerGuard.instance.runActive(() async {
      if (newBalance < 0 || !newBalance.isFinite) {
        return LedgerResult.failure(
            'This change would make the account balance invalid.');
      }
      if (_mutationInProgress) {
        return LedgerResult.failure(
            'Another transaction is still being saved.');
      }
      if (reviewedAction?.mutationPlan?['version'] == 1) {
        final currentAccount = await _db.getAccountByUuid(account.uuid);
        final goal = await _db.getGoalByUuid(transaction.goalUuid);
        final currentBefore = beforeTransaction == null
            ? null
            : await _db.getTransactionByUuid(beforeTransaction.uuid);
        try {
          if (currentAccount == null || goal == null) {
            throw StateError('The reviewed finance target changed.');
          }
          reviewedAction!.verifyLedgerPlan(
              account: currentAccount.toJson(),
              goal: goal.toJson(),
              transaction: transaction.toJson(),
              beforeTransaction: currentBefore?.toJson());
        } on StateError {
          await reviewedAction!.settle(ReviewedActionState.notApplied);
          return LedgerResult.failure(
              'Finance changed. Review a new proposal before applying this action.');
        }
        if (_mutationInProgress) {
          return LedgerResult.failure(
              'Another transaction is still being saved.');
        }
      }
      _mutationInProgress = true;
      if (reviewedAction != null &&
          reviewedAction.targetUuid != transaction.uuid) {
        _mutationInProgress = false;
        return LedgerResult.failure('The reviewed transaction target changed.');
      }
      final beforeBalance = account.currentBalance;
      final journal = <String, dynamic>{
        'phase': 'prepared',
        'operationId': const Uuid().v4(),
        'userId': FinanceOwnerGuard.instance.mutationOwnerUid,
        'accountUuid': account.uuid,
        'beforeAccount': account.toJson(),
        'beforeBalance': beforeBalance,
        'transactionUuid': transaction.uuid,
        'beforeTransaction': beforeTransaction?.toJson(),
        'beforeTransactionId': beforeTransaction?.id,
        'createdAt': DateTime.now().toIso8601String(),
        if (reviewedAction != null)
          'reviewedAction': reviewedAction.toJournal(),
      };
      int? journalKey;
      var locallyCommitted = false;
      var commitPhaseAttempted = false;
      var journalCleared = false;

      try {
        journalKey = await _db.putLedgerMutation(journal);
        account.currentBalance = newBalance;
        await _db.putAccount(account);
        await _db.putTransaction(transaction);
        await _db.flushLedgerRecords();
        journal['phase'] = 'committed';
        journal['afterTransaction'] = transaction.toJson();
        journal['afterAccount'] = account.toJson();
        commitPhaseAttempted = true;
        await _db.updateLedgerMutation(journalKey, journal);
        locallyCommitted = true;
        await reviewedAction?.settle(ReviewedActionState.committed);
        await _queueCommittedJournal(journal);
        await _db.deleteLedgerMutation(journalKey);
        journalCleared = true;
        if (refreshAndDrain) {
          await _refreshAfterCommit();
        }
        return LedgerResult.success(transaction);
      } catch (error, stack) {
        FlowDiagnostics('finance.ledger')
            .event('mutation_failed', error: error, stackTrace: stack);
        if (locallyCommitted) {
          _recovered = false;
          if (refreshAndDrain) {
            await _refreshAfterCommit();
          }
          return LedgerResult.success(transaction,
              warning: 'Saved on this device. Sync will retry.');
        }
        if (commitPhaseAttempted) {
          // A journal write can fail after reaching storage. Keep its preimage
          // and actual finance rows for recovery to choose rollback or commit;
          // never overwrite a possibly durable commit with a blind rollback.
          _recovered = false;
          return LedgerResult.failure(
              'The save outcome needs recovery. Reopen before trying again.');
        }
        account.currentBalance = beforeBalance;
        account.updated_at =
            DateTime.parse(journal['beforeAccount']['updated_at']);
        await _db.putAccount(account, bumpTimestamp: false);
        if (beforeTransaction != null) {
          await _db.putTransaction(beforeTransaction, bumpTimestamp: false);
        } else {
          await _db.deleteTransactionByUuid(transaction.uuid);
        }
        await reviewedAction?.settle(ReviewedActionState.notApplied);
        await _db.flushLedgerRecords();
        if (journalKey != null) await _db.deleteLedgerMutation(journalKey);
        return LedgerResult.failure(
            'The transaction could not be saved. No balance change was kept.');
      } finally {
        _mutationInProgress = false;
        if (journalCleared && refreshAndDrain) _requestSyncDrain();
      }
    });
  }

  Future<void> _settleJournalAction(
      Map mutation, ReviewedActionState state) async {
    if (mutation['reviewedAction'] == null) return;
    final store =
        _receiptStore ?? await ReviewedActionReceiptStore.forActiveSession();
    await store.settleJournal(mutation, state);
  }

  Future<ReviewedActionReceipt?> _verifyJournalAction(Map mutation) async {
    if (mutation['reviewedAction'] == null) return null;
    final store =
        _receiptStore ?? await ReviewedActionReceiptStore.forActiveSession();
    return store.verifyJournal(mutation);
  }

  Future<void> _queueCommittedJournal(Map mutation) async {
    final outbox = Get.isRegistered<SyncOutboxService>()
        ? SyncOutboxService.to
        : SyncOutboxService();
    if (mutation['beforeAccount'] is Map && mutation['afterAccount'] is Map) {
      final operation = FinancialSyncOperation.fromJournal(mutation);
      await outbox.ensureFinancialOperation(operation);
      if (mutation['kind'] == 'account' &&
          mutation['beforeAccount']['currentBalance'] !=
              mutation['afterAccount']['currentBalance']) {
        await _db.addAccountBalanceEvent({
          'uuid': mutation['operationId'],
          'accountUuid': mutation['accountUuid'],
          'previousBalance': mutation['beforeAccount']['currentBalance'],
          'newBalance': mutation['afterAccount']['currentBalance'],
          'reason': 'manualReconciliation',
          'createdAt': mutation['afterAccount']['updated_at'],
          'financialOperationVersion': FinancialSyncOperation.version,
          'intent': operation,
          'schemaVersion': 3,
        });
        await _db.flushLedgerRecords();
      }
      return;
    }
    // Retain old committed journals verbatim. Their missing before-images do
    // not entitle this client to guess an account effect during migration.
    await outbox.ensureOperationDirty(
      'transaction',
      mutation['transactionUuid'] as String,
      operationId: mutation['operationId'] as String,
    );
  }

  Future<void> replaceAccount(Account account, {Account? expected, ReviewedActionCommit? reviewedAction}) async {
    await FinanceOwnerGuard.instance.runFinancial(() async {
      await recoverPendingMutations();
      if (_mutationInProgress) {
        throw StateError('A transaction is still being saved.');
      }
      final previous = await _db.getAccountByUuid(account.uuid);
      if (previous == null) throw StateError('The account is missing.');
      if (reviewedAction != null) {
        await reviewedAction.verifyBeforeMutation(ChatbotActionType.updateAccount);
        final plan = reviewedAction.mutationPlan;
        if (reviewedAction.targetUuid != account.uuid || plan?['kind'] != 'recordUpdate' ||
            !FinancialSyncOperation.same(previous.toJson(), plan!['accountBefore']) ||
            !FinancialSyncOperation.same(account.toJson(), plan['accountAfter'])) {
          throw StateError('The account changed after review.');
        }
      }
      if (account.deletedAt != null &&
          (await _db.getAllTransactionsForAccountUuid(account.uuid))
              .isNotEmpty) {
        throw StateError('This account has goal activity. Archive it instead.');
      }
      if (expected != null &&
          !FinancialSyncOperation.same(expected.toJson(), previous.toJson())) {
        throw StateError('The account changed. Reopen before saving.');
      }
      final before = previous.toJson();
      if (account.syncGeneration != previous.syncGeneration) {
        throw StateError('The account changed. Reopen before saving.');
      }
      final journal = <String, dynamic>{
        'kind': 'account',
        'phase': 'prepared',
        'operationId': const Uuid().v4(),
        'userId': FinanceOwnerGuard.instance.mutationOwnerUid,
        'accountUuid': account.uuid,
        'beforeAccount': before,
        'beforeTransaction': null,
        'afterTransaction': null,
        if (reviewedAction != null) 'reviewedAction': reviewedAction.toJournal(),
      };
      _mutationInProgress = true;
      int? key;
      var commitAttempted = false;
      try {
        key = await _db.putLedgerMutation(journal);
        await _db.putAccount(account);
        await _db.flushLedgerRecords();
        journal['afterAccount'] = account.toJson();
        journal['phase'] = 'committed';
        commitAttempted = true;
        await _db.updateLedgerMutation(key, journal);
        await reviewedAction?.settle(ReviewedActionState.committed);
        await _queueCommittedJournal(journal);
        await _db.deleteLedgerMutation(key);
      } catch (_) {
        if (!commitAttempted) {
          await _db.putAccount(Account.fromJson(before), bumpTimestamp: false);
          await _db.flushLedgerRecords();
          await reviewedAction?.settle(ReviewedActionState.notApplied);
          if (key != null) await _db.deleteLedgerMutation(key);
        }
        _recovered = false;
        rethrow;
      } finally {
        _mutationInProgress = false;
      }
      _requestSyncDrain();
    });
  }

  Future<void> _refreshAfterCommit() async {
    try {
      await _refreshControllers();
    } catch (_) {
      CommonUtils.printLog(
          'Saved finance state; presentation refresh deferred.');
    }
  }

  void _requestSyncDrain() {
    if (Get.isRegistered<SyncOutboxService>()) {
      unawaited(SyncOutboxService.to.drainAfterCurrent());
    }
  }

  Future<double> _goalProgress(String goalUuid) async {
    final transactions = await _db.getAllTransactionsForGoalUuid(goalUuid);
    return LedgerMath.goalProgress(
      transactions.map((transaction) =>
          (type: transaction.type, amount: transaction.amount)),
    );
  }

  Future<double> _accountGoalProgress(
      String goalUuid, String accountUuid) async {
    final transactions = await _db.getAllTransactionsForGoalUuid(goalUuid);
    return LedgerMath.goalProgress(transactions
        .where((tx) => tx.deletedAt == null && tx.accountUuid == accountUuid)
        .map((tx) => (type: tx.type, amount: tx.amount)));
  }

  Future<double> _withdrawableProgress(String goalUuid) async {
    final progress = await _goalProgress(goalUuid);
    final goal = await _db.getGoalByUuid(goalUuid);
    if (goal == null || !goal.isRecurringObligation) return progress;
    final occurrences = await _db.getGoalOccurrences(goalUuid);
    final consumed = occurrences
        .where((item) =>
            item.deletedAt == null &&
            item.resolvedStatus == GoalOccurrenceStatus.fulfilled)
        .fold<double>(
            0, (sum, item) => LedgerMath.addAmounts(sum, item.fulfilledAmount));
    return LedgerMath.subtractAmounts(progress, consumed)
        .clamp(0, double.infinity)
        .toDouble();
  }

  Future<bool> _isTransactionCycleClosed(AccountTransaction transaction) async {
    final key = transaction.goalOccurrenceKey;
    if (key != null) {
      final occurrence = await _db.getGoalOccurrenceByUuid(key);
      if (occurrence?.isClosed == true) return true;

      final goal = await _db.getGoalByUuid(transaction.goalUuid);
      if (occurrence != null &&
          goal != null &&
          goal.isRecurring &&
          occurrence.scheduleVersion < goal.scheduleVersion) {
        final occurrences = await _db.getGoalOccurrences(goal.uuid);
        return occurrences.any((item) =>
            item.scheduleVersion == goal.scheduleVersion &&
            item.isClosed &&
            _sameCivilDate(item.dueDate, occurrence.dueDate));
      }
      return false;
    }
    final goal = await _db.getGoalByUuid(transaction.goalUuid);
    if (goal == null || !goal.isRecurring) return false;
    final occurrences = await _db.getGoalOccurrences(goal.uuid);
    final date = DateTime(
        transaction.date.year, transaction.date.month, transaction.date.day);
    return occurrences.any((item) =>
        item.isClosed &&
        !date.isBefore(item.windowStart) &&
        !date.isAfter(item.dueDate));
  }

  Future<_RecurringOccurrenceResolution> _resolveOpenOccurrence(
    SavingsGoal goal,
    DateTime date, {
    String? requestedKey,
  }) async {
    if (!goal.isRecurring) {
      return const _RecurringOccurrenceResolution.success(null);
    }
    final window = GoalScheduleService.currentWindow(goal, date);
    if (requestedKey == null &&
        (window == null ||
            (window.scheduleEnded && date.isAfter(window.dueDate)))) {
      return const _RecurringOccurrenceResolution.failure(
          'The selected date is outside this recurring schedule.');
    }

    final occurrenceKey = requestedKey ?? window!.occurrenceUuid;
    var occurrence = await _db.getGoalOccurrenceByUuid(occurrenceKey);
    if (occurrence == null && window?.occurrenceUuid == occurrenceKey) {
      final service = Get.isRegistered<RecurringGoalService>()
          ? RecurringGoalService.to
          : RecurringGoalService();
      occurrence = await service.ensureCurrentOccurrence(goal, now: date);
    }
    if (occurrence == null ||
        occurrence.deletedAt != null ||
        occurrence.goalUuid != goal.uuid ||
        occurrence.scheduleVersion != goal.scheduleVersion) {
      return const _RecurringOccurrenceResolution.failure(
          'The selected recurring cycle is invalid.');
    }
    if (occurrence.isClosed) {
      return const _RecurringOccurrenceResolution.failure(
          'Reopen this cycle before changing its funds.');
    }
    return _RecurringOccurrenceResolution.success(occurrence.uuid);
  }

  bool _sameCivilDate(DateTime left, DateTime right) =>
      left.year == right.year &&
      left.month == right.month &&
      left.day == right.day;

  Future<void> _refreshControllers() async {
    if (Get.isRegistered<AccountController>()) {
      await AccountController.to.fetchAccounts();
    }
    if (Get.isRegistered<TransactionController>()) {
      await TransactionController.to.fetchTransactions();
    }
    if (Get.isRegistered<GoalController>()) {
      GoalController.to.updateGoalsCurrentAmounts();
    }
  }
}
