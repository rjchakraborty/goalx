import 'dart:async';

import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

import '../data/local/hive/hive_initializer.dart';
import '../firebase/firebase_controller.dart';
import 'firebase_sync_service.dart';
import 'flow_diagnostics.dart';
import 'sync_outbox_contract.dart';
import 'finance_owner_guard.dart';
import 'finance_restore_journal.dart';
import 'reviewed_goal_update_journal.dart';
import 'financial_sync_operation.dart';
import 'legacy_finance_review.dart';
import '../database/DBHelper.dart';
import '../models/savings_goal.dart';
import '../models/goal_occurrence.dart';
import '../models/account.dart';
import '../models/account_transaction.dart';

class SyncOutboxService extends GetxService {
  static SyncOutboxService get to => Get.find();

  Future<void>? _activeDrain;
  static Future<void>? _activeUndoRecovery;

  static const _financialResolution = 'financialResolution';

  static Future<void> keepCloudFinancialVersion({
    required FinancialOperationCloudConflict conflict,
    required Map<String, dynamic> account,
    required List<Map<String, dynamic>> transactions,
  }) async {
    await FinanceOwnerGuard.instance.runFinancialOwned(conflict.ownerUid,
        () async {
      if (FinanceOwnerGuard.instance.sessionEpoch != conflict.ownerEpoch ||
          conflict.pendingOperations.isEmpty) {
        throw StateError(
            'This financial review belongs to an earlier session.');
      }
      await HiveInitializer.instance.init();
      final box = HiveInitializer.instance.syncOutboxBox;
      final uuid = conflict.pendingOperations.first['uuid'];
      final current = box.values
          .where((op) =>
              FinancialSyncOperation.isOperation(op) && op['uuid'] == uuid)
          .toList();
      if (current.length != conflict.pendingOperations.length ||
          !FinancialSyncOperation.same({'operations': current},
              {'operations': conflict.pendingOperations}) ||
          account['uuid'] != uuid) {
        throw StateError('Pending finance changed. Review sync again.');
      }
      Account.fromJson(account);
      final seen = <String>{};
      for (final data in transactions) {
        final tx = AccountTransaction.fromJson(data);
        if (tx.accountUuid != uuid ||
            !seen.add(tx.uuid) ||
            !tx.amount.isFinite ||
            tx.amount <= 0) {
          throw StateError('The saved cloud ledger is invalid.');
        }
      }
      final key = 'financialResolution:$uuid';
      if (box.containsKey(key)) {
        throw StateError('Financial recovery is already pending.');
      }
      final previous = await DBHelper.mInstance.getAccountByUuid(uuid);
      await box.put(key, {
        'entity': _financialResolution,
        'version': 1,
        'userId': conflict.ownerUid,
        'uuid': uuid,
        'operations': conflict.pendingOperations,
        'account': account,
        'transactions': transactions,
        'resolutionId': const Uuid().v4(),
        'previousBalance':
            previous?.currentBalance ?? account['currentBalance'],
        'createdAt': DateTime.now().toIso8601String(),
      });
      await box.flush();
      await recoverFinancialResolutions();
    });
  }

