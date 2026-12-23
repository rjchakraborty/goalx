import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/app_refresh_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/flow_log_store_io.dart';
import 'package:hive/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory directory;

  setUpAll(() async {
    FinanceOwnerGuard.enableUnitTestBypass();
    directory = await Directory.systemTemp.createTemp('transaction_readiness_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    Get.put<AppRefreshService>(AppRefreshService());
  });

  tearDownAll(() async {
    await Hive.close();
    Get.reset();
    // Drain queued diagnostics while their temporary storage is still available.
    await writeFlowBreadcrumb(
        '{"flow":"test.transaction_readiness","stage":"cleanup"}');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  test('real Hive read readiness, stale completion and local failure lifecycle',
      () async {
    final db = DBHelper.mInstance;
    final controller = TransactionController();
    expect(controller.loadState.value, TransactionLoadState.loading);
    controller.onInit();

    expect(await controller.fetchTransactions(), isEmpty);
    expect(controller.loadState.value, TransactionLoadState.ready);

    final account = Account(
      uuid: 'readiness-account',
      name: 'Recorded account',
      accountType: AccountType.bankSavings.name,
      currentBalance: 100,
    );
    final goal = SavingsGoal(
      uuid: 'readiness-goal',
      title: 'Recorded goal',
      type: GoalType.custom.name,
      priority: Priority.medium.name,
      targetAmount: 1000,
      targetDate: DateTime(2030),
    );
    await db.putAccount(account);
    await db.putGoal(goal);
    final transaction = AccountTransaction(
      uuid: 'readiness-record',
      accountId: account.id,
      accountUuid: account.uuid,
      goalUuid: goal.uuid,
      amount: 7.125,
      type: TransactionType.credit.name,
      date: DateTime(2026, 10, 18),
      note: 'An existing local record',
    );
    await db.putTransaction(transaction);
    final beforeRecord = jsonEncode(transaction.toJson());
    final beforeAccount = jsonEncode(account.toJson());

    final loaded = await controller.fetchTransactions();
    expect(loaded.single.uuid, transaction.uuid);
    expect(controller.loadState.value, TransactionLoadState.ready);
    final older = controller.fetchTransactions();
    final newer = controller.fetchTransactions();
    expect(controller.loadState.value, TransactionLoadState.loading);
    expect(controller.transactions.single.uuid, transaction.uuid);
    expect(await older, isEmpty);
    expect((await newer).single.uuid, transaction.uuid);
    expect(controller.loadState.value, TransactionLoadState.ready);
    expect(jsonEncode((await db.getTransactionByUuid(transaction.uuid))!.toJson()),
        beforeRecord);
    expect(jsonEncode((await db.getAccountByUuid(account.uuid))!.toJson()),
        beforeAccount);
    expect(await db.getLedgerMutations(), isEmpty);
    expect(HiveInitializer.instance.syncOutboxBox, isEmpty);

    final disposed = TransactionController()..onInit();
    final abandoned = disposed.fetchTransactions();
    disposed.onClose();
    expect(await abandoned, isEmpty);
    expect(disposed.transactions, isEmpty);
    expect(disposed.loadState.value, TransactionLoadState.loading);

    // This test owns the temporary database. Close its actual box to exercise
    // a real read failure after a valid cache, then startup and refresh errors.
    await HiveInitializer.instance.transactionBox.close();
    final failed = controller.fetchTransactions();
    expect(controller.loadState.value, TransactionLoadState.loading);
    expect(jsonEncode(controller.transactions.single.toJson()), beforeRecord);
    await expectLater(failed, throwsA(isA<HiveError>()));
    expect(controller.loadState.value, TransactionLoadState.unavailable);
    expect(jsonEncode(controller.transactions.single.toJson()), beforeRecord);

    final escaped = <Object>[];
    final startup = TransactionController();
    await runZonedGuarded(() async {
      startup.onInit();
      await Future<void>.delayed(Duration.zero);
      expect(startup.loadState.value, TransactionLoadState.unavailable);
      startup.onAppRefresh();
      await Future<void>.delayed(Duration.zero);
      expect(startup.loadState.value, TransactionLoadState.unavailable);
    }, (error, _) => escaped.add(error));
    expect(escaped, isEmpty);
    expect(startup.transactions, isEmpty);
    startup.onClose();
    controller.onClose();
  });
}
