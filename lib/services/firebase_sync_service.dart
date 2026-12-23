import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'flow_diagnostics.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';
import '../models/user_profile.dart';
import '../models/savings_goal.dart';
import '../models/account.dart';
import '../models/account_transaction.dart';
import '../models/goal_occurrence.dart';
import '../firebase/firebase_controller.dart';
import '../database/DBHelper.dart';
import '../data/local/hive/hive_initializer.dart';
import 'goal_schedule_service.dart';
import 'sync_conflict_resolver.dart';
import 'sync_outbox_contract.dart';
import 'sync_outbox_service.dart';
import 'finance_owner_guard.dart';
import 'ledger_service.dart';
import 'financial_sync_operation.dart';
import 'finance_cloud_dataset.dart';
import 'cloud_dataset_adoption.dart';
import 'finance_restore_journal.dart';
import 'legacy_finance_review.dart';
import 'reviewed_goal_update_journal.dart';

class CloudDatasetReviewRequired extends StateError {
  CloudDatasetReviewRequired(this.ownerUid, this.ownerEpoch,
      this.previousGeneration, this.nextGeneration)
      : super('A restored backup is available. Preserve your pending local '
            'changes in an archive before loading it.');
  final String ownerUid;
  final int ownerEpoch;
  final String previousGeneration;
  final String nextGeneration;
}

/// Service to handle Firebase Firestore synchronization with local Hive-backed data
class FirebaseSyncService {
  static final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final Set<String> _pendingRemoteBootstrapAccounts = {};
  static final _datasetZoneKey = Object();
  static final _uploadComparisonsZoneKey = Object();

  // Firestore web invokes transaction handlers through JavaScript, outside the
  // caller's zone. Retain the admitted owner, financial lock and dataset lease
  // for every retry; their existing epoch/active checks still reject stale work.
  Future<T> _runTransaction<T>(TransactionHandler<T> operation) =>
      _firestore.runTransaction<T>(Zone.current.bindUnaryCallback(operation));

  FinanceCloudLease _lease(String userId) {
    final lease = Zone.current[_datasetZoneKey];
    if (lease is! FinanceCloudLease || lease.ownerUid != userId) {
      throw StateError('A current cloud finance dataset is required.');
    }
    FinanceOwnerGuard.instance.assertOwner(userId);
    return lease;
  }

  DocumentReference<Map<String, dynamic>> _financeRoot(String userId) =>
      _lease(userId).root;

  Future<T> _withCloudDataset<T>(
      String userId, Future<T> Function() operation) async {
    final held = Zone.current[_datasetZoneKey];
    if (held is FinanceCloudLease) {
      if (held.ownerUid != userId) throw StateError('Cloud owner changed.');
      return operation();
    }
    await HiveInitializer.instance.init();
    await FinanceRestoreJournal.recover();
    final lease = await FinanceCloudDataset().open(userId);
    _pendingRemoteBootstrapAccounts.clear();
    return runZoned(() async {
      await _adoptCloudDataset(lease);
      final result = await operation();
      final validation = FlowDiagnostics('finance.dataset_validation');
      await lease.assertStillCurrent();
      validation.event('verified');
      return result;
    }, zoneValues: {_datasetZoneKey: lease});
  }

  Future<Map<String, List<Map<String, dynamic>>>> _readDataset(
      FinanceCloudLease lease) async {
    final result = <String, List<Map<String, dynamic>>>{};
    for (final collection in SyncOutboxContract.restoreCollections) {
      final snapshot = await lease.root
          .collection(collection)
          .get(const GetOptions(source: Source.server));
      FinanceOwnerGuard.instance.assertOwner(lease.ownerUid);
      final records = snapshot.docs.map((doc) => doc.data()).toList()
        ..sort((a, b) => (a['uuid'] as String).compareTo(b['uuid'] as String));
      result[collection] = records;
    }
    await lease.assertStillCurrent();
    return result;
  }

  Future<void> _adoptCloudDataset(FinanceCloudLease lease,
      {bool preservePending = false, bool force = false}) async {
    final hive = HiveInitializer.instance;
    final key = 'cloudDataset:${lease.ownerUid}';
    final previous =
        hive.financeOwnerStateBox.get(key)?['generation'] ?? 'legacy';
    if (previous == lease.activeGeneration && !force) {
      if (!hive.financeOwnerStateBox.containsKey(key)) {
        await hive.financeOwnerStateBox.put(key, {'generation': previous});
        await hive.financeOwnerStateBox.flush();
      }
      return;
    }
    await _ensureLedgerSettled();
    if (!preservePending && hive.syncOutboxBox.isNotEmpty) {
      throw CloudDatasetReviewRequired(
          lease.ownerUid,
          FinanceOwnerGuard.instance.sessionEpoch,
          previous as String,
          lease.activeGeneration);
    }
    // Two matching server passes prevent installing a torn cross-collection
    // snapshot while another device is committing current-generation finance.
    Map<String, List<Map<String, dynamic>>>? stable;
    var before = await _readDataset(lease);
    for (var attempt = 0; attempt < 3; attempt++) {
      final after = await _readDataset(lease);
      if (FinanceCloudDataset.sameSnapshot(before, after)) {
        stable = after;
        break;
      }
      before = after;
    }
    if (stable == null) {
      throw StateError('Cloud finance is changing. Retry sync.');
    }
    if (stable[_accountsCollection]!
        .any((account) => account['ledgerBootstrapPending'] == true)) {
      throw StateError('Another device is completing an account sync. '
          'Your records were kept; retry when that sync finishes.');
    }
    final archiveId = await FinanceOwnerGuard.instance
        .archiveForCloudDatasetChange(lease.ownerUid);
    await lease.assertStillCurrent();
    final installed = await DBHelper.mInstance.restoreBackupData(
      stable[_goalsCollection]!.map(SavingsGoal.fromJson).toList(),
      stable[_accountsCollection]!.map(Account.fromJson).toList(),
      stable[_transactionsCollection]!
          .map(AccountTransaction.fromJson)
          .toList(),
      balanceEvents: stable[_accountBalanceEventsCollection]!,
      goalOccurrences: stable[_goalOccurrencesCollection]!
          .map(GoalOccurrence.fromJson)
          .toList(),
      cloudAdoption: CloudDatasetAdoption(
          ownerUid: lease.ownerUid,
          generation: lease.activeGeneration,
          archiveId: archiveId),
    );
    if (!installed) {
      throw StateError('The restored dataset could not be loaded. '
          'Your previous records remain protected.');
    }
    await lease.assertStillCurrent();
  }

  Future<void> acceptCloudDatasetChange(CloudDatasetReviewRequired review) =>
      FinanceOwnerGuard.instance.runFinancialOwned(review.ownerUid, () async {
        if (FinanceOwnerGuard.instance.sessionEpoch != review.ownerEpoch) {
          throw StateError(
              'This restore review belongs to an earlier session.');
        }
        final lease = await FinanceCloudDataset().open(review.ownerUid);
        final current = HiveInitializer.instance.financeOwnerStateBox
                .get('cloudDataset:${review.ownerUid}')?['generation'] ??
            'legacy';
        if (current != review.previousGeneration ||
            lease.activeGeneration != review.nextGeneration) {
          throw StateError('The restored dataset changed. Review sync again.');
        }
        await _adoptCloudDataset(lease, preservePending: true);
      });

  Future<Map<String, List<Map<String, dynamic>>>> _localSnapshot() async => {
        _goalsCollection: (await DBHelper.mInstance.getAllGoalsForSync())
            .map((item) => item.toJson())
            .toList(),
        _accountsCollection: (await DBHelper.mInstance.getAllAccountsForSync())
            .map((item) => item.toJson())
            .toList(),
        _transactionsCollection:
            (await DBHelper.mInstance.getAllTransactionsForSync())
                .map((item) => item.toJson())
                .toList(),
        _goalOccurrencesCollection:
            (await DBHelper.mInstance.getAllGoalOccurrencesForSync())
                .map((item) => item.toJson())
                .toList(),
        _accountBalanceEventsCollection:
            await DBHelper.mInstance.getAccountBalanceEventsForSync(),
      };

  List<Map<String, dynamic>> _pendingSnapshot() =>
      HiveInitializer.instance.syncOutboxBox.values
          .map((item) => Map<String, dynamic>.from(item))
          .toList();