  /// Only an explicit cloud-choice receipt can discard queued account changes.
  /// A partially installed choice is replayed before any new ledger mutation.
  static Future<void> recoverFinancialResolutions() async {
    await FinanceOwnerGuard.instance.runFinancial(() async {
      await HiveInitializer.instance.init();
      final box = HiveInitializer.instance.syncOutboxBox;
      final keys = box.keys
          .where((key) => box.get(key)?['entity'] == _financialResolution)
          .toList();
      for (final key in keys) {
        final receipt = box.get(key)!;
        if (receipt['version'] != 1 ||
            receipt['userId'] != FinanceOwnerGuard.instance.mutationOwnerUid ||
            receipt['operations'] is! List ||
            receipt['account'] is! Map ||
            receipt['transactions'] is! List ||
            receipt['resolutionId'] is! String ||
            receipt['previousBalance'] is! num ||
            receipt['account']['uuid'] != receipt['uuid']) {
          throw StateError('The financial resolution receipt is invalid.');
        }
        final operations = receipt['operations'] as List;
        final account =
            Account.fromJson(Map<String, dynamic>.from(receipt['account']));
        if (!account.currentBalance.isFinite || account.currentBalance < 0) {
          throw StateError('The saved cloud balance is invalid.');
        }
        final transactions = (receipt['transactions'] as List)
            .map((data) =>
                AccountTransaction.fromJson(Map<String, dynamic>.from(data)))
            .toList();
        if (transactions.any((tx) =>
                tx.accountUuid != account.uuid ||
                !tx.amount.isFinite ||
                tx.amount <= 0) ||
            transactions.map((tx) => tx.uuid).toSet().length !=
                transactions.length) {
          throw StateError('The saved cloud ledger is invalid.');
        }
        final ids = <String>{};
        for (final raw in operations) {
          if (raw is! Map) {
            throw StateError('The financial resolution intent is invalid.');
          }
          FinancialSyncOperation.validate(raw, receipt['userId']);
          if (raw['uuid'] != account.uuid || !ids.add(raw['operationId'])) {
            throw StateError('The financial resolution account is invalid.');
          }
          final current = box.get('operation:${raw['operationId']}');
          if (current != null && !FinancialSyncOperation.same(current, raw)) {
            throw StateError('A selected financial operation changed.');
          }
        }
        if (box.values.any((op) =>
            FinancialSyncOperation.isOperation(op) &&
            op['uuid'] == account.uuid &&
            !ids.contains(op['operationId']))) {
          throw StateError('New pending finance must be reviewed first.');
        }
        final db = DBHelper.mInstance;
        final current = await db.getAllTransactionsForSync();
        for (final tx
            in current.where((tx) => tx.accountUuid == account.uuid)) {
          await db.deleteTransactionByUuid(tx.uuid);
        }
        await db.putAccount(account, bumpTimestamp: false);
        for (final tx in transactions) {
          tx.accountId = account.id;
          await db.putTransaction(tx, bumpTimestamp: false);
        }
        await db.addAccountBalanceEvent({
          'uuid': receipt['resolutionId'],
          'accountUuid': account.uuid,
          'previousBalance': receipt['previousBalance'],
          'newBalance': account.currentBalance,
          'createdAt': receipt['createdAt'],
          'localResolution': true,
          'reason': 'cloudConflictResolution',
          'schemaVersion': 3,
          'discardedOperationIds': ids.toList(),
        });
        await db.flushLedgerRecords();
        await box.deleteAll(ids.map((id) => 'operation:$id'));
        await box.flush();
        await box.delete(key);
        await box.flush();
      }
    });
  }

  Future<void> restoreDeletedGoal({
    required SavingsGoal deleted,
    required SavingsGoal restored,
    required String ownerUid,
    required int ownerEpoch,
  }) async {
    await FinanceOwnerGuard.instance.runOwned(ownerUid, () async {
      if (FinanceOwnerGuard.instance.sessionEpoch != ownerEpoch) {
        throw StateError('Goal Undo belongs to an earlier session.');
      }
      final current = await DBHelper.mInstance.getGoalByUuid(deleted.uuid);
      if (deleted.deletedAt == null ||
          current == null ||
          !SyncOutboxContract.sameUndoDocument(
              current.toJson(), deleted.toJson(),
              local: true)) {
        throw StateError('The deleted goal has changed.');
      }
      await HiveInitializer.instance.init();
      final box = HiveInitializer.instance.syncOutboxBox;
      final key = SyncOutboxContract.goalUndoKey(deleted.uuid);
      if (box.containsKey(key)) {
        throw StateError('Goal Undo is already pending.');
      }
      restored.updated_at = DateTime.now();
      final documents = <Map<String, dynamic>>[
        {
          'collection': 'savings_goals',
          'uuid': deleted.uuid,
          'deleted': deleted.toJson(),
          'restored': restored.toJson(),
        }
      ];
      if (deleted.isRecurring) {
        for (final occurrence in await DBHelper.mInstance
            .getAllGoalOccurrences(includeDeleted: true)) {
          if (occurrence.goalUuid != deleted.uuid ||
              occurrence.deletedAt == null ||
              occurrence.deletedAt!.millisecondsSinceEpoch !=
                  deleted.deletedAt!.millisecondsSinceEpoch) {
            continue;
          }
          final copy = GoalOccurrence.fromJson(occurrence.toJson())
            ..deletedAt = null
            ..updatedAt = restored.updated_at;
          documents.add({
            'collection': 'goal_occurrences',
            'uuid': occurrence.uuid,
            'deleted': occurrence.toJson(),
            'restored': copy.toJson()
          });
        }
      }
      final receipt = {
        'entity': SyncOutboxContract.goalUndoEntity,
        'uuid': deleted.uuid,
        'userId': ownerUid,
        'documents': documents
      };
      SyncOutboxContract.validateGoalUndo(receipt, ownerUid);
      await box.put(key, receipt);
      await box.flush(); // Commit intent before the first local restoration.
      try {
        await recoverGoalUndos(ownerUid);
      } catch (_) {
        // A live failure rolls back. A process interruption leaves the receipt
        // durable for roll-forward recovery at the next sync/startup.
        for (final document in documents.reversed) {
          await _putUndoDocument(document, restored: false);
        }
        await box.delete(key);
        await box.flush();
        rethrow;
      }
    });
    unawaited(drainAfterCurrent());
  }

