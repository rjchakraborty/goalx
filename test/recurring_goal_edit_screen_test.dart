import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/recurring_goal_edit_screen.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';

class _GoalControllerStub extends GoalController {
  SavingsGoal? savedGoal;
  int updateCalls = 0;

  @override
  // Widget test intentionally skips database startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<GoalUpdateResult> updateGoal(SavingsGoal goal) async {
    updateCalls++;
    goal.touch();
    savedGoal = goal;
    return GoalUpdateResult.refreshed;
  }
}

class _HomeControllerStub extends HomeController {
  @override
  // Widget test intentionally skips backup and storage startup.
  // ignore: must_call_super
  void onInit() {
    selectedCurrency.value = Currency(
      name: 'Indian Rupee',
      symbol: '₹',
      exchangeRateToUSD: 1,
    );
  }
}

class _RecurringGoalServiceStub extends RecurringGoalService {
  _RecurringGoalServiceStub(
    this.currentOccurrence, {
    this.unresolvedOccurrences = const <GoalOccurrence>[],
  });

  final GoalOccurrence currentOccurrence;
  final List<GoalOccurrence> unresolvedOccurrences;

  @override
  // Widget test intentionally skips database startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<GoalOccurrence?> ensureCurrentOccurrence(
    SavingsGoal goal, {
    DateTime? now,
  }) async =>
      currentOccurrence;

  @override
  Future<RecurringScheduleRevisionState> inspectScheduleRevision(
    SavingsGoal goal, {
    DateTime? now,
  }) async {
    if (goal.completed) {
      return const RecurringScheduleRevisionState(
        canRevise: false,
        message: 'Reopen this finished plan before changing its schedule.',
        unresolvedOccurrences: <GoalOccurrence>[],
      );
    }
    final unresolved = unresolvedOccurrences.isNotEmpty
        ? unresolvedOccurrences
        : currentOccurrence.isClosed
            ? const <GoalOccurrence>[]
            : <GoalOccurrence>[currentOccurrence];
    if (unresolved.isNotEmpty) {
      return RecurringScheduleRevisionState(
        canRevise: false,
        message:
            'Resolve the open cycle due ${unresolved.first.dueDate.day} before changing the schedule.',
        unresolvedOccurrences: unresolved,
      );
    }
    final currentWindow = GoalScheduleService.currentWindow(
      goal,
      now ?? DateTime.now(),
    )!;
    final next = GoalScheduleService.windowForIndex(
      goal,
      currentWindow.index + 1,
    );
    if (next == null) {
      return const RecurringScheduleRevisionState(
        canRevise: false,
        message:
            'This plan has no later cycle. Reopen the final cycle before changing its schedule.',
        unresolvedOccurrences: <GoalOccurrence>[],
      );
    }
    return RecurringScheduleRevisionState(
      canRevise: true,
      message: 'Past cycles are kept.',
      unresolvedOccurrences: const <GoalOccurrence>[],
      nextAnchor: next.dueDate,
    );
  }
}

class _FuturePlanService extends _RecurringGoalServiceStub {
  _FuturePlanService(super.currentOccurrence);