  Future<LegacyFinanceReview> _legacyReview(
          String userId, String generation) async =>
      LegacyFinanceReview(
        ownerUid: userId,
        ownerEpoch: FinanceOwnerGuard.instance.sessionEpoch,
        generation: generation,
        snapshot: await _localSnapshot(),
        pendingOperations: _pendingSnapshot(),
      );

  Future<void> resolveLegacyFinanceReview(
          LegacyFinanceReview review, LegacyFinanceReviewChoice choice) =>
      FinanceOwnerGuard.instance.runFinancialOwned(review.ownerUid, () async {
        await _ensureLedgerSettled();
        final lease = await FinanceCloudDataset().open(review.ownerUid);
        if (!review.matches(
            ownerUid: review.ownerUid,
            ownerEpoch: FinanceOwnerGuard.instance.sessionEpoch,
            generation: lease.activeGeneration,
            snapshot: await _localSnapshot(),
            pendingOperations: _pendingSnapshot())) {
          throw StateError('Your records changed. Review sync again.');
        }
        if (choice == LegacyFinanceReviewChoice.cloud) {
          await _adoptCloudDataset(lease, preservePending: true, force: true);
          return;
        }
        // Missing old before-images cannot be reconstructed. This explicitly
        // reviewed whole-dataset replacement creates a new restore identity.
        await FinanceOwnerGuard.instance
            .archiveForCloudDatasetChange(review.ownerUid);
        await lease.assertStillCurrent();
        final selected = review.snapshot;
        final restored = await DBHelper.mInstance.restoreBackupData(
          selected[_goalsCollection]!.map(SavingsGoal.fromJson).toList(),
          selected[_accountsCollection]!.map(Account.fromJson).toList(),
          selected[_transactionsCollection]!
              .map(AccountTransaction.fromJson)
              .toList(),
          goalOccurrences: selected[_goalOccurrencesCollection]!
              .map(GoalOccurrence.fromJson)
              .toList(),
          balanceEvents: selected[_accountBalanceEventsCollection]!,
          authoritativeRestoreUserId: review.ownerUid,
        );
        if (!restored) {
          throw StateError('Your records were kept. '
              'The selected replacement could not be prepared.');
        }
      });

  List<Map<String, dynamic>> _financialOperations(String userId) {
    final values = HiveInitializer.instance.syncOutboxBox.values
        .where(FinancialSyncOperation.isOperation)
        .map((v) => Map<String, dynamic>.from(v))
        .toList();
    for (final value in values) {
      FinancialSyncOperation.validate(value, userId);
    }
    return values;
  }

  // Collection names
  static const String _userProfilesCollection = 'user_profiles';
  static const String _goalsCollection = 'savings_goals';
  static const String _accountsCollection = 'accounts';
  static const String _transactionsCollection = 'transactions';
  static const String _goalOccurrencesCollection = 'goal_occurrences';
  static const String _accountBalanceEventsCollection =
      'account_balance_events';

  Future<void> _ensureLedgerSettled() async {
    if (Get.isRegistered<LedgerService>()) {
      await LedgerService.to.recoverPendingMutations();
    }
    if ((await DBHelper.mInstance.getLedgerMutations()).isNotEmpty) {
      throw StateError(
          'Local transaction recovery must finish before syncing.');
    }
  }

  /// The initial profile read must reach Firestore before a new device can
  /// publish a profile generated from Firebase Auth's optional display name.
  Future<UserProfile?> readUserProfileFromServer(String userId) async {
    final user = FirebaseController.to.firebaseUser.value;
    if (user == null || user.isAnonymous || user.uid != userId) {
      throw StateError('Profile read requires the signed-in owner.');
    }
    final doc = await _firestore
        .collection(_userProfilesCollection)
        .doc(userId)
        .get(const GetOptions(source: Source.server));
    FinanceOwnerGuard.instance.assertOwner(userId);
    if (!doc.exists || doc.data() == null) return null;
    final profile = UserProfile.fromFirebaseJson(doc.data()!);
    if (profile.firebaseUid != userId) {
      throw StateError(
          'Cloud profile owner does not match the signed-in user.');
    }
    return profile;
  }

  /// Sync user profile with Firebase
  Future<void> syncUserProfile(UserProfile profile) async {
    if (profile.isAnonymous) return;

    final user = FirebaseController.to.firebaseUser.value;
    if (user == null || user.isAnonymous || user.uid != profile.firebaseUid) {
      throw StateError('Profile write requires the signed-in owner.');
    }
    if (profile.name.trim().isEmpty) {
      throw StateError('Cannot sync a profile with an empty name.');
    }

    try {
      final docRef = _firestore
          .collection(_userProfilesCollection)
          .doc(profile.firebaseUid);

      // A clean profile has nothing to publish. Keep the server identity check
      // without a read-only transaction's verification commit and retries.
      if (!profile.needsSync) {
        final current =
            await docRef.get(const GetOptions(source: Source.server));
        FinanceOwnerGuard.instance.assertOwner(profile.firebaseUid);
        // Server reads can still include local writes awaiting acknowledgement.
        // Validate those through the transaction's committed server view.
        if (!current.metadata.isFromCache &&
            !current.metadata.hasPendingWrites &&
            current.exists &&
            current.data() != null) {
          final remote = UserProfile.fromFirebaseJson(current.data()!);
          if (remote.firebaseUid != profile.firebaseUid ||
              remote.uuid != profile.uuid) {
            throw StateError('Cloud profile changed; refresh before syncing.');
          }
          // A local edit may have arrived while the server read was pending.
          if (!profile.needsSync) return;
        }
      }

      final uploaded = await _runTransaction<bool>((transaction) async {
        final current = await transaction.get(docRef);
        FinanceOwnerGuard.instance.assertOwner(profile.firebaseUid);
        if (current.exists && current.data() != null) {
          final remote = UserProfile.fromFirebaseJson(current.data()!);
          if (remote.firebaseUid != profile.firebaseUid ||
              remote.uuid != profile.uuid) {
            throw StateError('Cloud profile changed; refresh before syncing.');
          }
          if (!profile.needsSync) {
            return false;
          }
          if (remote.name.trim().isNotEmpty &&
              remote.updatedAt.isAfter(profile.updatedAt)) {
            throw StateError('Cloud profile is newer; refresh before syncing.');
          }
        }
        transaction.set(
            docRef, profile.toFirebaseJson(), SetOptions(merge: true));
        return true;
      });

      if (!uploaded) return;

      await DBHelper.mInstance.markUserProfileSyncedIfUnchanged(profile);
    } catch (e) {
      debugPrint('Failed to sync user profile: $e');
      rethrow;
    }
  }