  static Future<void> _putUndoDocument(Map<dynamic, dynamic> document,
      {required bool restored}) async {
    final data = Map<String, dynamic>.from(
        document[restored ? 'restored' : 'deleted'] as Map);
    if (document['collection'] == 'savings_goals') {
      await DBHelper.mInstance
          .putGoal(SavingsGoal.fromJson(data), bumpTimestamp: false);
    } else if (document['collection'] == 'goal_occurrences') {
      await DBHelper.mInstance.putGoalOccurrence(GoalOccurrence.fromJson(data),
          bumpTimestamp: false);
    } else {
      throw StateError('Invalid goal Undo collection.');
    }
  }

  static Future<void> recoverGoalUndos(String ownerUid) {
    return FinanceOwnerGuard.instance.runFinancialOwned(ownerUid,
        () => _joinGoalUndoRecovery(ownerUid));
  }

  static Future<void> _joinGoalUndoRecovery(String ownerUid) {
    FinanceOwnerGuard.instance.assertOwner(ownerUid);
    final active = _activeUndoRecovery;
    if (active != null) return active;
    late final Future<void> recovery;
    recovery = _recoverGoalUndos(ownerUid).whenComplete(() {
      if (identical(_activeUndoRecovery, recovery)) _activeUndoRecovery = null;
    });
    _activeUndoRecovery = recovery;
    return recovery;
  }

  static Future<void> _recoverGoalUndos(String ownerUid) async {
    FinanceOwnerGuard.instance.assertOwner(ownerUid);
    await HiveInitializer.instance.init();
    final receipts = HiveInitializer.instance.syncOutboxBox.values
        .where(SyncOutboxContract.isGoalUndo)
        .toList();
    for (final receipt in receipts) {
      SyncOutboxContract.validateGoalUndo(receipt, ownerUid);
      final resolution = receipt['cloudResolution'] as List?;
      final documents = receipt['documents'] as List;
      for (var i = 0; i < documents.length; i++) {
        final raw = documents[i];
        final document = raw as Map;
        final uuid = document['uuid'] as String;
        final Map<String, dynamic>? current;
        if (document['collection'] == 'savings_goals') {
          current = (await DBHelper.mInstance.getGoalByUuid(uuid))?.toJson();
        } else if (document['collection'] == 'goal_occurrences') {
          current = (await DBHelper.mInstance.getGoalOccurrenceByUuid(uuid))
              ?.toJson();
        } else {
          throw StateError('Invalid goal Undo collection.');
        }
        if (current == null ||
            (!SyncOutboxContract.sameUndoDocument(
                    current, document['deleted'] as Map, local: true) &&
                !SyncOutboxContract.sameUndoDocument(
                    current, document['restored'] as Map, local: true) &&
                (resolution == null ||
                    !SyncOutboxContract.sameUndoDocument(
                        current, resolution[i]['data'] as Map,
                        local: true)))) {
          throw StateError('Goal Undo conflicts with a local revision.');
        }
        if (resolution == null) {
          await _putUndoDocument(document, restored: true);
        } else {
          await _putCloudResolutionDocument(document,
              Map<String, dynamic>.from(resolution[i]['data'] as Map));
        }
      }
      // A selected cloud version is a durable local action, never an upload
      // entitlement. Flush every child before acknowledging this exact intent.
      if (resolution != null) {
        await HiveInitializer.instance.goalBox.flush();
        await HiveInitializer.instance.goalOccurrenceBox.flush();
        final box = HiveInitializer.instance.syncOutboxBox;
        final key = SyncOutboxContract.goalUndoKey(receipt['uuid'] as String);
        final current = box.get(key);
        if (current == null ||
            !SyncOutboxContract.sameGoalUndoCloudResolution(current, receipt)) {
          throw StateError('The pending goal Undo has changed.');
        }
        await box.delete(key);
        await HiveInitializer.instance.syncOutboxBox.flush();
      }
    }
    await HiveInitializer.instance.goalBox.flush();
    await HiveInitializer.instance.goalOccurrenceBox.flush();
  }

