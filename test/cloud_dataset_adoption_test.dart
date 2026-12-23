import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/services/cloud_dataset_adoption.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/finance_restore_journal.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';
import 'package:hive/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  const owner = 'adoption-owner';
  const stateKey = 'cloudDataset:$owner';
  late Directory directory;
  late FinanceOwnerGuard guard;
  final hive = HiveInitializer.instance;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('cloud-adoption-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    await hive.init();
    guard = FinanceOwnerGuard.forTesting(
      store: await FinanceOwnerStore.fromHiveInitializer(),
      currentAuthUid: () => owner,
    );
    await guard.initializeWithResolvedAuth(owner);
  });

  setUp(() async {
    await hive.accountBox.clear();
    await hive.syncOutboxBox.clear();
    await hive.reviewedActionReceiptBox.clear();
    await hive.financeOwnerArchiveBox.clear();
    await hive.financeOwnerStateBox.delete(stateKey);
    await hive.accountBox.put(
        73,
        Account(
          uuid: 'old-account',
          name: 'Original',
          accountType: AccountType.bankSavings.name,
          currentBalance: 100.25,
        )..id = 73);
    await hive.syncOutboxBox.put('pending-credit', {
      'entity': 'transaction',
      'uuid': 'unsynced-credit',
      'amount': 3.25,
    });
    await hive.financeOwnerStateBox
        .put('unrelated-owner-metadata', {'keep': true});
  });

  tearDownAll(() async {
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  test(
      'archives complete owner dataset and pending operations without purging older archives',
      () async {
    final first = await guard.archiveForCloudDatasetChange(owner);
    final second = await guard.archiveForCloudDatasetChange(owner);
    expect(first, isNot(second));
    guard.assertCloudDatasetArchive(owner, first);
    guard.assertCloudDatasetArchive(owner, second);
    final archive = hive.financeOwnerArchiveBox;
    expect(archive.get('$first:manifest')!['ownerUid'], owner);
    final outbox =
        archive.get('$first:${HiveBoxNames.syncOutbox}')!['rows'] as List;
    expect(outbox.single['key'], 'pending-credit');
    expect(outbox.single['value']['amount'], 3.25);
    expect(hive.syncOutboxBox.keys, ['pending-credit']);
    expect(hive.accountBox.keys, [73]);
    final reopenedGuard = FinanceOwnerGuard.forTesting(
      store: await FinanceOwnerStore.fromHiveInitializer(),
      currentAuthUid: () => owner,
    );
    await reopenedGuard.initializeWithResolvedAuth(owner);
    reopenedGuard.assertCloudDatasetArchive(owner, first);
    reopenedGuard.assertCloudDatasetArchive(owner, second);
  });

  test('foreign owner cannot archive or claim another archive', () async {
    final archiveId = await guard.archiveForCloudDatasetChange(owner);
    await expectLater(
        guard.archiveForCloudDatasetChange('foreign'), throwsStateError);
    expect(() => guard.assertCloudDatasetArchive('foreign', archiveId),
        throwsStateError);
    expect(() => guard.assertCloudDatasetArchive(owner, 'missing'),
        throwsStateError);
    expect(hive.accountBox.keys, [73]);
  });

  for (final previous in [
    null,
    {'generation': 'old', 'archiveId': 'earlier'}
  ]) {
    test('rollback restores exact prior dataset marker $previous and outbox',
        () async {
      if (previous != null) {
        await hive.financeOwnerStateBox.put(stateKey, previous);
      }
      await expectLater(
          FinanceRestoreJournal.replace<void>(() async {
            await hive.accountBox.clear();
            await hive.financeOwnerStateBox
                .put(stateKey, {'generation': 'partial'});
            await hive.syncOutboxBox.delete('pending-credit');
            throw StateError('Interrupted after metadata write');
          }, datasetStateKey: stateKey, ownerGuard: guard),
          throwsStateError);
      expect(hive.financeOwnerStateBox.get(stateKey), previous);
      expect(hive.financeOwnerStateBox.get('unrelated-owner-metadata'),
          {'keep': true});
      expect(hive.accountBox.keys, [73]);
      expect(hive.accountBox.get(73)!.currentBalance, 100.25);
      expect(hive.syncOutboxBox.keys, ['pending-credit']);
    });
  }

  test(
      'reopened durable beforeimage recovers metadata before acknowledging old outbox',
      () async {
    final old = {'generation': 'old', 'archiveId': 'old-archive'};
    await hive.financeOwnerStateBox.put(stateKey, old);
    Map? record;
    await expectLater(
        FinanceRestoreJournal.replace<void>(() async {
          record = hive.syncOutboxBox.get(FinanceRestoreJournal.key);
          throw StateError('Capture complete beforeimage');
        }, datasetStateKey: stateKey, ownerGuard: guard),
        throwsStateError);
    // Reopen the actual adapter-backed journal from disk, then model the
    // durable partial state left by termination before journal acknowledgement.
    var transport = await Hive.openBox<Map>('dataset-journal-reopen');
    await transport.put('record', record!);
    await transport.flush();
    await transport.close();
    transport = await Hive.openBox<Map>('dataset-journal-reopen');
    await hive.accountBox.clear();
    await hive.financeOwnerStateBox.put(stateKey, {'generation': 'new'});
    await hive.syncOutboxBox.clear();
    await hive.syncOutboxBox
        .put(FinanceRestoreJournal.key, transport.get('record')!);
    await hive.syncOutboxBox.flush();
    await FinanceRestoreJournal.recover(ownerGuard: guard);
    expect(hive.accountBox.keys, [73]);
    expect(hive.financeOwnerStateBox.get(stateKey), old);
    expect(hive.syncOutboxBox.keys, ['pending-credit']);
    await FinanceRestoreJournal.recover(ownerGuard: guard);
    expect(hive.accountBox.get(73)!.currentBalance, 100.25);
    await transport.deleteFromDisk();
  });

  test('foreign metadata target fails before invoking replacement', () async {
    var entered = false;
    await expectLater(
        FinanceRestoreJournal.replace<void>(() async {
          entered = true;
        }, datasetStateKey: 'cloudDataset:foreign', ownerGuard: guard),
        throwsStateError);
    expect(entered, isFalse);
    expect(hive.syncOutboxBox.containsKey(FinanceRestoreJournal.key), isFalse);
  });

  test(
      'signed-in restore rotates account generation to frozen restore identity',
      () async {
    // Only DB bootstrap is controlled here. Archival tests above use a real
    // initialized owner and never use this singleton bypass as archive proof.
    FinanceOwnerGuard.enableUnitTestBypass();
    expect(
        await DBHelper.mInstance.restoreBackupData([], [
          Account(
              uuid: 'restored-a',
              name: 'A',
              accountType: AccountType.bankSavings.name,
              currentBalance: 20,
              syncGeneration: 'old-a'),
          Account(
              uuid: 'restored-b',
              name: 'B',
              accountType: AccountType.bankSavings.name,
              currentBalance: 30,
              syncGeneration: 'old-b'),
        ], [], authoritativeRestoreUserId: owner),
        isTrue);
    final marker = hive.syncOutboxBox.values.single;
    expect(marker['restoreId'], isA<String>());
    expect(hive.accountBox.values.map((item) => item.syncGeneration).toSet(),
        {marker['restoreId']});
    final snapshot =
        SyncOutboxContract.authoritativeRestoreSnapshot(marker, owner);
    expect(snapshot['accounts']!.map((item) => item['syncGeneration']).toSet(),
        {marker['restoreId']});
    expect(hive.syncOutboxBox.containsKey('pending-credit'), isFalse);
  });

  test('cloud adoption cannot also request an authoritative upload', () async {
    FinanceOwnerGuard.enableUnitTestBypass();
    expect(
        await DBHelper.mInstance.restoreBackupData([], [], [],
            authoritativeRestoreUserId: owner,
            cloudAdoption: const CloudDatasetAdoption(
                ownerUid: owner, generation: 'new', archiveId: 'archive')),
        isFalse);
    expect(hive.accountBox.keys, [73]);
    expect(hive.syncOutboxBox.keys, ['pending-credit']);
  });

  test('malformed recovery metadata fails before clearing financial data',
      () async {
    Map? record;
    await expectLater(
        FinanceRestoreJournal.replace<void>(() async {
          record = hive.syncOutboxBox.get(FinanceRestoreJournal.key);
          throw StateError('Capture');
        }, datasetStateKey: stateKey, ownerGuard: guard),
        throwsStateError);
    await hive.syncOutboxBox.put(FinanceRestoreJournal.key, {
      ...record!,
      'datasetState': {'key': 'cloudDataset:foreign', 'before': null},
    });
    await expectLater(
        FinanceRestoreJournal.recover(ownerGuard: guard), throwsStateError);
    expect(hive.accountBox.keys, [73]);
    expect(hive.syncOutboxBox.containsKey(FinanceRestoreJournal.key), isTrue);
    await hive.syncOutboxBox.delete(FinanceRestoreJournal.key);
  });

  test('successful replacement flushes metadata with the new dataset',
      () async {
    const adoption = CloudDatasetAdoption(
        ownerUid: owner, generation: 'new', archiveId: 'verified');
    await FinanceRestoreJournal.replace<void>(() async {
      await hive.accountBox.clear();
      await hive.financeOwnerStateBox
          .put(adoption.stateKey, adoption.toState());
      await hive.syncOutboxBox.delete('pending-credit');
    }, datasetStateKey: adoption.stateKey, ownerGuard: guard);
    expect(hive.financeOwnerStateBox.get(stateKey), adoption.toState());
    expect(hive.syncOutboxBox.isEmpty, isTrue);
    expect(hive.accountBox.isEmpty, isTrue);
  });
}
