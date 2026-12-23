import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/goal_details_screen.dart';
import 'package:goal_x/widgets/app_message_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    Get.testMode = true;
    AppMessageController.instance.reset();
  });
  tearDown(() {
    AppMessageController.instance.reset();
    Get.reset();
  });

  testWidgets('completion waits for save and ignores repeated taps',
      (tester) async {
    final fixture = await _pumpFundedGoal(tester);
    final goal = fixture.goal;
    final controller = fixture.controller;
    final completionButton = _statusButton('Mark as completed');
    final staleCallback =
        tester.widget<IconButton>(completionButton).onPressed!;

    await tester.tap(completionButton);
    await tester.pump();

    expect(controller.updateCalls, 1);
    expect(controller.lastCandidate, isNot(same(goal)));
    expect(controller.lastCandidate?.completed, isTrue);
    expect(goal.completed, isFalse);
    expect(controller.goals.single, same(goal));
    expect(_statusButton('Saving goal status'), findsOneWidget);
    expect(
      tester.widget<IconButton>(_statusButton('Saving goal status')).onPressed,
      isNull,
    );
    expect(AppMessageController.instance.current.value, isNull);

    // A callback captured before the rebuild must also be unable to save twice.
    staleCallback();
    await tester.pump();
    expect(controller.updateCalls, 1);

    controller.saveGates.single.complete();
    await tester.pumpAndSettle();

    expect(goal.completed, isTrue);
    expect(goal.updated_at, controller.lastCandidate!.updated_at);
    expect(_statusButton('Mark as incomplete'), findsOneWidget);
    expect(
        AppMessageController.instance.current.value?.title, 'Goal completed');
    expect(tester.takeException(), isNull);
  });

  testWidgets('rejected completion retains the goal and permits a retry',
      (tester) async {
    final fixture = await _pumpFundedGoal(tester);
    final goal = fixture.goal;
    final controller = fixture.controller;
    final before = goal.toJson();

    await tester.tap(_statusButton('Mark as completed'));
    await tester.pump();
    controller.saveGates.single.completeError(StateError('outbox unavailable'));
    await tester.pumpAndSettle();

    expect(controller.updateCalls, 1);
    expect(goal.toJson(), before);
    expect(controller.goals.single, same(goal));
    expect(_statusButton('Mark as completed'), findsOneWidget);
    expect(
      AppMessageController.instance.current.value?.title,
      'Goal status not confirmed',
    );
    expect(tester.takeException(), isNull);

    await tester.tap(_statusButton('Mark as completed'));
    await tester.pump();
    expect(controller.updateCalls, 2);
    expect(goal.toJson(), before);
    controller.saveGates.last.complete();
    await tester.pumpAndSettle();

    expect(goal.completed, isTrue);
    expect(_statusButton('Mark as incomplete'), findsOneWidget);
    expect(
        AppMessageController.instance.current.value?.title, 'Goal completed');
    expect(tester.takeException(), isNull);
  });
}

Finder _statusButton(String tooltip) => find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == tooltip,
    );

Future<_GoalFixture> _pumpFundedGoal(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final goal = SavingsGoal(
    uuid: 'goal-completion-feedback-test',
    title: 'Emergency buffer',
    type: GoalType.emergency.name,
    targetAmount: 5000,
    targetDate: DateTime.now().add(const Duration(days: 365)),
    priority: Priority.high.name,
  )..id = 7;
  final controller = _DelayedGoalController()..goals.assignAll([goal]);
  Get.put<HomeController>(_HomeControllerStub());
  Get.put<AccountController>(_AccountControllerStub());
  Get.put<GoalController>(controller);
  Get.put<TransactionController>(_TransactionControllerStub());

  await tester.pumpWidget(
    GetMaterialApp(
      builder: (context, child) => AppMessageHost(
        child: child ?? const SizedBox.shrink(),
      ),
      home: GoalDetailsScreen(goal: goal),
    ),
  );
  await tester.pumpAndSettle();
  expect(_statusButton('Mark as completed'), findsOneWidget);
  return _GoalFixture(goal, controller);
}

class _GoalFixture {
  const _GoalFixture(this.goal, this.controller);

  final SavingsGoal goal;
  final _DelayedGoalController controller;
}

class _DelayedGoalController extends GoalController {
  final saveGates = <Completer<void>>[];
  int updateCalls = 0;
  SavingsGoal? lastCandidate;

  @override
  // This widget test deliberately does not start persistent storage.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  double calculateGoalCurrentAmount(int goalId, String goalUuid) => 5000;

  @override
  Future<GoalUpdateResult> updateGoal(SavingsGoal goal) async {
    updateCalls++;
    lastCandidate = goal;
    final gate = Completer<void>();
    saveGates.add(gate);
    await gate.future;
    goal.touch();
    return GoalUpdateResult.refreshed;
  }
}

class _AccountControllerStub extends AccountController {
  @override
  // This widget test deliberately does not start persistent storage.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}

class _TransactionControllerStub extends TransactionController {
  @override
  // This widget test deliberately does not start persistent storage.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}

class _HomeControllerStub extends HomeController {
  @override
  // This widget test deliberately does not start persistent storage.
  // ignore: must_call_super
  void onInit() {
    selectedCurrency.value = Currency(
      name: 'USD',
      symbol: '\$',
      exchangeRateToUSD: 1,
    );
  }

  @override
  void onClose() {}
}
