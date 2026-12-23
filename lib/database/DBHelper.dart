import 'package:goal_x/data/local/hive/data_sources/account_local_data_source.dart';
import 'package:goal_x/data/local/hive/data_sources/conversation_local_data_source.dart';
import 'package:goal_x/data/local/hive/data_sources/goal_local_data_source.dart';
import 'package:goal_x/data/local/hive/data_sources/goal_occurrence_local_data_source.dart';
import 'package:goal_x/data/local/hive/data_sources/transaction_local_data_source.dart';
import 'package:goal_x/data/local/hive/data_sources/user_profile_local_data_source.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/user_profile.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/finance_restore_journal.dart';
import 'package:goal_x/services/reviewed_goal_update_journal.dart';
import 'package:goal_x/services/cloud_dataset_adoption.dart';
import 'package:uuid/uuid.dart';
import 'package:goal_x/services/flow_diagnostics.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/utils/common_utils.dart';

class DBHelper {
  DBHelper._();

  static final DBHelper mInstance = DBHelper._();

  bool _initialized = false;

  late GoalLocalDataSource _goalSource;
  late AccountLocalDataSource _accountSource;
  late TransactionLocalDataSource _transactionSource;
  late UserProfileLocalDataSource _userProfileSource;
  late ConversationLocalDataSource _conversationSource;
  late GoalOccurrenceLocalDataSource _goalOccurrenceSource;

  Future<void> _ensureInitialized({bool readOnly = false}) async {
    if (_initialized) {
      FinanceOwnerGuard.instance.assertActive(readOnly: readOnly);
      await FinanceRestoreJournal.recover();
      await ReviewedGoalUpdateJournal.recoverActive();
      return;
    }
    await HiveInitializer.instance.init();
    _goalSource = GoalLocalDataSource(HiveInitializer.instance.goalBox);
    _accountSource =
        AccountLocalDataSource(HiveInitializer.instance.accountBox);
    _transactionSource =
        TransactionLocalDataSource(HiveInitializer.instance.transactionBox);
    _userProfileSource =
        UserProfileLocalDataSource(HiveInitializer.instance.userProfileBox);
    _conversationSource =
        ConversationLocalDataSource(HiveInitializer.instance.conversationBox);
    _goalOccurrenceSource = GoalOccurrenceLocalDataSource(
        HiveInitializer.instance.goalOccurrenceBox);
    _initialized = true;
    FinanceOwnerGuard.instance.assertActive(readOnly: readOnly);
    await FinanceRestoreJournal.recover();
    await ReviewedGoalUpdateJournal.recoverActive();
  }

  Future<T> _write<T>(Future<T> Function() operation) =>
      FinanceOwnerGuard.instance.runFinancial(() async {
        try {
          await _ensureInitialized();
          return await operation();
        } catch (error, stack) {
          FlowDiagnostics('storage.database')
              .event('write_failed', error: error, stackTrace: stack);
          rethrow;
        }
      });

  Future<T> _read<T>(Future<T> Function() operation) =>
      FinanceOwnerGuard.instance.runFinancial(() async {
        try {
          await _ensureInitialized(readOnly: true);
          return await operation();
        } catch (error, stack) {
          FlowDiagnostics('storage.database')
              .event('read_failed', error: error, stackTrace: stack);
          rethrow;
        }
      }, readOnly: true);

  Future<List<SavingsGoal>> getAllGoals() =>
      _read(() => _goalSource.fetchAll());

  Future<List<SavingsGoal>> getAllGoalsForSync() =>
      _read(() async => HiveInitializer.instance.goalBox.values.toList());

  Future<List<SavingsGoal>> getActiveNonCompletedGoals() =>
      _read(() => _goalSource.fetchActiveNonCompleted());

  Future<int> putGoal(SavingsGoal goal, {bool bumpTimestamp = true}) async {
    return _write(() => _goalSource.upsert(goal, bumpTimestamp: bumpTimestamp));
  }

  Future<void> deleteGoal(int id) async {
    await _write(() async {
      final goal = (await _goalSource.fetchAll(includeArchived: true))
          .firstWhere((item) => item.id == id);
      goal.deletedAt = DateTime.now();
      await _goalSource.upsert(goal);
    });
  }

  Future<void> deleteGoalPermanentlyByUuid(String uuid) async {
    await _write(() => _goalSource.deleteByUuid(uuid));
  }

