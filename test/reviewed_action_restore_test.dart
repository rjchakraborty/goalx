import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/data/local/hive/adapters/account_adapter.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/finance_restore_journal.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';

// A bounded serialization fault, while every successful read/write remains Hive.
class _RestoreFaultAccountAdapter extends AccountAdapter {
  final failOnceForUuid = <String>{};
  final beforeWrite = <void Function(Account)>[];

  @override
  void write(BinaryWriter writer, Account obj) {
    for (final callback in beforeWrite) {
      callback(obj);
    }
    if (failOnceForUuid.remove(obj.uuid)) {
      throw StateError('Injected restore serialization failure');
    }
    super.write(writer, obj);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  const origin = ReviewedActionOrigin(
      ownerUid: 'owner',
      conversationId: 'conversation',
      messageStorageId: 'message');
  const action = ChatbotAction(
      type: ChatbotActionType.createAccount,
      payload: {'name': 'Saved', 'balance': 100});
  late Directory directory;
  late ReviewedActionReceiptStore store;
  final adapter = _RestoreFaultAccountAdapter();

  Account account(String uuid, double balance) => Account(
      uuid: uuid,
      name: uuid,
      accountType: AccountType.bankSavings.name,
      currentBalance: balance);

  setUpAll(() async {
    // Controlled auth/bootstrap and path-provider boundary; finance uses real Hive.
    FinanceOwnerGuard.enableUnitTestBypass();
    directory = await Directory.systemTemp.createTemp('goalx-receipt-restore-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    await HiveInitializer.instance.init();
    Hive.registerAdapter<Account>(adapter, override: true);
    final hive = HiveInitializer.instance;
    final guard = FinanceOwnerGuard.forTesting(
      currentAuthUid: () => origin.ownerUid,
      store: FinanceOwnerStore(
        stateBox: await Hive.openBox<Map>('receipt-owner'),
        archiveBox: await Hive.openBox<Map>('receipt-archive'),
        dataBoxes: [
          FinanceOwnerDataBox.fromBox('receipts', hive.reviewedActionReceiptBox)
        ],
      ),
    );
    await guard.initializeWithResolvedAuth(origin.ownerUid);
    store = ReviewedActionReceiptStore(
        box: hive.reviewedActionReceiptBox, ownerGuard: guard);
  });

  setUp(() async {
    adapter.beforeWrite.clear();
    await HiveInitializer.instance.reviewedActionReceiptBox.clear();
    await HiveInitializer.instance.ledgerMutationBox.clear();
    await DBHelper.mInstance.clearFinanceData();
    await DBHelper.mInstance.putAccount(account('original', 1234.567));
  });

  tearDownAll(() async {
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  Future<ReviewedActionReceipt> prepare() =>
      store.prepare(origin: origin, rawActionIndex: 2, action: action);

  test('successful restore retains terminal tombstone for committed proposal',
      () async {
    final receipt = await prepare();
    await store.recordOutcome(
        origin: origin,
        rawActionIndex: 2,
        payloadHash: receipt.payloadHash,
        state: ReviewedActionState.committed);
    expect(
        await DBHelper.mInstance
            .restoreBackupData([], [account('restored', 42.125)], []),
        isTrue);
    expect(await DBHelper.mInstance.getAccountByUuid('original'), isNull);
    expect(
        (await DBHelper.mInstance.getAccountByUuid('restored'))!.currentBalance,
        42.125);
    expect((await prepare()).state, ReviewedActionState.invalidated);
    await expectLater(
        store.recordOutcome(
            origin: origin,
            rawActionIndex: 2,
            payloadHash: receipt.payloadHash,
            state: ReviewedActionState.notApplied),
        throwsStateError);
  });

  test(
      'started proposal blocks restore and clear without losing original finance',
      () async {
    final receipt = await prepare();
    await store.savePlan(
        origin: origin,
        rawActionIndex: 2,
        payloadHash: receipt.payloadHash,
        mutationPlan: {'payload': action.payload});
    await store.beginAttempt(
        origin: origin, rawActionIndex: 2, payloadHash: receipt.payloadHash);
    expect(
        await DBHelper.mInstance
            .restoreBackupData([], [account('restored', 42)], []),
        isFalse);
    await expectLater(DBHelper.mInstance.clearFinanceData(), throwsStateError);
    expect(
        (await DBHelper.mInstance.getAccountByUuid('original'))!.currentBalance,
        1234.567);
    expect((await prepare()).state, ReviewedActionState.prepared);
    expect((await prepare()).attemptStarted, isTrue);
  });

  test('uncertain proposal blocks replacement and corrupt receipts fail closed',
      () async {
    final receipt = await prepare();
    await store.recordOutcome(
        origin: origin,
        rawActionIndex: 2,
        payloadHash: receipt.payloadHash,
        state: ReviewedActionState.uncertain);
    expect(
        await DBHelper.mInstance
            .restoreBackupData([], [account('restored', 42)], []),
        isFalse);
    await HiveInitializer.instance.reviewedActionReceiptBox.put(
        receipt.operationId, {...receipt.toMap(), 'payloadHash': 'corrupted'});
    expect(
        await DBHelper.mInstance
            .restoreBackupData([], [account('restored', 42)], []),
        isFalse);
    expect(
        (await DBHelper.mInstance.getAccountByUuid('original'))!.currentBalance,
        1234.567);
  });

  test('invalid backup leaves an unstarted proposal and finance unchanged',
      () async {
    await prepare();
    expect(
        await DBHelper.mInstance
            .restoreBackupData([], [account('invalid', -1)], []),
        isFalse);
    expect((await prepare()).state, ReviewedActionState.prepared);
    expect(
        (await DBHelper.mInstance.getAccountByUuid('original'))!.currentBalance,
        1234.567);
  });

  test('dataset replacement cannot nest inside an active reviewed action',
      () async {
    await store.runExclusive(origin, () async {
      await expectLater(
        Future<void>.sync(() =>
            ReviewedActionReceiptStore.runDatasetReplacement(
                HiveInitializer.instance.reviewedActionReceiptBox,
                () async {})),
        throwsStateError,
      );
    });
    expect(
        (await DBHelper.mInstance.getAccountByUuid('original'))!.currentBalance,
        1234.567);
  });

  test('write failure restores original finance, receipt state and outbox',
      () async {
    final receipt = await prepare();
    await store.recordOutcome(
        origin: origin,
        rawActionIndex: 2,
        payloadHash: receipt.payloadHash,
        state: ReviewedActionState.committed);
    final outbox = HiveInitializer.instance.syncOutboxBox;
    await outbox.put('old-intent', {'entity': 'account', 'uuid': 'original'});
    adapter.failOnceForUuid.add('fault-on-write');
    expect(
        await DBHelper.mInstance.restoreBackupData(
            [], [account('fault-on-write', 42)], [],
            authoritativeRestoreUserId: origin.ownerUid),
        isFalse);
    expect(
        (await DBHelper.mInstance.getAccountByUuid('original'))!.currentBalance,
        1234.567);
    expect(await DBHelper.mInstance.getAccountByUuid('fault-on-write'), isNull);
    expect((await prepare()).state, ReviewedActionState.committed);
    expect(outbox.keys, ['old-intent']);
    expect(outbox.get('old-intent'), {'entity': 'account', 'uuid': 'original'});
  });

  test('restore persists a complete rollback journal before replacement writes',
      () async {
    final outbox = HiveInitializer.instance.syncOutboxBox;
    await outbox.put('old-intent', {'entity': 'account', 'uuid': 'original'});
    Map? observed;
    adapter.beforeWrite.add((value) {
      if (value.uuid == 'fault-on-write') {
        observed = outbox.get('__finance_restore_journal__');
      }
    });
    adapter.failOnceForUuid.add('fault-on-write');
    expect(
        await DBHelper.mInstance.restoreBackupData(
            [], [account('fault-on-write', 42)], [],
            authoritativeRestoreUserId: origin.ownerUid),
        isFalse);
    expect(observed, isNotNull,
        reason: 'An in-memory rollback cannot recover a terminated process.');
    expect(observed!['version'], 1);
    expect((observed!['before'] as Map).length, 7);
    expect(outbox.keys, ['old-intent']);
  });

  test('reopened interrupted restore recovers exact keys before a DB read',
      () async {
    final hive = HiveInitializer.instance;
    final originalKey = hive.accountBox.keys.single;
    final originalId = hive.accountBox.get(originalKey)!.id;
    final outbox = hive.syncOutboxBox;
    await outbox.clear();
    await outbox.put('retained', {'entity': 'account', 'uuid': 'original'});
    final receipt = await prepare();
    await store.recordOutcome(
        origin: origin,
        rawActionIndex: 2,
        payloadHash: receipt.payloadHash,
        state: ReviewedActionState.committed);
    final receiptBefore = Map.from(hive.reviewedActionReceiptBox.values.single);
    Map? journal;
    await expectLater(FinanceRestoreJournal.replace<void>(() async {
      journal = outbox.get(FinanceRestoreJournal.key);
      throw StateError('Stop before replacement');
    }), throwsStateError);

    // Persist and reopen the actual typed record, rather than a JSON mock.
    var transport = await Hive.openBox<Map>('restore-reopen-proof');
    await transport.put('journal', journal!);
    await transport.flush();
    await transport.close();
    transport = await Hive.openBox<Map>('restore-reopen-proof');
    final reopened = transport.get('journal')!;
    await hive.accountBox.clear();
    await hive.accountBox.put(991, account('partial', 9)..id = 991);
    await hive.reviewedActionReceiptBox.clear();
    await outbox.clear();
    await outbox
        .put('partial-upload', {'entity': 'account', 'uuid': 'partial'});
    await outbox.put(FinanceRestoreJournal.key, reopened);
    await outbox.flush();
    expect(
        (await DBHelper.mInstance.getAccountByUuid('original'))!.currentBalance,
        1234.567);
    expect(hive.accountBox.keys, [originalKey]);
    expect(hive.accountBox.get(originalKey)!.id, originalId);
    expect(await DBHelper.mInstance.getAccountByUuid('partial'), isNull);
    expect(outbox.toMap(), {
      'retained': {'entity': 'account', 'uuid': 'original'}
    });
    expect(hive.reviewedActionReceiptBox.values.single, receiptBefore);
    await FinanceRestoreJournal.recover();
    expect(hive.accountBox.keys, [originalKey]);
    await transport.deleteFromDisk();
  });

  test('a rollback write failure retains the durable journal for the next read',
      () async {
    final hive = HiveInitializer.instance;
    final originalKey = hive.accountBox.keys.single;
    Map? journal;
    await expectLater(FinanceRestoreJournal.replace<void>(() async {
      journal = hive.syncOutboxBox.get(FinanceRestoreJournal.key);
      throw StateError('Interrupted replacement');
    }), throwsStateError);
    await hive.accountBox.clear();
    await hive.accountBox.put(991, account('partial', 9)..id = 991);
    await hive.syncOutboxBox.put(FinanceRestoreJournal.key, journal!);
    await hive.syncOutboxBox.flush();
    adapter.failOnceForUuid.add('original');
    await expectLater(DBHelper.mInstance.getAllAccounts(), throwsStateError);
    expect(hive.syncOutboxBox.containsKey(FinanceRestoreJournal.key), isTrue);
    expect(
        (await DBHelper.mInstance.getAccountByUuid('original'))!.currentBalance,
        1234.567);
    expect(hive.accountBox.keys, [originalKey]);
    expect(hive.syncOutboxBox.containsKey(FinanceRestoreJournal.key), isFalse);
  });

  test('replacement input cannot mutate the rollback pre-image local IDs',
      () async {
    final hive = HiveInitializer.instance;
    final originalKey = hive.accountBox.keys.single;
    final original = hive.accountBox.get(originalKey)!;
    final originalId = original.id;
    adapter.failOnceForUuid.add('fault-on-write');
    expect(
        await DBHelper.mInstance.restoreBackupData(
            [], [original, account('fault-on-write', 42)], []),
        isFalse);
    expect(hive.accountBox.keys, [originalKey]);
    expect(hive.accountBox.get(originalKey)!.id, originalId);
    expect(original.id, originalId);
    expect(hive.accountBox.get(originalKey)!.currentBalance, 1234.567);
  });

  test('malformed or foreign restore journal fails before changing live boxes',
      () async {
    final hive = HiveInitializer.instance;
    for (final journal in [
      {'version': 1, 'ownerUid': null, 'before': <String, dynamic>{}},
      {
        'version': 1,
        'ownerUid': 'different-owner',
        'before': <String, dynamic>{}
      },
    ]) {
      await hive.syncOutboxBox.put(FinanceRestoreJournal.key, journal);
      try {
        await expectLater(
            DBHelper.mInstance.getAllAccounts(), throwsStateError);
        expect(hive.accountBox.values.single.uuid, 'original');
        expect(hive.accountBox.values.single.currentBalance, 1234.567);
        expect(
            hive.syncOutboxBox.containsKey(FinanceRestoreJournal.key), isTrue);
      } finally {
        await hive.syncOutboxBox.delete(FinanceRestoreJournal.key);
      }
    }
  });

  test('restore waits for an active action before invalidating its outcome',
      () async {
    final entered = Completer<void>();
    final finish = Completer<void>();
    final activeAction = store.runExclusive(origin, () async {
      final receipt = await prepare();
      entered.complete();
      await finish.future;
      await store.recordOutcome(
          origin: origin,
          rawActionIndex: 2,
          payloadHash: receipt.payloadHash,
          state: ReviewedActionState.committed);
    });
    await entered.future;
    var replacementFinished = false;
    final restore = DBHelper.mInstance
        .restoreBackupData([], [account('restored', 42.125)], []).then((value) {
      replacementFinished = true;
      return value;
    });
    await Future<void>.delayed(Duration.zero);
    expect(replacementFinished, isFalse);
    var readFinished = false;
    final queuedRead = DBHelper.mInstance.getAccountByUuid('original').then((value) {
      readFinished = true;
      return value;
    });
    await Future<void>.delayed(Duration.zero);
    expect(readFinished, isFalse);
    finish.complete();
    await activeAction;
    expect(await restore, isTrue);
    expect(await queuedRead, isNull);
    expect((await prepare()).state, ReviewedActionState.invalidated);
    expect(
        (await DBHelper.mInstance.getAccountByUuid('restored'))!.currentBalance,
        42.125);
  });
}
