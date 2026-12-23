import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/goal_details_screen.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:hive/hive.dart';

import 'goal_activity_screen_test.dart' as presentation;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  setUpAll(() async {
    FinanceOwnerGuard.enableUnitTestBypass();
    directory = await Directory.systemTemp.createTemp('recurring_summary_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
  });
  tearDown(Get.reset);
  tearDownAll(() async {
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  testWidgets('summary completes after a persisted recurring deposit',
      (tester) async {
    Get.testMode = true;
    presentation.installControllers();
    late RecurringGoalService service;
    final db = DBHelper.mInstance;
    final goal = SavingsGoal(
      uuid: 'summary-goal',
      title: 'FIRE',
      type: 'custom',
      priority: 'medium',
      targetAmount: 100000,
      targetDate: null,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 100000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime.now().add(const Duration(days: 1)),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
    );
    final account = Account(
        uuid: 'summary-account',
        name: 'Bank',
        accountType: 'bank',
        currentBalance: 1);
    await tester.runAsync(() async {
      service = Get.put(RecurringGoalService());
      await db.clearFinanceData();
      await db.putGoal(goal);
      await db.putAccount(account);
      await service.snapshot(goal);
    });
    GoalController.to.goals.assign(goal);
    AccountController.to.accounts.assign(account);
    await tester.pumpWidget(GetMaterialApp(
        theme: AppTheme.darkTheme(), home: GoalDetailsScreen(goal: goal)));
    for (var i = 0; i < 20 && find.text('This cycle').evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('This cycle'), findsOneWidget);
    bool finished = false;
    Object? failure;
    await tester.runAsync(() async {
      () async {
        final result = await LedgerService()
            .record(
                account: account,
                goalUuid: goal.uuid,
                amount: 50000,
                type: TransactionType.credit,
                date: DateTime.now())
            .timeout(const Duration(seconds: 5));
        expect(result.isSuccess, isTrue, reason: result.error);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
            (await service.snapshot(goal).timeout(const Duration(seconds: 5)))!
                .recordedAmount,
            50000);
        expect(
            (await db.getAccountByUuid(account.uuid))!.currentBalance, 50001);
        expect((await db.getAllTransactionsForGoalUuid(goal.uuid)).length, 1);
      }()
          .then<void>((_) {
        finished = true;
      }, onError: (Object error, StackTrace stack) {
        debugPrint('Refresh regression failure: $error\n$stack');
        failure = error;
        finished = true;
      });
    });
    for (var i = 0; i < 300 && !finished; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(failure, isNull);
    expect(finished, isTrue);
    expect(find.text('This cycle'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('recurring-goal-cycle-card')),
            matching: find.byType(CircularProgressIndicator)),
        findsNothing);
    expect(TransactionController.to.transactions.single.amount, 50000);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