  Future<List<SavingsGoal>> getAllArchivedGoals() =>
      _read(() => _goalSource.fetchArchived());

  Future<bool> restoreBackupData(List<SavingsGoal> goals,
      List<Account> accounts, List<AccountTransaction> transactions,
      {List<Map<String, dynamic>> balanceEvents = const [],
      List<GoalOccurrence> goalOccurrences = const [],
      String? authoritativeRestoreUserId,
      CloudDatasetAdoption? cloudAdoption}) async {
    return FinanceOwnerGuard.instance.runFinancial(() async {
      await _ensureInitialized();
      return ReviewedActionReceiptStore.runDatasetReplacement(
          HiveInitializer.instance.reviewedActionReceiptBox, () async {
        if (HiveInitializer.instance.ledgerMutationBox.isNotEmpty) return false;
        try {
          ReviewedActionReceiptStore.assertDatasetReplacementSafe(
              HiveInitializer.instance.reviewedActionReceiptBox);
        } catch (_) {
          return false;
        }
        final restoreUserId = authoritativeRestoreUserId?.trim();
        if (cloudAdoption != null) {
          if (authoritativeRestoreUserId != null || !cloudAdoption.isValid) {
            return false;
          }
          FinanceOwnerGuard.instance.assertCloudDatasetArchive(
              cloudAdoption.ownerUid, cloudAdoption.archiveId);
        }
        if (authoritativeRestoreUserId != null && restoreUserId!.isEmpty) {
          return false;
        }
        final accountUuids = accounts.map((item) => item.uuid).toSet();
        final goalUuids = goals.map((item) => item.uuid).toSet();
        final transactionUuids = transactions.map((item) => item.uuid).toSet();
        final occurrenceUuids =
            goalOccurrences.map((item) => item.uuid).toSet();
        final balanceEventUuids = <String>{};
        for (final event in balanceEvents) {
          if (!_isValidRestoredBalanceEvent(event, accountUuids) ||
              !balanceEventUuids.add(event['uuid'] as String)) {
            return false;
          }
        }
        final logicalOccurrenceKeys = goalOccurrences
            .map((item) => '${item.goalUuid}|${item.cycleKey}')
            .toSet();
        if (accountUuids.length != accounts.length ||
            goalUuids.length != goals.length ||
            transactionUuids.length != transactions.length ||
            occurrenceUuids.length != goalOccurrences.length ||
            logicalOccurrenceKeys.length != goalOccurrences.length) {
          return false;
        }
        if (accounts.any((account) =>
                account.uuid.trim().isEmpty ||
                account.name.trim().isEmpty ||
                !account.currentBalance.isFinite ||
                account.currentBalance < 0) ||
            goals.any((goal) => !_isValidRestoredGoal(goal)) ||
            transactions.any((transaction) =>
                transaction.uuid.trim().isEmpty ||
                transaction.accountUuid.trim().isEmpty ||
                transaction.goalUuid.trim().isEmpty ||
                !transaction.amount.isFinite ||
                transaction.amount <= 0 ||
                (transaction.type != TransactionType.credit.name &&
                    transaction.type != TransactionType.debit.name)) ||
            goalOccurrences
                .any((occurrence) => !_isValidRestoredOccurrence(occurrence))) {
          return false;
        }
        if (transactions.any((tx) =>
            !accountUuids.contains(tx.accountUuid) ||
            !goalUuids.contains(tx.goalUuid))) return false;
        if (goalOccurrences.any((item) => !goalUuids.contains(item.goalUuid))) {
          return false;
        }
        final goalByUuid = {for (final goal in goals) goal.uuid: goal};
        if (goalOccurrences.any((occurrence) =>
            goalByUuid[occurrence.goalUuid]?.isRecurring != true ||
            !GoalScheduleService.isOccurrenceCompatibleWithGoal(
              goalByUuid[occurrence.goalUuid]!,
              occurrence,
            ))) {
          return false;
        }
        final occurrenceByUuid = {
          for (final occurrence in goalOccurrences) occurrence.uuid: occurrence,
        };
        if (transactions.any((transaction) {
          final goal = goalByUuid[transaction.goalUuid];
          if (goal == null) return true;
          final key = transaction.goalOccurrenceKey;
          if (key == null) return goal.isRecurring;
          if (!goal.isRecurring) return true;
          final occurrence = occurrenceByUuid[key];
          return occurrence == null ||
              occurrence.goalUuid != transaction.goalUuid;
        })) {
          return false;
        }
        if (goals.any((goal) => !isCompletedRecurringStateConsistent(
              goal: goal,
              transactions: transactions,
              occurrences: goalOccurrences,
            ))) {
          return false;
        }

        final syncOutbox = HiveInitializer.instance.syncOutboxBox;
        final restoreId = restoreUserId == null ? null : const Uuid().v4();
        try {
          return await FinanceRestoreJournal.replace(() async {
            if (restoreUserId != null || cloudAdoption != null) {
              // A confirmed signed-in restore supersedes every older dirty entry.
              // Keep the durable rollback record until all replacement writes flush.
              await syncOutbox.deleteAll(syncOutbox.keys
                  .where((key) => key != FinanceRestoreJournal.key)
                  .toList());
            }
            await clearFinanceData();

            final goalUuidToId = <String, int>{};
            final accountUuidToId = <String, int>{};

            for (final source in goals) {
              final goal = SavingsGoal.fromJson(source.toJson());
              goal.id = 0;
              final id = await _goalSource.upsert(goal, bumpTimestamp: false);
              goalUuidToId[goal.uuid] = id;
            }

            for (final source in accounts) {
              final account = Account.fromJson(source.toJson());
              account.id = 0;
              if (restoreId != null) account.syncGeneration = restoreId;
              final id =
                  await _accountSource.upsert(account, bumpTimestamp: false);
              accountUuidToId[account.uuid] = id;
            }

            for (final source in goalOccurrences) {
              final occurrence = GoalOccurrence.fromJson(source.toJson());
              occurrence.id = 0;
              await _goalOccurrenceSource.upsert(occurrence,
                  bumpTimestamp: false);
            }
            for (final source in transactions) {
              final transaction = AccountTransaction.fromJson(source.toJson());
              transaction.id = 0;
              final newAccountId = accountUuidToId[transaction.accountUuid];
              if (newAccountId != null) {
                transaction.accountId = newAccountId;
              }
              await _transactionSource.upsert(transaction,
                  bumpTimestamp: false);
            }
            for (final event in balanceEvents) {
              await HiveInitializer.instance.accountBalanceEventBox
                  .put(event['uuid'], event);
            }

            if (restoreUserId != null) {
              // Capture only after replacement, including remapped local IDs.
              // The rollback journal remains durable until this marker flushes.
              await syncOutbox.add(
                SyncOutboxContract.authoritativeRestoreMarker(
                  userId: restoreUserId,
                  restoreId: restoreId,
                  snapshot: {
                    'savings_goals': HiveInitializer.instance.goalBox.values
                        .map((item) => item.toJson())
                        .toList(),
                    'accounts': HiveInitializer.instance.accountBox.values
                        .map((item) => item.toJson())
                        .toList(),
                    'transactions': HiveInitializer
                        .instance.transactionBox.values
                        .map((item) => item.toJson())
                        .toList(),
                    'goal_occurrences': HiveInitializer
                        .instance.goalOccurrenceBox.values
                        .map((item) => item.toJson())
                        .toList(),
                    'account_balance_events': HiveInitializer
                        .instance.accountBalanceEventBox.values
                        .map((item) => Map<String, dynamic>.from(item))
                        .toList(),
                  },
                ),
              );
            }

            if (cloudAdoption != null) {
              await HiveInitializer.instance.financeOwnerStateBox
                  .put(cloudAdoption.stateKey, cloudAdoption.toState());
            }

            return true;
          }, datasetStateKey: cloudAdoption?.stateKey);
        } catch (e) {
          CommonUtils.printLog('Failed to restore backup data: $e');
          return false;
        }
      });
    });
  }