  /// Sync all user data with Firebase
  Future<void> syncAllData() async {
    final user = FirebaseController.to.firebaseUser.value;
    if (user == null || user.isAnonymous) return;
    final flow = FlowDiagnostics('finance.upload');
    await FinanceOwnerGuard.instance.runFinancialOwned(
        user.uid,
        () => _withCloudDataset(user.uid, () async {
              try {
                await _ensureLedgerSettled();
                flow.event('ledger_ready');
                await ReviewedGoalUpdateJournal.recoverActive();
                flow.event('goal_journal_ready');
                ReviewedGoalUpdateJournal.validateActiveUploadIntents(user.uid);
                if (HiveInitializer.instance.syncOutboxBox.values.any((entry) =>
                    (entry['operationId'] != null ||
                        entry['entity'] == 'transaction') &&
                    !FinancialSyncOperation.isOperation(entry) &&
                    !FinancialSyncOperation.isBootstrap(entry) &&
                    !ReviewedGoalUpdateJournal.isUploadIntent(entry))) {
                  throw await _legacyReview(
                      user.uid, _lease(user.uid).activeGeneration);
                }
                await SyncOutboxService.recoverGoalUndos(user.uid);
                await _uploadGoalUndos(user.uid);
                flow.event('undos_ready');
                final reopened = await DBHelper.mInstance
                    .reopenInconsistentCompletedRecurringGoals();
                if (reopened.isNotEmpty) {
                  debugPrint(
                    'Reopened ${reopened.length} completed recurring goal(s) after cross-record sync validation.',
                  );
                }

                // Sync user profile
                final profile = await DBHelper.mInstance
                    .getUserProfileByFirebaseUid(user.uid);
                flow.event('profile_read');
                Future<void> syncProfile() async {
                  if (profile != null) await syncUserProfile(profile);
                  flow.event('profile_synced');
                }
                final overlapProfileRead = kIsWeb && profile != null &&
                    !profile.needsSync &&
                    HiveInitializer.instance.syncOutboxBox.isEmpty;
                if (!overlapProfileRead) await syncProfile();

                await _withUploadComparisons(user.uid, () async {
                  Map<String, String>? checkedGoalParents;
                  final canReuseParents = kIsWeb &&
                      HiveInitializer.instance.syncOutboxBox.isEmpty;
                  // Relationship parents are written first. A valid completed recurring
                  // goal is represented as open only for this parent phase so historical
                  // child documents can hydrate a new cloud account under rules that lock
                  // completed plans. The exact completed revision is written last.
                  await _runSyncStage(
                    'savings goal parents',
                    () async {
                      final parents = await _syncSavingsGoalParents(user.uid);
                      if (canReuseParents) checkedGoalParents = parents;
                    },
                  );

                  // Occurrences reference goals and must arrive before transactions.
                  await _runSyncStage(
                    'goal occurrences',
                    () => _syncGoalOccurrences(user.uid),
                  );

                  // Sync accounts
                  await _runSyncStage(
                      'accounts', () => _syncAccounts(user.uid));

                  // Sync transactions
                  await _runSyncStage(
                    'transactions',
                    () => _syncTransactions(user.uid),
                  );
                  await _runSyncStage('initial account completion',
                      () => _finishAccountBootstraps(user.uid));
                  await _runSyncStage('financial operations',
                      () => _uploadFinancialOperations(user.uid));
                  await _runSyncStage(
                    'account balance events',
                    () => _syncAccountBalanceEvents(user.uid),
                  );

                  // Finalize the exact local goal state after every relationship-checked
                  // child is durable.
                  await _runSyncStage(
                    'savings goal finalization',
                    () => _syncSavingsGoals(user.uid,
                        checkedParents: HiveInitializer.instance.syncOutboxBox.isEmpty
                            ? checkedGoalParents : null),
                  );
                }, beforeUpload: overlapProfileRead ? syncProfile : null);
              } catch (e) {
                debugPrint('Failed to sync all data: $e');
                rethrow;
              }
            }));
  }

  Future<void> _withUploadComparisons(
      String userId, Future<void> Function() upload,
      {Future<void> Function()? beforeUpload}) async {
    // Keep pending-operation recovery and native uploads on their existing path.
    // These independent server reads only filter candidates; writes still run in
    // dependency order and revalidate each candidate inside its transaction.
    if (!kIsWeb || HiveInitializer.instance.syncOutboxBox.isNotEmpty) {
      if (beforeUpload != null) await beforeUpload();
      return upload();
    }
    final flow = FlowDiagnostics('finance.upload_comparisons');
    final goals = await DBHelper.mInstance.getAllGoalsForSync();
    flow.event('local_goals_read');
    final collections = [
      if (goals.isNotEmpty) _goalsCollection,
      if ((await _goalOccurrencesForCloud(localGoals: goals)).isNotEmpty)
        _goalOccurrencesCollection,
      if ((await DBHelper.mInstance.getAllAccountsForSync()).isNotEmpty)
        _accountsCollection,
      if ((await DBHelper.mInstance.getAllTransactionsForSync()).isNotEmpty)
        _transactionsCollection,
    ];
    flow.event('local_candidates_read');
    final comparisonReads = Future.wait([
      for (final collection in collections)
        _readRemoteCollection(userId, collection),
    ]);
    // A clean profile identity read and collection comparisons are independent.
    // Drain both even on failure; no financial upload starts before both pass.
    await Future.wait<void>([
      comparisonReads.then((_) {}),
      if (beforeUpload != null) beforeUpload(),
    ]);
    final comparisons = await comparisonReads;
    FinanceOwnerGuard.instance.assertOwner(userId);
    flow.event('ready');
    await runZoned(upload, zoneValues: {
      _uploadComparisonsZoneKey: {
        for (var i = 0; i < collections.length; i++)
          collections[i]: comparisons[i],
      },
    });
  }

  Future<void> _runSyncStage(
    String name,
    Future<void> Function() operation,
  ) async {
    final flow = FlowDiagnostics('finance.sync.${name.replaceAll(' ', '_')}');
    try {
      await operation();
      flow.event('completed');
    } catch (error, stack) {
      flow.event('failed');
      FlowDiagnostics('finance.sync')
          .event(name.replaceAll(' ', '_'), error: error, stackTrace: stack);
      debugPrint('Firebase sync stage failed ($name): $error');
      rethrow;
    }
  }

  /// Publishes only the frozen confirmed backup. The old dataset and immutable
  /// receipts remain untouched until a fully verified generation is active.
  Future<void> replaceFinanceDataAuthoritatively(String userId) =>
      FinanceOwnerGuard.instance.runFinancialOwned(userId, () async {
        final currentUser = FirebaseController.to.firebaseUser.value;
        if (currentUser == null ||
            currentUser.isAnonymous ||
            currentUser.uid != userId) {
          throw StateError(
            'The signed-in account does not match this backup restore.',
          );
        }
        await _ensureLedgerSettled();
        final markers = HiveInitializer.instance.syncOutboxBox.values
            .where(SyncOutboxContract.isAuthoritativeRestoreMarker)
            .toList(growable: false);
        if (markers.length != 1) {
          throw StateError('A single confirmed backup restore is required.');
        }
        if (markers.single['snapshotVersion'] != 1) {
          final lease = await FinanceCloudDataset().open(userId);
          throw await _legacyReview(userId, lease.activeGeneration);
        }
        final lease =
            await FinanceCloudDataset().stageAndPublish(userId, markers.single);
        // The live local dataset already contains this confirmed restore plus
        // possible later edits. Do not replace it from the frozen snapshot.
        final state = HiveInitializer.instance.financeOwnerStateBox;
        await state.put(
            'cloudDataset:$userId', {'generation': lease.activeGeneration});
        await state.flush();
      });

  /// Two-way sync: pull remote changes into local, then push local to remote.
  ///
  /// This is intentionally conservative: remote data is merged into local by UUID
  /// and timestamps, and then local state is uploaded with merge semantics.
  Future<void> syncTwoWay({Future<void> Function()? onDownloaded}) async {
    final user = FirebaseController.to.firebaseUser.value;
    if (user == null || user.isAnonymous) return;
    final flow = FlowDiagnostics('finance.two_way_sync');
    await FinanceOwnerGuard.instance.runFinancialOwned(
        user.uid,
        () => _withCloudDataset(user.uid, () async {
              flow.event('dataset_ready');
              await HiveInitializer.instance.init();
              final pendingRestoreUserIds = HiveInitializer
                  .instance.syncOutboxBox.values
                  .map(SyncOutboxContract.authoritativeRestoreUserId)
                  .whereType<String>()
                  .toSet();
              if (pendingRestoreUserIds.isNotEmpty) {
                if (pendingRestoreUserIds.length != 1 ||
                    pendingRestoreUserIds.single != user.uid) {
                  throw StateError(
                    'A backup restore belongs to a different signed-in account.',
                  );
                }
                throw StateError(
                  'Backup restore is waiting to replace cloud data. Reconnect and retry.',
                );
              }

              if (HiveInitializer.instance.syncOutboxBox.values
                  .any((entry) => entry['entity'] == 'account')) {
                // Classify older absolute account snapshots before a pull can
                // replace the local record and conceal an unreviewed edit.
                await syncAllData();
              }
              if (HiveInitializer.instance.syncOutboxBox.values
                  .any(SyncOutboxContract.isGoalUndo)) {
                await syncAllData(); // Resolve the explicit intent before a remote pull.
              }
              flow.event('download_started');
              await downloadAndMergeFromFirebase();
              flow.event('download_completed');
              if (onDownloaded != null) {
                // Presentation may use the complete merged dataset while the
                // ordered upload continues. Do not publish a replaced dataset
                // or treat this intermediate point as completed sync.
                await _lease(user.uid).assertStillCurrent();
                await onDownloaded();
              }
              await syncAllData();
              flow.event('upload_completed');
            }));
    flow.event('settled');
  }

  /// Sync savings goals with Firebase
  Future<void> _syncSavingsGoals(String userId,
      {Map<String, String>? checkedParents}) async {
    try {
      final goals = await DBHelper.mInstance.getAllGoalsForSync();
      await _commitDocuments(
        userId,
        _goalsCollection,
        goalFinalizationDocuments(goals, checkedParents: checkedParents),
      );
    } catch (e) {
      debugPrint('Failed to sync savings goals: $e');
      rethrow;
    }
  }

