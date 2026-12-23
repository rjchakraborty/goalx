import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/firebase_options.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:goal_x/services/financial_sync_operation.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:uuid/uuid.dart';

/// Controlled setup for the existing isolated financial QA owner, not E2E proof.
/// First preserve a stopped-device snapshot. Run with `flutter test
/// --no-uninstall`, FINANCE_QA_ALLOW_LEGACY_SEED=true and
/// FINANCE_QA_REVIEW_CASE=cloud|device. Never reset or uninstall the QA app.
/// Leaves one old-format intent for the NORMAL app's explicit review UI.
/// Does not start app controllers, sync, request AI, or resolve the intent.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const allowSeed = bool.fromEnvironment('FINANCE_QA_ALLOW_LEGACY_SEED');
  const reviewCase = String.fromEnvironment('FINANCE_QA_REVIEW_CASE');
  const expectedOwnerHash = '247765379b9e';
  const server = GetOptions(source: Source.server);

  testWidgets('seed one existing-owner legacy intent without changing finance',
      (tester) async {
    expect(allowSeed, isTrue,
        reason:
            'Explicit isolated QA fixture write authorization is required.');
    expect(const ['cloud', 'device'], contains(reviewCase),
        reason: 'Choose the exact later native review scenario.');
    expect(Platform.isIOS || Platform.isAndroid, isTrue);
    await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform);
    expect(Firebase.app().options.projectId,
        DefaultFirebaseOptions.currentPlatform.projectId);
    final auth = FirebaseAuth.instance;
    final user = await auth.authStateChanges().first;
    expect(user, isNotNull);
    expect(user!.isAnonymous, isFalse);
    final uid = user.uid;
    expect(sha256.convert(utf8.encode(uid)).toString().substring(0, 12),
        expectedOwnerHash,
        reason:
            'Only the existing isolated F4 financial QA account is allowed.');
    await FirebaseAppCheckService.activate();
    expect(FirebaseAppCheckService.isActivated, isTrue);
    final attestation = await FirebaseAppCheck.instance.getToken();
    expect(attestation?.isNotEmpty, isTrue,
        reason: 'Real configured app attestation is required.');
    final firestore = FirebaseFirestore.instance;
    // FlutterFire leaves these nullable settings unset for the native SDK's
    // production defaults. Explicit emulator/custom hosts or disabled TLS are
    // never permitted for this real-project QA fixture.
    expect(firestore.settings.host,
        anyOf(isNull, equals('firestore.googleapis.com')));
    expect(firestore.settings.sslEnabled, isNot(false));
    final userRoot = firestore.collection('users').doc(uid);
    final controlRef = userRoot.collection('finance_state').doc('current');
    final controlBefore = (await controlRef.get(server)).data();
    expect(controlBefore, isNotNull);
    expect(controlBefore!['version'], 1);
    expect(controlBefore['phase'], 'ready');
    expect(controlBefore['stagingGeneration'], isNull);
    final generation = controlBefore['activeGeneration'];
    expect(generation, isA<String>());
    expect(
        RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
            .hasMatch(generation as String),
        isTrue,
        reason:
            'This fixture requires an already verified generation cutover.');
    final financeRoot =
        userRoot.collection('finance_generations').doc(generation);
    final manifestBefore = (await financeRoot.get(server)).data();
    expect(manifestBefore?['ownerUid'], uid);
    expect(manifestBefore?['state'], 'sealed');

    Future<Map<String, Map<String, Map<String, dynamic>>>>
        readCloudFinance() async {
      final result = <String, Map<String, Map<String, dynamic>>>{};
      for (final collection in SyncOutboxContract.restoreCollections) {
        final snapshot = await financeRoot.collection(collection).get(server);
        result[collection] = {
          for (final document in snapshot.docs) document.id: document.data(),
        };
      }
      return result;
    }

    final cloudBefore = await readCloudFinance();
    expect(cloudBefore['accounts'], hasLength(2));
    expect(cloudBefore['savings_goals'], hasLength(1));
    expect(cloudBefore['transactions'], hasLength(4));

    final hive = HiveInitializer.instance;
    await hive.init();
    final ownerState = hive.financeOwnerStateBox.get('state');
    expect(ownerState?['phase'], 'active');
    expect(ownerState?['ownerUid'], uid);
    expect(ownerState?['snapshotId'], isNull);
    expect(ownerState?['clearStarted'], isFalse);
    expect(hive.financeOwnerStateBox.get('cloudDataset:$uid')?['generation'],
        generation);
    expect(hive.accountBox.length, 2);
    expect(hive.goalBox.length, 1);
    expect(hive.transactionBox.length, 4);
    expect(hive.ledgerMutationBox.isEmpty, isTrue);
    expect(hive.syncOutboxBox.isEmpty, isTrue,
        reason: 'Never append this setup to real pending finance or restore.');
    final transactions = hive.transactionBox.values
        .where((item) => item.deletedAt == null)
        .toList()
      ..sort((a, b) => a.uuid.compareTo(b.uuid));
    expect(transactions, isNotEmpty);
    final target = transactions.first;
    expect(target.amount, greaterThan(0));
    expect(const ['credit', 'debit'], contains(target.type));
    expect(
        hive.accountBox.values.where((item) => item.uuid == target.accountUuid),
        hasLength(1));
    expect(hive.goalBox.values.where((item) => item.uuid == target.goalUuid),
        hasLength(1));
    expect(cloudBefore['transactions']![target.uuid], isNotNull);
    expect(cloudBefore['transactions']![target.uuid]!['accountUuid'],
        target.accountUuid);
    expect(cloudBefore['transactions']![target.uuid]!['goalUuid'],
        target.goalUuid);

    final protectedBoxes = <BoxBase<dynamic>>[
      hive.goalBox,
      hive.accountBox,
      hive.transactionBox,
      hive.userProfileBox,
      hive.conversationBox,
      hive.ledgerMutationBox,
      hive.accountBalanceEventBox,
      hive.goalOccurrenceBox,
      hive.reviewedActionReceiptBox,
      hive.financeOwnerStateBox,
      hive.financeOwnerArchiveBox,
    ];
    final beforeFiles = <String, List<int>>{};
    for (final box in protectedBoxes) {
      await box.flush();
      expect(box.path, isNotNull);
      beforeFiles[box.name] = await File(box.path!).readAsBytes();
    }
    await hive.syncOutboxBox.flush();
    expect((await controlRef.get(server)).data(), controlBefore);
    expect(auth.currentUser?.uid, uid);
    expect(auth.currentUser?.isAnonymous, isFalse);
    expect(hive.syncOutboxBox.isEmpty, isTrue);
    expect(hive.ledgerMutationBox.isEmpty, isTrue);

    final operationId = const Uuid().v4();
    final marker = <String, dynamic>{
      'entity': 'transaction',
      'uuid': target.uuid,
      'operationId': operationId,
      'createdAt': DateTime.now().toIso8601String(),
    };
    expect(FinancialSyncOperation.isOperation(marker), isFalse);
    expect(FinancialSyncOperation.isBootstrap(marker), isFalse);
    expect(marker.containsKey('version'), isFalse);
    expect(marker.containsKey('accountBefore'), isFalse);
    expect(marker.containsKey('accountAfter'), isFalse);
    await hive.syncOutboxBox.put('operation:$operationId', marker);
    await hive.syncOutboxBox.flush();

    expect(hive.syncOutboxBox.length, 1);
    expect(hive.syncOutboxBox.keys.single, 'operation:$operationId');
    expect(hive.syncOutboxBox.values.single, marker);
    for (final box in protectedBoxes) {
      await box.flush();
      expect(await File(box.path!).readAsBytes(), beforeFiles[box.name],
          reason: 'No changes are permitted in protected store ${box.name}.');
    }
    expect(await readCloudFinance(), cloudBefore);
    expect((await controlRef.get(server)).data(), controlBefore);
    expect((await financeRoot.get(server)).data(), manifestBefore);
    expect(auth.currentUser?.uid, uid);
    expect(hive.syncOutboxBox.values.single, marker);
    // Intentionally retain the marker. Only the normal app's explicit
    // Cancel/cloud/device review flow may resolve it in the native QA journey.
    // No private UID, record values or attestation bytes enter test output.
    // ignore: avoid_print
    print('LEGACY_FINANCE_SEED_READY case=$reviewCase '
        'accounts=2 goals=1 transactions=4 legacyMarkers=1');
  });
}