  bool _isValidRestoredGoal(SavingsGoal goal) {
    if (GoalScheduleService.validate(goal) != null) return false;
    if (goal.uuid.trim().isEmpty ||
        goal.title?.trim().isEmpty == true ||
        !goal.targetAmount.isFinite ||
        goal.targetAmount < 0 ||
        !GoalMode.values.any((mode) => mode.name == goal.goalMode)) {
      return false;
    }
    if (!goal.isRecurring) return true;
    if (!goal.effectiveCycleTarget.isFinite ||
        goal.effectiveCycleTarget <= 0 ||
        goal.recurrenceAnchorDate == null ||
        goal.recurrenceInterval < 1 ||
        goal.recurrenceInterval > 365 ||
        !RecurrenceFrequency.values
            .any((value) => value.name == goal.recurrenceFrequency) ||
        !RecurrenceEndType.values
            .any((value) => value.name == goal.recurrenceEndType) ||
        !FundingFrequency.values
            .any((value) => value.name == goal.fundingFrequency) ||
        goal.scheduleVersion < 1 ||
        (goal.isRecurringObligation && !goal.carryForward)) {
      return false;
    }
    if (goal.overallTargetAmount != null &&
        (!goal.isRecurringContribution ||
            !goal.overallTargetAmount!.isFinite ||
            goal.overallTargetAmount! < goal.effectiveCycleTarget)) {
      return false;
    }
    switch (goal.resolvedRecurrenceEndType) {
      case RecurrenceEndType.ongoing:
        return true;
      case RecurrenceEndType.occurrenceCount:
        return goal.recurrenceCount != null && goal.recurrenceCount! >= 1;
      case RecurrenceEndType.endDate:
        return goal.recurrenceEndDate != null &&
            !goal.recurrenceEndDate!.isBefore(goal.recurrenceAnchorDate!);
    }
  }