  // Only identical payloads already conflict-checked in this owned sync may be
  // omitted. Completed recurring parents have an intermediate open revision,
  // so their final payload still takes the fresh read/transaction path.
  static List<MapEntry<String, Map<String, dynamic>>> goalFinalizationDocuments(
      Iterable<SavingsGoal> goals, {Map<String, String>? checkedParents}) {
    return goals.map((goal) => MapEntry(goal.uuid, goal.toJson()))
        .where((entry) => checkedParents?[entry.key] != jsonEncode(entry.value))
        .toList(growable: false);
  }

  Future<Map<String, String>> _syncSavingsGoalParents(String userId) async {
    final goals = await DBHelper.mInstance.getAllGoalsForSync();
    final documents = goals.map(
        (goal) => MapEntry(goal.uuid, _relationshipParentJson(goal)))
        .toList(growable: false);
    final checked = {
      for (final document in documents) document.key: jsonEncode(document.value),
    };
    await _commitDocuments(
      userId,
      _goalsCollection,
      documents,
    );
    return checked;
  }

  Map<String, dynamic> _relationshipParentJson(SavingsGoal goal) {
    final json = goal.toJson();
    if (goal.isRecurring && goal.completed && goal.deletedAt == null) {
      json['completed'] = false;
      json['updated_at'] = goal.updated_at
          .subtract(const Duration(microseconds: 1))
          .toIso8601String();
    }
    return json;
  }

  Future<void> _syncGoalOccurrences(String userId) async {
    final occurrences = await _goalOccurrencesForCloud();
    await _commitDocuments(
      userId,
      _goalOccurrencesCollection,
      occurrences.map((item) => MapEntry(item.uuid, item.toJson())),
    );
  }

  Future<List<GoalOccurrence>> _goalOccurrencesForCloud({
    List<SavingsGoal>? localGoals,
  }) async {
    final goals = localGoals ?? await DBHelper.mInstance.getAllGoalsForSync();
    final occurrences = await DBHelper.mInstance.getAllGoalOccurrencesForSync();
    final transactions = await DBHelper.mInstance.getAllTransactionsForSync();
    return _filterOccurrencesForCloud(
        goals: goals, occurrences: occurrences, transactions: transactions);
  }

  List<GoalOccurrence> _filterOccurrencesForCloud({
    required List<SavingsGoal> goals,
    required List<GoalOccurrence> occurrences,
    required List<AccountTransaction> transactions,
  }) {
    final goalByUuid = {for (final goal in goals) goal.uuid: goal};
    DateTime dateOnly(DateTime value) =>
        DateTime(value.year, value.month, value.day);
    bool hasLinkedFunding(GoalOccurrence occurrence) => transactions.any(
          (transaction) =>
              transaction.deletedAt == null &&
              transaction.goalUuid == occurrence.goalUuid &&
              (transaction.goalOccurrenceKey == occurrence.uuid ||
                  (transaction.goalOccurrenceKey == null &&
                      !dateOnly(transaction.date)
                          .isBefore(dateOnly(occurrence.windowStart)) &&
                      !dateOnly(transaction.date)
                          .isAfter(dateOnly(occurrence.dueDate)))),
        );
    return occurrences.where((occurrence) {
      final goal = goalByUuid[occurrence.goalUuid];
      final isPristinePlaceholder =
          occurrence.status == GoalOccurrenceStatus.open.name &&
              occurrence.fulfilledAmount.abs() <= 0.000001 &&
              occurrence.fulfilledAt == null &&
              !(occurrence.note?.trim().isNotEmpty ?? false) &&
              !hasLinkedFunding(occurrence);
      // Only a pristine open occurrence under a valid completed plan is an
      // empty future placeholder. Note-bearing or funded rows are meaningful,
      // force reconciliation to reopen the plan, and remain cloud-backed.
      return !(goal?.isRecurring == true &&
          goal?.completed == true &&
          goal?.deletedAt == null &&
          occurrence.deletedAt == null &&
          isPristinePlaceholder);
    }).toList(growable: false);
  }

  /// Sync accounts with Firebase
  Future<void> _syncAccounts(String userId) async {
    try {
      final operations = _financialOperations(userId);
      final accounts = await DBHelper.mInstance.getAllAccountsForSync();
      if (accounts.isEmpty) return;
      final existing = await _readRemoteCollection(userId, _accountsCollection);
      for (final account in accounts) {
        FinanceOwnerGuard.instance.assertOwner(userId);
        final pending =
            operations.where((op) => op['uuid'] == account.uuid).toList();
        final reference = _financeRoot(userId)
            .collection(_accountsCollection)
            .doc(account.uuid);
        final box = HiveInitializer.instance.syncOutboxBox;
        final key = 'bootstrap:${account.uuid}';
        Map<String, dynamic>? bootstrap = box.get(key) == null
            ? null
            : Map<String, dynamic>.from(box.get(key)!);
        final observed = existing[account.uuid];
        if (observed != null && bootstrap == null) {
          if (observed['ledgerBootstrapPending'] == true) {
            throw StateError(
                'Another device is completing initial account sync. Retry shortly.');
          }
          if (box.values.any((entry) =>
                  entry['entity'] == 'account' &&
                  entry['uuid'] == account.uuid) &&
              !FinancialSyncOperation.same(account.toJson(), observed)) {
            throw await _legacyReview(userId, _lease(userId).activeGeneration);
          }
          continue; // Existing financial/metadata changes have explicit intents.
        }
        if (observed == null && bootstrap == null) {
          final beforeByUuid = <String, Map?>{};
          for (final operation in pending) {
            final after = operation['afterTransaction'] as Map?;
            if (after != null) {
              beforeByUuid.putIfAbsent(
                  after['uuid'], () => operation['beforeTransaction'] as Map?);
            }
          }
          final transactions =
              await DBHelper.mInstance.getAllTransactionsForSync();
          bootstrap = {
            'entity': FinancialSyncOperation.bootstrapEntity,
            'version': 1,
            'userId': userId,
            'uuid': account.uuid,
            'operationId': const Uuid().v4(),
            'account': pending.isEmpty
                ? account.toJson()
                : pending.first['accountBefore'],
            'transactions': [
              for (final tx
                  in transactions.where((tx) => tx.accountUuid == account.uuid))
                if (!beforeByUuid.containsKey(tx.uuid))
                  tx.toJson()
                else if (beforeByUuid[tx.uuid] != null)
                  beforeByUuid[tx.uuid]
            ],
          };
          FinancialSyncOperation.validateBootstrap(bootstrap, userId);
          await box.put(key, bootstrap);
          await box.flush();
        }
        if (bootstrap != null) {
          FinancialSyncOperation.validateBootstrap(bootstrap, userId);
        }
        final seeded = await _runTransaction<bool>((transaction) async {
          await _lease(userId).assertCurrent(transaction);
          final snapshot = await transaction.get(reference);
          FinanceOwnerGuard.instance.assertOwner(userId);
          final remote = snapshot.data();
          if (remote == null) {
            // This baseline already includes historical/guest transactions, but
            // excludes every pending operation. Never seed its final balance.
            if (bootstrap == null) {
              throw StateError(
                  'Initial account sync needs a durable baseline.');
            }
            transaction.set(reference, {
              ...Map<String, dynamic>.from(bootstrap['account']),
              'ledgerBootstrapId': bootstrap['operationId'],
              'ledgerBootstrapPending': true,
            });
            return true;
          }
          if (bootstrap != null) {
            if (remote['ledgerBootstrapId'] != bootstrap['operationId']) {
              throw StateError(
                  'The cloud account changed during initial sync.');
            }
            return remote['ledgerBootstrapPending'] == true;
          }
          if (remote['ledgerBootstrapPending'] == true) {
            throw StateError(
                'Another device is completing initial account sync. Retry shortly.');
          }
          // Existing accounts change only through captured account/ledger
          // operations. A transaction's later timestamp cannot unarchive or
          // rename a cloud account before conflict validation.
          return false;
        });
        if (!seeded && bootstrap != null) {
          await box.delete(key);
          await box.flush();
        }
      }
    } catch (e) {
      debugPrint('Failed to sync accounts: $e');
      rethrow;
    }
  }

