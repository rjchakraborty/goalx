import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart' hide FirebaseService;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/firebase/firebase_service.dart';
import 'package:goal_x/main.dart' as app;
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/finance_cloud_dataset.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:uuid/uuid.dart';

/// Real F4-only protocol exercise. No AI, fake services, sign-in or cleanup.
/// Run with `flutter test --no-uninstall` after stopped-device snapshots.
/// preparePeer/restoreInitiator deliberately require an external process kill:
/// their disconnected runner is interruption evidence, never a passing test.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const ownerHash = String.fromEnvironment('FINANCE_QA_OWNER_HASH');
  const allowRestore = bool.fromEnvironment('FINANCE_QA_ALLOW_RESTORE');
  const qaCase = String.fromEnvironment('FINANCE_QA_CASE');
  const expectedStaging =
      String.fromEnvironment('FINANCE_QA_EXPECTED_STAGING_GENERATION');

  testWidgets('real isolated restore interruption protocol', (tester) async {
    expect(ownerHash == '247765379b9e' && allowRestore, isTrue,
        reason: 'Explicit isolated finance restore authorization is required.');
    expect(
        const {'preparePeer', 'restoreInitiator', 'compete'}.contains(qaCase),
        isTrue,
        reason: 'Select one explicit real protocol case.');
    expect(!kIsWeb && (Platform.isAndroid || Platform.isIOS), isTrue);
    await FirebaseService.initializeFirebase();
    expect(Firebase.app().options.projectId, isNotEmpty);
    final user = await FirebaseAuth.instance.authStateChanges().first;
    expect(user != null && !user.isAnonymous, isTrue);
    expect(
        sha256.convert(utf8.encode(user!.uid)).toString().substring(0, 12) ==
            '247765379b9e',
        isTrue,
        reason: 'This test cannot operate on another owner.');
    await FirebaseAppCheckService.activate();
    expect(FirebaseAppCheckService.isActivated, isTrue);

    if (qaCase == 'compete') {
      await _compete(user.uid, expectedStaging);
      return;
    }

    // All identity, platform and explicit authorization gates precede app.main.
    // This is the real bootstrap with its registered controllers and outbox.
    app.main();
    await _awaitRealAppReady(tester, user.uid);
    await SyncOutboxService.to.drainBeforePull();
    await FinanceOwnerGuard.instance.runFinancialOwned(user.uid, () async {
      final hive = HiveInitializer.instance;
      expect(
          hive.syncOutboxBox.isEmpty && hive.ledgerMutationBox.isEmpty, isTrue);
      final previous = await FinanceCloudDataset().open(user.uid);
      final original = await _localSnapshot();
      _assertFixture(original);
      await previous.assertStillCurrent();

      if (qaCase == 'preparePeer') {
        await _editTitle(original, ' [pending peer edit]');
        final pending = await _localSnapshot();
        expect(
            FinanceCloudDataset.sameSnapshot(
                _financialValues(original), _financialValues(pending)),
            isTrue);
        _assertOnlyGoalDirty(hive, original['savings_goals']!.single['uuid']);
        await _flushAll();
        debugPrint('PEER_PENDING_READY');
        // Keep the real financial lock until the external runner force-stops
        // this process. The real background uploader cannot publish the edit.
        await Completer<void>().future;
        return;
      }

      debugPrint('RESTORE_INITIATOR_ARM_READY');
      // The external VM driver arms and verifies the service breakpoint here,
      // before the actual local restore or any cloud restore write begins.
      developer.debugger(message: 'FINANCE_RESTORE_ARM_BREAKPOINT');
      final db = DBHelper.mInstance;
      expect(
          await db.restoreBackupData(
            original['savings_goals']!.map(SavingsGoal.fromJson).toList(),
            original['accounts']!.map(Account.fromJson).toList(),
            original['transactions']!.map(AccountTransaction.fromJson).toList(),
            goalOccurrences: original['goal_occurrences']!
                .map(GoalOccurrence.fromJson)
                .toList(),
            balanceEvents: original['account_balance_events']!,
            authoritativeRestoreUserId: user.uid,
          ),
          isTrue);
      final markers = hive.syncOutboxBox.values
          .where(SyncOutboxContract.isAuthoritativeRestoreMarker)
          .toList();
      expect(markers.length, 1);
      final marker = Map<dynamic, dynamic>.from(markers.single);
      final frozen =
          SyncOutboxContract.authoritativeRestoreSnapshot(marker, user.uid);
      final originalHash = marker['snapshotHash'];
      await _editTitle(frozen, ' [after restore]');
      final local = await _localSnapshot();
      expect(
          FinanceCloudDataset.sameSnapshot(
              _financialValues(original, rotateAccounts: true),
              _financialValues(local, rotateAccounts: true)),
          isTrue);
      expect(
          local['savings_goals']!.single['title'] ==
              '${frozen['savings_goals']!.single['title']} [after restore]',
          isTrue);
      final frozenTime = DateTime.parse(
          frozen['savings_goals']!.single['updated_at'] as String);
      final localTime = DateTime.parse(
          local['savings_goals']!.single['updated_at'] as String);
      expect(localTime.isAfter(frozenTime), isTrue);
      expect(hive.syncOutboxBox.length, 2);
      expect(
          hive.syncOutboxBox.values.any((entry) =>
              entry['entity'] == 'goal' &&
              entry['uuid'] == frozen['savings_goals']!.single['uuid']),
          isTrue);
      final unchangedMarker = hive.syncOutboxBox.values
          .singleWhere(SyncOutboxContract.isAuthoritativeRestoreMarker);
      expect(unchangedMarker['snapshotHash'] == originalHash, isTrue);
      expect(
          FinanceCloudDataset.sameSnapshot(
              frozen,
              SyncOutboxContract.authoritativeRestoreSnapshot(
                  unchangedMarker, user.uid)),
          isTrue);
      await _flushAll();
      debugPrint('RESTORE_FROZEN_AND_LATE_EDIT_READY');
      await FinanceCloudDataset().stageAndPublish(user.uid, marker);
      // Publication means the external first-chunk breakpoint was missed.
      // Do not silently pass, acknowledge the marker or repeat this restore.
      throw StateError('The interruption checkpoint was missed. The restore '
          'published; inspect saved state before continuing.');
    });
  }, timeout: Timeout.none);
}