  bool _isValidRestoredOccurrence(GoalOccurrence occurrence) {
    final expectedCycleKey = 'v${occurrence.scheduleVersion}:'
        '${occurrence.dueDate.year.toString().padLeft(4, '0')}-'
        '${occurrence.dueDate.month.toString().padLeft(2, '0')}-'
        '${occurrence.dueDate.day.toString().padLeft(2, '0')}';
    final expectedUuid = GoalOccurrence.deterministicUuid(
      goalUuid: occurrence.goalUuid,
      scheduleVersion: occurrence.scheduleVersion,
      cycleKey: occurrence.cycleKey,
    );
    final status = occurrence.resolvedStatus;
    final supportedStatus =
        const {'open', 'fulfilled', 'skipped'}.contains(occurrence.status);
    final validState = switch (status) {
      GoalOccurrenceStatus.open =>
        occurrence.fulfilledAmount == 0 && occurrence.fulfilledAt == null,
      GoalOccurrenceStatus.fulfilled =>
        occurrence.fulfilledAmount == occurrence.targetAmount &&
            occurrence.fulfilledAt != null,
      GoalOccurrenceStatus.skipped =>
        occurrence.fulfilledAmount == 0 && occurrence.fulfilledAt != null,
      _ => false,
    };
    return occurrence.uuid == expectedUuid &&
        occurrence.goalUuid.trim().isNotEmpty &&
        occurrence.cycleKey == expectedCycleKey &&
        occurrence.scheduleVersion >= 1 &&
        occurrence.windowStart.compareTo(occurrence.dueDate) <= 0 &&
        occurrence.targetAmount.isFinite &&
        occurrence.targetAmount > 0 &&
        supportedStatus &&
        validState;
  }

  bool _isValidRestoredBalanceEvent(
    Map<String, dynamic> event,
    Set<String> accountUuids,
  ) {
    final uuid = event['uuid'];
    final accountUuid = event['accountUuid'];
    final previousBalance = event['previousBalance'];
    final newBalance = event['newBalance'];
    return uuid is String &&
        uuid.trim().isNotEmpty &&
        accountUuid is String &&
        accountUuids.contains(accountUuid) &&
        previousBalance is num &&
        previousBalance.toDouble().isFinite &&
        previousBalance >= 0 &&
        newBalance is num &&
        newBalance.toDouble().isFinite &&
        newBalance >= 0;
  }

