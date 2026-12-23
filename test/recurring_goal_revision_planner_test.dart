import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/recurring_goal_edit_screen.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/recurring_goal_revision_planner.dart';
import 'package:goal_x/services/recurring_goal_service.dart';

class _HeldRevisionService extends RecurringGoalService {
  final result = Completer<RecurringScheduleRevisionState>();

  @override
  // The test controls only the readiness boundary, without database startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<RecurringScheduleRevisionState> inspectScheduleRevision(
          SavingsGoal goal,
          {DateTime? now}) =>
      result.future;
}

class _EditorHomeController extends HomeController {
  @override
  // The widget boundary does not start backup or storage services.
  // ignore: must_call_super
  void onInit() {
    selectedCurrency.value =
        Currency(name: 'Indian Rupee', symbol: '₹', exchangeRateToUSD: 1);
  }
}

SavingsGoal sourceGoal() => SavingsGoal(
      uuid: 'retirement',
      title: 'Retirement',
      type: 'investment',
      priority: 'high',
      targetAmount: 5000,
      targetDate: DateTime(2040),
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 5000,
      recurrenceFrequency: 'monthly',
      recurrenceAnchorDate: DateTime(2025, 1, 5),
      recurrenceEndType: 'occurrenceCount',
      recurrenceCount: 36,
      stepUpPercent: 10,
      stepUpAnchorDate: DateTime(2025, 1, 5),
      monthlyCommitment: 300,
      checkInDay: 8,
      pulseStartedAt: DateTime(2024),
      pulsePaused: true,
      archived: true,
      deletedAt: DateTime(2024, 12),
      created_at: DateTime(2024),
      updated_at: DateTime(2025),
    )
      ..id = 19
      ..currentAmount = 234.56;

RecurringGoalRevisionBaseline readyBaseline(SavingsGoal source) =>
    RecurringGoalRevisionBaseline(
      asOf: DateTime(2026, 1, 1),
      anchor: DateTime(2026, 2, 5),
      count: 23,
      minimumAnchor: DateTime(2026, 2, 5),
      readiness: RecurringRevisionReadiness.ready,
    );

RecurringGoalRevisionDraft draft(
  SavingsGoal source,
  RecurringGoalRevisionBaseline baseline, {
  String? title,
  double? amount,
  double? percent = 10,
  int months = 12,
  RecurrenceFrequency? frequency,
  int interval = 1,
  RecurrenceEndType? endType,
  DateTime? endDate,
  int? count,
  double? overall,
  DateTime? anchor,
}) =>
    RecurringGoalRevisionDraft(
      title: title ?? source.title!,
      type: source.type!,
      priority: source.priority!,
      cycleAmount: amount ?? source.effectiveCycleTarget,
      overallTarget: overall,
      trackOverallTarget: overall != null,
      frequency: frequency ?? source.resolvedRecurrenceFrequency,
      interval: interval,
      anchor: anchor ?? baseline.anchor,
      endType: endType ?? source.resolvedRecurrenceEndType,
      endDate: endDate ?? baseline.endDate,
      count: count ?? baseline.count,
      fundingFrequency: source.resolvedFundingFrequency,
      carryForward: source.carryForward,
      remindersEnabled: !source.remindersMuted,
      stepUpPercent: percent,
      stepUpIntervalMonths: months,
    );

