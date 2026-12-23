import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/data/local/hive/adapters/savings_goal_adapter.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:goal_x/widgets/goal_step_up_field.dart';
import 'package:hive/hive.dart';

SavingsGoal plan({DateTime? anchor, double? percent = 10, int months = 12}) =>
    SavingsGoal(
      title: 'Retirement',
      type: 'investment',
      targetAmount: 5000000,
      overallTargetAmount: 5000000,
      targetDate: null,
      priority: 'medium',
      goalMode: 'recurringContribution',
      cycleTargetAmount: 5000,
      recurrenceAnchorDate: anchor ?? DateTime(2026, 10, 20),
      recurrenceFrequency: 'monthly',
      recurrenceEndType: 'ongoing',
      stepUpPercent: percent,
      stepUpIntervalMonths: months,
      created_at: anchor ?? DateTime(2026, 10, 20),
      updated_at: DateTime(2026, 10, 20),
    );

void main() {
  testWidgets('enabling step-up uses the revised first due date in its preview',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final goal = plan(anchor: DateTime(2027, 1, 1), percent: null)
      ..cycleTargetAmount = 605
      ..stepUpAnchorDate = DateTime(2026, 12, 1)
      ..recurrenceEndType = 'occurrenceCount'
      ..recurrenceCount = 22;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalStepUpField(
          goal: goal,
          currencySymbol: '₹',
          onChanged: (_, __) {},
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('goal-step-up-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('5%'));
    await tester.pumpAndSettle();
    final preview = tester
        .widget<Text>(find.byKey(const ValueKey('goal-step-up-preview')))
        .data!;
    expect(preview, contains('635.25'));
    expect(preview, contains('1 Jan 2028'));
    expect(goal.stepUpPercent, isNull);
    expect(goal.stepUpAnchorDate, DateTime(2026, 12, 1));
  });

  testWidgets('active step-up preserves its anniversary until the rule changes',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final goal = plan(anchor: DateTime(2027, 1, 1), percent: 5)
      ..cycleTargetAmount = 605
      ..stepUpAnchorDate = DateTime(2026, 12, 1);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalStepUpField(
          goal: goal,
          currencySymbol: '₹',
          onChanged: (_, __) {},
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('goal-step-up-entry')));
    await tester.pumpAndSettle();
    String preview() => tester
        .widget<Text>(find.byKey(const ValueKey('goal-step-up-preview')))
        .data!;
    expect(preview(), contains('1 Dec 2027'));
    await tester.tap(find.text('10%'));
    await tester.pumpAndSettle();
    expect(preview(), contains('665.50'));
    expect(preview(), contains('1 Jan 2028'));
    expect(goal.stepUpPercent, 5);
    expect(goal.stepUpAnchorDate, DateTime(2026, 12, 1));
  });

  test('disabled and legacy plans keep flat targets', () {
    final goal = plan(percent: null);
    final legacy = goal.toJson()
      ..remove('stepUpPercent')
      ..remove('stepUpIntervalMonths')
      ..remove('stepUpAnchorDate');
    final restored = SavingsGoal.fromJson(legacy);
    expect(restored.stepUpPercent, isNull);
    expect(restored.stepUpIntervalMonths, 12);
    expect(GoalScheduleService.contributionTargetOn(restored, DateTime(2040)),
        5000);
  });

  test('annual increase compounds on the exact anniversary, corpus unchanged',
      () {
    final goal = plan();
    expect(
        GoalScheduleService.contributionTargetOn(goal, DateTime(2027, 10, 19)),
        5000);
    expect(
        GoalScheduleService.contributionTargetOn(goal, DateTime(2027, 10, 20)),
        5500);
    expect(
        GoalScheduleService.contributionTargetOn(goal, DateTime(2028, 10, 20)),
        6050);
    expect(goal.cycleTargetAmount, 5000);
    expect(goal.overallTargetAmount, 5000000);
    expect(goal.currentAmount, 0);
  });

  test('monthly anniversaries clamp month end without cumulative date drift',
      () {
    final goal = plan(anchor: DateTime(2028, 1, 31), months: 1);
    expect(
        GoalScheduleService.contributionTargetOn(goal, DateTime(2028, 2, 28)),
        5000);
    expect(
        GoalScheduleService.contributionTargetOn(goal, DateTime(2028, 2, 29)),
        5500);
    expect(
        GoalScheduleService.contributionTargetOn(goal, DateTime(2028, 3, 30)),
        5500);
    expect(
        GoalScheduleService.contributionTargetOn(goal, DateTime(2028, 3, 31)),
        6050);
  });

  test('leap-day annual anchor returns to February 29 in leap years', () {
    final goal = plan(anchor: DateTime(2028, 2, 29));
    expect(
        GoalScheduleService.contributionTargetOn(goal, DateTime(2029, 2, 28)),
        5500);
    expect(
        GoalScheduleService.contributionTargetOn(goal, DateTime(2032, 2, 28)),
        6655);
    expect(
        GoalScheduleService.contributionTargetOn(goal, DateTime(2032, 2, 29)),
        7320.5);
  });

  test('decimal midpoint rounding is half-up at each increase', () {
    expect(LedgerMath.increasePercentRounded(1, .5), 1.01);
    expect(LedgerMath.increasePercentRounded(1.01, .5), 1.02);
  });

  test('finite plans disclose no increase and use stepped total', () {
    final goal = plan()
      ..recurrenceEndType = 'occurrenceCount'
      ..recurrenceCount = 12;
    expect(
        GoalScheduleService.nextStepUpWindow(goal, goal.recurrenceAnchorDate!),
        isNull);
    expect(stepUpPreview(goal, '₹'), contains('ends before'));
    goal.recurrenceCount = 24;
    expect(GoalScheduleService.plannedContributionsBefore(goal, 24), 126000);
    expect(
        GoalScheduleService.nextStepUpWindow(goal, goal.recurrenceAnchorDate!)
            ?.index,
        12);
  });

  test('long-plan total agrees with individual cycle targets', () {
    final goal = plan(percent: 0.01, months: 1);
    var expected = 0.0;
    for (var index = 0; index < 120; index++) {
      expected = LedgerMath.addAmounts(
          expected,
          GoalScheduleService.contributionTargetOn(
              goal, GoalScheduleService.dueDateForIndex(goal, index)));
    }
    expect(GoalScheduleService.plannedContributionsBefore(goal, 120), expected);
    expect(GoalScheduleService.plannedContributionsBefore(goal, 10000),
        greaterThan(50000000));
  });

  test(
      'snapshot and carry-forward use variable prior targets even before materialization',
      () {
    final goal = plan(months: 1);
    final tx = AccountTransaction(
        id: 1,
        accountId: 1,
        uuid: 'saving',
        accountUuid: 'account',
        goalUuid: goal.uuid,
        amount: 11500,
        type: 'credit',
        date: DateTime(2026, 10, 20));
    final snapshot = GoalScheduleService.calculate(
        goal: goal,
        transactions: [tx],
        occurrences: [],
        now: DateTime(2026, 12, 20))!;
    expect(snapshot.targetAmount, 6050);
    expect(snapshot.recordedAmount, 1000);
    expect(snapshot.gap, 5050);
    final partialHistory = [
      GoalScheduleService.occurrenceForWindow(
          goal, GoalScheduleService.windowForIndex(goal, 0)!)
    ];
    final partial = GoalScheduleService.calculate(
        goal: goal,
        transactions: [tx],
        occurrences: partialHistory,
        now: DateTime(2026, 12, 20))!;
    expect(partial.recordedAmount, snapshot.recordedAmount);
  });

  test('persisted occurrence target and historical revision stay intact', () {
    final goal = plan(months: 1);
    final window = GoalScheduleService.windowForIndex(goal, 2)!;
    final occurrence = GoalScheduleService.occurrenceForWindow(goal, window);
    expect(occurrence.targetAmount, 6050);
    expect(GoalScheduleService.isOccurrenceCompatibleWithGoal(goal, occurrence),
        isTrue);
    goal
      ..scheduleVersion = 2
      ..stepUpPercent = null
      ..cycleTargetAmount = 6050;
    expect(GoalScheduleService.isOccurrenceCompatibleWithGoal(goal, occurrence),
        isTrue);
    expect(occurrence.targetAmount, 6050);
  });

  test('invalid configurations fail validation', () {
    for (final percent in [0.0, -1.0, 100.01, double.nan, double.infinity]) {
      expect(GoalScheduleService.validate(plan(percent: percent)), isNotNull);
    }
    expect(GoalScheduleService.validate(plan(months: 6)), isNotNull);
    expect(
        GoalScheduleService.validate(plan()..goalMode = 'oneTime'), isNotNull);
    expect(
        GoalScheduleService.validate(plan()..goalMode = 'recurringObligation'),
        isNotNull);
  });

  test('Hive close/reopen and JSON preserve the complete step-up rule',
      () async {
    final directory = await Directory.systemTemp.createTemp('goal-step-up-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(0)) {
      Hive.registerAdapter(SavingsGoalAdapter());
    }
    try {
      var box = await Hive.openBox<SavingsGoal>('step-up');
      final goal = plan(months: 1)..stepUpAnchorDate = DateTime(2026, 10, 20);
      await box.put('goal', goal);
      await box.close();
      box = await Hive.openBox<SavingsGoal>('step-up');
      final read = box.get('goal')!;
      expect(read.toJson(), goal.toJson());
      final restored = SavingsGoal.fromJson(read.toJson());
      expect(
          GoalScheduleService.contributionTargetOn(
              restored, DateTime(2027, 1, 20)),
          6655);
      await box.close();
    } finally {
      await directory.delete(recursive: true);
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets(
        'step-up sheet stages enable, cancel, validation and removal in $brightness',
        (tester) async {
      final goal = plan(percent: null);
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Scaffold(
              body: StatefulBuilder(
                  builder: (context, setState) => GoalStepUpField(
                        goal: goal,
                        currencySymbol: '₹',
                        onChanged: (percent, months) => setState(() {
                          goal.stepUpPercent = percent;
                          goal.stepUpIntervalMonths = months;
                        }),
                      )))));
      expect(find.byKey(const ValueKey('goal-step-up-percent')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('goal-step-up-entry')));
      await tester.pumpAndSettle();
      expect(find.text('10%'), findsOneWidget);
      expect(find.textContaining('5,500.00'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(goal.stepUpPercent, isNull);
      await tester.tap(find.byKey(const ValueKey('goal-step-up-entry')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('goal-step-up-percent')), '0');
      await tester.tap(find.byKey(const ValueKey('goal-step-up-save')));
      await tester.pumpAndSettle();
      expect(find.text('Enter a percentage from 0.01 to 100.'), findsOneWidget);
      await tester.tap(find.text('15%'));
      await tester.tap(find.text('Month'));
      await tester.tap(find.byKey(const ValueKey('goal-step-up-save')));
      await tester.pumpAndSettle();
      expect(goal.stepUpPercent, 15);
      expect(goal.stepUpIntervalMonths, 1);
      await tester.tap(find.byKey(const ValueKey('goal-step-up-entry')));
      await tester.pumpAndSettle();
      await tester
          .ensureVisible(find.byKey(const ValueKey('goal-step-up-remove')));
      await tester.tap(find.byKey(const ValueKey('goal-step-up-remove')));
      await tester.pumpAndSettle();
      expect(goal.stepUpPercent, isNull);
    });
  }
}