  /// Sync transactions with Firebase
  Future<void> _syncTransactions(String userId) async {
    try {
      final operations = _financialOperations(userId);
      final beforeByUuid = <String, Map?>{};
      for (final operation in operations) {
        final after = operation['afterTransaction'] as Map?;
        if (after != null) {
          beforeByUuid.putIfAbsent(
              after['uuid'], () => operation['beforeTransaction'] as Map?);
        }
      }
      final transactions = await DBHelper.mInstance.getAllTransactionsForSync();
      final bootstraps = HiveInitializer.instance.syncOutboxBox.values
          .where(FinancialSyncOperation.isBootstrap)
          .toList();
      final bootstrapping = bootstraps.map((b) => b['uuid']).toSet();
      await _commitDocuments(
        userId,
        _transactionsCollection,
        transactions
            .where((tx) =>
                !beforeByUuid.containsKey(tx.uuid) &&
                !bootstrapping.contains(tx.accountUuid))
            .map((transaction) =>
                MapEntry(transaction.uuid, transaction.toJson())),
      );
      for (final bootstrap in bootstraps) {
        FinancialSyncOperation.validateBootstrap(bootstrap, userId);
        await _commitDocuments(
            userId,
            _transactionsCollection,
            (bootstrap['transactions'] as List).map((raw) => MapEntry(
                    raw['uuid'] as String, {
                  ...Map<String, dynamic>.from(raw),
                  'ledgerBootstrapId': bootstrap['operationId']
                })));
      }
    } catch (e) {
      debugPrint('Failed to sync transactions: $e');
      rethrow;
    }
  }

  Future<void> _finishAccountBootstraps(String userId) async {
    final box = HiveInitializer.instance.syncOutboxBox;
    final receipts =
        box.values.where(FinancialSyncOperation.isBootstrap).toList();
    for (final receipt in receipts) {
      FinancialSyncOperation.validateBootstrap(receipt, userId);
      final reference = _financeRoot(userId)
          .collection(_accountsCollection)
          .doc(receipt['uuid']);
      await _runTransaction((transaction) async {
        await _lease(userId).assertCurrent(transaction);
        final snapshot = await transaction.get(reference);
        FinanceOwnerGuard.instance.assertOwner(userId);
        final remote = snapshot.data();
        if (remote == null ||
            remote['ledgerBootstrapId'] != receipt['operationId']) {
          throw StateError(
              'Initial account sync conflicts with another account revision.');
        }
        if (remote['ledgerBootstrapPending'] != true) return;
        if (remote['currentBalance'] != receipt['account']['currentBalance']) {
          throw StateError(
              'The initial account balance changed before its ledger completed.');
        }
        transaction.update(reference, {
          'ledgerBootstrapPending': false,
          'ledgerProtocolVersion': 1,
          'ledgerOperationId': receipt['operationId'],
          'syncGeneration': remote['syncGeneration'] ?? receipt['uuid'],
        });
      });
      await box.delete('bootstrap:${receipt['uuid']}');
      await box.flush();
    }
  }

  Future<void> _syncAccountBalanceEvents(String userId) async {
    final events = await DBHelper.mInstance.getAccountBalanceEventsForSync();
    await _commitDocuments(
      userId,
      _accountBalanceEventsCollection,
      events.where((event) {
        if (event['financialOperationVersion'] != null ||
            event['localResolution'] == true) {
          return false;
        }
        final uuid = event['uuid'] as String?;
        return uuid != null && uuid.isNotEmpty;
      }).map((event) => MapEntry(event['uuid'] as String, event)),
    );
  }

  Future<void> _uploadFinancialOperations(String userId) async {
    final operations = _financialOperations(userId);
    if (operations.isEmpty) return;
    final box = HiveInitializer.instance.syncOutboxBox;
    for (final intent in operations) {
      final operationId = intent['operationId'] as String;
      final user = _financeRoot(userId);
      final accountRef =
          user.collection(_accountsCollection).doc(intent['uuid']);
      final eventRef =
          user.collection(_accountBalanceEventsCollection).doc(operationId);
      final txData = intent['afterTransaction'] as Map?;
      final txRef = txData == null
          ? null
          : user.collection(_transactionsCollection).doc(txData['uuid']);
      FinancialSyncResolution? resolution;
      for (var attempt = 0; attempt < 5; attempt++) {
        Map<String, dynamic>? observedAccount;
        try {
          resolution = await _runTransaction<FinancialSyncResolution>(
              (transaction) async {
            await _lease(userId).assertCurrent(transaction);
            // Sequential native reads, all before writes. FlutterFire iOS callbacks
            // must not enqueue parallel reads against an expired transaction.
            final event = await transaction.get(eventRef);
            final account = await transaction.get(accountRef);
            observedAccount = account.data();
            final tx = txRef == null ? null : await transaction.get(txRef);
            FinanceOwnerGuard.instance.assertOwner(userId);
            if (!account.exists || account.data() == null) {
              throw FinancialSyncRevisionConflict(
                  'The cloud account is missing.');
            }
            final result = FinancialSyncOperation.resolve(intent,
                ownerUid: userId,
                remoteAccount: account.data()!,
                remoteTransaction: tx?.data(),
                existingEvent: event.data());
            if (!result.alreadyApplied) {
              transaction.set(accountRef, result.account);
              if (txRef != null) transaction.set(txRef, result.transaction!);
              transaction.set(eventRef, result.event);
            }
            return result;
          });
          break;
        } on FinancialSyncRevisionConflict catch (error) {
          throw FinancialOperationCloudConflict(
              ownerUid: userId,
              ownerEpoch: FinanceOwnerGuard.instance.sessionEpoch,
              pending: _financialOperations(userId)
                  .where((op) => op['uuid'] == intent['uuid'])
                  .toList(),
              reason: error.message.toString());
        } on FirebaseException catch (error) {
          if (error.code != 'permission-denied' ||
              observedAccount == null ||
              attempt == 4) {
            rethrow;
          }
          // Rules can reject the stale before-balance before the SDK reports
          // ABORTED. Retry only with evidence of another acknowledged revision;
          // an unchanged permission failure must not become a retry loop.
          final current =
              await accountRef.get(const GetOptions(source: Source.server));
          final event =
              await eventRef.get(const GetOptions(source: Source.server));
          FinanceOwnerGuard.instance.assertOwner(userId);
          if (FinancialSyncOperation.same(current.data(), observedAccount) &&
              !event.exists) {
            rethrow;
          }
        }
      }
      if (resolution == null) {
        throw StateError('Financial sync needs another attempt.');
      }
      FinanceOwnerGuard.instance.assertOwner(userId);
      // Retain the exact intent until its server receipt is durable locally.
      // On a crash here, the same receipt prevents a second account effect.
      await DBHelper.mInstance.addAccountBalanceEvent(resolution.event);
      await DBHelper.mInstance.flushLedgerRecords();
      final key = 'operation:$operationId';
      if (!FinancialSyncOperation.same(box.get(key), intent)) {
        throw StateError('The pending financial operation changed.');
      }
      await box.delete(key);
      await box.flush();
    }
    // Install acknowledged account balances and transaction revisions from the
    // server, regardless of the losing device's wall-clock timestamp.
    await _downloadAccounts(userId);
    await _downloadTransactions(userId);
  }

