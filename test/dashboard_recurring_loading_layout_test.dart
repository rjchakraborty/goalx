import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/dashboard_screen.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => Get.testMode = true);

  testWidgets('initial dashboard waits for sign-in before reading finance',
      (tester) async {
    final auth = _PendingAuthController();
    final goals = _GoalControllerStub()
      ..beforeRead = () {
        if (auth.isAuthOperationInProgress.value) {
          throw StateError('Local finance is waiting for account verification.');
        }
      };
    Get.put<FirebaseController>(auth);
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<GoalController>(goals);
    Get.put<TransactionController>(_TransactionControllerStub());
    Get.put<UserProfileController>(_UserProfileControllerStub());
    await tester.pumpWidget(const GetMaterialApp(
      home: Scaffold(body: DashboardScreen()),
    ));
    await tester.pump();
    expect(goals.reads, 0);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Dashboard data could not be loaded.'), findsNothing);

    auth.settled.complete();
    auth.isAuthOperationInProgress.value = false;
    await tester.pumpAndSettle();
    expect(goals.reads, 1);
    expect(find.text('Dashboard data could not be loaded.'), findsNothing);
    expect(find.text('Retry'), findsNothing);
    expect(tester.takeException(), isNull);

    auth.firebaseUser.value = _SignedInUser();
    await tester.pumpAndSettle();
    expect(goals.reads, 2);
    expect(tester.takeException(), isNull);
  });
  tearDown(Get.reset);

  testWidgets(
      'early Auth refresh failures reach Retry without escaping before a frame',
      (tester) async {
    final auth = _PendingAuthController();
    final goals = _GoalControllerStub()
      ..beforeRead = () {
        if (auth.firebaseUser.value == null) {
          throw StateError('Local finance belongs to another account.');
        }
      };
    Get.put<FirebaseController>(auth);
    auth.firebaseUser.value = _SignedInUser();
    auth.settled.complete();
    auth.isAuthOperationInProgress.value = false;
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<GoalController>(goals);
    Get.put<TransactionController>(_TransactionControllerStub());
    Get.put<UserProfileController>(_UserProfileControllerStub());
    await tester.pumpWidget(const GetMaterialApp(
      home: Scaffold(body: DashboardScreen()),
    ));
    await tester.pumpAndSettle();
    expect(goals.reads, 1);

    // Flush the real widget's Auth-triggered read before FutureBuilder's next
    // frame, matching the runtime failure window. This is a component boundary,
    // not evidence of Firebase provider success.
    auth.firebaseUser.value = null;
    await tester.idle();
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(find.text('Dashboard data could not be loaded.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('No Goals Yet'), findsNothing);

    await tester.tap(find.text('Retry'));
    await tester.idle();
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(find.text('Dashboard data could not be loaded.'), findsOneWidget);

    auth.firebaseUser.value = _SignedInUser();
    await tester.idle();
    await tester.pumpAndSettle();
    expect(find.text('Dashboard data could not be loaded.'), findsNothing);
    expect(find.text('No Goals Yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('recurring summary stays visible while a return refresh is pending',
      (tester) async {
    final goal = SavingsGoal(
      title: 'Monthly safety buffer',
      type: GoalType.custom.name,
      targetAmount: 12000,
      priority: Priority.medium.name,
      uuid: 'dashboard-return-refresh',
      targetDate: null,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 1000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 10, 1),
    );
    final goals = _GoalControllerStub()
      ..goals.assignAll([goal])
      ..dashboardGoals.assignAll([goal]);
    final recurring = _RefreshingRecurringGoalService();
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<GoalController>(goals);
    Get.put<TransactionController>(_TransactionControllerStub());
    Get.put<UserProfileController>(_UserProfileControllerStub());
    Get.put<RecurringGoalService>(recurring);
    await tester.pumpWidget(const GetMaterialApp(
      home: Scaffold(body: DashboardScreen()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('₹ 300 of ₹ 1000 this cycle'), findsOneWidget);

    // Cover and return to the retained dashboard without changing saved data.
    Get.to<void>(() => const Scaffold(body: Text('Conversation')));
    await tester.pumpAndSettle();
    recurring.holdRefresh = true;
    goals.dashboardGoals.refresh();
    await tester.pump();
    Get.back<void>();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Monthly safety buffer'), findsOneWidget);
    expect(find.text('₹ 300 of ₹ 1000 this cycle'), findsOneWidget);
    expect(goals.dashboardGoals.single.uuid, goal.uuid);

    recurring.pending.complete(recurring.snapshotWithAmount(400));
    await tester.pumpAndSettle();
    expect(find.text('₹ 400 of ₹ 1000 this cycle'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 1.35]) {
    testWidgets(
        'recurring goal loading card stays finite at ${scale}x text scale',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final goal = SavingsGoal(
        title: 'Monthly safety buffer',
        type: GoalType.custom.name,
        targetAmount: 12000,
        targetDate: DateTime.utc(2027, 10, 1),
        priority: Priority.medium.name,
        uuid: 'dashboard-recurring-loading-test',
        goalMode: GoalMode.recurringContribution.name,
        cycleTargetAmount: 1000,
        recurrenceFrequency: RecurrenceFrequency.monthly.name,
        recurrenceAnchorDate: DateTime.utc(2026, 10, 1),
      );
      final goalController = _GoalControllerStub()
        ..goals.assignAll([goal])
        ..dashboardGoals.assignAll([goal]);

      Get.put<HomeController>(_HomeControllerStub());
      Get.put<GoalController>(goalController);
      Get.put<TransactionController>(_TransactionControllerStub());
      Get.put<UserProfileController>(_UserProfileControllerStub());
      Get.put<RecurringGoalService>(_PendingRecurringGoalService());

      await tester.pumpWidget(
        GetMaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(402, 874),
              textScaler: TextScaler.linear(scale),
            ),
            child: const Scaffold(body: DashboardScreen()),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final card = find.byKey(
        const ValueKey(
          'dashboard-recurring-goal-dashboard-recurring-loading-test',
        ),
      );
      final title = find.text('Monthly safety buffer');
      final progress = find.descendant(
        of: card,
        matching: find.byType(LinearProgressIndicator),
      );

      expect(card, findsOneWidget);
      expect(title, findsOneWidget);
      expect(progress, findsOneWidget);

      final cardRect = tester.getRect(card);
      final titleRect = tester.getRect(title);
      final progressRect = tester.getRect(progress);
      expect(cardRect.width.isFinite, isTrue);
      expect(cardRect.height.isFinite, isTrue);
      expect(progressRect.top, greaterThan(titleRect.bottom));
      expect(progressRect.left, greaterThanOrEqualTo(cardRect.left));
      expect(progressRect.right, lessThanOrEqualTo(cardRect.right));
      expect(progressRect.bottom, lessThanOrEqualTo(cardRect.bottom));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  }
}

class _GoalControllerStub extends GoalController {
  int reads = 0;
  VoidCallback? beforeRead;
  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<List<SavingsGoal>> fetchGoals() async {
    reads++;
    beforeRead?.call();
    return goals;
  }
}

class _PendingAuthController extends FirebaseController {
  final settled = Completer<void>();

  @override
  // Component test controls the real widget's sign-in completion boundary.
  // ignore: must_call_super
  void onInit() {
    isAuthOperationInProgress.value = true;
  }

  @override
  Future<void> waitForAuthCompletion() => settled.future;

  @override
  void onClose() {}
}

class _SignedInUser extends Fake implements User {
  @override
  String get uid => 'dashboard-component-owner';

  @override
  bool get isAnonymous => false;
}

class _TransactionControllerStub extends TransactionController {
  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<List<AccountTransaction>> fetchTransactions() async => transactions;
}

class _HomeControllerStub extends HomeController {
  @override
  // Test fake intentionally skips startup persistence.
  // ignore: must_call_super
  void onInit() {
    selectedCurrency.value = Currency(
      name: 'Indian Rupee',
      symbol: '₹',
      exchangeRateToUSD: 1,
    );
  }

  @override
  void onClose() {}
}

class _UserProfileControllerStub extends UserProfileController {
  @override
  // Test fake intentionally skips Firebase startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}

class _PendingRecurringGoalService extends RecurringGoalService {
  final Completer<RecurringGoalSnapshot?> _snapshot = Completer();

  @override
  Future<RecurringGoalSnapshot?> snapshot(
    SavingsGoal goal, {
    DateTime? now,
  }) =>
      _snapshot.future;
}

class _RefreshingRecurringGoalService extends RecurringGoalService {
  bool holdRefresh = false;
  final pending = Completer<RecurringGoalSnapshot?>();

  RecurringGoalSnapshot snapshotWithAmount(double amount) =>
      RecurringGoalSnapshot(
        window: GoalCycleWindow(
          index: 0,
          start: DateTime(2026, 10, 1),
          dueDate: DateTime(2026, 11, 1),
          cycleKey: '2026-10',
          occurrenceUuid: 'dashboard-return-cycle',
        ),
        targetAmount: 1000,
        recordedAmount: amount,
        gap: 1000 - amount,
        lifetimeNetContributions: amount,
        availableReserve: amount,
        status: GoalOccurrenceStatus.open,
        occurrence: null,
      );

  @override
  Future<RecurringGoalSnapshot?> snapshot(SavingsGoal goal, {DateTime? now}) =>
      holdRefresh ? pending.future : Future.value(snapshotWithAmount(300));
}
