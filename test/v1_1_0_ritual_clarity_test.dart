import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/accounts_screen.dart';
import 'package:goal_x/screens/guided_setup_screen.dart';
import 'package:goal_x/screens/home_screen.dart';
import 'package:goal_x/screens/payday_split_screen.dart';
import 'package:goal_x/screens/plan_screen.dart';
import 'package:goal_x/screens/settings_screen.dart';
import 'package:goal_x/services/account_allocation_service.dart';
import 'package:goal_x/services/dashboard_insight_service.dart';
import 'package:goal_x/services/feature_flags_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/services/payday_split_service.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:hive/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('goalx_v110_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (_) async => tempDir.path);
    await GetStorage.init();
  });

  setUp(() {
    Get.testMode = true;
    GetStorage().listenable.value.clear();
    GetStorage().writeInMemory(
      'selected_currency',
      jsonEncode(
        Currency(name: 'INR', symbol: '₹', exchangeRateToUSD: 0.012).toJson(),
      ),
    );
    FunnelTelemetryService.instance.clearBuffer();
  });

  tearDown(() async {
    Get.reset();
    GetStorage().listenable.value.clear();
  });

  tearDownAll(() async {
    await DBHelper.mInstance.clearFinanceData();
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('AccountAllocationService', () {
    test('computes exact allocated vs free cash and detects over-allocation',
        () {
      final acctA = Account(
        uuid: 'acct-a',
        name: 'HDFC Savings',
        accountType: AccountType.bankSavings.name,
        currentBalance: 100000,
      );
      final acctB = Account(
        uuid: 'acct-b',
        name: 'ICICI Savings',
        accountType: AccountType.bankSavings.name,
        currentBalance: 30000,
      );
      final acctArchived = Account(
        uuid: 'acct-arch',
        name: 'Old',
        accountType: AccountType.bankSavings.name,
        currentBalance: 50000,
        archived: true,
      );

      final goal1 = SavingsGoal(
        uuid: 'g1',
        title: 'Emergency',
        type: GoalType.emergency.name,
        targetAmount: 150000,
        targetDate: DateTime(2027, 6, 1),
        priority: Priority.high.name,
      );
      final goal2 = SavingsGoal(
        uuid: 'g2',
        title: 'Laptop',
        type: GoalType.purchase.name,
        targetAmount: 80000,
        targetDate: DateTime(2027, 3, 1),
        priority: Priority.medium.name,
      );
      final goalArchived = SavingsGoal(
        uuid: 'g-arch',
        title: 'Old Goal',
        type: GoalType.custom.name,
        targetAmount: 10000,
        targetDate: DateTime(2027, 1, 1),
        priority: Priority.low.name,
        archived: true,
      );

      final txs = [
        AccountTransaction(
          accountId: 1,
          accountUuid: 'acct-a',
          goalUuid: 'g1',
          amount: 45000,
          date: DateTime(2026, 11, 1),
          type: TransactionType.credit.name,
        ),
        AccountTransaction(
          accountId: 1,
          accountUuid: 'acct-a',
          goalUuid: 'g1',
          amount: 5000,
          date: DateTime(2026, 11, 10),
          type: TransactionType.debit.name,
        ),
        // Over-allocated on acct-b (40k > 30k balance)
        AccountTransaction(
          accountId: 2,
          accountUuid: 'acct-b',
          goalUuid: 'g2',
          amount: 40000,
          date: DateTime(2026, 11, 12),
          type: TransactionType.credit.name,
        ),
        // Archived goal transactions must not count as active allocations
        AccountTransaction(
          accountId: 1,
          accountUuid: 'acct-a',
          goalUuid: 'g-arch',
          amount: 9000,
          date: DateTime(2026, 11, 15),
          type: TransactionType.credit.name,
        ),
      ];

      final summary = AccountAllocationService.summarize(
        accounts: [acctA, acctB, acctArchived],
        goals: [goal1, goal2, goalArchived],
        transactions: txs,
      );

      expect(summary.totalBalance, 130000);
      expect(summary.totalAllocated, 80000);
      expect(summary.totalFreeCash, 50000);
      expect(summary.overAllocatedCount, 1);
      expect(summary.hasOverAllocation, isTrue);

      final a = summary.byAccountUuid['acct-a']!;
      expect(a.goalAllocated, 40000);
      expect(a.unallocatedFreeCash, 60000);
      expect(a.isOverAllocated, isFalse);

      final b = summary.byAccountUuid['acct-b']!;
      expect(b.goalAllocated, 40000);
      expect(b.unallocatedFreeCash, -10000);
      expect(b.isOverAllocated, isTrue);
      expect(b.overAllocatedBy, 10000);
      expect(summary.byAccountUuid.containsKey('acct-arch'), isFalse);
    });
  });

  group('PaydaySplitService', () {
    test('prioritizes recurring obligations then commitments and rebalances locks',
        () {
      final now = DateTime(2026, 12, 10);
      final bill = SavingsGoal(
        uuid: 'bill-1',
        title: 'Insurance',
        type: GoalType.insurance.name,
        targetAmount: 12000,
        targetDate: null,
        priority: Priority.medium.name,
        goalMode: GoalMode.recurringObligation.name,
        cycleTargetAmount: 12000,
        recurrenceFrequency: RecurrenceFrequency.yearly.name,
        recurrenceAnchorDate: DateTime(2026, 12, 25),
      );
      final emergency = SavingsGoal(
        uuid: 'emerg-1',
        title: 'Emergency Fund',
        type: GoalType.emergency.name,
        targetAmount: 150000,
        targetDate: DateTime(2027, 12, 1),
        priority: Priority.high.name,
        monthlyCommitment: 15000,
      );
      final trip = SavingsGoal(
        uuid: 'trip-1',
        title: 'Goa Trip',
        type: GoalType.purchase.name,
        targetAmount: 40000,
        targetDate: DateTime(2027, 6, 1),
        priority: Priority.low.name,
      );

      final plan = PaydaySplitService.buildPlan(
        totalSurplus: 25000,
        goals: [trip, emergency, bill],
        transactions: const [],
        occurrences: [
          GoalOccurrence(
            goalUuid: 'bill-1',
            cycleKey: '2026-12-25',
            windowStart: DateTime(2026, 12, 1),
            dueDate: DateTime(2026, 12, 25),
            targetAmount: 12000,
          ),
        ],
        now: now,
        defaultAccountUuid: 'acct-1',
      );

      expect(plan.buckets.length, 3);
      expect(plan.buckets[0].goal.uuid, 'bill-1');
      expect(plan.buckets[0].amount, 12000);
      expect(plan.buckets[1].goal.uuid, 'emerg-1');
      expect(plan.buckets[1].amount, 13000);
      expect(plan.buckets[2].goal.uuid, 'trip-1');
      expect(plan.buckets[2].amount, 0);
      expect(plan.allocatedTotal, 25000);

      // Lock emergency at 10,000, toggle trip on, and rebalance 30,000 surplus.
      final edited = [
        plan.buckets[0],
        plan.buckets[1].copyWith(amount: 10000, locked: true, selected: true),
        plan.buckets[2].copyWith(selected: true),
      ];
      final rebalanced = PaydaySplitService.rebalance(
        totalSurplus: 30000,
        currentBuckets: edited,
      );
      expect(rebalanced.buckets[1].amount, 10000);
      expect(rebalanced.allocatedTotal, 30000);
    });
  });

  group('LedgerService.recordBatch', () {
    setUp(() async {
      FinanceOwnerGuard.enableUnitTestBypass();
      await DBHelper.mInstance.clearFinanceData();
    });

    tearDown(() async {
      await DBHelper.mInstance.clearFinanceData();
    });

    test(
        'pre-validates all items before writing and commits valid multi-goal batch atomically',
        () async {
      final account = Account(
        uuid: 'batch-acct',
        name: 'Primary Savings',
        accountType: AccountType.bankSavings.name,
        currentBalance: 10000,
      );
      final g1 = SavingsGoal(
        uuid: 'batch-g1',
        title: 'Emergency',
        type: GoalType.emergency.name,
        targetAmount: 50000,
        targetDate: DateTime(2027, 6, 1),
        priority: Priority.high.name,
      );
      final g2 = SavingsGoal(
        uuid: 'batch-g2',
        title: 'Insurance',
        type: GoalType.insurance.name,
        targetAmount: 20000,
        targetDate: DateTime(2027, 8, 1),
        priority: Priority.medium.name,
      );
      await DBHelper.mInstance.putAccount(account);
      await DBHelper.mInstance.putGoal(g1);
      await DBHelper.mInstance.putGoal(g2);

      final ledger = LedgerService();

      // Failing batch (second item invalid amount <= 0) must write zero rows.
      final failed = await ledger.recordBatch(
        items: [
          LedgerBatchItem(
            account: account,
            goalUuid: g1.uuid,
            amount: 3000,
            type: TransactionType.credit,
          ),
          LedgerBatchItem(
            account: account,
            goalUuid: g2.uuid,
            amount: -100,
            type: TransactionType.credit,
          ),
        ],
        date: DateTime(2026, 12, 10),
      );
      expect(failed.isSuccess, isFalse);
      expect((await DBHelper.mInstance.getAccountByUuid(account.uuid))!.currentBalance,
          10000);
      expect(await DBHelper.mInstance.getAllTransactions(), isEmpty);

      // Valid batch commits both items and updates account balance exactly.
      final ok = await ledger.recordBatch(
        items: [
          LedgerBatchItem(
            account: account,
            goalUuid: g1.uuid,
            amount: 3000,
            type: TransactionType.credit,
            note: 'Payday Split',
          ),
          LedgerBatchItem(
            account: account,
            goalUuid: g2.uuid,
            amount: 2000,
            type: TransactionType.credit,
            note: 'Payday Split',
          ),
        ],
        date: DateTime(2026, 12, 10),
      );
      expect(ok.isSuccess, isTrue);
      expect(ok.transactions.length, 2);
      final updatedAccount =
          await DBHelper.mInstance.getAccountByUuid(account.uuid);
      expect(updatedAccount!.currentBalance, 15000);
      final savedTx = await DBHelper.mInstance.getAllTransactions();
      expect(savedTx.length, 2);
      expect(await DBHelper.mInstance.getLedgerMutations(), isEmpty);
    });
  });

  group('DashboardInsightService', () {
    test('caps insights at 2, respects priority order, and honors dismissals',
        () {
      final now = DateTime(2026, 12, 10);
      final account = Account(
        uuid: 'acct-1',
        name: 'HDFC',
        accountType: AccountType.bankSavings.name,
        currentBalance: 40000,
        maturityDate: DateTime(2026, 12, 20),
      );
      final goal = SavingsGoal(
        uuid: 'goal-1',
        title: 'Emergency',
        type: GoalType.emergency.name,
        targetAmount: 200000,
        targetDate: DateTime(2027, 12, 1),
        priority: Priority.high.name,
      );

      final insights = DashboardInsightService.evaluate(
        goals: [goal],
        accounts: [account],
        transactions: const [],
        occurrences: const [],
        now: now,
        currencySymbol: '₹',
        paydayDayOfMonth: 1,
        lastPaydaySplitMonth: null,
        monthlyBaselineExpenses: 50000,
      );

      expect(insights.length, 2);
      expect(insights[0].kind, DashboardInsightKind.paydayReady);
      expect(insights[1].kind, DashboardInsightKind.emergencyRunway);

      final afterDismiss = DashboardInsightService.evaluate(
        goals: [goal],
        accounts: [account],
        transactions: const [],
        occurrences: const [],
        now: now,
        currencySymbol: '₹',
        paydayDayOfMonth: 1,
        lastPaydaySplitMonth: null,
        monthlyBaselineExpenses: 50000,
        isDismissed: (id) => id == insights[0].id,
      );
      expect(afterDismiss.length, 2);
      expect(afterDismiss[0].kind, DashboardInsightKind.emergencyRunway);
      expect(afterDismiss[1].kind, DashboardInsightKind.accountMaturity);
    });
  });

  group('FunnelTelemetryService & FeatureFlags', () {
    test('sanitizes disallowed keys/currency values and honors opt-out', () {
      FunnelTelemetryService.instance.track(
        FunnelEvent.paydaySplitCommitted,
        properties: {
          'bucket_count': 3,
          'source': 'plan_tab',
          'amount': 50000,
          'goal_title': 'Secret Emergency',
          'insight_kind': '₹25000',
        },
        optOutOverride: false,
      );

      final events = FunnelTelemetryService.instance.recentEvents;
      expect(events.length, 1);
      expect(events.first.properties['bucket_count'], 3);
      expect(events.first.properties['source'], 'plan_tab');
      expect(events.first.properties.containsKey('amount'), isFalse);
      expect(events.first.properties.containsKey('goal_title'), isFalse);
      expect(events.first.properties.containsKey('insight_kind'), isFalse);

      FunnelTelemetryService.instance.track(
        FunnelEvent.planTabOpened,
        optOutOverride: true,
      );
      expect(FunnelTelemetryService.instance.recentEvents.length, 1);
      expect(GoalXFeatureFlags.isEnabled(GoalXFeatureFlag.paydaySplit), isTrue);
      expect(
        GoalXFeatureFlags.isEnabled(GoalXFeatureFlag.sharedFamilyGoals),
        isFalse,
      );
    });
  });

  group('v1.1.0 UI Widgets', () {
    testWidgets('PlanScreen, PaydaySplitScreen, GuidedSetupScreen & Accounts Free Cash render cleanly',
        (tester) async {
      final home = _HomeStub()
        ..selectedCurrency.value =
            Currency(name: 'INR', symbol: '₹', exchangeRateToUSD: 0.012);
      final goals = _GoalStub()
        ..dashboardGoals.assignAll([
          SavingsGoal(
            uuid: 'ui-g1',
            title: 'Emergency Fund',
            type: GoalType.emergency.name,
            targetAmount: 100000,
            targetDate: DateTime(2027, 12, 1),
            priority: Priority.high.name,
            monthlyCommitment: 10000,
          ),
        ])
        ..goals.assignAll([
          SavingsGoal(
            uuid: 'ui-g1',
            title: 'Emergency Fund',
            type: GoalType.emergency.name,
            targetAmount: 100000,
            targetDate: DateTime(2027, 12, 1),
            priority: Priority.high.name,
            monthlyCommitment: 10000,
          ),
        ]);
      final accounts = _AccountStub()
        ..accounts.assignAll([
          Account(
            uuid: 'ui-a1',
            name: 'Salary Bank',
            accountType: AccountType.bankSavings.name,
            currentBalance: 75000,
          ),
        ]);
      final tx = _TxStub()
        ..transactions.assignAll([
          AccountTransaction(
            accountId: 1,
            accountUuid: 'ui-a1',
            goalUuid: 'ui-g1',
            amount: 25000,
            date: DateTime(2026, 12, 1),
            type: TransactionType.credit.name,
          ),
        ]);
      final profile = _ProfileStub();

      Get.put<HomeController>(home);
      Get.put<GoalController>(goals);
      Get.put<AccountController>(accounts);
      Get.put<TransactionController>(tx);
      Get.put<UserProfileController>(profile);
      Get.put<NotificationService>(_NotifStub());

      // 1. AccountsScreen displays Free Cash summary card
      await tester.pumpWidget(const GetMaterialApp(home: Scaffold(body: AccountsScreen())));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('accounts-free-cash-summary')),
        findsOneWidget,
      );
      expect(find.text('Free cash'), findsOneWidget);

      // 2. PlanScreen displays Payday Split, Rhythm, Commitments & Sara prompts
      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: PlanScreen(onOpenSara: ({String? initialPrompt}) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('plan-payday-split-card')), findsOneWidget);
      expect(find.text('Payday Split'), findsOneWidget);

      // 3. PaydaySplitScreen loads & edits allocation
      await tester.pumpWidget(const GetMaterialApp(home: PaydaySplitScreen()));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('payday-surplus-input')), findsOneWidget);
      expect(find.text('Emergency Fund'), findsOneWidget);

      // 4. GuidedSetupScreen advances & skips cleanly
      await tester.pumpWidget(const GetMaterialApp(home: GuidedSetupScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Quick Setup (1/4)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('guided-setup-next')));
      await tester.pumpAndSettle();
      expect(find.text('Quick Setup (2/4)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('guided-setup-skip')));
      await tester.pumpAndSettle();
      expect(StorageManager().isOnboardingCompleted(), isTrue);

      // 5. HomeScreen uses 4-tab nav & opens Settings from Profile sheet
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(const GetMaterialApp(home: HomeScreen()));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Plan'), findsOneWidget);
      expect(find.bySemanticsLabel('Settings'), findsNothing);
      await tester.tap(find.byTooltip('Profile'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('profile-open-settings')));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Privacy & Experience'),
        400,
        scrollable: find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Privacy & Experience'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

class _HomeStub extends HomeController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _GoalStub extends GoalController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
  @override
  Future<List<SavingsGoal>> fetchGoals() async => goals;
}

class _AccountStub extends AccountController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
  @override
  Future<void> fetchAccounts() async {}
}

class _TxStub extends TransactionController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
  @override
  Future<List<AccountTransaction>> fetchTransactions() async => transactions;
}

class _ProfileStub extends UserProfileController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _NotifStub extends NotificationService {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}
