import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/goal_edit_screen.dart';
import 'package:goal_x/widgets/app_message_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => Get.testMode = true);
  tearDown(() {
    AppMessageController.instance.reset();
    Get.reset();
  });

  testWidgets('failed goal edit leaves the source goal unchanged',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final today = DateTime.now();
    final originalDate = DateTime(today.year + 2, 7, 20);
    final earlierDate = DateTime(today.year + 2, 7, 19);
    final original = SavingsGoal(
      uuid: 'goal-edit-failure-test',
      title: 'Emergency buffer',
      type: GoalType.emergency.name,
      targetAmount: 5000,
      targetDate: originalDate,
      priority: Priority.high.name,
    )..id = 7;
    final goalController = _RejectingGoalController()
      ..goals.assignAll([original]);
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<GoalController>(goalController);

    await tester.pumpWidget(
      GetMaterialApp(
        builder: (context, child) => AppMessageHost(
          child: child ?? const SizedBox.shrink(),
        ),
        home: GoalEditScreen(goal: original),
      ),
    );
    await tester.pump();

    final semantics = tester.ensureSemantics();
    try {
      for (final label in ['Goal Name', 'Target Amount', 'Target Date']) {
        final field = find.bySemanticsLabel(RegExp('^$label'));
        expect(field, findsOneWidget);
        expect(tester.getSemantics(field).getSemanticsData().flagsCollection.isTextField,
            isTrue, reason: '$label must name the input, not its parent group');
      }
    } finally {
      semantics.dispose();
    }

    await tester.enterText(
      find.byType(TextFormField).at(0),
      'Updated emergency buffer',
    );
    await tester.enterText(find.byType(TextFormField).at(1), '6k');
    final datePicker = find.ancestor(
      of: find.byIcon(Icons.calendar_today_rounded),
      matching: find.byType(InkWell),
    );
    await tester.ensureVisible(datePicker);
    await tester.tap(datePicker);
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tester.tap(find.text('19'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, 'SAVE'));
    await tester.pump();

    try {
      expect(goalController.updateCalls, 1);
      expect(goalController.lastUpdated, isNot(same(original)));
      expect(goalController.lastUpdated?.title, 'Updated emergency buffer');
      expect(goalController.lastUpdated?.targetAmount, 6000);
      expect(goalController.lastUpdated?.targetDate, earlierDate);
      expect(goalController.goals.single, same(original));
      expect(original.title, 'Emergency buffer');
      expect(original.targetAmount, 5000);
      expect(original.targetDate, originalDate);
    } finally {
      goalController.finishSave.complete();
      await tester.pump();
    }

    await tester.pump(const Duration(milliseconds: 300));
    expect(goalController.goals.single, same(original));
    expect(original.title, 'Emergency buffer');
    expect(original.targetAmount, 5000);
    expect(original.targetDate, originalDate);
    expect(find.byType(GoalEditScreen), findsOneWidget);
    expect(find.textContaining('Failed to update goal'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'SAVE'))
          .onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('committed edit closes with refresh-pending feedback',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final original = SavingsGoal(
      uuid: 'goal-edit-refresh-pending-test',
      title: 'Emergency buffer',
      type: GoalType.emergency.name,
      targetAmount: 5000,
      targetDate: DateTime(DateTime.now().year + 2, 7, 20),
      priority: Priority.high.name,
    )..id = 8;
    final goalController = _RefreshPendingGoalController()
      ..goals.assignAll([original]);
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<GoalController>(goalController);

    await tester.pumpWidget(
      GetMaterialApp(
        builder: (context, child) => AppMessageHost(
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(body: Text('Goals root')),
      ),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final result = navigator.push<bool>(
      MaterialPageRoute(builder: (_) => GoalEditScreen(goal: original)),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextFormField).at(0),
      'Updated emergency buffer',
    );
    await tester.enterText(find.byType(TextFormField).at(1), '6k');
    await tester.tap(find.widgetWithText(TextButton, 'SAVE'));
    await tester.pumpAndSettle();

    expect(await result, isTrue);
    expect(goalController.updateCalls, 1);
    expect(goalController.lastUpdated, isNot(same(original)));
    expect(original.title, 'Updated emergency buffer');
    expect(original.targetAmount, 6000);
    expect(find.byType(GoalEditScreen), findsNothing);
    expect(find.text('Goals root'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'SAVE'), findsNothing);
    final message = AppMessageController.instance.current.value;
    expect(message?.title.toLowerCase(), contains('saved'));
    expect(message?.message.toLowerCase(), contains('refresh'));
    expect(message?.actionLabel, isNull);
    expect(tester.takeException(), isNull);
  });
}

class _RejectingGoalController extends GoalController {
  final finishSave = Completer<void>();
  int updateCalls = 0;
  SavingsGoal? lastUpdated;

  @override
  // The widget test deliberately skips database startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  double calculateGoalCurrentAmount(int goalId, String goalUuid) => 0;

  @override
  Future<GoalUpdateResult> updateGoal(SavingsGoal goal) async {
    updateCalls++;
    lastUpdated = goal;
    await finishSave.future;
    throw StateError('simulated save failure');
  }
}

class _RefreshPendingGoalController extends GoalController {
  int updateCalls = 0;
  SavingsGoal? lastUpdated;

  @override
  // The widget test deliberately skips database startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  double calculateGoalCurrentAmount(int goalId, String goalUuid) => 0;

  @override
  Future<GoalUpdateResult> updateGoal(SavingsGoal goal) async {
    updateCalls++;
    lastUpdated = goal;
    goal.touch();
    return GoalUpdateResult.refreshPending;
  }
}

class _HomeControllerStub extends HomeController {
  @override
  // The widget test deliberately skips storage startup.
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
