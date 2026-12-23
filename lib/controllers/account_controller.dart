import 'dart:async';

import 'package:get/get.dart';
import 'package:flutter/foundation.dart';
import 'package:goal_x/services/flow_diagnostics.dart';
import 'package:goal_x/services/notification_service.dart';
import '../models/account.dart';
import '../database/DBHelper.dart';
import 'package:goal_x/services/app_refresh_service.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';

class AccountController extends GetxController with AppRefreshMixin {
  static AccountController get to => Get.find();
  final accounts = <Account>[].obs;
  final archivedAccounts = <Account>[].obs;

  // Track when accounts are added for auto-scroll
  final accountAddedCount = 0.obs;
  String? lastAddedAccountUuid;
  int _fetchGeneration = 0;

  @override
  void onInit() {
    super.onInit();
    fetchAccounts();
  }

  Future<void> fetchAccounts() async {
    final timing = kIsWeb ? FlowDiagnostics('accounts.local_load') : null;
    final generation = ++_fetchGeneration;
    final ownerEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    final storedAccounts = await DBHelper.mInstance.getAllAccounts();
    final storedArchivedAccounts =
        (await DBHelper.mInstance.getAllAccountsForSync())
            .where((account) => account.deletedAt == null && account.archived)
            .toList();
    timing?.event('records_read');
    // Startup sync, pull-to-refresh, and a just-completed mutation can overlap.
    // Never let an older snapshot replace a newer controller refresh.
    if (generation != _fetchGeneration ||
        FinanceOwnerGuard.instance.isTransitioning ||
        FinanceOwnerGuard.instance.sessionEpoch != ownerEpoch) {
      return;
    }
    FinanceOwnerGuard.instance.assertActive(readOnly: true);
    storedAccounts.sort((a, b) => b.created_at.compareTo(a.created_at));
    storedArchivedAccounts.sort((a, b) => b.updated_at.compareTo(a.updated_at));
    accounts.assignAll(storedAccounts);
    archivedAccounts.assignAll(storedArchivedAccounts);
    timing?.event('published');
  }

  Future<void> addAccount(Account account) => _addAccount(account);

  Future<void> addReviewedAccount(
          Account account, ReviewedActionCommit reviewedAction) =>
      _addAccount(account, reviewedAction: reviewedAction);

  Future<void> _addAccount(Account account,
      {ReviewedActionCommit? reviewedAction}) async {
    await FinanceOwnerGuard.instance.runFinancial(() async {
      try {
        if (reviewedAction != null) {
          await reviewedAction
              .verifyBeforeMutation(ChatbotActionType.createAccount);
          final previous =
              await DBHelper.mInstance.getAccountByUuid(account.uuid);
          final expected = reviewedAction.mutationPlan?['createdEntity'];
          final rolledBackTarget = previous != null &&
              previous.deletedAt != null &&
              reviewedAction.retryOfNotApplied &&
              expected is Map &&
              ReviewedActionReceiptStore.sameEntity(
                  {...previous.toJson(), 'deletedAt': null}, expected);
          if (account.uuid != reviewedAction.targetUuid ||
              (previous != null && !rolledBackTarget)) {
            throw StateError('Reconcile the reviewed account before retrying.');
          }
        }
        CommonUtils.printLog(
            'AccountController: Adding account: ${account.name}');
        await DBHelper.mInstance.putAccount(account);
        try {
          if (Get.isRegistered<SyncOutboxService>()) {
            await SyncOutboxService.to.markDirty('account', account.uuid);
          }
        } catch (_) {
          final rolledBack = _copyAccount(
            account,
            deletedAt: DateTime.now(),
          );
          await DBHelper.mInstance.putAccount(rolledBack);
          await reviewedAction?.settle(ReviewedActionState.notApplied);
          rethrow;
        }
        // The write and dirty intent are durable. A presentation refresh failure
        // cannot turn that commit into an unapplied action or invite a retry.
        await reviewedAction?.settle(ReviewedActionState.committed);
        try {
          await fetchAccounts();
        } catch (_) {
          CommonUtils.printLog('Account saved; presentation refresh deferred.');
        }
        lastAddedAccountUuid = account.uuid; // Track the newly added account
        accountAddedCount.value++; // Signal listeners for auto-scroll
        if (Get.isRegistered<NotificationService>()) {
          unawaited(
              NotificationService.to.reconcileAccountMaturityReminders());
        }
        CommonUtils.printLog('AccountController: Account added successfully');
      } catch (e, stackTrace) {
        CommonUtils.printLog('AccountController: Error adding account: $e');
        CommonUtils.printLog('StackTrace: $stackTrace');
        rethrow; // Re-throw so calling code can handle it
      }
    });
  }

  Future<void> updateAccount(Account account) async {
    final previous = _findVisibleAccount(account.uuid);
    await _persistReplacement(
      account,
      previous: previous == null ? null : _copyAccount(previous),
    );
  }