  /// Verifies the cross-record facts that make a finished recurring goal safe.
  ///
  /// Completed plans are immutable in the normal controller/ledger flow. This
  /// check applies the same boundary to data that arrives as one backup or as
  /// independently merged cloud documents. Empty future occurrence
  /// placeholders are ignored because opening goal details may materialize one
  /// without changing the finished plan's money or acknowledged history.
  static bool isCompletedRecurringStateConsistent({
    required SavingsGoal goal,
    required Iterable<AccountTransaction> transactions,
    required Iterable<GoalOccurrence> occurrences,
  }) {
    if (!goal.isRecurring || !goal.completed || goal.deletedAt != null) {
      return true;
    }

    final allTransactions = transactions
        .where((transaction) => transaction.goalUuid == goal.uuid)
        .toList(growable: false);
    final activeTransactions = allTransactions
        .where((transaction) => transaction.deletedAt == null)
        .toList(growable: false);
    final allOccurrences = occurrences
        .where((occurrence) => occurrence.goalUuid == goal.uuid)
        .toList(growable: false);
    final activeOccurrences = allOccurrences
        .where((occurrence) => occurrence.deletedAt == null)
        .toList(growable: false);
    final occurrenceByUuid = {
      for (final occurrence in activeOccurrences) occurrence.uuid: occurrence,
    };

    // Every active recurring transaction must resolve to one live cycle. This
    // is already mandatory for new backups, but is repeated here for legacy or
    // independently merged cloud data.
    if (activeTransactions.any((transaction) {
      final key = transaction.goalOccurrenceKey;
      return key == null || occurrenceByUuid[key] == null;
    })) {
      return false;
    }
    if (activeOccurrences.any(
      (occurrence) =>
          !GoalScheduleService.isOccurrenceCompatibleWithGoal(goal, occurrence),
    )) {
      return false;
    }

    final corpusTarget =
        goal.isRecurringContribution ? goal.overallTargetAmount : null;
    final hasCorpusTarget = corpusTarget != null && corpusTarget > 0;
    late final DateTime completionBoundary;

    if (hasCorpusTarget) {
      final closedCurrentPlan = activeOccurrences
          .where((occurrence) =>
              occurrence.scheduleVersion == goal.scheduleVersion &&
              occurrence.isClosed)
          .toList(growable: false)
        ..sort((left, right) => left.dueDate.compareTo(right.dueDate));
      if (closedCurrentPlan.isEmpty) return false;
      completionBoundary = closedCurrentPlan.last.dueDate;

      var lifetimeNet = 0.0;
      for (final transaction in activeTransactions) {
        // Goal completion only counts records effective by the completion
        // revision. Future-dated entries cannot satisfy the corpus early.
        if (transaction.date.isAfter(goal.updated_at)) continue;
        lifetimeNet += transaction.type == TransactionType.credit.name
            ? transaction.amount
            : -transaction.amount;
      }
      if (lifetimeNet + 0.000001 < corpusTarget) return false;
    } else {
      if (goal.resolvedRecurrenceEndType == RecurrenceEndType.ongoing) {
        return false;
      }
      final count = GoalScheduleService.plannedOccurrenceCount(goal);
      if (count == null || count < 1) return false;
      final finalWindow = GoalScheduleService.windowForIndex(goal, count - 1);
      if (finalWindow == null) return false;
      final finalOccurrence = occurrenceByUuid[finalWindow.occurrenceUuid];
      if (finalOccurrence == null || !finalOccurrence.isClosed) return false;
      completionBoundary = finalWindow.dueDate;
    }

    bool transactionFundsOccurrence(GoalOccurrence occurrence) =>
        activeTransactions.any((transaction) {
          if (transaction.goalOccurrenceKey == occurrence.uuid) return true;
          return transaction.goalOccurrenceKey == null &&
              !DateTime(
                transaction.date.year,
                transaction.date.month,
                transaction.date.day,
              ).isBefore(DateTime(
                occurrence.windowStart.year,
                occurrence.windowStart.month,
                occurrence.windowStart.day,
              )) &&
              !DateTime(
                transaction.date.year,
                transaction.date.month,
                transaction.date.day,
              ).isAfter(DateTime(
                occurrence.dueDate.year,
                occurrence.dueDate.month,
                occurrence.dueDate.day,
              ));
        });

    final boundaryDate = DateTime(
      completionBoundary.year,
      completionBoundary.month,
      completionBoundary.day,
    );
    if (activeOccurrences.any((occurrence) {
      if (occurrence.isClosed) return false;
      final dueDate = DateTime(
        occurrence.dueDate.year,
        occurrence.dueDate.month,
        occurrence.dueDate.day,
      );
      return !dueDate.isAfter(boundaryDate) ||
          !_isPristineOpenOccurrence(occurrence) ||
          transactionFundsOccurrence(occurrence);
    })) {
      return false;
    }

    // A child mutation after the completion revision is a legacy/offline path
    // around the local lock. Reopening preserves that child data while making
    // the changed financial state explicit again. Empty future placeholders
    // are the sole safe exception.
    if (allTransactions.any((transaction) =>
        transaction.updated_at.isAfter(goal.updated_at) ||
        (transaction.deletedAt?.isAfter(goal.updated_at) ?? false))) {
      return false;
    }
    if (allOccurrences.any((occurrence) {
      final changedAfterCompletion =
          occurrence.updatedAt.isAfter(goal.updated_at) ||
              (occurrence.deletedAt?.isAfter(goal.updated_at) ?? false);
      if (!changedAfterCompletion) return false;
      final dueDate = DateTime(
        occurrence.dueDate.year,
        occurrence.dueDate.month,
        occurrence.dueDate.day,
      );
      final isEmptyFuturePlaceholder = occurrence.deletedAt == null &&
          _isPristineOpenOccurrence(occurrence) &&
          dueDate.isAfter(boundaryDate) &&
          !transactionFundsOccurrence(occurrence);
      return !isEmptyFuturePlaceholder;
    })) {
      return false;
    }

    return true;
  }