  static Future<void> keepCloudGoalUndoVersion({
    required GoalUndoCloudConflict conflict,
    required List<Map<String, dynamic>> cloudDocuments,
  }) async {
    await FinanceOwnerGuard.instance.runOwned(conflict.ownerUid, () async {
      if (FinanceOwnerGuard.instance.sessionEpoch != conflict.ownerEpoch) {
        throw StateError('Goal Undo belongs to an earlier session.');
      }
      final activeRecovery = _activeUndoRecovery;
      if (activeRecovery != null) await activeRecovery;
      await HiveInitializer.instance.init();
      final box = HiveInitializer.instance.syncOutboxBox;
      final key =
          SyncOutboxContract.goalUndoKey(conflict.receipt['uuid'] as String);
      final current = box.get(key);
      if (current == null ||
          !SyncOutboxContract.samePendingGoalUndo(current, conflict.receipt)) {
        throw StateError('The pending goal Undo has changed.');
      }
      final next = Map<String, dynamic>.from(current)
        ..['cloudResolution'] = cloudDocuments;
      SyncOutboxContract.validateGoalUndo(next, conflict.ownerUid);
      // Reject a local edit before committing the user's resolution. Parse all
      // selected models first so invalid cloud data cannot poison recovery.
      for (final raw in current['documents'] as List) {
        final document = raw as Map;
        final data = document['collection'] == 'savings_goals'
            ? (await DBHelper.mInstance.getGoalByUuid(document['uuid']))
                ?.toJson()
            : (await DBHelper.mInstance
                    .getGoalOccurrenceByUuid(document['uuid']))
                ?.toJson();
        if (data == null ||
            (!SyncOutboxContract.sameUndoDocument(data, document['deleted'],
                    local: true) &&
                !SyncOutboxContract.sameUndoDocument(data, document['restored'],
                    local: true))) {
          throw StateError('Goal Undo conflicts with a local revision.');
        }
      }
      for (final selected in cloudDocuments) {
        final data = Map<String, dynamic>.from(selected['data'] as Map);
        if (selected['collection'] == 'savings_goals') {
          SavingsGoal.fromJson(data);
        } else {
          GoalOccurrence.fromJson(data);
        }
      }
      await box.put(key, next);
      await box.flush(); // Recovery authority precedes the first local write.
      await recoverGoalUndos(conflict.ownerUid);
    });
  }