  @override
  Future<RecurringScheduleRevisionState> inspectScheduleRevision(
      SavingsGoal goal, {DateTime? now}) async =>
      RecurringGoalService.evaluateScheduleRevision(goal,
          occurrences: [currentOccurrence], transactions: const [],
          now: now ?? DateTime.now());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => Get.testMode = true);
  tearDown(Get.reset);

  testWidgets('unstarted future edit keeps all 22 contributions', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final today = DateTime.now();
    final anchor = DateTime(today.year + 1, 1, 1);
    final goal = SavingsGoal(title: 'Future plan', type: 'investment',
        targetAmount: 605, targetDate: null, priority: 'medium',
        goalMode: 'recurringContribution', cycleTargetAmount: 605,
        recurrenceFrequency: 'monthly', recurrenceAnchorDate: anchor,
        recurrenceEndType: 'occurrenceCount', recurrenceCount: 22,
        stepUpPercent: 5, stepUpIntervalMonths: 12, stepUpAnchorDate: anchor);
    final first = GoalScheduleService.occurrenceForWindow(
        goal, GoalScheduleService.windowForIndex(goal, 0)!);
    final controller = _GoalControllerStub();
    Get.put<GoalController>(controller);
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<RecurringGoalService>(_FuturePlanService(first));
    await tester.pumpWidget(GetMaterialApp(home: RecurringGoalEditScreen(goal: goal)));
    await tester.pumpAndSettle();
    final amount = find.byKey(const ValueKey('recurring-goal-cycle-amount-input'));
    await tester.ensureVisible(amount);
    await tester.enterText(amount, '650');
    await tester.pumpAndSettle();
    final save = find.byKey(const ValueKey('recurring-goal-edit-save-button'));
    await tester.scrollUntilVisible(save, 350, scrollable: find.byType(Scrollable).first);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(controller.updateCalls, 1);
    expect(controller.savedGoal!.cycleTargetAmount, 650);
    expect(controller.savedGoal!.recurrenceAnchorDate, anchor);
    expect(controller.savedGoal!.recurrenceCount, 22);
    expect(controller.savedGoal!.stepUpPercent, 5);
    expect(first.status, GoalOccurrenceStatus.open.name);
  });

  testWidgets(
      'turning off step-up retains accrued amount in a new schedule revision',
      (tester) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final today = DateTime.now();
    final goal = SavingsGoal(
        title: 'Growing saving',
        type: 'investment',
        targetAmount: 5000,
        targetDate: null,
        priority: 'medium',
        goalMode: 'recurringContribution',
        cycleTargetAmount: 5000,
        recurrenceFrequency: 'monthly',
        recurrenceAnchorDate: DateTime(today.year - 1, today.month, today.day),
        recurrenceEndType: 'ongoing',
        stepUpPercent: 10,
        stepUpIntervalMonths: 12);
    final current = GoalScheduleService.currentWindow(goal, today)!;
    final closed = GoalScheduleService.occurrenceForWindow(goal, current)
      ..status = GoalOccurrenceStatus.skipped.name;
    final controller = _GoalControllerStub();
    Get.put<GoalController>(controller);
    Get.put<HomeController>(_HomeControllerStub());
    Get.put<RecurringGoalService>(_RecurringGoalServiceStub(closed));
    await tester
        .pumpWidget(GetMaterialApp(home: RecurringGoalEditScreen(goal: goal)));
    await tester.pumpAndSettle();
    final entry = find.byKey(const ValueKey('goal-step-up-entry'));
    await tester.scrollUntilVisible(entry, 250,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    final remove = find.byKey(const ValueKey('goal-step-up-remove'));
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    final save = find.byKey(const ValueKey('recurring-goal-edit-save-button'));
    await tester.scrollUntilVisible(save, 350,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(controller.updateCalls, 1);
    expect(controller.savedGoal!.stepUpPercent, isNull);
    expect(controller.savedGoal!.cycleTargetAmount, 5500);
    expect(controller.savedGoal!.scheduleVersion, 2);
    expect(closed.targetAmount, 5500);
  });

  testWidgets(
    'category and priority edits keep the recurring schedule revision',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final today = DateTime.now();
      final goal = SavingsGoal(
        title: 'Investment SIP',
        type: GoalType.investment.name,
        targetAmount: 5000,
        targetDate: null,
        priority: Priority.medium.name,
        uuid: 'recurring-editor-category-priority',
        goalMode: GoalMode.recurringContribution.name,
        cycleTargetAmount: 5000,
        recurrenceFrequency: RecurrenceFrequency.monthly.name,
        recurrenceAnchorDate: today.add(const Duration(days: 10)),
        recurrenceEndType: RecurrenceEndType.occurrenceCount.name,
        recurrenceCount: 1,
        fundingFrequency: FundingFrequency.monthly.name,
        scheduleVersion: 7,
      )..id = 4;
      final currentWindow = GoalScheduleService.currentWindow(goal, today)!;
      final closedCurrent = GoalScheduleService.occurrenceForWindow(
        goal,
        currentWindow,
      )
        ..status = GoalOccurrenceStatus.fulfilled.name
        ..fulfilledAmount = goal.effectiveCycleTarget
        ..fulfilledAt = today;
      final goalController = _GoalControllerStub();
      Get.put<GoalController>(goalController);
      Get.put<HomeController>(_HomeControllerStub());
      Get.put<RecurringGoalService>(
        _RecurringGoalServiceStub(closedCurrent),
      );

      await tester.pumpWidget(
        GetMaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => RecurringGoalEditScreen(goal: goal),
                    ),
                  ),
                  child: const Text('Open editor'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open editor'));
      await tester.pumpAndSettle();

      final category =
          find.byKey(const ValueKey('recurring-goal-category-dropdown'));
      await tester.ensureVisible(category);
      await tester.tap(category);
      await tester.pumpAndSettle();
      await tester.tap(find.text('School & education').last);
      await tester.pumpAndSettle();

      final priority =
          find.byKey(const ValueKey('recurring-goal-priority-dropdown'));
      await tester.ensureVisible(priority);
      await tester.tap(priority);
      await tester.pumpAndSettle();
      await tester.tap(find.text('High').last);
      await tester.pumpAndSettle();

      final save =
          find.byKey(const ValueKey('recurring-goal-edit-save-button'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();

      expect(goalController.updateCalls, 1);
      expect(goalController.savedGoal?.type, GoalType.education.name);
      expect(goalController.savedGoal?.priority, Priority.high.name);
      expect(goalController.savedGoal?.scheduleVersion, 7);
      expect(goal.type, GoalType.education.name);
      expect(goal.priority, Priority.high.name);
      expect(goal.scheduleVersion, 7);
    },
  );

  testWidgets(
    'a closed current cycle anchors a schedule revision at the next due date',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final today = DateTime.now();
      final goal = SavingsGoal(
        title: 'Home loan EMI',
        type: GoalType.loanPrepayment.name,
        targetAmount: 32000,
        targetDate: null,
        priority: Priority.high.name,
        uuid: 'recurring-editor-next-cycle',
        goalMode: GoalMode.recurringObligation.name,
        cycleTargetAmount: 32000,
        recurrenceFrequency: RecurrenceFrequency.monthly.name,
        recurrenceAnchorDate: today.add(const Duration(days: 10)),
        recurrenceEndType: RecurrenceEndType.ongoing.name,
        fundingFrequency: FundingFrequency.monthly.name,
        scheduleVersion: 7,
      )..id = 5;
      final currentWindow = GoalScheduleService.currentWindow(goal, today)!;
      final nextWindow = GoalScheduleService.windowForIndex(
        goal,
        currentWindow.index + 1,
      )!;
      final closedCurrent = GoalScheduleService.occurrenceForWindow(
        goal,
        currentWindow,
      )
        ..status = GoalOccurrenceStatus.fulfilled.name
        ..fulfilledAmount = goal.effectiveCycleTarget
        ..fulfilledAt = today;
      final goalController = _GoalControllerStub();
      Get.put<GoalController>(goalController);
      Get.put<HomeController>(_HomeControllerStub());
      Get.put<RecurringGoalService>(
        _RecurringGoalServiceStub(closedCurrent),
      );

      await tester.pumpWidget(
        GetMaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => RecurringGoalEditScreen(goal: goal),
                    ),
                  ),
                  child: const Text('Open editor'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open editor'));
      await tester.pumpAndSettle();

      final amount =
          find.byKey(const ValueKey('recurring-goal-cycle-amount-input'));
      await tester.ensureVisible(amount);
      await tester.enterText(amount, '33000');
      await tester.pump();

      final save =
          find.byKey(const ValueKey('recurring-goal-edit-save-button'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();

      expect(goalController.updateCalls, 1);
      expect(goalController.savedGoal?.scheduleVersion, 8);
      expect(
        goalController.savedGoal?.recurrenceAnchorDate,
        nextWindow.dueDate,
      );
      expect(goal.scheduleVersion, 8);
      expect(goal.recurrenceAnchorDate, nextWindow.dueDate);
    },
  );

  testWidgets(
    'a closed final cycle blocks schedule changes without duplicating it',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final today = DateTime.now();
      final goal = SavingsGoal(
        title: 'Last school fee',
        type: GoalType.education.name,
        targetAmount: 15000,
        targetDate: null,
        priority: Priority.high.name,
        uuid: 'recurring-editor-final-cycle',
        goalMode: GoalMode.recurringObligation.name,
        cycleTargetAmount: 15000,
        recurrenceFrequency: RecurrenceFrequency.monthly.name,
        recurrenceAnchorDate: today.add(const Duration(days: 10)),
        recurrenceEndType: RecurrenceEndType.occurrenceCount.name,
        recurrenceCount: 1,
        fundingFrequency: FundingFrequency.monthly.name,
        scheduleVersion: 7,
      )..id = 6;
      final currentWindow = GoalScheduleService.currentWindow(goal, today)!;
      final originalAnchor = goal.recurrenceAnchorDate;
      final closedCurrent = GoalScheduleService.occurrenceForWindow(
        goal,
        currentWindow,
      )
        ..status = GoalOccurrenceStatus.fulfilled.name
        ..fulfilledAmount = goal.effectiveCycleTarget
        ..fulfilledAt = today;
      final goalController = _GoalControllerStub();
      Get.put<GoalController>(goalController);
      Get.put<HomeController>(_HomeControllerStub());
      Get.put<RecurringGoalService>(
        _RecurringGoalServiceStub(closedCurrent),
      );

      await tester.pumpWidget(
        GetMaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => RecurringGoalEditScreen(goal: goal),
                    ),
                  ),
                  child: const Text('Open editor'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open editor'));
      await tester.pumpAndSettle();

      final amount =
          find.byKey(const ValueKey('recurring-goal-cycle-amount-input'));
      await tester.ensureVisible(amount);
      await tester.enterText(amount, '16000');
      await tester.pump();

      final save =
          find.byKey(const ValueKey('recurring-goal-edit-save-button'));
      await tester.ensureVisible(save);
      await tester.pump();
      expect(
        find.textContaining('This plan has no later cycle.'),
        findsOneWidget,
      );

      await tester.tap(save);
      await tester.pump();

      expect(goalController.updateCalls, 0);
      expect(goal.scheduleVersion, 7);
      expect(goal.recurrenceAnchorDate, originalAnchor);
    },
  );

  testWidgets(
    'an open current cycle blocks a due-plan change with resolution guidance',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final today = DateTime.now();
      final goal = SavingsGoal(
        title: 'Home loan EMI',
        type: GoalType.loanPrepayment.name,
        targetAmount: 32000,
        targetDate: null,
        priority: Priority.high.name,
        uuid: 'recurring-editor-open-cycle',
        goalMode: GoalMode.recurringObligation.name,
        cycleTargetAmount: 32000,
        recurrenceFrequency: RecurrenceFrequency.monthly.name,
        recurrenceAnchorDate: today.add(const Duration(days: 10)),
        recurrenceEndType: RecurrenceEndType.ongoing.name,
        fundingFrequency: FundingFrequency.monthly.name,
        scheduleVersion: 3,
      )..id = 7;
      final currentWindow = GoalScheduleService.currentWindow(goal, today)!;
      final openCurrent = GoalScheduleService.occurrenceForWindow(
        goal,
        currentWindow,
      );
      final goalController = _GoalControllerStub();
      Get.put<GoalController>(goalController);
      Get.put<HomeController>(_HomeControllerStub());
      Get.put<RecurringGoalService>(
        _RecurringGoalServiceStub(
          openCurrent,
          unresolvedOccurrences: [openCurrent],
        ),
      );

      await tester.pumpWidget(
        GetMaterialApp(
          home: RecurringGoalEditScreen(goal: goal),
        ),
      );
      await tester.pumpAndSettle();

      final frequency =
          find.byKey(const ValueKey('recurring-goal-frequency-dropdown'));
      await tester.ensureVisible(frequency);
      await tester.tap(frequency);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Weekly').last);
      await tester.pumpAndSettle();

      expect(find.textContaining('Resolve the open cycle'), findsOneWidget);
      final save =
          find.byKey(const ValueKey('recurring-goal-edit-save-button'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pump();

      expect(goalController.updateCalls, 0);
      expect(goal.scheduleVersion, 3);
    },
  );

  testWidgets(
    'a finished recurring plan keeps plan controls locked but saves metadata',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final today = DateTime.now();
      final goal = SavingsGoal(
        title: 'Finished SIP',
        type: GoalType.investment.name,
        targetAmount: 50000,
        targetDate: null,
        priority: Priority.medium.name,
        uuid: 'recurring-editor-finished',
        completed: true,
        goalMode: GoalMode.recurringContribution.name,
        cycleTargetAmount: 5000,
        overallTargetAmount: 50000,
        recurrenceFrequency: RecurrenceFrequency.monthly.name,
        recurrenceAnchorDate: today.add(const Duration(days: 10)),
        recurrenceEndType: RecurrenceEndType.ongoing.name,
        scheduleVersion: 4,
      )..id = 8;
      final currentWindow = GoalScheduleService.currentWindow(goal, today)!;
      final closedCurrent = GoalScheduleService.occurrenceForWindow(
        goal,
        currentWindow,
      )
        ..status = GoalOccurrenceStatus.fulfilled.name
        ..fulfilledAmount = 5000
        ..fulfilledAt = today;
      final goalController = _GoalControllerStub();
      Get.put<GoalController>(goalController);
      Get.put<HomeController>(_HomeControllerStub());
      Get.put<RecurringGoalService>(
        _RecurringGoalServiceStub(closedCurrent),
      );

      await tester.pumpWidget(
        GetMaterialApp(home: RecurringGoalEditScreen(goal: goal)),
      );
      await tester.pumpAndSettle();

      final amount = tester.widget<TextFormField>(
        find.byKey(const ValueKey('recurring-goal-cycle-amount-input')),
      );
      expect(amount.enabled, isFalse);
      expect(find.textContaining('This plan is finished.'), findsOneWidget);

      final priority =
          find.byKey(const ValueKey('recurring-goal-priority-dropdown'));
      await tester.ensureVisible(priority);
      await tester.tap(priority);
      await tester.pumpAndSettle();
      await tester.tap(find.text('High').last);
      await tester.pumpAndSettle();

      final reminders =
          find.byKey(const ValueKey('recurring-goal-reminders-toggle'));
      for (var index = 0; index < 12 && reminders.evaluate().isEmpty; index++) {
        await tester.drag(
          find.byType(ListView),
          const Offset(0, -700),
        );
        await tester.pumpAndSettle();
      }
      expect(reminders, findsOneWidget);
      await tester.tap(reminders);
      await tester.pump();

      final save =
          find.byKey(const ValueKey('recurring-goal-edit-save-button'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();

      expect(goalController.updateCalls, 1);
      expect(goalController.savedGoal?.priority, Priority.high.name);
      expect(goalController.savedGoal?.completed, isTrue);
      expect(goalController.savedGoal?.remindersMuted, isTrue);
      expect(goalController.savedGoal?.scheduleVersion, 4);
    },
  );
}
