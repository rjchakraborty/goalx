import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/firebase_options.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/finance_cloud_dataset.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';
import 'package:integration_test/integration_test.dart';

/// Real isolated finance-only owner; never signs in, resets, or cleans up data.
/// Requires a stopped-device before-image and the existing F4 signed-in session.
/// Run with `flutter test --no-uninstall` to preserve app/Auth/stored records.
/// The confirmed restore marker intentionally remains for normal app recovery.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const ownerHash = String.fromEnvironment('FINANCE_QA_OWNER_HASH');
  const allowRestore = bool.fromEnvironment('FINANCE_QA_ALLOW_RESTORE');
  const isolatedOwnerHash = '247765379b9e';
  const server = GetOptions(source: Source.server);

  testWidgets('real frozen restore publishes one generation and retries once',
      (tester) async {
    // These gates run before Firebase/Hive initialization or any local write.
    expect(ownerHash == isolatedOwnerHash && allowRestore, isTrue,
        reason: 'Explicit isolated finance restore authorization is required.');
    await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform);
    expect(Firebase.app().options.projectId,
        DefaultFirebaseOptions.currentPlatform.projectId);
    final user = await FirebaseAuth.instance.authStateChanges().first;
    expect(user != null && !user.isAnonymous, isTrue,
        reason:
            'The existing finance-only QA session must already be signed in.');
    final actualHash =
        sha256.convert(utf8.encode(user!.uid)).toString().substring(0, 12);
    expect(actualHash == isolatedOwnerHash && actualHash == ownerHash, isTrue,
        reason: 'This test cannot mutate another owner.');
    await FirebaseAppCheckService.activate();
    expect(FirebaseAppCheckService.isActivated, isTrue);
    final hive = HiveInitializer.instance;
    await hive.init();
    await FinanceOwnerGuard.instance.initializeWithResolvedAuth(user.uid);
    FinanceOwnerGuard.instance.assertOwner(user.uid);
    expect(hive.ledgerMutationBox.isEmpty, isTrue,
        reason: 'Recover the actual ledger before running this restore.');
    expect(hive.syncOutboxBox.isEmpty, isTrue,
        reason: 'Actual pending sync must settle before this restore.');

    final dataset = FinanceCloudDataset();
    final previous = await dataset.open(user.uid);
    final db = DBHelper.mInstance;
    final original = <String, List<Map<String, dynamic>>>{
      'savings_goals':
          (await db.getAllGoalsForSync()).map((row) => row.toJson()).toList(),
      'accounts': (await db.getAllAccountsForSync())
          .map((row) => row.toJson())
          .toList(),
      'goal_occurrences': (await db.getAllGoalOccurrencesForSync())
          .map((row) => row.toJson())
          .toList(),
      'transactions': (await db.getAllTransactionsForSync())
          .map((row) => row.toJson())
          .toList(),
      'account_balance_events': await db.getAccountBalanceEventsForSync(),
    };
    expect(original['accounts']!.isNotEmpty, isTrue,
        reason:
            'The existing finance-only fixture must contain its real account.');
    final previousRecords = await _readServerDataset(previous.root);
    await previous.assertStillCurrent();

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
        isTrue,
        reason: 'The same real financial dataset must restore locally.');
    final markers = hive.syncOutboxBox.values
        .where(SyncOutboxContract.isAuthoritativeRestoreMarker)
        .toList();
    expect(markers.length, 1);
    final marker = Map<dynamic, dynamic>.from(markers.single);
    final frozen =
        SyncOutboxContract.authoritativeRestoreSnapshot(marker, user.uid);
    final restoreId = marker['restoreId'] as String;
    expect(restoreId != previous.activeGeneration, isTrue);
    expect(
        frozen['accounts']!
            .every((account) => account['syncGeneration'] == restoreId),
        isTrue);
    // Local keys may be remapped and account ledger generations must rotate.
    // Every other captured field, including all money and activity, is exact.
    expect(
        FinanceCloudDataset.sameSnapshot(
            _financialValues(original), _financialValues(frozen)),
        isTrue);

    final published = await dataset.stageAndPublish(user.uid, marker);
    expect(published.activeGeneration, restoreId);
    final actual = await _readServerDataset(published.root);
    expect(FinanceCloudDataset.sameSnapshot(_byUuid(frozen), _byUuid(actual)),
        isTrue,
        reason:
            'Every frozen record and transport field must match the server.');
    final manifest = (await published.root.get(server)).data();
    expect(manifest?['state'], 'sealed');
    expect(manifest?['snapshotHash'], marker['snapshotHash']);
    expect(manifest?['previousGeneration'], previous.activeGeneration);
    final opened = await dataset.open(user.uid);
    expect(opened.activeGeneration, restoreId);
    expect(opened.root.path == published.root.path, isTrue);
    await opened.assertStillCurrent();

    final firestore = FirebaseFirestore.instance;
    final generations = firestore
        .collection('users')
        .doc(user.uid)
        .collection('finance_generations');
    final generationIdsBefore =
        (await generations.get(server)).docs.map((doc) => doc.id).toSet();
    final retry = await dataset.stageAndPublish(user.uid, marker);
    expect(retry.activeGeneration, restoreId);
    expect(
        FinanceCloudDataset.sameSnapshot(
            manifest, (await retry.root.get(server)).data()),
        isTrue);
    expect(
        FinanceCloudDataset.sameSnapshot(
            _byUuid(actual), _byUuid(await _readServerDataset(retry.root))),
        isTrue);
    expect((await generations.get(server)).docs.map((doc) => doc.id).toSet(),
        generationIdsBefore);

    // A retired dataset cannot be read or revived through the old namespace.
    // Its protected stopped/cloud before-images remain available to the runner.
    expect(previousRecords.keys.toSet(), SyncOutboxContract.restoreCollections);
    for (final collection in SyncOutboxContract.restoreCollections) {
      await expectLater(
          previous.root.collection(collection).get(server),
          throwsA(isA<FirebaseException>()
              .having((error) => error.code, 'code', 'permission-denied')));
    }
    final pending = hive.syncOutboxBox.values
        .where(SyncOutboxContract.isAuthoritativeRestoreMarker)
        .toList();
    expect(pending.length, 1);
    expect(SyncOutboxContract.sameAuthoritativeRestore(marker, pending.single),
        isTrue);
    expect(hive.ledgerMutationBox.isEmpty, isTrue);
    FinanceOwnerGuard.instance.assertOwner(user.uid);
    // Do not acknowledge the marker here. The ordinary app outbox must prove
    // published-retry recovery, local generation adoption and acknowledgement.
  }, timeout: const Timeout(Duration(minutes: 15)));
}