  static Future<void> _putCloudResolutionDocument(
      Map document, Map<String, dynamic> selected) {
    // Recovery has already initialized/repaired the stores through DBHelper.
    // Recheck and publish to the existing Hive key with no intervening await,
    // so an edit racing the prior async read cannot be overwritten.
    bool allowed(Map current) =>
        SyncOutboxContract.sameUndoDocument(current, document['deleted'],
            local: true) ||
        SyncOutboxContract.sameUndoDocument(current, document['restored'],
            local: true) ||
        SyncOutboxContract.sameUndoDocument(current, selected, local: true);
    if (document['collection'] == 'savings_goals') {
      final box = HiveInitializer.instance.goalBox;
      final keys = box.keys
          .where((key) => box.get(key)?.uuid == document['uuid'])
          .toList();
      if (keys.length != 1 || !allowed(box.get(keys.single)!.toJson())) {
        throw StateError('Goal Undo conflicts with a local revision.');
      }
      final saved = SavingsGoal.fromJson(selected)
        ..id = box.get(keys.single)!.id;
      return box.put(keys.single, saved);
    }
    final box = HiveInitializer.instance.goalOccurrenceBox;
    final keys = box.keys
        .where((key) => box.get(key)?.uuid == document['uuid'])
        .toList();
    if (keys.length != 1 || !allowed(box.get(keys.single)!.toJson())) {
      throw StateError('Goal Undo conflicts with a local revision.');
    }
    final saved = GoalOccurrence.fromJson(selected)
      ..id = box.get(keys.single)!.id;
    return box.put(keys.single, saved);
  }

  @override
  void onInit() {
    super.onInit();
    Future.microtask(drainAfterCurrent);
  }

  Future<void> markDirty(String entity, String uuid) async {
    await FinanceOwnerGuard.instance.runActive(() async {
      await HiveInitializer.instance.init();
      await HiveInitializer.instance.syncOutboxBox.add({
        'entity': entity,
        'uuid': uuid,
        'createdAt': DateTime.now().toIso8601String(),
      });
    });
    unawaited(drainAfterCurrent());
  }

  /// Journal recovery may repeat after restart. One operation keeps one durable
  /// intent until upload acknowledges it; this does not claim cloud atomicity.
  Future<void> ensureOperationDirty(String entity, String uuid,
      {required String operationId}) async {
    if (operationId.isEmpty) throw ArgumentError('Missing sync operation ID.');
    await FinanceOwnerGuard.instance.runActive(() async {
      await HiveInitializer.instance.init();
      final box = HiveInitializer.instance.syncOutboxBox;
      final key = 'operation:$operationId';
      final existing = box.get(key);
      if (existing != null) {
        if (existing['entity'] != entity || existing['uuid'] != uuid) {
          throw StateError('The sync operation targets another record.');
        }
        return;
      }
      await box.put(key, {
        'entity': entity,
        'uuid': uuid,
        'operationId': operationId,
        'createdAt': DateTime.now().toIso8601String(),
      });
      await box.flush();
    });
    // The journal owner starts draining after its receipt and journal cleanup.
    // Publishing here could expose a prepared financial mutation at startup.
  }

  Future<void> ensureFinancialOperation(Map<String, dynamic> operation) async {
    await FinanceOwnerGuard.instance.runActive(() async {
      FinancialSyncOperation.validate(
          operation, FinanceOwnerGuard.instance.mutationOwnerUid);
      await HiveInitializer.instance.init();
      final box = HiveInitializer.instance.syncOutboxBox;
      final key = 'operation:${operation['operationId']}';
      final current = box.get(key);
      if (current != null && !FinancialSyncOperation.same(current, operation)) {
        throw StateError('The sync operation identity was reused.');
      }
      if (current == null) await box.put(key, operation);
      await box.flush();
    });
  }

  Future<void> drainAfterCurrent() =>
      FinanceOwnerGuard.instance.detachedFinancial(_drainAfterCurrent);

  Future<void> _drainAfterCurrent() async {
    final active = _activeDrain;
    if (active != null) {
      try {
        await active;
      } catch (_) {
        // The persisted intents remain available for this next attempt.
      }
    }
    try {
      await drain();
    } catch (error, stack) {
      FlowDiagnostics('finance.outbox')
          .event('drain_failed', error: error, stackTrace: stack);
      // A startup/owner failure must retain work without an unhandled Future.
    }
  }

  Future<void> drain() {
    final activeDrain = _activeDrain;
    if (activeDrain != null) return activeDrain;

    late final Future<void> drainFuture;
    drainFuture = _drainLoop().whenComplete(() {
      if (identical(_activeDrain, drainFuture)) {
        _activeDrain = null;
      }
    });
    _activeDrain = drainFuture;
    return drainFuture;
  }

