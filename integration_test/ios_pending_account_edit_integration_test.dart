import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart' hide FirebaseService;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/firebase/firebase_service.dart';
import 'package:goal_x/main.dart' as app;
import 'package:goal_x/models/account.dart';
import 'package:goal_x/services/finance_cloud_dataset.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:goal_x/services/financial_sync_operation.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';

/// Real existing F4 iOS-only pending absolute edit for reverse conflict QA.
/// Take stopped-device snapshots first; use `flutter test --no-uninstall`.
/// Requires FINANCE_QA_OWNER_HASH=247765379b9e and
/// FINANCE_QA_ALLOW_PENDING_ACCOUNT_EDIT=true. No sign-in, reset or AI calls.
/// The normal controller writes the operation. Its detached background uploader
/// waits behind this held financial lease until the owner force-stops the app.
/// A disconnected SDK runner is setup evidence, never a passing native test.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const ownerHash = String.fromEnvironment('FINANCE_QA_OWNER_HASH');
  const allowEdit =
      bool.fromEnvironment('FINANCE_QA_ALLOW_PENDING_ACCOUNT_EDIT');
  const targetName = 'Saving QA P20261020F4';
  const server = GetOptions(source: Source.server);

  testWidgets('hold a real isolated iOS manual account operation',
      (tester) async {
    expect(ownerHash == '247765379b9e' && allowEdit, isTrue,
        reason:
            'Explicit existing isolated financial QA authorization required.');
    expect(!kIsWeb && Platform.isIOS, isTrue);
    await FirebaseService.initializeFirebase();
    expect(Firebase.app().options.projectId, isNotEmpty);
    final auth = FirebaseAuth.instance;
    final user = await auth.authStateChanges().first;
    expect(user != null && !user.isAnonymous, isTrue);
    final uid = user!.uid;
    expect(sha256.convert(utf8.encode(uid)).toString().substring(0, 12),
        '247765379b9e');
    await FirebaseAppCheckService.activate();
    expect(FirebaseAppCheckService.isActivated, isTrue);
    expect((await FirebaseAppCheck.instance.getToken())?.isNotEmpty, isTrue);
    final firestore = FirebaseFirestore.instance;
    expect(firestore.settings.host,
        anyOf(isNull, equals('firestore.googleapis.com')));
    expect(firestore.settings.sslEnabled, isNot(false));
    final hive = HiveInitializer.instance;
    await hive.init();
    // Reject replay before app bootstrap could upload an earlier pending edit.
    expect(hive.syncOutboxBox.isEmpty, isTrue);
    expect(hive.ledgerMutationBox.isEmpty, isTrue);
    expect(hive.financeOwnerStateBox.get('state')?['phase'], 'active');
    expect(hive.financeOwnerStateBox.get('state')?['ownerUid'], uid);
    _assertCounts(hive);
    final beforeBootstrapTargets =
        hive.accountBox.values.where((account) => account.name == targetName);
    expect(beforeBootstrapTargets, hasLength(1));
    expect(beforeBootstrapTargets.single.currentBalance, 2150);

    // Identity and replay guards precede the actual app/controller bootstrap.
    app.main();
    await _awaitRealAppReady(tester, uid);
    await SyncOutboxService.to.drainBeforePull();
    await FinanceOwnerGuard.instance.runFinancialOwned(uid, () async {
      FinanceOwnerGuard.instance.assertOwner(uid);
      expect(auth.currentUser?.uid, uid);
      expect(auth.currentUser?.isAnonymous, isFalse);
      expect(hive.syncOutboxBox.isEmpty, isTrue);
      expect(hive.ledgerMutationBox.isEmpty, isTrue);
      _assertCounts(hive);
      final lease = await FinanceCloudDataset().open(uid);
      expect(lease.activeGeneration, isNot('legacy'));
      expect(hive.financeOwnerStateBox.get('cloudDataset:$uid')?['generation'],
          lease.activeGeneration);
      final control = firestore
          .collection('users')
          .doc(uid)
          .collection('finance_state')
          .doc('current');
      final beforeControl = (await control.get(server)).data();
      expect(beforeControl?['phase'], 'ready');
      expect(beforeControl?['stagingGeneration'], isNull);
      expect(beforeControl?['activeGeneration'], lease.activeGeneration);
      final beforeManifest = (await lease.root.get(server)).data();
      expect(beforeManifest?['ownerUid'], uid);
      expect(beforeManifest?['state'], 'sealed');
      final targets =
          hive.accountBox.values.where((account) => account.name == targetName);
      expect(targets, hasLength(1));
      final target = targets.single;
      expect(target.currentBalance, 2150,
          reason: 'Never replay or reinterpret an already changed baseline.');
      expect(target.deletedAt, isNull);
      expect(target.archived, isFalse);
      expect(target.syncGeneration, lease.activeGeneration);
      final beforeAccount = _copyMap(target.toJson());
      final visibleTargets = AccountController.to.accounts
          .where((account) => account.uuid == target.uuid);
      expect(visibleTargets, hasLength(1));
      expect(visibleTargets.single.toJson(), beforeAccount,
          reason: 'The real account controller must show the exact baseline.');
      final beforeCompleteAccounts = {
        for (final key in hive.accountBox.keys)
          key: _completeAccount(hive.accountBox.get(key)!),
      };
      final beforeFinance = _localFinance(hive);
      final beforeCloud = await _readCloudFinance(lease);
      final cloudAccount = beforeCloud['accounts']![target.uuid];
      expect(cloudAccount, isNotNull);
      expect(cloudAccount!['currentBalance'], 2150);
      expect(Account.fromJson(cloudAccount).toJson(), beforeAccount);
      final targetKeys = hive.accountBox.keys
          .where((key) => hive.accountBox.get(key)?.uuid == target.uuid)
          .toList();
      expect(targetKeys, hasLength(1));
      final targetKey = targetKeys.single;
      final beforeLocalId = target.id;
      await _flushAll(hive);
      final unchangedFiles = <String, List<int>>{};
      for (final box in _protectedBoxes(hive)) {
        expect(box.path, isNotNull);
        unchangedFiles[box.name] = await File(box.path!).readAsBytes();
      }
      await lease.assertStillCurrent();
      final detached = _detachedAccount(target)..currentBalance = 2200;
      await AccountController.to.updateAccount(detached);
      await _flushAll(hive);

      expect(hive.syncOutboxBox.length, 1);
      expect(hive.ledgerMutationBox.isEmpty, isTrue);
      final intent =
          Map<String, dynamic>.from(hive.syncOutboxBox.values.single);
      FinancialSyncOperation.validate(intent, uid);
      expect(intent['entity'], FinancialSyncOperation.entity);
      expect(intent['version'], FinancialSyncOperation.version);
      expect(intent['uuid'], target.uuid);
      expect(intent['beforeTransaction'], isNull);
      expect(intent['afterTransaction'], isNull);
      expect(intent['accountBefore'], beforeAccount);
      final saved = hive.accountBox.get(targetKey)!;
      expect(saved.id, beforeLocalId);
      expect(saved.currentBalance, 2200);
      expect(saved.syncGeneration, lease.activeGeneration);
      expect(intent['accountAfter'], saved.toJson());
      expect(
          hive.syncOutboxBox.keys.single, 'operation:${intent['operationId']}');
      final afterFinance = _localFinance(hive);
      final expectedAccount = _copyMap(beforeAccount)
        ..['currentBalance'] = 2200.0
        ..['updated_at'] = saved.toJson()['updated_at'];
      expect(saved.toJson(), expectedAccount);
      expect({
        for (final key in hive.accountBox.keys)
          key: _completeAccount(hive.accountBox.get(key)!),
      }, {
        ...beforeCompleteAccounts,
        targetKey: {
          ...beforeCompleteAccounts[targetKey]!,
          'currentBalance': 2200.0,
          'updated_at': saved.toJson()['updated_at'],
        },
      });
      expect(
          DateTime.parse(saved.toJson()['updated_at'] as String)
              .isAfter(DateTime.parse(beforeAccount['updated_at'] as String)),
          isTrue);
      for (final collection in const [
        'savings_goals',
        'transactions',
        'goal_occurrences',
      ]) {
        expect(afterFinance[collection], beforeFinance[collection]);
      }
      expect(afterFinance['accounts'], {
        ...beforeFinance['accounts']!,
        target.uuid: expectedAccount,
      });
      final beforeEvents = beforeFinance['account_balance_events']!;
      final afterEvents = afterFinance['account_balance_events']!;
      final operationId = intent['operationId'] as String;
      expect(beforeEvents.containsKey(operationId), isFalse);
      expect(afterEvents.length, beforeEvents.length + 1);
      final manual = afterEvents[operationId]!;
      expect(manual['uuid'], operationId);
      expect(manual['accountUuid'], target.uuid);
      expect(manual['previousBalance'], 2150);
      expect(manual['newBalance'], 2200);
      expect(manual['reason'], 'manualReconciliation');
      expect(manual['schemaVersion'], 3);
      expect(
          manual['financialOperationVersion'], FinancialSyncOperation.version);
      expect(manual['intent'], intent);
      expect(manual['createdAt'], saved.toJson()['updated_at']);
      expect(afterEvents, {...beforeEvents, operationId: manual});
      for (final box in _protectedBoxes(hive)) {
        expect(await File(box.path!).readAsBytes(), unchangedFiles[box.name],
            reason:
                'Only the reviewed financial account/event/outbox may change.');
      }
      // Holding the real lease blocks detached uploads. Verify actual server
      // state instead of assuming that a queued operation stayed on-device.
      expect(await _readCloudFinance(lease), beforeCloud);
      expect((await control.get(server)).data(), beforeControl);
      expect((await lease.root.get(server)).data(), beforeManifest);
      FinanceOwnerGuard.instance.assertOwner(uid);
      expect(hive.syncOutboxBox.values.single, intent);
      await _flushAll(hive);
      debugPrint('IOS_PENDING_ACCOUNT_EDIT_READY');
      // Keep the actual serial financial lease until an external process kill.
      // No timeout, implicit upload, manual outbox injection or cleanup.
      await Completer<void>().future;
    });
  }, timeout: Timeout.none);
}