  /// Download and merge data from Firebase
  Future<void> downloadAndMergeFromFirebase() async {
    final user = FirebaseController.to.firebaseUser.value;
    if (user == null || user.isAnonymous) return;
    await FinanceOwnerGuard.instance.runFinancialOwned(
        user.uid,
        () => _withCloudDataset(user.uid, () async {
              final flow = FlowDiagnostics('finance.download');
              try {
                await HiveInitializer.instance.init();
                await _ensureLedgerSettled();
                if (_financialOperations(user.uid).isNotEmpty ||
                    HiveInitializer.instance.syncOutboxBox.values
                        .any((entry) => entry['entity'] == 'account') ||
                    HiveInitializer.instance.syncOutboxBox.values
                        .any(FinancialSyncOperation.isBootstrap)) {
                  await syncAllData();
                }
                if (_financialOperations(user.uid).isNotEmpty ||
                    HiveInitializer.instance.syncOutboxBox.values
                        .any(FinancialSyncOperation.isBootstrap)) {
                  throw StateError(
                      'Pending finance must sync before downloading changes.');
                }
                if (HiveInitializer.instance.syncOutboxBox.values
                    .any(SyncOutboxContract.isGoalUndo)) {
                  await syncAllData();
                }
                await _ensureLedgerSettled();
                flow.event('preflight_completed');
                // Fetch the profile and independent finance collections
                // together. Apply nothing until every read succeeds, then keep
                // the profile-first, dependency-ordered merge below.
                late DocumentSnapshot<Map<String, dynamic>> profileSnapshot;
                late List<QuerySnapshot<Map<String, dynamic>>> snapshots;
                await Future.wait<void>([
                  _firestore
                      .collection(_userProfilesCollection)
                      .doc(user.uid)
                      .get()
                      .then<void>((value) => profileSnapshot = value),
                  Future.wait([
                    for (final collection in [
                      _goalsCollection,
                      _goalOccurrencesCollection,
                      _accountsCollection,
                      _transactionsCollection,
                      _accountBalanceEventsCollection,
                    ])
                      _financeRoot(user.uid)
                          .collection(collection)
                          .get(const GetOptions(source: Source.server)),
                  ]).then<void>((value) => snapshots = value),
                ]);
                FinanceOwnerGuard.instance.assertOwner(user.uid);
                flow.event('collections_downloaded');

                await _downloadUserProfile(user.uid, snapshot: profileSnapshot);
                flow.event('profile_downloaded');

                await _downloadSavingsGoals(user.uid, snapshot: snapshots[0]);
                flow.event('goals_downloaded');

                await _downloadGoalOccurrences(user.uid,
                    snapshot: snapshots[1]);
                flow.event('occurrences_downloaded');

                // Download accounts
                await _downloadAccounts(user.uid, snapshot: snapshots[2]);
                flow.event('accounts_downloaded');

                // Download transactions
                await _downloadTransactions(user.uid, snapshot: snapshots[3]);
                flow.event('transactions_downloaded');
                await _downloadAccountBalanceEvents(user.uid,
                    snapshot: snapshots[4]);
                flow.event('balance_events_downloaded');
                final reopened = await DBHelper.mInstance
                    .reopenInconsistentCompletedRecurringGoals();
                if (reopened.isNotEmpty) {
                  debugPrint(
                    'Reopened ${reopened.length} completed recurring goal(s) after remote child merge.',
                  );
                }
                flow.event('completed');
              } catch (e) {
                flow.event('failed');
                debugPrint('Failed to download and merge data: $e');
                rethrow;
              }
            }));
  }

  Future<void> _downloadGoalOccurrences(String userId,
      {QuerySnapshot<Map<String, dynamic>>? snapshot}) async {
    snapshot ??= await _financeRoot(userId)
        .collection(_goalOccurrencesCollection)
        .get(const GetOptions(source: Source.server));
    for (final doc in snapshot.docs) {
      late final GoalOccurrence remote;
      try {
        remote = GoalOccurrence.fromJson(doc.data());
      } catch (error) {
        debugPrint(
          'Skipping malformed recurring occurrence ${doc.id}: $error',
        );
        continue;
      }
      final goal = await DBHelper.mInstance.getGoalByUuid(remote.goalUuid);
      if (goal == null ||
          !goal.isRecurring ||
          remote.uuid != doc.id ||
          remote.uuid !=
              GoalOccurrence.deterministicUuid(
                goalUuid: remote.goalUuid,
                scheduleVersion: remote.scheduleVersion,
                cycleKey: remote.cycleKey,
              ) ||
          !GoalScheduleService.isOccurrenceCompatibleWithGoal(goal, remote) ||
          !_isValidRemoteOccurrence(remote)) {
        debugPrint('Skipping invalid recurring occurrence: ${doc.id}');
        continue;
      }
      final local =
          await DBHelper.mInstance.getGoalOccurrenceByUuid(remote.uuid);
      if (local == null || remote.updatedAt.isAfter(local.updatedAt)) {
        if (local != null) remote.id = local.id;
        await DBHelper.mInstance
            .putGoalOccurrence(remote, bumpTimestamp: false);
      }
    }
  }

  bool _isValidRemoteOccurrence(GoalOccurrence occurrence) {
    final dueDate = occurrence.dueDate;
    final expectedCycleKey = 'v${occurrence.scheduleVersion}:'
        '${dueDate.year.toString().padLeft(4, '0')}-'
        '${dueDate.month.toString().padLeft(2, '0')}-'
        '${dueDate.day.toString().padLeft(2, '0')}';
    if (occurrence.cycleKey != expectedCycleKey ||
        occurrence.windowStart.isAfter(dueDate) ||
        !occurrence.targetAmount.isFinite ||
        occurrence.targetAmount <= 0 ||
        !occurrence.fulfilledAmount.isFinite ||
        occurrence.fulfilledAmount < 0 ||
        occurrence.fulfilledAmount > occurrence.targetAmount ||
        occurrence.scheduleVersion < 1 ||
        occurrence.scheduleVersion > 9999) {
      return false;
    }

    switch (occurrence.status) {
      case 'open':
        return occurrence.fulfilledAmount == 0 &&
            occurrence.fulfilledAt == null;
      case 'fulfilled':
        return occurrence.fulfilledAmount == occurrence.targetAmount &&
            occurrence.fulfilledAt != null;
      case 'skipped':
        return occurrence.fulfilledAmount == 0 &&
            occurrence.fulfilledAt != null;
      default:
        return false;
    }
  }

  /// Download user profile from Firebase
  Future<void> _downloadUserProfile(String userId,
      {DocumentSnapshot<Map<String, dynamic>>? snapshot}) async {
    try {
      final doc = snapshot ??
          await _firestore
              .collection(_userProfilesCollection)
              .doc(userId)
              .get();

      if (doc.exists && doc.data() != null) {
        final remoteProfile = UserProfile.fromFirebaseJson(doc.data()!);
        final localProfile =
            await DBHelper.mInstance.getUserProfileByFirebaseUid(userId);

        if (localProfile != null) {
          // Merge profiles based on most recent update
          if (remoteProfile.updatedAt.isAfter(localProfile.updatedAt)) {
            await DBHelper.mInstance.saveRemoteUserProfile(remoteProfile);
          }
        } else {
          await DBHelper.mInstance.saveRemoteUserProfile(remoteProfile);
        }
      }
    } catch (e) {
      debugPrint('Failed to download user profile: $e');
      rethrow;
    }
  }

  /// Download savings goals from Firebase
  Future<void> _downloadSavingsGoals(String userId,
      {QuerySnapshot<Map<String, dynamic>>? snapshot}) async {
    try {
      snapshot ??= await _financeRoot(userId)
          .collection(_goalsCollection)
          .get(const GetOptions(source: Source.server));

      for (final doc in snapshot.docs) {
        late final SavingsGoal remoteGoal;
        try {
          remoteGoal = SavingsGoal.fromJson(doc.data());
        } catch (error) {
          debugPrint('Skipping malformed savings goal ${doc.id}: $error');
          continue;
        }
        if (remoteGoal.uuid != doc.id ||
            !remoteGoal.targetAmount.isFinite ||
            remoteGoal.targetAmount < 0 ||
            (remoteGoal.isRecurring &&
                GoalScheduleService.validate(remoteGoal) != null)) {
          debugPrint('Skipping invalid savings goal: ${doc.id}');
          continue;
        }
        final localGoal =
            await DBHelper.mInstance.getGoalByUuid(remoteGoal.uuid);

        if (localGoal == null) {
          // New goal from remote
          await DBHelper.mInstance.putGoal(remoteGoal, bumpTimestamp: false);
        } else {
          // Merge based on most recent update
          if (remoteGoal.updated_at.isAfter(localGoal.updated_at)) {
            remoteGoal.id = localGoal.id;
            await DBHelper.mInstance.putGoal(remoteGoal, bumpTimestamp: false);
          }
        }
      }
    } catch (e) {
      debugPrint('Failed to download savings goals: $e');
      rethrow;
    }
  }

  /// Download accounts from Firebase
  Future<void> _downloadAccounts(String userId,
      {QuerySnapshot<Map<String, dynamic>>? snapshot}) async {
    try {
      snapshot ??= await _financeRoot(userId)
          .collection(_accountsCollection)
          .get(const GetOptions(source: Source.server));

      _pendingRemoteBootstrapAccounts.clear();
      for (final doc in snapshot.docs) {
        if (doc.data()['ledgerBootstrapPending'] == true) {
          _pendingRemoteBootstrapAccounts.add(doc.id);
          continue;
        }
        final remoteAccount = Account.fromJson(doc.data());
        final localAccount =
            await DBHelper.mInstance.getAccountByUuid(remoteAccount.uuid);

        if (localAccount == null) {
          // New account from remote
          await DBHelper.mInstance
              .putAccount(remoteAccount, bumpTimestamp: false);
        } else {
          // Merge based on most recent update
          if (doc.data()['ledgerProtocolVersion'] ==
                  FinancialSyncOperation.version ||
              remoteAccount.updated_at.isAfter(localAccount.updated_at)) {
            remoteAccount.id = localAccount.id;
            await DBHelper.mInstance
                .putAccount(remoteAccount, bumpTimestamp: false);
          }
        }
      }
    } catch (e) {
      debugPrint('Failed to download accounts: $e');
      rethrow;
    }
  }