Future<Map<String, List<Map<String, dynamic>>>> _readServerDataset(
    DocumentReference<Map<String, dynamic>> root) async {
  final result = <String, List<Map<String, dynamic>>>{};
  for (final collection in SyncOutboxContract.restoreCollections) {
    final snapshot = await root
        .collection(collection)
        .get(const GetOptions(source: Source.server));
    result[collection] = snapshot.docs.map((doc) {
      final data = doc.data();
      expect(data['uuid'] == doc.id, isTrue,
          reason: 'The real server record identity must match its document.');
      return data;
    }).toList();
  }
  return result;
}

Map<String, dynamic> _byUuid(
        Map<String, List<Map<String, dynamic>>> snapshot) =>
    snapshot.map((collection, rows) => MapEntry(collection, {
          for (final row in rows) row['uuid'] as String: row,
        }));

Map<String, dynamic> _financialValues(
    Map<String, List<Map<String, dynamic>>> snapshot) {
  return snapshot.map((collection, rows) => MapEntry(collection, {
        for (final row in rows)
          row['uuid'] as String: {
            for (final entry in row.entries)
              if (entry.key != 'id' &&
                  entry.key != 'accountId' &&
                  !(collection == 'accounts' && entry.key == 'syncGeneration'))
                entry.key: entry.value,
          },
      }));
}
