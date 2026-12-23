import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart' hide FirebaseService;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/firebase/firebase_service.dart';
import 'package:goal_x/main.dart' as app;
import 'package:goal_x/services/finance_cloud_dataset.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';
import 'package:integration_test/integration_test.dart';

/// Observe the real profile-loading window; never hold or fake a server reply.
/// Existing isolated F4 session only. Run with `flutter test --no-uninstall`
/// after stopped snapshots. A missed race window is an unverified run, not PASS.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const ownerHash = String.fromEnvironment('FINANCE_QA_OWNER_HASH');
  const allowSync = bool.fromEnvironment('FINANCE_QA_ALLOW_PROFILE_SYNC');
  const refreshAuth = bool.fromEnvironment('FINANCE_QA_REFRESH_AUTH');

  testWidgets('manual sync joins actual profile hydration without another tap',
      (tester) async {
    expect(ownerHash == '247765379b9e' && allowSync, isTrue);
    await FirebaseService.initializeFirebase();
    expect(Firebase.app().options.projectId, isNotEmpty);
    final user = await FirebaseAuth.instance.authStateChanges().first;
    expect(user != null && !user.isAnonymous, isTrue);
    expect(
        sha256.convert(utf8.encode(user!.uid)).toString().substring(0, 12) ==
            '247765379b9e',
        isTrue);
    await FirebaseAppCheckService.activate();
    expect(FirebaseAppCheckService.isActivated, isTrue);
    final hive = HiveInitializer.instance;
    await hive.init();
    await FinanceOwnerGuard.instance.initializeWithResolvedAuth(user.uid);
    FinanceOwnerGuard.instance.assertOwner(user.uid);
    expect(
        hive.ledgerMutationBox.isEmpty && hive.syncOutboxBox.isEmpty, isTrue);
    final before = await _localFinance();
    expect(before['accounts']!.length, 2);
    expect(before['savings_goals']!.length, 1);
    expect(before['transactions']!.length, 4);
    final lease = await FinanceCloudDataset().open(user.uid);
    final cloudBefore = await _serverFinance(lease);

    // No app/controller mocks, timing hooks, network changes or delayed replies.
    app.main();
    final observeUntil = DateTime.now().add(const Duration(seconds: 45));
    UserProfileController? observed;
    while (DateTime.now().isBefore(observeUntil)) {
      await tester.pump(const Duration(milliseconds: 16));
      if (Get.isRegistered<UserProfileController>() &&
          UserProfileController.to.isLoading.value) {
        observed = UserProfileController.to;
        break;
      }
    }
    if (observed == null) {
      throw StateError('The actual profile-loading window was not observed. '
          'No manual sync was requested; this race remains unverified.');
    }
    final controller = observed;
    expect(controller.isLoading.value, isTrue);
    FinanceOwnerGuard.instance.assertOwner(user.uid);
    debugPrint('ACTUAL_PROFILE_LOADING_MANUAL_SYNC_REQUESTED');
    final sync = controller.syncAllDataWithFirebase();
    expect(controller.isSyncing.value, isTrue);
    expect(find.text('Please wait'), findsNothing);
    if (refreshAuth) {
      // Exercise the real same-owner reactive Auth refresh and duplicate tap.
      // The original request must retain its future and join the newer read.
      expect(identical(sync, controller.syncAllDataWithFirebase()), isTrue);
      FirebaseController.to.firebaseUser.refresh();
      expect(identical(sync, controller.syncAllDataWithFirebase()), isTrue);
      expect(controller.isSyncing.value, isTrue);
      debugPrint('ACTUAL_SAME_OWNER_AUTH_REFRESH_JOINED');
    }
    var completed = false;
    Object? failure;
    unawaited(sync.then((_) => completed = true, onError: (Object error) {
      failure = error;
      completed = true;
    }));
    final finishUntil = DateTime.now().add(const Duration(minutes: 3));
    while (!completed && DateTime.now().isBefore(finishUntil)) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(completed, isTrue,
        reason: 'The original tap must complete after the real profile read.');
    expect(failure, isNull);
    await tester.pump();
    expect(find.text('Please wait'), findsNothing);
    expect(find.text('Sync Error'), findsNothing);
    expect(find.text('Data synced successfully'), findsOneWidget);
    expect(
        controller.currentUserProfile.value?.firebaseUid == user.uid, isTrue);
    expect(controller.isLoading.value, isFalse);
    expect(controller.isSyncing.value, isFalse);
    expect(
        controller.initialFinanceSyncState.value, InitialFinanceSyncState.idle);
    FinanceOwnerGuard.instance.assertOwner(user.uid);
    expect(
        hive.syncOutboxBox.isEmpty && hive.ledgerMutationBox.isEmpty, isTrue);
    expect(
        FinanceCloudDataset.sameSnapshot(_byUuid(before, localKeys: true),
            _byUuid(await _localFinance(), localKeys: true)),
        isTrue);
    await lease.assertStillCurrent();
    expect(
        FinanceCloudDataset.sameSnapshot(
            _byUuid(cloudBefore), _byUuid(await _serverFinance(lease))),
        isTrue);
    debugPrint('ACTUAL_PROFILE_LOADING_MANUAL_SYNC_COMPLETED');
  }, timeout: const Timeout(Duration(minutes: 5)));
}

Future<Map<String, List<Map<String, dynamic>>>> _localFinance() async {
  final db = DBHelper.mInstance;
  return {
    'savings_goals':
        (await db.getAllGoalsForSync()).map((row) => row.toJson()).toList(),
    'accounts':
        (await db.getAllAccountsForSync()).map((row) => row.toJson()).toList(),
    'transactions': (await db.getAllTransactionsForSync())
        .map((row) => row.toJson())
        .toList(),
    'goal_occurrences': (await db.getAllGoalOccurrencesForSync())
        .map((row) => row.toJson())
        .toList(),
    'account_balance_events': HiveInitializer
        .instance.accountBalanceEventBox.values
        .map((row) => Map<String, dynamic>.from(row))
        .toList(),
  };
}

Future<Map<String, List<Map<String, dynamic>>>> _serverFinance(
    FinanceCloudLease lease) async {
  final result = <String, List<Map<String, dynamic>>>{};
  for (final collection in SyncOutboxContract.restoreCollections) {
    final query = await lease.root
        .collection(collection)
        .get(const GetOptions(source: Source.server));
    result[collection] = query.docs.map((doc) => doc.data()).toList();
  }
  await lease.assertStillCurrent();
  return result;
}

Map<String, dynamic> _byUuid(Map<String, List<Map<String, dynamic>>> snapshot,
        {bool localKeys = false}) =>
    snapshot.map((collection, rows) => MapEntry(collection, {
          for (final row in rows)
            row['uuid'] as String: {
              for (final entry in row.entries)
                if (!localKeys ||
                    !const {'id', 'accountId'}.contains(entry.key))
                  entry.key: entry.value,
            }
        }));