  static bool _isPristineOpenOccurrence(GoalOccurrence occurrence) =>
      occurrence.status == GoalOccurrenceStatus.open.name &&
      occurrence.fulfilledAmount.abs() <= 0.000001 &&
      occurrence.fulfilledAt == null &&
      !(occurrence.note?.trim().isNotEmpty ?? false);

  /// Reopens any completed recurring plan whose independently merged child
  /// records no longer support completion. No financial record is discarded.
  /// The repair timestamp is guaranteed to win over every child revision that
  /// triggered it, even when this device's wall clock is behind another one.
  Future<List<SavingsGoal>> reopenInconsistentCompletedRecurringGoals() async {
    return _write(() async {
      await _ensureInitialized();
      final goals = HiveInitializer.instance.goalBox.values.toList();
      final transactions =
          HiveInitializer.instance.transactionBox.values.toList();
      final occurrences =
          HiveInitializer.instance.goalOccurrenceBox.values.toList();
      final reopened = <SavingsGoal>[];

      for (final goal in goals) {
        if (isCompletedRecurringStateConsistent(
          goal: goal,
          transactions: transactions,
          occurrences: occurrences,
        )) {
          continue;
        }

        var latestRevision = goal.updated_at;
        for (final transaction
            in transactions.where((item) => item.goalUuid == goal.uuid)) {
          if (transaction.updated_at.isAfter(latestRevision)) {
            latestRevision = transaction.updated_at;
          }
          final deletedAt = transaction.deletedAt;
          if (deletedAt != null && deletedAt.isAfter(latestRevision)) {
            latestRevision = deletedAt;
          }
        }
        for (final occurrence
            in occurrences.where((item) => item.goalUuid == goal.uuid)) {
          if (occurrence.updatedAt.isAfter(latestRevision)) {
            latestRevision = occurrence.updatedAt;
          }
          final deletedAt = occurrence.deletedAt;
          if (deletedAt != null && deletedAt.isAfter(latestRevision)) {
            latestRevision = deletedAt;
          }
        }
        final now = DateTime.now();
        final repairTimestamp = now.isAfter(latestRevision)
            ? now
            : latestRevision.add(const Duration(microseconds: 1));
        final repaired = SavingsGoal.fromJson(goal.toJson())
          ..id = goal.id
          ..completed = false
          ..updated_at = repairTimestamp;
        await _goalSource.upsert(repaired, bumpTimestamp: false);
        reopened.add(repaired);
      }
      return reopened;
    });
  }

  Future<void> clearFinanceData() async {
    await _write(() async {
      await ReviewedActionReceiptStore.runDatasetReplacement(
          HiveInitializer.instance.reviewedActionReceiptBox, () async {
        if (HiveInitializer.instance.ledgerMutationBox.isNotEmpty) {
          throw StateError(
              'Recover pending finance before clearing the dataset.');
        }
        await ReviewedActionReceiptStore.invalidateForDatasetReplacement(
            HiveInitializer.instance.reviewedActionReceiptBox);
        await _goalSource.clear();
        await _accountSource.clear();
        await _transactionSource.clear();
        await HiveInitializer.instance.accountBalanceEventBox.clear();
        await _goalOccurrenceSource.clear();
        await HiveInitializer.instance.ledgerMutationBox.clear();
      });
    });
  }