void _assertCounts(HiveInitializer hive) {
  expect(hive.accountBox.length, 2);
  expect(hive.goalBox.length, 1);
  expect(hive.transactionBox.length, 4);
}

// Account.toJson omits some optional local investment metadata.
// A detached QA edit must preserve every actual model field, not recreate it
// through the narrower backup/sync representation.
Account _detachedAccount(Account source) => Account(
      uuid: source.uuid,
      name: source.name,
      accountType: source.accountType,
      currentBalance: source.currentBalance,
      goalAvailability: source.goalAvailability,
      availableOn: source.availableOn,
      note: source.note,
      archived: source.archived,
      deletedAt: source.deletedAt,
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
    )..id = source.id;

Map<String, dynamic> _completeAccount(Account account) => {
      ...account.toJson(),
      'localId': account.id,
      'lockingPeriod': account.lockingPeriod,
      'maturityDate': account.maturityDate,
      'schemeCode': account.schemeCode,
      'averageReturn': account.averageReturn,
      'expenseRatio': account.expenseRatio,
      'interestRate': account.interestRate,
      'penalty': account.penalty,
    };

Future<void> _awaitRealAppReady(WidgetTester tester, String uid) async {
  final deadline = DateTime.now().add(const Duration(minutes: 3));
  var settled = 0;
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (Get.isRegistered<UserProfileController>() &&
        Get.isRegistered<AccountController>() &&
        Get.isRegistered<GoalController>() &&
        Get.isRegistered<SyncOutboxService>() &&
        Get.isRegistered<FirebaseController>()) {
      final profile = UserProfileController.to;
      final ready = profile.currentUserProfile.value?.firebaseUid == uid &&
          FirebaseController.to.firebaseUser.value?.uid == uid &&
          !profile.isLoading.value &&
          !profile.isSyncing.value &&
          profile.initialFinanceSyncState.value == InitialFinanceSyncState.idle;
      settled = ready ? settled + 1 : 0;
      if (settled >= 5) {
        FinanceOwnerGuard.instance.assertOwner(uid);
        return;
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  throw StateError('The actual iOS financial owner/app did not settle.');
}

Object? _detach(Object? value) {
  if (value is Map) {
    return {
      for (final entry in value.entries)
        entry.key as String: _detach(entry.value),
    };
  }
  if (value is List) return value.map(_detach).toList();
  if (value == null ||
      value is String ||
      value is num ||
      value is bool ||
      value is DateTime ||
      value is Timestamp) {
    return value;
  }
  throw StateError('Unsupported fixture snapshot metadata.');
}

Map<String, dynamic> _copyMap(Map value) =>
    _detach(value) as Map<String, dynamic>;

Map<String, Map<String, Map<String, dynamic>>> _localFinance(
        HiveInitializer hive) =>
    {
      'accounts': {
        for (final row in hive.accountBox.values)
          row.uuid: _copyMap(row.toJson()),
      },
      'savings_goals': {
        for (final row in hive.goalBox.values) row.uuid: _copyMap(row.toJson()),
      },
      'transactions': {
        for (final row in hive.transactionBox.values)
          row.uuid: _copyMap(row.toJson()),
      },
      'goal_occurrences': {
        for (final row in hive.goalOccurrenceBox.values)
          row.uuid: _copyMap(row.toJson()),
      },
      'account_balance_events': {
        for (final row in hive.accountBalanceEventBox.values)
          row['uuid'] as String: _copyMap(row),
      },
    };

Future<Map<String, Map<String, Map<String, dynamic>>>> _readCloudFinance(
    FinanceCloudLease lease) async {
  final result = <String, Map<String, Map<String, dynamic>>>{};
  for (final collection in SyncOutboxContract.restoreCollections) {
    final snapshot = await lease.root
        .collection(collection)
        .get(const GetOptions(source: Source.server));
    result[collection] = {
      for (final doc in snapshot.docs) doc.id: doc.data(),
    };
  }
  await lease.assertStillCurrent();
  return result;
}

List<Box<dynamic>> _protectedBoxes(HiveInitializer hive) => [
      hive.goalBox,
      hive.transactionBox,
      hive.userProfileBox,
      hive.conversationBox,
      hive.goalOccurrenceBox,
      hive.reviewedActionReceiptBox,
      hive.financeOwnerStateBox,
      hive.financeOwnerArchiveBox,
    ];

Future<void> _flushAll(HiveInitializer hive) async {
  for (final box in [
    ..._protectedBoxes(hive),
    hive.accountBox,
    hive.accountBalanceEventBox,
    hive.syncOutboxBox,
    hive.ledgerMutationBox,
  ]) {
    await box.flush();
  }
}