  Future<void> deleteAccount(int id) async {
    final account = accounts.firstWhereOrNull((item) => item.id == id) ??
        archivedAccounts.firstWhereOrNull((item) => item.id == id);
    if (account == null) return;
    final linked =
        await DBHelper.mInstance.getAllTransactionsForAccountUuid(account.uuid);
    if (linked.isNotEmpty) {
      throw StateError(
          'This account has goal activity. Archive it instead of deleting it.');
    }
    final deletedAccount = _copyAccount(
      account,
      deletedAt: DateTime.now(),
    );
    await _persistReplacement(
      deletedAccount,
      previous: _copyAccount(account),
    );
  }

  Future<Account> archiveAccount(Account account) async {
    final archivedAccount = _copyAccount(account, archived: true);
    await _persistReplacement(
      archivedAccount,
      previous: _copyAccount(account),
    );
    return archivedAccount;
  }

  Future<Account> unarchiveAccount(Account account) async {
    final activeAccount = _copyAccount(account, archived: false);
    await _persistReplacement(
      activeAccount,
      previous: _copyAccount(account),
    );
    return activeAccount;
  }

  String getNameFromType(String type) {
    switch (type) {
      case 'mutualFund':
        return 'Mutual Fund';
      case 'bankSavings':
        return 'Bank Account';
      case 'fixedDeposit':
        return 'Fixed Deposit';
      case 'piggyBank':
        return 'Cash / Piggy Bank';
      default:
        return 'Other';
    }
  }

  /// Check if an account with the same name and type already exists
  /// Returns true if duplicate found, false otherwise
  bool isDuplicateAccount(String name, String accountType, {int? excludeId}) {
    return accounts.any((account) {
      // Exclude the current account if we're editing
      if (excludeId != null && account.id == excludeId) {
        return false;
      }
      // Check for exact match on name (case-insensitive) and type
      return account.name.toLowerCase().trim() == name.toLowerCase().trim() &&
          account.accountType == accountType;
    });
  }

  /// Get a formatted display name with account type
  /// Example: "My Savings (Bank Savings)"
  String getDisplayNameWithType(Account account) {
    return '${account.name} (${getNameFromType(account.accountType)})';
  }

  /// Get a short display string for account selection
  /// Example: "My Savings - ₹1,234.56"
  String getAccountDisplayString(Account account, String currencySymbol) {
    return '${account.name} - $currencySymbol${account.currentBalance.toStringAsFixed(2)}';
  }

  Account? _findVisibleAccount(String uuid) {
    return accounts.firstWhereOrNull((item) => item.uuid == uuid) ??
        archivedAccounts.firstWhereOrNull((item) => item.uuid == uuid);
  }

  Future<void> _persistReplacement(
    Account account, {
    required Account? previous,
  }) async {
    await (Get.isRegistered<LedgerService>()
            ? LedgerService.to
            : LedgerService())
        .replaceAccount(account, expected: previous);
    _replaceVisibleAccount(account);
    if (Get.isRegistered<NotificationService>()) {
      unawaited(NotificationService.to.reconcileAccountMaturityReminders());
    }
  }

  void _replaceVisibleAccount(Account account) {
    accounts.removeWhere((item) => item.uuid == account.uuid);
    archivedAccounts.removeWhere((item) => item.uuid == account.uuid);
    if (account.deletedAt != null) return;

    if (account.archived) {
      archivedAccounts.add(account);
      archivedAccounts.sort((a, b) => b.updated_at.compareTo(a.updated_at));
    } else {
      accounts.add(account);
      accounts.sort((a, b) => b.created_at.compareTo(a.created_at));
    }
  }

  Account _copyAccount(
    Account source, {
    bool? archived,
    DateTime? deletedAt,
  }) {
    final copy = Account(
      uuid: source.uuid,
      name: source.name,
      accountType: source.accountType,
      currentBalance: source.currentBalance,
      goalAvailability: source.goalAvailability,
      availableOn: source.availableOn,
      note: source.note,
      archived: archived ?? source.archived,
      deletedAt: deletedAt ?? source.deletedAt,
      schemaVersion: source.schemaVersion,
      syncGeneration: source.syncGeneration,
      lockingPeriod: source.lockingPeriod,
      maturityDate: source.maturityDate,
      schemeCode: source.schemeCode,
      averageReturn: source.averageReturn,
      expenseRatio: source.expenseRatio,
      interestRate: source.interestRate,
      penalty: source.penalty,
      created_at: source.created_at,
      updated_at: source.updated_at,
    );
    copy.id = source.id;
    return copy;
  }

  @override
  void onAppRefresh() {
    super.onAppRefresh();
    // Refresh all accounts data after backup restoration
    fetchAccounts();
    update(); // Notify all listeners
  }
}