  /// Download transactions from Firebase
  Future<void> _downloadTransactions(String userId,
      {QuerySnapshot<Map<String, dynamic>>? snapshot}) async {
    try {
      snapshot ??= await _financeRoot(userId)
          .collection(_transactionsCollection)
          .get(const GetOptions(source: Source.server));

      for (final doc in snapshot.docs) {
        final remoteTransaction = AccountTransaction.fromJson(doc.data());
        if (_pendingRemoteBootstrapAccounts
            .contains(remoteTransaction.accountUuid)) {
          continue;
        }
        final localTransaction = await DBHelper.mInstance
            .getTransactionByUuid(remoteTransaction.uuid);

        if (localTransaction == null) {
          if (remoteTransaction.deletedAt != null) {
            await DBHelper.mInstance
                .putTransaction(remoteTransaction, bumpTimestamp: false);
            continue;
          }
          // New transaction from remote - validate before adding
          if (!await _validateRemoteTransaction(remoteTransaction)) {
            debugPrint(
                'Skipping invalid remote transaction: ${remoteTransaction.uuid}');
            continue;
          }
          await DBHelper.mInstance
              .addTransaction(remoteTransaction, bumpTimestamp: false);
        } else {
          // Merge based on most recent update
          if (doc.data()['ledgerProtocolVersion'] ==
                  FinancialSyncOperation.version ||
              remoteTransaction.updated_at
                  .isAfter(localTransaction.updated_at)) {
            // Validate before merging
            if (!await _validateRemoteTransactionUpdate(
                localTransaction, remoteTransaction)) {
              debugPrint(
                  'Skipping invalid remote transaction update: ${remoteTransaction.uuid}');
              continue;
            }
            remoteTransaction.id = localTransaction.id;
            await DBHelper.mInstance
                .putTransaction(remoteTransaction, bumpTimestamp: false);
          }
        }
      }
    } catch (e) {
      debugPrint('Failed to download transactions: $e');
      rethrow;
    }
  }

  Future<void> _downloadAccountBalanceEvents(String userId,
      {QuerySnapshot<Map<String, dynamic>>? snapshot}) async {
    snapshot ??= await _financeRoot(userId)
        .collection(_accountBalanceEventsCollection)
        .get(const GetOptions(source: Source.server));
    for (final doc in snapshot.docs) {
      await DBHelper.mInstance
          .addAccountBalanceEvent({...doc.data(), 'uuid': doc.id});
    }
  }

  /// Validate a new remote transaction before applying it locally
  Future<bool> _validateRemoteTransaction(AccountTransaction remoteTx) async {
    // Ensure account exists
    final account =
        await DBHelper.mInstance.getAccountByUuid(remoteTx.accountUuid);
    if (account == null) {
      debugPrint(
          'Transaction references non-existent account: ${remoteTx.accountUuid}');
      return false;
    }
    final goal = await DBHelper.mInstance.getGoalByUuid(remoteTx.goalUuid);
    if (goal == null) {
      debugPrint(
          'Transaction references non-existent goal: ${remoteTx.goalUuid}');
      return false;
    }
    final occurrenceKey = remoteTx.goalOccurrenceKey;
    if (occurrenceKey != null) {
      final occurrence =
          await DBHelper.mInstance.getGoalOccurrenceByUuid(occurrenceKey);
      if (occurrence == null || occurrence.goalUuid != remoteTx.goalUuid) {
        debugPrint('Transaction references an invalid recurring occurrence.');
        return false;
      }
    }

    // For debit transactions, ensure sufficient balance
    // Note: This checks current balance, which may have changed since transaction was created
    if (remoteTx.type == 'debit' && remoteTx.amount > account.currentBalance) {
      debugPrint(
          'Remote debit transaction exceeds current balance: ${remoteTx.amount} > ${account.currentBalance}');
      // Allow it but log warning - the transaction may be from the past
      return true; // Changed to true to allow historical transactions
    }

    // Ensure amount is positive
    if (remoteTx.amount <= 0) {
      debugPrint('Transaction has invalid amount: ${remoteTx.amount}');
      return false;
    }

    return true;
  }

  Future<void> _commitDocuments(
    String userId,
    String collection,
    Iterable<MapEntry<String, Map<String, dynamic>>> documents,
  ) async {
    FinanceOwnerGuard.instance.assertOwner(userId);
    final values = documents.toList(growable: false);
    await _commitConflictAwareDocuments(userId, collection, values);
  }

  Future<void> _uploadGoalUndos(String userId) async {
    final box = HiveInitializer.instance.syncOutboxBox;
    final keys = box.keys
        .where((key) => SyncOutboxContract.isGoalUndo(box.get(key)))
        .toList();
    for (final key in keys) {
      final receipt = box.get(key);
      if (receipt == null) continue;
      SyncOutboxContract.validateGoalUndo(receipt, userId);
      final goalUuid = receipt['uuid'];
      for (final raw in receipt['documents'] as List) {
        final document = raw as Map;
        final collection = document['collection'];
        final deleted = Map<String, dynamic>.from(document['deleted'] as Map);
        final restored = Map<String, dynamic>.from(document['restored'] as Map);
        if ((collection != _goalsCollection &&
                collection != _goalOccurrencesCollection) ||
            document['uuid'] != restored['uuid'] ||
            (collection == _goalsCollection
                ? restored['uuid'] != goalUuid
                : restored['goalUuid'] != goalUuid)) {
          throw StateError('Invalid goal Undo target.');
        }
        final reference = _financeRoot(userId)
            .collection(collection as String)
            .doc(document['uuid'] as String);
        try {
          await _runTransaction((transaction) async {
            await _lease(userId).assertCurrent(transaction);
            final snapshot = await transaction.get(reference);
            FinanceOwnerGuard.instance.assertOwner(userId);
            if (SyncConflictResolver.shouldUploadGoalUndo(
                deleted: deleted,
                restored: restored,
                remote: snapshot.data(),
                updatedAtField: collection == _goalsCollection
                    ? 'updated_at'
                    : 'updatedAt')) {
              transaction.set(reference, restored, SetOptions(merge: true));
            }
          });
        } on StateError catch (error) {
          if (error.message !=
              'Goal Undo conflicts with another cloud revision.') {
            rethrow;
          }
          throw GoalUndoCloudConflict(
              ownerUid: userId,
              ownerEpoch: FinanceOwnerGuard.instance.sessionEpoch,
              intent: receipt);
        }
      }
      FinanceOwnerGuard.instance.assertOwner(userId);
      // Another local resolution/new Undo can reuse this key while native
      // transactions await. Never acknowledge a different durable intent.
      final current = box.get(key);
      if (current == null ||
          !SyncOutboxContract.samePendingGoalUndo(current, receipt)) {
        continue;
      }
      await box.delete(key); // All captured documents acknowledged.
      await box.flush();
    }
  }

  /// Explicit local resolution uses only real reads; it never overwrites a
  /// cloud deletion. The durable local phase survives interruption.
  Future<void> keepCloudGoalUndoVersion(GoalUndoCloudConflict conflict) async {
    await FinanceOwnerGuard.instance.runFinancialOwned(
        conflict.ownerUid,
        () => _withCloudDataset(conflict.ownerUid, () async {
              if (FinanceOwnerGuard.instance.sessionEpoch !=
                  conflict.ownerEpoch) {
                throw StateError('Goal Undo belongs to an earlier session.');
              }
              SyncOutboxContract.validateGoalUndo(
                  conflict.receipt, conflict.ownerUid);
              final selected = <Map<String, dynamic>>[];
              for (final raw in conflict.receipt['documents'] as List) {
                final document = raw as Map;
                final snapshot = await _financeRoot(conflict.ownerUid)
                    .collection(document['collection'] as String)
                    .doc(document['uuid'] as String)
                    .get(const GetOptions(source: Source.server));
                FinanceOwnerGuard.instance.assertOwner(conflict.ownerUid);
                final data = snapshot.data();
                if (data == null) {
                  throw StateError(
                      'The saved cloud goal or cycle is unavailable. Retry sync.');
                }
                selected.add({
                  'collection': document['collection'],
                  'uuid': document['uuid'],
                  'data': data
                });
              }
              await SyncOutboxService.keepCloudGoalUndoVersion(
                  conflict: conflict, cloudDocuments: selected);
            }));
  }