  Future<List<GoalOccurrence>> getAllGoalOccurrences(
          {bool includeDeleted = false}) =>
      _read(
          () => _goalOccurrenceSource.fetchAll(includeDeleted: includeDeleted));

  Future<List<GoalOccurrence>> getAllGoalOccurrencesForSync() =>
      _read(() => _goalOccurrenceSource.fetchAll(includeDeleted: true));

  Future<List<GoalOccurrence>> getGoalOccurrences(String goalUuid) =>
      _read(() => _goalOccurrenceSource.fetchForGoal(goalUuid));

  Future<GoalOccurrence?> getGoalOccurrenceByCycleKey(
          String goalUuid, String cycleKey) =>
      _read(() => _goalOccurrenceSource.getByCycleKey(goalUuid, cycleKey));

  Future<GoalOccurrence?> getGoalOccurrenceByUuid(String uuid) =>
      _read(() => _goalOccurrenceSource.getByUuid(uuid));

  Future<int> putGoalOccurrence(GoalOccurrence occurrence,
      {bool bumpTimestamp = true}) async {
    return _write(() =>
        _goalOccurrenceSource.upsert(occurrence, bumpTimestamp: bumpTimestamp));
  }

  Future<void> deleteGoalOccurrenceByUuid(String uuid) async {
    await _write(() => _goalOccurrenceSource.deleteByUuid(uuid));
  }

  Future<void> addAccountBalanceEvent(Map<String, dynamic> event) async {
    await _write(() => HiveInitializer.instance.accountBalanceEventBox
        .put(event['uuid'], event));
  }

  Future<List<Map<String, dynamic>>> getAccountBalanceEvents({
    bool includeDeleted = false,
  }) =>
      _read(() async => HiveInitializer.instance.accountBalanceEventBox.values
          .map((event) => Map<String, dynamic>.from(event))
          .where((event) => includeDeleted || event['deletedAt'] == null)
          .toList());

  Future<List<Map<String, dynamic>>> getAccountBalanceEventsForSync() =>
      getAccountBalanceEvents(includeDeleted: true);

  Future<void> clearAllData() async {
    await _write(() async {
      await clearFinanceData();
      await _userProfileSource.clear();
      await _conversationSource.clear();
    });
  }

  Future<int> putLedgerMutation(Map<String, dynamic> mutation) async {
    return _write(() async {
      final box = HiveInitializer.instance.ledgerMutationBox;
      final key = await box.add(mutation);
      await box.flush();
      return key;
    });
  }

  Future<void> flushLedgerRecords() => _write(() async {
        await HiveInitializer.instance.accountBox.flush();
        await HiveInitializer.instance.transactionBox.flush();
        await HiveInitializer.instance.accountBalanceEventBox.flush();
      });

  Future<void> updateLedgerMutation(int key, Map<String, dynamic> mutation) {
    return _write(() async {
      final box = HiveInitializer.instance.ledgerMutationBox;
      if (!box.containsKey(key)) {
        throw StateError('The transaction journal is missing.');
      }
      await box.put(key, mutation);
      await box.flush();
    });
  }

  Future<void> deleteLedgerMutation(int key) async {
    await _write(() async {
      final box = HiveInitializer.instance.ledgerMutationBox;
      await box.delete(key);
      await box.flush();
    });
  }

  Future<Map<int, Map<dynamic, dynamic>>> getLedgerMutations() =>
      _read(() async {
        final box = HiveInitializer.instance.ledgerMutationBox;
        return {
          for (final key in box.keys.whereType<int>()) key: box.get(key)!
        };
      });

  Future<SavingsGoal?> getGoalByUuid(String uuid) =>
      _read(() => _goalSource.getByUuid(uuid));

  Future<Account?> getAccountByUuid(String uuid) =>
      _read(() => _accountSource.getByUuid(uuid));

  Future<List<SavingsGoal>> getGoalsByRecentlyUpdated() =>
      _read(() => _goalSource.fetchRecentlyUpdated());

  Future<List<Account>> getAccountsByRecentlyCreated() =>
      _read(() => _accountSource.fetchRecentlyCreated());