Future<void> _awaitRealAppReady(WidgetTester tester, String ownerUid) async {
  final deadline = DateTime.now().add(const Duration(minutes: 3));
  var settled = 0;
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (Get.isRegistered<UserProfileController>() &&
        Get.isRegistered<GoalController>() &&
        Get.isRegistered<SyncOutboxService>() &&
        Get.isRegistered<FirebaseController>()) {
      final profile = UserProfileController.to;
      final ready = profile.currentUserProfile.value?.firebaseUid == ownerUid &&
          FirebaseController.to.firebaseUser.value?.uid == ownerUid &&
          !profile.isLoading.value &&
          !profile.isSyncing.value &&
          profile.initialFinanceSyncState.value == InitialFinanceSyncState.idle;
      settled = ready ? settled + 1 : 0;
      if (settled >= 5) {
        FinanceOwnerGuard.instance.assertOwner(ownerUid);
        return;
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  throw StateError(
      'The actual app profile and initial finance sync did not settle.');
}

Future<void> _editTitle(
    Map<String, List<Map<String, dynamic>>> snapshot, String suffix) async {
  final original = snapshot['savings_goals']!.single;
  final title = original['title'] as String;
  expect(!title.endsWith(suffix), isTrue,
      reason: 'Do not replay an already prepared title mutation.');
  final replacement = SavingsGoal.fromJson(original)..title = '$title$suffix';
  await GoalController.to.updateGoal(replacement);
  final saved = await DBHelper.mInstance.getGoalByUuid(replacement.uuid);
  expect(saved?.title == replacement.title, isTrue);
}

void _assertOnlyGoalDirty(HiveInitializer hive, Object? goalUuid) {
  expect(hive.syncOutboxBox.length, 1);
  final entry = hive.syncOutboxBox.values.single;
  expect(entry['entity'] == 'goal' && entry['uuid'] == goalUuid, isTrue);
  expect(entry['operationId'] == null, isTrue);
  expect(hive.ledgerMutationBox.isEmpty, isTrue);
}

Future<void> _compete(String ownerUid, String expectedStaging) async {
  expect(
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
          .hasMatch(expectedStaging),
      isTrue,
      reason: 'Provide the exact independently observed staging generation.');
  final hive = HiveInitializer.instance;
  await hive.init();
  await FinanceOwnerGuard.instance.initializeWithResolvedAuth(ownerUid);
  FinanceOwnerGuard.instance.assertOwner(ownerUid);
  expect(hive.ledgerMutationBox.isEmpty, isTrue);
  final original = await _localSnapshot();
  _assertFixture(original);
  _assertOnlyGoalDirty(hive, original['savings_goals']!.single['uuid']);
  final firestore = FirebaseFirestore.instance;
  final userRoot = firestore.collection('users').doc(ownerUid);
  final control = userRoot.collection('finance_state').doc('current');
  const server = GetOptions(source: Source.server);
  final before = (await control.get(server)).data();
  expect(before?['phase'] == 'staging', isTrue);
  expect(before?['stagingGeneration'] == expectedStaging, isTrue);
  expect(before?['activeGeneration'] != expectedStaging, isTrue);
  final generations = userRoot.collection('finance_generations');
  final generationIds =
      (await generations.get(server)).docs.map((doc) => doc.id).toSet();
  final beforeBytes = await _boxHashes();
  final competingId = const Uuid().v4();
  final detached = jsonDecode(jsonEncode(original)) as Map<String, dynamic>;
  final competing = detached.map((key, value) => MapEntry(key,
      (value as List).map((row) => Map<String, dynamic>.from(row)).toList()));
  for (final account in competing['accounts']!) {
    account['syncGeneration'] = competingId;
  }
  final marker = SyncOutboxContract.authoritativeRestoreMarker(
      userId: ownerUid, restoreId: competingId, snapshot: competing);
  await expectLater(
      FinanceCloudDataset().stageAndPublish(ownerUid, marker),
      throwsA(isA<StateError>().having((error) => error.message, 'reason',
          'Another backup restore changed cloud finance.')));
  expect(
      FinanceCloudDataset.sameSnapshot(
          before, (await control.get(server)).data()),
      isTrue);
  expect((await generations.get(server)).docs.map((doc) => doc.id).toSet(),
      generationIds);
  expect((await generations.doc(competingId).get(server)).exists, isFalse);
  expect(await _boxHashes(), beforeBytes,
      reason:
          'A rejected in-memory restore cannot change any of the 12 Hive files.');
  FinanceOwnerGuard.instance.assertOwner(ownerUid);
  debugPrint('COMPETING_RESTORE_REJECTED_WITHOUT_WRITES');
}

Future<Map<String, List<Map<String, dynamic>>>> _localSnapshot() async {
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

void _assertFixture(Map<String, List<Map<String, dynamic>>> snapshot) {
  expect(snapshot['accounts']!.length, 2);
  expect(snapshot['savings_goals']!.length, 1);
  expect(snapshot['transactions']!.length, 4);
  for (final rows in snapshot.values) {
    expect(rows.map((row) => row['uuid']).toSet().length, rows.length);
  }
}

Map<String, dynamic> _financialValues(
    Map<String, List<Map<String, dynamic>>> snapshot,
    {bool rotateAccounts = false}) {
  return snapshot.map((collection, rows) => MapEntry(collection, {
        for (final row in rows)
          row['uuid'] as String: {
            for (final entry in row.entries)
              if (!const {'id', 'accountId'}.contains(entry.key) &&
                  !(rotateAccounts &&
                      collection == 'accounts' &&
                      entry.key == 'syncGeneration') &&
                  !(collection == 'savings_goals' &&
                      const {'title', 'updated_at'}.contains(entry.key)))
                entry.key: entry.value,
          },
      }));
}

List<Box<dynamic>> _boxes() {
  final hive = HiveInitializer.instance;
  return [
    hive.goalBox,
    hive.accountBox,
    hive.transactionBox,
    hive.userProfileBox,
    hive.conversationBox,
    hive.ledgerMutationBox,
    hive.syncOutboxBox,
    hive.accountBalanceEventBox,
    hive.goalOccurrenceBox,
    hive.reviewedActionReceiptBox,
    hive.financeOwnerStateBox,
    hive.financeOwnerArchiveBox,
  ];
}

Future<void> _flushAll() async {
  for (final box in _boxes()) {
    await box.flush();
  }
}

Future<Map<String, String>> _boxHashes() async {
  await _flushAll();
  final hashes = <String, String>{};
  for (final box in _boxes()) {
    final path = box.path;
    expect(path != null, isTrue);
    hashes[box.name] =
        sha256.convert(await File(path!).readAsBytes()).toString();
  }
  expect(hashes.length, 12);
  return hashes;
}
