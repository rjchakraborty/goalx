import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';

void main() {
  group('GoalScheduleService calendar rules', () {
    test('monthly anchors retain the intended day through short months', () {
      final goal = _recurringGoal(
        anchor: DateTime(2027, 1, 31),
        frequency: RecurrenceFrequency.monthly,
      );

      expect(
          GoalScheduleService.dueDateForIndex(goal, 0), DateTime(2027, 1, 31));
      expect(
          GoalScheduleService.dueDateForIndex(goal, 1), DateTime(2027, 2, 28));
      expect(
          GoalScheduleService.dueDateForIndex(goal, 2), DateTime(2027, 3, 31));
      expect(
          GoalScheduleService.dueDateForIndex(goal, 3), DateTime(2027, 4, 30));
    });

    test('yearly leap-day recurrence returns to leap day when available', () {
      final goal = _recurringGoal(
        anchor: DateTime(2028, 2, 29),
        frequency: RecurrenceFrequency.yearly,
      );

      expect(
          GoalScheduleService.dueDateForIndex(goal, 1), DateTime(2029, 2, 28));
      expect(
          GoalScheduleService.dueDateForIndex(goal, 4), DateTime(2032, 2, 29));
    });

    final frequencyCases = <({
      RecurrenceFrequency frequency,
      DateTime expected,
    })>[
      (
        frequency: RecurrenceFrequency.daily,
        expected: DateTime(2026, 1, 5),
      ),
      (
        frequency: RecurrenceFrequency.weekly,
        expected: DateTime(2026, 1, 29),
      ),
      (
        frequency: RecurrenceFrequency.monthly,
        expected: DateTime(2026, 5, 1),
      ),
      (
        frequency: RecurrenceFrequency.quarterly,
        expected: DateTime(2027, 1, 1),
      ),
      (
        frequency: RecurrenceFrequency.halfYearly,
        expected: DateTime(2028, 1, 1),
      ),
      (
        frequency: RecurrenceFrequency.yearly,
        expected: DateTime(2030, 1, 1),
      ),
    ];

    for (final testCase in frequencyCases) {
      test('${testCase.frequency.name} honors an interval greater than one',
          () {
        final goal = _recurringGoal(
          anchor: DateTime(2026, 1, 1),
          frequency: testCase.frequency,
          interval: 2,
        );

        expect(
          GoalScheduleService.dueDateForIndex(goal, 2),
          testCase.expected,
        );
      });
    }
  });

  group('GoalScheduleService end policies', () {
    test('ongoing schedule keeps exposing the current and next window', () {
      final goal = _recurringGoal(
        anchor: DateTime(2026, 7, 5),
        frequency: RecurrenceFrequency.monthly,
      );

      final current = GoalScheduleService.currentWindow(
        goal,
        DateTime(2026, 8, 1),
      );
      final next = GoalScheduleService.nextWindow(goal, DateTime(2026, 8, 1));

      expect(current?.index, 1);
      expect(current?.dueDate, DateTime(2026, 8, 5));
      expect(current?.scheduleEnded, isFalse);
      expect(next?.index, 2);
      expect(next?.dueDate, DateTime(2026, 9, 5));
    });

    test('occurrence-count schedule stops exactly after the configured count',
        () {
      final goal = _recurringGoal(
        anchor: DateTime(2026, 1, 31),
        frequency: RecurrenceFrequency.monthly,
        endType: RecurrenceEndType.occurrenceCount,
        count: 3,
      );

      final last = GoalScheduleService.currentWindow(
        goal,
        DateTime(2026, 3, 31),
      );
      final ended = GoalScheduleService.currentWindow(
        goal,
        DateTime(2026, 4, 1),
      );

      expect(last?.index, 2);
      expect(last?.dueDate, DateTime(2026, 3, 31));
      expect(
          GoalScheduleService.nextWindow(goal, DateTime(2026, 3, 31)), isNull);
      expect(ended?.index, 2);
      expect(ended?.scheduleEnded, isTrue);
    });

    test('end-date schedule includes a due date equal to its end date', () {
      final goal = _recurringGoal(
        anchor: DateTime(2026, 1, 31),
        frequency: RecurrenceFrequency.monthly,
        endType: RecurrenceEndType.endDate,
        endDate: DateTime(2026, 3, 31),
      );

      final last = GoalScheduleService.currentWindow(
        goal,
        DateTime(2026, 3, 1),
      );

      expect(last?.index, 2);
      expect(last?.dueDate, DateTime(2026, 3, 31));
      expect(
          GoalScheduleService.nextWindow(goal, DateTime(2026, 3, 1)), isNull);
    });
  });

  group('GoalScheduleService funding guidance', () {
    test('daily obligations with monthly funding expose aggregate risk', () {
      final guidance = GoalScheduleService.fundingGuidance(
        _recurringGoal(
          anchor: DateTime(2026, 7, 21),
          frequency: RecurrenceFrequency.daily,
          mode: GoalMode.recurringObligation,
          cycleTarget: 1000,
          funding: FundingFrequency.monthly,
        ),
        asOf: DateTime(2026, 7, 20),
      )!;

      expect(guidance.firstCycleSetAsideCount, 1);
      expect(guidance.firstCycleAmountPerSetAside, 1000);
      expect(guidance.requiresExactPerCyclePlanning, isTrue);
      expect(guidance.targetsBeforeNextFundingEvent, 31);
      expect(guidance.maximumReserveBeforeNextFundingEvent, 31000);
      expect(guidance.steadyStateAmountPerSetAside, 1000);
    });

    test('weekly obligations with monthly funding never divide one target', () {
      final guidance = GoalScheduleService.fundingGuidance(
        _recurringGoal(
          anchor: DateTime(2026, 7, 27),
          frequency: RecurrenceFrequency.weekly,
          mode: GoalMode.recurringObligation,
          cycleTarget: 8000,
          funding: FundingFrequency.monthly,
        ),
        asOf: DateTime(2026, 7, 20),
      )!;

      expect(guidance.requiresExactPerCyclePlanning, isTrue);
      expect(guidance.targetsBeforeNextFundingEvent, 5);
      expect(guidance.maximumReserveBeforeNextFundingEvent, 40000);
      expect(guidance.steadyStateAmountPerSetAside, 8000);
    });

    test('annual target near due separates catch-up from monthly steady pace',
        () {
      final guidance = GoalScheduleService.fundingGuidance(
        _recurringGoal(
          anchor: DateTime(2026, 7, 25),
          frequency: RecurrenceFrequency.yearly,
          mode: GoalMode.recurringObligation,
          cycleTarget: 12000,
          funding: FundingFrequency.monthly,
        ),
        asOf: DateTime(2026, 7, 20),
      )!;

      expect(guidance.firstCycleSetAsideCount, 1);
      expect(guidance.firstCycleAmountPerSetAside, 12000);
      expect(guidance.requiresExactPerCyclePlanning, isFalse);
      expect(guidance.steadyStateSetAsideCount, 12);
      expect(guidance.steadyStateAmountPerSetAside, 1000);
    });

    test('monthly target uses four guaranteed weekly set-asides', () {
      final guidance = GoalScheduleService.fundingGuidance(
        _recurringGoal(
          anchor: DateTime(2026, 8, 20),
          frequency: RecurrenceFrequency.monthly,
          mode: GoalMode.recurringObligation,
          cycleTarget: 10000,
          funding: FundingFrequency.weekly,
        ),
        asOf: DateTime(2026, 7, 20),
      )!;

      expect(guidance.requiresExactPerCyclePlanning, isFalse);
      expect(guidance.steadyStateSetAsideCount, 4);
      expect(guidance.steadyStateAmountPerSetAside, 2500);
    });
  });

  test('occurrence UUID is deterministic and schedule-version specific', () {
    const goalUuid = 'goal-emi';
    const cycleKey = 'v1:2026-08-05';
    final first = GoalOccurrence.deterministicUuid(
      goalUuid: goalUuid,
      scheduleVersion: 1,
      cycleKey: cycleKey,
    );
    final repeated = GoalOccurrence.deterministicUuid(
      goalUuid: goalUuid,
      scheduleVersion: 1,
      cycleKey: cycleKey,
    );
    final revised = GoalOccurrence.deterministicUuid(
      goalUuid: goalUuid,
      scheduleVersion: 2,
      cycleKey: 'v2:2026-08-05',
    );

    expect(repeated, first);
    expect(revised, isNot(first));
    expect(
      first,
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
  });

  test('current-version occurrence must exactly match its parent schedule', () {
    final goal = _recurringGoal(
      anchor: DateTime(2026, 7, 5),
      frequency: RecurrenceFrequency.monthly,
      cycleTarget: 32000,
      scheduleVersion: 2,
    );
    final window = GoalScheduleService.windowForIndex(goal, 1)!;
    final occurrence = GoalScheduleService.occurrenceForWindow(goal, window);

    expect(
      GoalScheduleService.isOccurrenceCompatibleWithGoal(goal, occurrence),
      isTrue,
    );

    final wrongTarget = GoalOccurrence.fromJson(occurrence.toJson())
      ..targetAmount = 31000;
    final wrongWindow = GoalOccurrence.fromJson(occurrence.toJson())
      ..windowStart = occurrence.windowStart.add(const Duration(days: 1));
    expect(
      GoalScheduleService.isOccurrenceCompatibleWithGoal(goal, wrongTarget),
      isFalse,
    );
    expect(
      GoalScheduleService.isOccurrenceCompatibleWithGoal(goal, wrongWindow),
      isFalse,
    );
  });

  test('occurrence cannot claim a schedule version newer than its parent', () {
    final goal = _recurringGoal(
      anchor: DateTime(2026, 7, 5),
      frequency: RecurrenceFrequency.monthly,
      scheduleVersion: 2,
    );
    final window = GoalScheduleService.windowForIndex(goal, 0)!;
    final futureVersion = GoalOccurrence(
      goalUuid: goal.uuid,
      cycleKey: 'v3:2026-07-05',
      windowStart: window.start,
      dueDate: window.dueDate,
      targetAmount: goal.effectiveCycleTarget,
      scheduleVersion: 3,
    );

    expect(
      GoalScheduleService.isOccurrenceCompatibleWithGoal(goal, futureVersion),
      isFalse,
    );
  });

  test('fulfilled obligations consume reserve before the current cycle', () {
    final goal = _recurringGoal(
      anchor: DateTime(2026, 7, 5),
      frequency: RecurrenceFrequency.monthly,
      mode: GoalMode.recurringObligation,
      cycleTarget: 32000,
    );
    final julyWindow = GoalScheduleService.currentWindow(
      goal,
      DateTime(2026, 7, 3),
    )!;
    final augustWindow = GoalScheduleService.currentWindow(
      goal,
      DateTime(2026, 8, 1),
    )!;
    final fulfilledJuly = GoalScheduleService.occurrenceForWindow(
      goal,
      julyWindow,
    )
      ..status = GoalOccurrenceStatus.fulfilled.name
      ..fulfilledAmount = 32000
      ..fulfilledAt = DateTime(2026, 7, 5);

    final snapshot = GoalScheduleService.calculate(
      goal: goal,
      transactions: [
        _transaction(
          amount: 40000,
          date: DateTime(2026, 7, 3),
          goalOccurrenceKey: julyWindow.occurrenceUuid,
        ),
        _transaction(
          amount: 12000,
          date: DateTime(2026, 8, 1),
          goalOccurrenceKey: augustWindow.occurrenceUuid,
        ),
      ],
      occurrences: [fulfilledJuly],
      now: DateTime(2026, 8, 1),
    )!;

    expect(snapshot.window.occurrenceUuid, augustWindow.occurrenceUuid);
    expect(snapshot.lifetimeNetContributions, 52000);
    expect(snapshot.availableReserve, 20000);
    expect(snapshot.recordedAmount, 20000);
    expect(snapshot.gap, 12000);
    expect(snapshot.status, GoalOccurrenceStatus.partial);
  });

  test('fractional carry-forward keeps a fully funded cycle ready', () {
    final goal = _recurringGoal(
        anchor: DateTime(2026, 7, 5),
        frequency: RecurrenceFrequency.monthly,
        cycleTarget: 0.10);
    final snapshot = GoalScheduleService.calculate(
        goal: goal,
        transactions: [
          _transaction(amount: 0.40, date: DateTime(2026, 7, 3)),
        ],
        occurrences: const [],
        now: DateTime(2026, 10, 1))!;
    expect(snapshot.window.index, 3);
    expect(snapshot.recordedAmount, 0.10);
    expect(snapshot.gap, 0);
    expect(snapshot.status, GoalOccurrenceStatus.funded);
  });

  test(
      'carry-forward contributions use lifetime surplus after prior cycle allocations',
      () {
    final goal = _recurringGoal(
      anchor: DateTime(2026, 7, 5),
      frequency: RecurrenceFrequency.monthly,
      cycleTarget: 6000,
      carryForward: true,
    );
    final julyWindow = GoalScheduleService.currentWindow(
      goal,
      DateTime(2026, 7, 3),
    )!;
    final augustWindow = GoalScheduleService.currentWindow(
      goal,
      DateTime(2026, 8, 1),
    )!;

    final snapshot = GoalScheduleService.calculate(
      goal: goal,
      transactions: [
        _transaction(
          amount: 8000,
          date: DateTime(2026, 7, 3),
          goalOccurrenceKey: julyWindow.occurrenceUuid,
        ),
        _transaction(
          amount: 1000,
          date: DateTime(2026, 8, 1),
          goalOccurrenceKey: augustWindow.occurrenceUuid,
        ),
      ],
      occurrences: const [],
      now: DateTime(2026, 8, 1),
    )!;

    expect(snapshot.window.index, 1);
    expect(snapshot.lifetimeNetContributions, 9000);
    expect(snapshot.recordedAmount, 3000);
    expect(snapshot.gap, 3000);
    expect(snapshot.status, GoalOccurrenceStatus.partial);
  });

  test('non-carry-forward contributions use only current-cycle transactions',
      () {
    final goal = _recurringGoal(
      anchor: DateTime(2026, 7, 5),
      frequency: RecurrenceFrequency.monthly,
      cycleTarget: 6000,
      carryForward: false,
    );
    final julyWindow = GoalScheduleService.currentWindow(
      goal,
      DateTime(2026, 7, 3),
    )!;
    final augustWindow = GoalScheduleService.currentWindow(
      goal,
      DateTime(2026, 8, 1),
    )!;

    final snapshot = GoalScheduleService.calculate(
      goal: goal,
      transactions: [
        _transaction(
          amount: 8000,
          date: DateTime(2026, 7, 3),
          goalOccurrenceKey: julyWindow.occurrenceUuid,
        ),
        _transaction(
          amount: 1000,
          date: DateTime(2026, 8, 1),
          goalOccurrenceKey: augustWindow.occurrenceUuid,
        ),
      ],
      occurrences: const [],
      now: DateTime(2026, 8, 1),
    )!;

    expect(snapshot.window.index, 1);
    expect(snapshot.lifetimeNetContributions, 9000);
    expect(snapshot.recordedAmount, 1000);
    expect(snapshot.gap, 5000);
    expect(snapshot.status, GoalOccurrenceStatus.partial);
  });

  test('funded overdue obligation stays visibly overdue until marked paid', () {
    final goal = _recurringGoal(
      anchor: DateTime(2026, 7, 5),
      frequency: RecurrenceFrequency.monthly,
      mode: GoalMode.recurringObligation,
      cycleTarget: 32000,
    );
    final julyWindow = GoalScheduleService.windowForIndex(goal, 0)!;
    final julyOccurrence =
        GoalScheduleService.occurrenceForWindow(goal, julyWindow);

    final snapshot = GoalScheduleService.calculate(
      goal: goal,
      transactions: [
        _transaction(
          amount: 32000,
          date: DateTime(2026, 7, 1),
          goalOccurrenceKey: julyWindow.occurrenceUuid,
        ),
      ],
      occurrences: [julyOccurrence],
      now: DateTime(2026, 7, 6),
      windowOverride: julyWindow,
    )!;

    expect(snapshot.funded, isTrue);
    expect(snapshot.gap, 0);
    expect(snapshot.status, GoalOccurrenceStatus.overdue);
  });

  test('first revised cycle keeps progress keyed to the superseded open cycle',
      () {
    final revisedGoal = _recurringGoal(
      anchor: DateTime(2026, 8, 5),
      frequency: RecurrenceFrequency.monthly,
      carryForward: false,
      scheduleVersion: 2,
    );
    final revisedWindow = GoalScheduleService.windowForIndex(revisedGoal, 0)!;
    final superseded = GoalOccurrence(
      uuid: 'superseded-occurrence',
      goalUuid: revisedGoal.uuid,
      cycleKey: 'v1:2026-08-05',
      windowStart: DateTime(2026, 8, 1),
      dueDate: DateTime(2026, 8, 5),
      targetAmount: 6000,
      scheduleVersion: 1,
    );
    final differentDueDate = GoalOccurrence(
      uuid: 'different-old-occurrence',
      goalUuid: revisedGoal.uuid,
      cycleKey: 'v1:2026-09-05',
      windowStart: DateTime(2026, 8, 6),
      dueDate: DateTime(2026, 9, 5),
      targetAmount: 6000,
      scheduleVersion: 1,
    );

    final snapshot = GoalScheduleService.calculate(
      goal: revisedGoal,
      transactions: [
        _transaction(
          amount: 2500,
          date: DateTime(2026, 8, 1),
          goalOccurrenceKey: superseded.uuid,
        ),
        _transaction(
          amount: 4000,
          date: DateTime(2026, 8, 1),
          goalOccurrenceKey: differentDueDate.uuid,
        ),
      ],
      occurrences: [superseded, differentDueDate],
      now: DateTime(2026, 8, 2),
      windowOverride: revisedWindow,
    )!;

    expect(snapshot.recordedAmount, 2500);
    expect(snapshot.gap, 3500);
  });

  test('superseded open cycles do not consume revised carry-forward progress',
      () {
    final revisedGoal = _recurringGoal(
      anchor: DateTime(2026, 8, 5),
      frequency: RecurrenceFrequency.monthly,
      scheduleVersion: 2,
    );
    final septemberWindow = GoalScheduleService.windowForIndex(revisedGoal, 1)!;
    final superseded = GoalOccurrence(
      uuid: 'superseded-open-cycle',
      goalUuid: revisedGoal.uuid,
      cycleKey: 'v1:2026-08-05',
      windowStart: DateTime(2026, 8, 1),
      dueDate: DateTime(2026, 8, 5),
      targetAmount: 10000,
      scheduleVersion: 1,
    );

    final snapshot = GoalScheduleService.calculate(
      goal: revisedGoal,
      transactions: [
        _transaction(
          amount: 9000,
          date: DateTime(2026, 9, 1),
          goalOccurrenceKey: septemberWindow.occurrenceUuid,
        ),
      ],
      occurrences: [superseded],
      now: DateTime(2026, 9, 1),
      windowOverride: septemberWindow,
    )!;

    expect(snapshot.recordedAmount, 3000);
    expect(snapshot.gap, 3000);
  });

  group('recurring completion policy', () {
    test('finite plan requires its final cycle to be closed', () {
      final goal = _recurringGoal(
        anchor: DateTime(2026, 8, 5),
        frequency: RecurrenceFrequency.monthly,
        endType: RecurrenceEndType.occurrenceCount,
        count: 1,
      );
      final window = GoalScheduleService.windowForIndex(goal, 0)!;
      final occurrence = GoalScheduleService.occurrenceForWindow(goal, window);
      final transactions = [
        _transaction(
          amount: 6000,
          date: DateTime(2026, 8, 1),
          goalOccurrenceKey: window.occurrenceUuid,
        ),
      ];
      final openSnapshot = GoalScheduleService.calculate(
        goal: goal,
        transactions: transactions,
        occurrences: [occurrence],
        now: DateTime(2026, 8, 4),
      )!;

      expect(openSnapshot.funded, isTrue);
      expect(
        GoalScheduleService.completionState(
          goal: goal,
          snapshot: openSnapshot,
          now: DateTime(2026, 8, 4),
        ).canFinish,
        isFalse,
      );

      occurrence
        ..status = GoalOccurrenceStatus.fulfilled.name
        ..fulfilledAmount = 6000
        ..fulfilledAt = DateTime(2026, 8, 4);
      final closedSnapshot = GoalScheduleService.calculate(
        goal: goal,
        transactions: transactions,
        occurrences: [occurrence],
        now: DateTime(2026, 8, 4),
      )!;
      expect(
        GoalScheduleService.completionState(
          goal: goal,
          snapshot: closedSnapshot,
          now: DateTime(2026, 8, 4),
        ).canFinish,
        isTrue,
      );
    });

    test('finite corpus plan cannot finish below its overall target', () {
      final goal = _recurringGoal(
        anchor: DateTime(2026, 8, 5),
        frequency: RecurrenceFrequency.monthly,
        endType: RecurrenceEndType.occurrenceCount,
        count: 1,
        overallTarget: 10000,
      );
      final window = GoalScheduleService.windowForIndex(goal, 0)!;
      final occurrence = GoalScheduleService.occurrenceForWindow(goal, window)
        ..status = GoalOccurrenceStatus.fulfilled.name
        ..fulfilledAmount = 6000
        ..fulfilledAt = DateTime(2026, 8, 4);
      final snapshot = GoalScheduleService.calculate(
        goal: goal,
        transactions: [
          _transaction(
            amount: 6000,
            date: DateTime(2026, 8, 1),
            goalOccurrenceKey: window.occurrenceUuid,
          ),
        ],
        occurrences: [occurrence],
        now: DateTime(2026, 8, 4),
      )!;
      final completion = GoalScheduleService.completionState(
        goal: goal,
        snapshot: snapshot,
        now: DateTime(2026, 8, 4),
      );

      expect(completion.currentCycleClosed, isTrue);
      expect(completion.corpusGap, 4000);
      expect(completion.canFinish, isFalse);
    });

    test('an ongoing corpus goal must also close its current cycle', () {
      final goal = _recurringGoal(
        anchor: DateTime(2026, 8, 5),
        frequency: RecurrenceFrequency.monthly,
        overallTarget: 12000,
      );
      final window = GoalScheduleService.windowForIndex(goal, 0)!;
      final transactions = [
        _transaction(
          amount: 12000,
          date: DateTime(2026, 8, 1),
          goalOccurrenceKey: window.occurrenceUuid,
        ),
      ];
      final openSnapshot = GoalScheduleService.calculate(
        goal: goal,
        transactions: transactions,
        occurrences: const [],
        now: DateTime(2026, 8, 4),
      )!;
      final openCompletion = GoalScheduleService.completionState(
        goal: goal,
        snapshot: openSnapshot,
        now: DateTime(2026, 8, 4),
      );

      expect(openCompletion.corpusReached, isTrue);
      expect(openCompletion.isFinalCycle, isFalse);
      expect(openCompletion.currentCycleClosed, isFalse);
      expect(openCompletion.canFinish, isFalse);

      final occurrence = GoalScheduleService.occurrenceForWindow(goal, window)
        ..status = GoalOccurrenceStatus.fulfilled.name
        ..fulfilledAmount = goal.effectiveCycleTarget
        ..fulfilledAt = DateTime(2026, 8, 4);
      final closedSnapshot = GoalScheduleService.calculate(
        goal: goal,
        transactions: transactions,
        occurrences: [occurrence],
        now: DateTime(2026, 8, 4),
      )!;
      final closedCompletion = GoalScheduleService.completionState(
        goal: goal,
        snapshot: closedSnapshot,
        now: DateTime(2026, 8, 4),
      );
      expect(closedCompletion.currentCycleClosed, isTrue);
      expect(closedCompletion.canFinish, isTrue);
    });
  });
}

SavingsGoal _recurringGoal({
  required DateTime anchor,
  required RecurrenceFrequency frequency,
  int interval = 1,
  GoalMode mode = GoalMode.recurringContribution,
  double cycleTarget = 6000,
  RecurrenceEndType endType = RecurrenceEndType.ongoing,
  DateTime? endDate,
  int? count,
  bool carryForward = true,
  double? overallTarget,
  int scheduleVersion = 1,
  FundingFrequency funding = FundingFrequency.manual,
}) {
  return SavingsGoal(
    uuid: 'goal-1',
    title: 'Recurring goal',
    type: GoalType.custom.name,
    targetAmount: 0,
    targetDate: null,
    priority: Priority.high.name,
    goalMode: mode.name,
    cycleTargetAmount: cycleTarget,
    overallTargetAmount: overallTarget,
    recurrenceFrequency: frequency.name,
    recurrenceInterval: interval,
    recurrenceAnchorDate: anchor,
    recurrenceEndType: endType.name,
    recurrenceEndDate: endDate,
    recurrenceCount: count,
    carryForward: carryForward,
    fundingFrequency: funding.name,
    scheduleVersion: scheduleVersion,
    created_at: DateTime(anchor.year, anchor.month, 1),
  );
}

AccountTransaction _transaction({
  required double amount,
  required DateTime date,
  String? goalOccurrenceKey,
}) {
  return AccountTransaction(
    accountId: 1,
    accountUuid: 'account-1',
    amount: amount,
    date: date,
    type: TransactionType.credit.name,
    goalUuid: 'goal-1',
    goalOccurrenceKey: goalOccurrenceKey,
  );
}