  Future<void> keepCloudFinancialVersion(
      FinancialOperationCloudConflict conflict) async {
    await FinanceOwnerGuard.instance.runFinancialOwned(
        conflict.ownerUid,
        () => _withCloudDataset(conflict.ownerUid, () async {
              if (FinanceOwnerGuard.instance.sessionEpoch !=
                      conflict.ownerEpoch ||
                  conflict.pendingOperations.isEmpty) {
                throw StateError(
                    'This financial review belongs to an earlier session.');
              }
              await _ensureLedgerSettled();
              final uuid = conflict.pendingOperations.first['uuid'] as String;
              final user = _financeRoot(conflict.ownerUid);
              Map<String, dynamic>? selectedAccount;
              List<Map<String, dynamic>>? selectedTransactions;
              for (var attempt = 0; attempt < 5; attempt++) {
                final reference =
                    user.collection(_accountsCollection).doc(uuid);
                final before = await reference
                    .get(const GetOptions(source: Source.server));
                final transactions = await user
                    .collection(_transactionsCollection)
                    .where('accountUuid', isEqualTo: uuid)
                    .get(const GetOptions(source: Source.server));
                final after = await reference
                    .get(const GetOptions(source: Source.server));
                FinanceOwnerGuard.instance.assertOwner(conflict.ownerUid);
                if (after.data() == null) {
                  throw StateError('The saved cloud account is unavailable.');
                }
                if (FinancialSyncOperation.same(before.data(), after.data())) {
                  selectedAccount = after.data();
                  selectedTransactions =
                      transactions.docs.map((doc) => doc.data()).toList();
                  break;
                }
              }
              if (selectedAccount == null || selectedTransactions == null) {
                throw StateError(
                    'Cloud finance is changing. Review sync again.');
              }
              await _downloadSavingsGoals(conflict.ownerUid);
              await _downloadGoalOccurrences(conflict.ownerUid);
              await SyncOutboxService.keepCloudFinancialVersion(
                  conflict: conflict,
                  account: selectedAccount,
                  transactions: selectedTransactions);
            }));
  }

  Future<void> _commitConflictAwareDocuments(
    String userId,
    String collection,
    List<MapEntry<String, Map<String, dynamic>>> documents,
  ) async {
    final updatedAtField = collection == _goalOccurrencesCollection ||
            collection == _accountBalanceEventsCollection
        ? 'updatedAt'
        : 'updated_at';
    // FlutterFire's native transaction callback can time out while parallel
    // reads are still queued. A later queued read then aborts the iOS process.
    // Keep each document's conflict check and write atomic without issuing a
    // second native read against a transaction that may have already ended.
    if (documents.isEmpty) return;
    // Avoid opening native transactions for the entire already-synced ledger.
    // This server snapshot only filters candidates; every candidate is checked
    // again inside its transaction so a concurrent newer edit wins.
    final remoteById = await _readRemoteCollection(userId, collection);
    documents = documents
        .where((document) => SyncConflictResolver.shouldUpload(
              local: document.value,
              remote: remoteById[document.key],
              updatedAtField: updatedAtField,
            ))
        .toList(growable: false);
    const chunkSize = 1;
    for (var start = 0; start < documents.length; start += chunkSize) {
      FinanceOwnerGuard.instance.assertOwner(userId);
      final end = (start + chunkSize).clamp(0, documents.length);
      final chunk = documents.sublist(start, end);
      final references = chunk
          .map((document) =>
              _financeRoot(userId).collection(collection).doc(document.key))
          .toList(growable: false);
      await _runTransaction((transaction) async {
        await _lease(userId).assertCurrent(transaction);
        final remoteSnapshot = await transaction.get(references.single);
        FinanceOwnerGuard.instance.assertOwner(userId);
        for (var index = 0; index < chunk.length; index++) {
          final remote = remoteSnapshot.data();
          final local = chunk[index].value;
          if (collection == _transactionsCollection &&
              remote?['ledgerProtocolVersion'] ==
                  FinancialSyncOperation.version) {
            // Managed revisions are written only with their account effect.
            // A later remote edit wins the following pull, never this snapshot.
            return;
          }
          if (SyncConflictResolver.shouldUpload(
            local: local,
            remote: remote,
            updatedAtField: updatedAtField,
          )) {
            transaction.set(
              references[index],
              local,
              SetOptions(merge: true),
            );
          }
        }
      });
    }
  }

  Future<Map<String, Map<String, dynamic>>> _readRemoteCollection(
    String userId,
    String collection,
  ) async {
    _lease(userId);
    final comparisons = Zone.current[_uploadComparisonsZoneKey]
        as Map<String, Map<String, Map<String, dynamic>>>?;
    // Consume each collection once. In particular, goal finalization must read
    // again after the parent phase may have written an intermediate revision.
    final prefetched = comparisons?.remove(collection);
    if (prefetched != null) return prefetched;
    final snapshot = await _financeRoot(userId)
        .collection(collection)
        .get(const GetOptions(source: Source.server));
    FinanceOwnerGuard.instance.assertOwner(userId);
    return {
      for (final doc in snapshot.docs)
        doc.id: Map<String, dynamic>.from(doc.data()),
    };
  }

  /// Validate a remote transaction update before applying
  Future<bool> _validateRemoteTransactionUpdate(
      AccountTransaction localTx, AccountTransaction remoteTx) async {
    if (!await _validateRemoteTransaction(remoteTx)) return false;
    // Ensure account exists
    final account =
        await DBHelper.mInstance.getAccountByUuid(remoteTx.accountUuid);
    if (account == null) {
      debugPrint(
          'Transaction update references non-existent account: ${remoteTx.accountUuid}');
      return false;
    }

    // Account snapshots already include committed ledger effects. Downloading
    // an updated row must not project its delta onto that balance a second time.

    // Ensure amount is positive
    if (remoteTx.amount <= 0) {
      debugPrint('Transaction update has invalid amount: ${remoteTx.amount}');
      return false;
    }

    return true;
  }

  /// Delete user data from Firebase
  Future<void> deleteUserDataFromFirebase(String userId) async {
    try {
      // Delete user profile
      await _firestore.collection(_userProfilesCollection).doc(userId).delete();

      // Completed recurring parents lock child writes. Reopen only the remote
      // parent flags before this explicit whole-account deletion so physical
      // child deletes remain possible under the same rules. An interrupted
      // deletion leaves records visible/recoverable instead of silently
      // deleting part of a finished plan.
      final goalSnapshot = await _firestore
          .collection('users')
          .doc(userId)
          .collection(_goalsCollection)
          .get();
      final lockedGoals = goalSnapshot.docs.where((doc) {
        final data = doc.data();
        return data['completed'] == true &&
            const {'recurringContribution', 'recurringObligation'}
                .contains(data['goalMode']);
      }).toList(growable: false);
      const unlockChunkSize = 450;
      for (var start = 0;
          start < lockedGoals.length;
          start += unlockChunkSize) {
        final batch = _firestore.batch();
        final end = (start + unlockChunkSize).clamp(0, lockedGoals.length);
        for (final doc in lockedGoals.sublist(start, end)) {
          batch.update(doc.reference, {
            'completed': false,
            'updated_at': DateTime.now().toIso8601String(),
          });
        }
        await batch.commit();
      }

      for (final collection in const [
        _transactionsCollection,
        _goalOccurrencesCollection,
        _accountBalanceEventsCollection,
        _accountsCollection,
        _goalsCollection,
      ]) {
        final snapshot = await _firestore
            .collection('users')
            .doc(userId)
            .collection(collection)
            .get();
        const chunkSize = 450;
        for (var start = 0; start < snapshot.docs.length; start += chunkSize) {
          final batch = _firestore.batch();
          final end = (start + chunkSize).clamp(0, snapshot.docs.length);
          for (final doc in snapshot.docs.sublist(start, end)) {
            batch.delete(doc.reference);
          }
          await batch.commit();
        }
      }
    } catch (e) {
      debugPrint('Failed to delete user data from Firebase: $e');
      rethrow;
    }
  }
}