void main() {
  test('one-time sources cannot enter the recurring planner', () {
    final source = sourceGoal()..goalMode = GoalMode.oneTime.name;
    final baseline = readyBaseline(source);
    expect(
        () => RecurringGoalRevisionPlanner.candidate(
            source, baseline, draft(source, baseline)),
        throwsArgumentError);
    expect(
        () => RecurringGoalRevisionPlanner.validatedCandidate(
            source, baseline, draft(source, baseline)),
        throwsArgumentError);
  });

  test('minimum boundary uses civil dates rather than time of day', () {
    final source = sourceGoal();
    final baseline = RecurringGoalRevisionBaseline(
        asOf: DateTime(2026),
        anchor: DateTime(2026, 2, 5),
        count: 23,
        minimumAnchor: DateTime(2026, 2, 5, 20),
        readiness: RecurringRevisionReadiness.ready);
    expect(
        RecurringGoalRevisionPlanner.validatedCandidate(
                source, baseline, draft(source, baseline, amount: 6000))
            .recurrenceAnchorDate,
        DateTime(2026, 2, 5));
  });

  testWidgets(
      'late readiness preserves the occurrence count edited while pending',
      (tester) async {
    Get.testMode = true;
    addTearDown(Get.reset);
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final source = sourceGoal()
      ..recurrenceAnchorDate = DateTime.now().add(const Duration(days: 10))
      ..recurrenceCount = 8;
    final service = _HeldRevisionService();
    Get.put<HomeController>(_EditorHomeController());
    Get.put<RecurringGoalService>(service);
    await tester.pumpWidget(
        GetMaterialApp(home: RecurringGoalEditScreen(goal: source)));
    await tester.pump();
    final count =
        find.byKey(const ValueKey('recurring-goal-occurrence-count-input'));
    await tester.ensureVisible(count);
    await tester.enterText(count, '3');
    await tester.pump();
    service.result.complete(RecurringScheduleRevisionState(
        canRevise: true,
        message: '',
        unresolvedOccurrences: const [],
        nextAnchor: DateTime.now().add(const Duration(days: 40))));
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(count).controller!.text, '3');
    expect(source.recurrenceCount, 8);
    expect(source.scheduleVersion, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('initial finite baseline and closed-current count rebase are distinct',
      () {
    final source = sourceGoal()..deletedAt = null;
    final asOf = DateTime(2026, 1, 1, 23);
    final initial = RecurringGoalRevisionBaseline.initial(source, asOf: asOf);
    final current = GoalScheduleService.currentWindow(source, asOf)!;
    expect(initial.asOf, DateTime(2026, 1, 1));
    expect(initial.count, 36 - current.index);
    expect(
        RecurringGoalRevisionBaseline.remainingAfterCurrent(
            source, current.index),
        initial.count! - 1);
  });

  test('initial end date clamps leap anniversary without mutating source', () {
    final source = sourceGoal()
      ..recurrenceAnchorDate = DateTime(2024, 2, 29)
      ..recurrenceEndType = 'endDate'
      ..recurrenceEndDate = null;
    final initial = RecurringGoalRevisionBaseline.initial(source,
        asOf: DateTime(2024, 2, 29));
    expect(initial.endDate, DateTime(2025, 2, 28));
    expect(source.recurrenceEndDate, isNull);
  });

  test('no-op retains original anchor/count/version and every identity field',
      () {
    final source = sourceGoal();
    final before = source.toJson();
    final baseline = readyBaseline(source);
    final input = draft(source, baseline);
    expect(RecurringGoalRevisionPlanner.hasChanges(source, baseline, input),
        isFalse);
    final result = RecurringGoalRevisionPlanner.validatedCandidate(
        source, baseline, input);
    expect(result.toJson(), before);
    expect(result.id, 19);
    expect(result.currentAmount, 234.56);
    expect(identical(result, source), isFalse);
    expect(source.toJson(), before);
  });

  test('schedule revision rebases finite count once and preserves anniversary',
      () {
    final source = sourceGoal();
    final baseline = readyBaseline(source);
    final result = RecurringGoalRevisionPlanner.validatedCandidate(
        source,
        baseline,
        draft(source, baseline, frequency: RecurrenceFrequency.quarterly));
    expect(result.recurrenceCount, 23);
    expect(result.recurrenceAnchorDate, baseline.anchor);
    expect(result.scheduleVersion, 2);
    expect(result.stepUpAnchorDate, source.stepUpAnchorDate);
    expect(source.recurrenceCount, 36);
    expect(source.scheduleVersion, 1);
  });

  test('changing amount, percentage or interval resets anniversary', () {
    final source = sourceGoal();
    final baseline = readyBaseline(source);
    for (final input in [
      draft(source, baseline, amount: 6000),
      draft(source, baseline, percent: 15),
      draft(source, baseline, months: 1)
    ]) {
      final result = RecurringGoalRevisionPlanner.validatedCandidate(
          source, baseline, input);
      expect(result.stepUpAnchorDate, baseline.anchor);
      expect(result.scheduleVersion, 2);
    }
    expect(
        RecurringGoalRevisionPlanner.validatedCandidate(
                source, baseline, draft(source, baseline, percent: null))
            .stepUpAnchorDate,
        isNull);
  });

  test('disabled rule keeps accrued growth; repeated toggle does not compound',
      () {
    final source = sourceGoal();
    final anchor = DateTime(2026, 2, 5);
    final rebased = RecurringGoalRevisionPlanner.amountAfterStepUpChange(
        source: source,
        currentAmount: 5000,
        amountExplicitlyOverridden: false,
        currentPercent: 10,
        currentIntervalMonths: 12,
        nextPercent: null,
        nextIntervalMonths: 12,
        anchor: anchor);
    expect(rebased, 5500);
    expect(
        RecurringGoalRevisionPlanner.amountAfterStepUpChange(
            source: source,
            currentAmount: rebased,
            amountExplicitlyOverridden: true,
            currentPercent: null,
            currentIntervalMonths: 12,
            nextPercent: 20,
            nextIntervalMonths: 12,
            anchor: anchor),
        5500);
  });

  test(
      'explicit old-base override wins; unchanged rule and new rule do not rebase',
      () {
    final source = sourceGoal();
    double? changed({bool explicit = false, double? next}) =>
        RecurringGoalRevisionPlanner.amountAfterStepUpChange(
            source: source,
            currentAmount: 5000,
            amountExplicitlyOverridden: explicit,
            currentPercent: source.stepUpPercent,
            currentIntervalMonths: 12,
            nextPercent: next,
            nextIntervalMonths: 12,
            anchor: DateTime(2026, 2, 5));
    expect(changed(explicit: true), 5000);
    expect(changed(next: 10), 5000);
    source.stepUpPercent = null;
    expect(changed(next: 10), 5000);
  });

  test('metadata remains editable without readiness and at revision limit', () {
    final source = sourceGoal()
      ..scheduleVersion = 9999
      ..completed = true;
    final baseline = RecurringGoalRevisionBaseline(
        asOf: DateTime(2026),
        anchor: DateTime(2026, 2, 5),
        count: 23,
        readiness: RecurringRevisionReadiness.unavailable,
        blockMessage: 'Offline');
    final result = RecurringGoalRevisionPlanner.validatedCandidate(
        source, baseline, draft(source, baseline, title: 'New title'));
    expect(result.title, 'New title');
    expect(result.scheduleVersion, 9999);
    expect(result.recurrenceAnchorDate, source.recurrenceAnchorDate);
  });

  test('changed plan fails closed on pending, unavailable, minimum and limit',
      () {
    final source = sourceGoal();
    final ready = readyBaseline(source);
    for (final baseline in [
      RecurringGoalRevisionBaseline(
          asOf: ready.asOf, anchor: ready.anchor, count: 23),
      RecurringGoalRevisionBaseline(
          asOf: ready.asOf,
          anchor: ready.anchor,
          count: 23,
          readiness: RecurringRevisionReadiness.unavailable,
          blockMessage: 'Unresolved'),
    ]) {
      expect(
          () => RecurringGoalRevisionPlanner.candidate(
              source, baseline, draft(source, baseline, amount: 6000)),
          throwsStateError);
    }
    expect(
        () => RecurringGoalRevisionPlanner.candidate(
            source, ready, draft(source, ready, anchor: DateTime(2026, 1, 5))),
        throwsStateError);
    source.scheduleVersion = 9999;
    expect(
        () => RecurringGoalRevisionPlanner.candidate(
            source, ready, draft(source, ready, amount: 6000)),
        throwsStateError);
    source.scheduleVersion = 1;
    source.completed = true;
    expect(
        () => RecurringGoalRevisionPlanner.candidate(
            source, ready, draft(source, ready, amount: 6000)),
        throwsStateError);
  });

  test(
      'validated entry rejects invalid interval, count, dates, corpus and step-up',
      () {
    final source = sourceGoal();
    final baseline = readyBaseline(source);
    for (final input in [
      draft(source, baseline, interval: 0),
      draft(source, baseline, count: 0),
      draft(source, baseline,
          endType: RecurrenceEndType.endDate, endDate: DateTime(2026, 1, 1)),
      draft(source, baseline, percent: double.nan),
      draft(source, baseline, percent: 101),
      draft(source, baseline, months: 6),
      draft(source, baseline, overall: 100),
    ]) {
      expect(
          () => RecurringGoalRevisionPlanner.validatedCandidate(
              source, baseline, input),
          throwsStateError);
    }
  });
}