  Future<void> _drainLoop() async {
    await HiveInitializer.instance.init();
    await FinanceRestoreJournal.recover();
    await ReviewedGoalUpdateJournal.recoverActive();
    final box = HiveInitializer.instance.syncOutboxBox;

    while (box.isNotEmpty) {
      final user = FirebaseController.to.firebaseUser.value;
      if (user == null || user.isAnonymous) return;

      // Only acknowledge entries that existed before this upload. Mutations
      // added during the request stay queued and are sent by the next loop.
      try {
        final uploaded = await FinanceOwnerGuard.instance
            .runFinancialOwned(user.uid, () async {
          await ReviewedGoalUpdateJournal.recoverActive();
          final pendingKeys = box.keys.toList(growable: false);
          final restoreMarkers = {
            for (final key in pendingKeys)
              if (SyncOutboxContract.isAuthoritativeRestoreMarker(box.get(key)))
                key: Map<dynamic, dynamic>.from(box.get(key)!),
          };
          final restoreUserIds = pendingKeys
              .map((key) => SyncOutboxContract.authoritativeRestoreUserId(
                    box.get(key),
                  ))
              .whereType<String>()
              .toSet();
          if (restoreUserIds.isNotEmpty) {
            // Never apply a restore marker to a different signed-in account.
            if (restoreUserIds.length != 1 ||
                restoreUserIds.single != user.uid) {
              return false;
            }
            await FirebaseSyncService()
                .replaceFinanceDataAuthoritatively(user.uid);
          } else {
            await FirebaseSyncService().syncAllData();
          }
          FinanceOwnerGuard.instance.assertOwner(user.uid);
          // Explicit Undo receipts are acknowledged by their transactional
          // uploader. A second Undo may reuse the goal key during normal sync;
          // the older drain must not erase that newly committed intent.
          await box.deleteAll(pendingKeys.where((key) =>
              key != FinanceRestoreJournal.key &&
              (restoreUserIds.isEmpty ||
                  SyncOutboxContract.sameAuthoritativeRestore(
                      restoreMarkers[key], box.get(key))) &&
              !SyncOutboxContract.isGoalUndo(box.get(key)) &&
              !FinancialSyncOperation.isOperation(box.get(key)) &&
              !FinancialSyncOperation.isBootstrap(box.get(key))));
          return true;
        });
        if (!uploaded) return;
      } catch (error, stack) {
        FlowDiagnostics('finance.outbox')
            .event('upload_failed', error: error, stackTrace: stack);
        if (error is FinancialOperationCloudConflict ||
            error is CloudDatasetReviewRequired ||
            error is LegacyFinanceReview) {
          rethrow;
        }
        // Keep entries for the next startup/auth/network retry.
        return;
      }
    }
  }

  /// Drains pending writes and blocks a following pull if a confirmed restore
  /// could not yet replace the matching cloud dataset.
  Future<void> drainBeforePull() async {
    await drain();
    if (HiveInitializer.instance.syncOutboxBox.values.any((entry) =>
        FinancialSyncOperation.isOperation(entry) ||
        entry['operationId'] != null)) {
      throw StateError('Pending finance must sync before downloading changes.');
    }
    if (await hasPendingAuthoritativeRestore()) {
      throw StateError(
        'Backup restore is waiting to replace cloud data. Reconnect and retry.',
      );
    }
  }

  /// Sign-out can proceed only after every local finance marker has been
  /// acknowledged by the signed-in owner's cloud upload.
  Future<void> drainAndRequireEmpty() async {
    await drain();
    await FinanceOwnerGuard.instance.runActive(() async {
      await HiveInitializer.instance.init();
      if (HiveInitializer.instance.syncOutboxBox.isNotEmpty) {
        throw StateError('Pending finance changes could not be synced.');
      }
    }, readOnly: true);
  }

  Future<bool> hasPendingAuthoritativeRestore() async {
    await HiveInitializer.instance.init();
    FinanceOwnerGuard.instance.assertActive();
    return HiveInitializer.instance.syncOutboxBox.values
        .any(SyncOutboxContract.isAuthoritativeRestoreMarker);
  }

  Future<void> clear() async {
    await HiveInitializer.instance.init();
    FinanceOwnerGuard.instance.assertActive();
    await HiveInitializer.instance.syncOutboxBox.clear();
  }
}
