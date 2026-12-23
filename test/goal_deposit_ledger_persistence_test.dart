import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/data/local/hive/data_sources/transaction_local_data_source.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:goal_x/services/financial_sync_operation.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:hive/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  final db = DBHelper.mInstance;
  late Directory directory;
  late Account account;
  late SavingsGoal goal;

  setUpAll(() async {
    FinanceOwnerGuard.enableUnitTestBypass();
    directory = await Directory.systemTemp.createTemp('goal_deposit_ledger_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
  });
  setUp(() async {
    Get.reset();
    await db.clearFinanceData();
    account = Account(
        uuid: 'sbi',
        name: 'SBI',
        accountType: 'mutualFund',
        currentBalance: 45);
    goal = SavingsGoal(
        uuid: 'car',
        title: 'Car',
        type: 'custom',
        priority: 'medium',
        targetAmount: 1000000,
        targetDate: DateTime(2030));
    await db.putAccount(account);
    await db.putGoal(goal);
  });
  tearDown(Get.reset);
  tearDownAll(() async {
    await db.clearFinanceData();
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  Future<LedgerResult> record(double amount, TransactionType type,
          {Account? into, SavingsGoal? toward}) =>
      LedgerService().record(
          account: into ?? account,
          goalUuid: (toward ?? goal).uuid,
          amount: amount,
          type: type,
          date: DateTime(2026, 10, 17));
  Future<double> balance() async =>
      (await db.getAccountByUuid(account.uuid))!.currentBalance;
  Future<double> progress() async => LedgerMath.goalProgress(
      (await db.getAllTransactionsForGoalUuid(goal.uuid))
          .map((tx) => (type: tx.type, amount: tx.amount)));

  test('45 plus first 20K installment persists 20045 and 20K goal savings',
      () async {
    final saved = await record(20000, TransactionType.credit);
    expect(saved.isSuccess, isTrue, reason: saved.error);
    expect(await balance(), 20045);
    expect(await progress(), 20000);
    final persisted = (await db.getTransactionByUuid(saved.transaction!.uuid))!;
    expect(persisted.schemaVersion, 4);
    expect(AccountTransaction.fromJson(persisted.toJson()).schemaVersion, 4);
    expect(persisted.accountUuid, account.uuid);
    expect(persisted.goalUuid, goal.uuid);

    final withdrawn = await record(5000, TransactionType.debit);
    expect(withdrawn.isSuccess, isTrue, reason: withdrawn.error);
    expect(await balance(), 15045);
    expect(await progress(), 15000);
    expect((await LedgerService().delete(withdrawn.transaction!)).isSuccess,
        isTrue);
    expect(await balance(), 20045);
    expect((await LedgerService().delete(withdrawn.transaction!)).isSuccess,
        isFalse);
    expect(await balance(), 20045);
    expect(
        (await LedgerService().delete(saved.transaction!)).isSuccess, isTrue);
    expect(await balance(), 45);
    expect(await progress(), 0);
    expect(await db.getLedgerMutations(), isEmpty);
  });

  test(
      'financial intent retains before-images on disk and replay has one queue entry',
      () async {
    final saved = await record(100.25, TransactionType.credit);
    expect(saved.isSuccess, isTrue, reason: saved.error);
    final box = HiveInitializer.instance.syncOutboxBox;
    final intent = Map<String, dynamic>.from(box.values.singleWhere((entry) =>
        FinancialSyncOperation.isOperation(entry) &&
        entry['afterTransaction']['uuid'] == saved.transaction!.uuid));
    expect(intent['accountBefore']['currentBalance'], 45);
    expect(intent['accountAfter']['currentBalance'], 145.25);
    expect(intent['beforeTransaction'], isNull);
    await box.flush();
    const copyName = 'durable_financial_intent_copy';
    await File(box.path!).copy('${directory.path}/$copyName.hive');
    final reopened = await Hive.openBox<Map>(copyName);
    final persisted = reopened.get('operation:${intent['operationId']}');
    expect(FinancialSyncOperation.same(persisted, intent), isTrue);
    await reopened.close();
    final count = box.length;
    await SyncOutboxService().ensureFinancialOperation(intent);
    expect(box.length, count);
    expect(await db.getLedgerMutations(), isEmpty);
  });

  for (final committed in [false, true]) {
    test(
        'account journal interrupted committed=$committed recovers exact balance and audit',
        () async {
      final before = account.toJson();
      final after = {...before, 'currentBalance': 500.0};
      await db.putAccount(Account.fromJson(after), bumpTimestamp: false);
      final operationId = 'account-recovery-$committed';
      await db.putLedgerMutation({
        'kind': 'account',
        'phase': committed ? 'committed' : 'prepared',
        'operationId': operationId,
        'userId': null,
        'accountUuid': account.uuid,
        'beforeAccount': before,
        'afterAccount': after,
        'beforeTransaction': null,
        'afterTransaction': null,
      });
      await LedgerService().recoverPendingMutations();
      expect(await balance(), committed ? 500 : 45);
      final intent =
          HiveInitializer.instance.syncOutboxBox.get('operation:$operationId');
      expect(intent != null, committed);
      final events = await db.getAccountBalanceEvents();
      expect(events.where((e) => e['uuid'] == operationId).length,
          committed ? 1 : 0);
      expect(await db.getLedgerMutations(), isEmpty);
    });
  }

  test('long-lived ledger recovers a journal discovered after empty recovery',
      () async {
    final ledger = LedgerService();
    final beforeOutbox = HiveInitializer.instance.syncOutboxBox.toMap();
    await ledger.recoverPendingMutations();
    final before = account.toJson();
    final after = {...before, 'currentBalance': 500.0};
    await db.putAccount(Account.fromJson(after), bumpTimestamp: false);
    await db.putLedgerMutation({
      'kind': 'account',
      'phase': 'prepared',
      'operationId': 'later-owner-journal',
      'userId': null,
      'accountUuid': account.uuid,
      'beforeAccount': before,
      'afterAccount': after,
      'beforeTransaction': null,
      'afterTransaction': null,
    });
    await db.flushLedgerRecords();
    await HiveInitializer.instance.ledgerMutationBox.flush();

    try {
      await ledger.recoverPendingMutations();
      expect(await balance(), 45);
      expect(await db.getLedgerMutations(), isEmpty);
      expect(HiveInitializer.instance.syncOutboxBox.toMap(), beforeOutbox);
    } finally {
      // Dispose only this fault fixture even when the recovery assertion fails.
      await HiveInitializer.instance.ledgerMutationBox.clear();
    }
  });

  test('separate ledger callers serialize planning and preserve both credits',
      () async {
    final results = await Future.wait([
      record(2, TransactionType.credit),
      record(3, TransactionType.credit),
    ]);
    expect(results.every((result) => result.isSuccess), isTrue);
    expect(await balance(), 50);
    expect(await progress(), 5);
  });

  test('repeated submission to one ledger instance is rejected while saving',
      () async {
    final ledger = LedgerService();
    final first = ledger.record(
        account: account,
        goalUuid: goal.uuid,
        amount: 2,
        date: DateTime.utc(2026),
        type: TransactionType.credit);
    final repeated = await ledger.record(
        account: account,
        goalUuid: goal.uuid,
        amount: 2,
        date: DateTime.utc(2026),
        type: TransactionType.credit);
    expect(repeated.isSuccess, isFalse);
    expect((await first).isSuccess, isTrue);
    expect(await balance(), 47);
    expect(await progress(), 2);
  });

  test('edit uses persisted preimage and delete reverses the edited deposit',
      () async {
    final saved = (await record(20000, TransactionType.credit)).transaction!;
    final edited = await LedgerService().update(
        oldTransaction: saved,
        newAmount: 25000,
        newType: 'credit',
        newDate: saved.date);
    expect(edited.isSuccess, isTrue, reason: edited.error);
    expect(await balance(), 25045);
    expect(await progress(), 25000);
    expect((await LedgerService().delete(saved)).isSuccess, isTrue);
    expect(await balance(), 45);
  });

  test('monthly installments accumulate and a type edit reverses exactly once',
      () async {
    await record(10000, TransactionType.credit);
    final second = (await record(20000, TransactionType.credit)).transaction!;
    expect(await balance(), 30045);
    expect(await progress(), 30000);
    final edit = await LedgerService().update(
        oldTransaction: second,
        newAmount: 5000,
        newType: 'debit',
        newDate: second.date);
    expect(edit.isSuccess, isTrue, reason: edit.error);
    expect(await balance(), 5045);
    expect(await progress(), 5000);
    expect((await LedgerService().delete(edit.transaction!)).isSuccess, isTrue);
    expect(await balance(), 10045);
    expect(await progress(), 10000);
  });

  test('decimal remainder can be withdrawn exactly', () async {
    expect((await record(0.30, TransactionType.credit)).isSuccess, isTrue);
    expect((await record(0.10, TransactionType.debit)).isSuccess, isTrue);
    final remainder = await record(0.20, TransactionType.debit);
    expect(remainder.isSuccess, isTrue, reason: remainder.error);
    expect(await balance(), 45);
    expect(await progress(), 0);
  });

  test('withdrawal cannot use another account or another goal savings',
      () async {
    expect((await record(20000, TransactionType.credit)).isSuccess, isTrue);
    final other = Account(
        uuid: 'other',
        name: 'Bank',
        accountType: 'bankSavings',
        currentBalance: 50000);
    await db.putAccount(other);
    final crossAccount = await record(1000, TransactionType.debit, into: other);
    expect(crossAccount.isSuccess, isFalse);
    expect(crossAccount.error, contains('in this account'));
    expect((await record(20001, TransactionType.debit)).isSuccess, isFalse);
    final second = SavingsGoal(
        uuid: 'holiday',
        title: 'Holiday',
        type: 'custom',
        priority: 'medium',
        targetAmount: 100000,
        targetDate: DateTime(2030));
    await db.putGoal(second);
    expect((await record(1, TransactionType.debit, toward: second)).isSuccess,
        isFalse);
    expect(await balance(), 20045);
    expect(await progress(), 20000);
  });

  test('withdrawal also respects account balance after manual reconciliation',
      () async {
    await record(20000, TransactionType.credit);
    final reconciled = (await db.getAccountByUuid(account.uuid))!
      ..currentBalance = 50;
    await db.putAccount(reconciled);
    expect((await record(100, TransactionType.debit)).isSuccess, isFalse);
    expect(await balance(), 50);
  });

  test('edit or delete cannot erase savings already withdrawn', () async {
    final saved = (await record(20000, TransactionType.credit)).transaction!;
    await record(15000, TransactionType.debit);
    final edit = await LedgerService().update(
        oldTransaction: saved,
        newAmount: 10000,
        newType: 'credit',
        newDate: saved.date);
    expect(edit.isSuccess, isFalse);
    expect((await LedgerService().delete(saved)).isSuccess, isFalse);
    expect(await balance(), 5045);
    expect(await progress(), 5000);
  });

  test('legacy allocation edit and delete preserve historical account effects',
      () async {
    account.currentBalance = 900;
    await db.putAccount(account);
    final legacy = AccountTransaction(
        accountId: account.id,
        accountUuid: account.uuid,
        goalUuid: goal.uuid,
        amount: 100,
        type: 'credit',
        date: DateTime(2026),
        schemaVersion: 3);
    await db.putTransaction(legacy);
    final edit = await LedgerService().update(
        oldTransaction: legacy,
        newAmount: 200,
        newType: 'credit',
        newDate: legacy.date);
    expect(edit.isSuccess, isTrue, reason: edit.error);
    expect(edit.transaction!.schemaVersion, 3);
    expect(await balance(), 800);
    expect((await LedgerService().delete(edit.transaction!)).isSuccess, isTrue);
    expect(await balance(), 1000);
    final legacyJson = legacy.toJson()..remove('schemaVersion');
    expect(AccountTransaction.fromJson(legacyJson).schemaVersion, 1);
  });

  test('Hive close and reopen retains new and legacy ledger versions',
      () async {
    final deposit = (await record(20000, TransactionType.credit)).transaction!;
    final legacy = AccountTransaction(
        accountId: account.id,
        accountUuid: account.uuid,
        goalUuid: goal.uuid,
        amount: 100,
        type: 'credit',
        date: DateTime(2026),
        schemaVersion: 3);
    var box = await Hive.openBox<AccountTransaction>('version_restart');
    var source = TransactionLocalDataSource(box);
    await source.upsert(deposit);
    await source.upsert(legacy);
    await box.close();
    box = await Hive.openBox<AccountTransaction>('version_restart');
    source = TransactionLocalDataSource(box);
    expect((await source.getByUuid(deposit.uuid))!.schemaVersion, 4);
    expect((await source.getByUuid(legacy.uuid))!.schemaVersion, 3);
    expect((await source.getByUuid(deposit.uuid))!.amount, 20000);
    await box.deleteFromDisk();
  });
}