  Future<List<Account>> getAllAccounts() =>
      _read(() => _accountSource.fetchAll());

  Future<List<Account>> getAllAccountsForSync() =>
      _read(() async => HiveInitializer.instance.accountBox.values.toList());

  Future<int> putAccount(Account account, {bool bumpTimestamp = true}) async {
    return _write(
        () => _accountSource.upsert(account, bumpTimestamp: bumpTimestamp));
  }

  Future<void> deleteAccount(int id) async {
    await _write(() async {
      final account =
          (await _accountSource.fetchAll()).firstWhere((item) => item.id == id);
      account.deletedAt = DateTime.now();
      await _accountSource.upsert(account);
    });
  }

  Future<List<AccountTransaction>> getAllTransactions() =>
      _read(() => _transactionSource.fetchAll());

  Future<List<AccountTransaction>> getAllTransactionsForSync() => _read(
      () async => HiveInitializer.instance.transactionBox.values.toList());

  Future<int> addTransaction(AccountTransaction transaction,
      {bool bumpTimestamp = true}) async {
    return _write(() =>
        _transactionSource.upsert(transaction, bumpTimestamp: bumpTimestamp));
  }

  Future<List<AccountTransaction>> getAllTransactionsForAccount(
          int accountId) =>
      _read(() => _transactionSource.fetchByAccountId(accountId));

  Future<int> putTransaction(AccountTransaction transaction,
      {bool bumpTimestamp = true}) async {
    return _write(() =>
        _transactionSource.upsert(transaction, bumpTimestamp: bumpTimestamp));
  }

  Future<AccountTransaction?> getTransactionByUuid(String uuid) =>
      _read(() => _transactionSource.getByUuid(uuid));

  Future<void> deleteTransaction(int id) async {
    await _write(() async {
      final transaction = (await _transactionSource.fetchAll())
          .firstWhere((item) => item.id == id);
      transaction.deletedAt = DateTime.now();
      await _transactionSource.upsert(transaction);
    });
  }

  Future<void> deleteTransactionByUuid(String uuid) async {
    await _write(() async {
      final transaction = await getTransactionByUuid(uuid);
      if (transaction != null) {
        await _transactionSource.delete(transaction.id);
      }
    });
  }

  Future<List<AccountTransaction>> fetchTransactions() async {
    return getAllTransactions();
  }

  Future<List<AccountTransaction>> getAllTransactionsForGoalUuid(
          String goalUuid) =>
      _read(() => _transactionSource.fetchByGoalUuid(goalUuid));

  Future<List<AccountTransaction>> getAllTransactionsForAccountUuid(
          String accountUuid) =>
      _read(() => _transactionSource.fetchByAccountUuid(accountUuid));

  Future<UserProfile?> getUserProfileByFirebaseUid(String firebaseUid) =>
      _read(() => _userProfileSource.getByFirebaseUid(firebaseUid));

  Future<UserProfile> saveUserProfile(UserProfile profile,
      {bool bumpTimestamp = true}) async {
    return _write(
        () => _userProfileSource.upsert(profile, bumpTimestamp: bumpTimestamp));
  }

  Future<UserProfile> saveRemoteUserProfile(UserProfile profile) async {
    return _write(() => _userProfileSource.upsertRemote(profile));
  }

  Future<bool> markUserProfileSyncedIfUnchanged(UserProfile profile) async {
    return _write(() => _userProfileSource.markSyncedIfUnchanged(profile));
  }

  Future<List<UserProfile>> getAllUserProfiles() =>
      _read(() => _userProfileSource.fetchAll());

  Future<ConversationContext> saveConversationContext(
      ConversationContext context) async {
    return _write(() => _conversationSource.upsert(context));
  }

  Future<List<ConversationContext>> getConversationHistory() =>
      _read(() => _conversationSource.fetchAll());

  Future<List<ConversationContext>> getConversationHistoryForUser(
          String userId) =>
      _read(() async {
        final contexts = await _conversationSource.fetchAll();
        final filtered = contexts.where((ctx) => ctx.userId == userId).toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        return filtered;
      });

  Future<ConversationContext?> getConversationByUuid(String uuid) =>
      _read(() async {
        final contexts = await _conversationSource.fetchAll();
        try {
          return contexts.firstWhere((ctx) => ctx.uuid == uuid);
        } catch (_) {
          return null;
        }
      });
}
