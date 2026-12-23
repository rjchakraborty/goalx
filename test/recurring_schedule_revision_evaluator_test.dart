import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';

SavingsGoal goal({DateTime? anchor, int? count}) => SavingsGoal(
    uuid: 'selected-goal',
    title: 'Reserve',
    type: 'custom',
    priority: 'medium',
    targetAmount: 100,
    targetDate: null,
    cycleTargetAmount: 100,
    goalMode: GoalMode.recurringContribution.name,
    recurrenceFrequency: RecurrenceFrequency.monthly.name,
    recurrenceAnchorDate: anchor ?? DateTime(2026, 6, 5),
    recurrenceEndType: count == null
        ? RecurrenceEndType.ongoing.name
        : RecurrenceEndType.occurrenceCount.name,
    recurrenceCount: count,
    created_at: DateTime(2026, 6, 1));

GoalOccurrence row(SavingsGoal goal, int index, {bool closed = true}) {
  final window = GoalScheduleService.windowForIndex(goal, index)!;
  return GoalOccurrence(
      uuid: window.occurrenceUuid,
      goalUuid: goal.uuid,
      cycleKey: window.cycleKey,
      windowStart: window.start,
      dueDate: window.dueDate,
      targetAmount: 100,
      status: closed
          ? GoalOccurrenceStatus.skipped.name
          : GoalOccurrenceStatus.open.name,
      fulfilledAt: closed ? DateTime(2026, 8, 1) : null,
      scheduleVersion: goal.scheduleVersion,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026));
}

AccountTransaction funding(GoalOccurrence occurrence,
        {String? goalUuid, bool linked = true, bool deleted = false}) =>
    AccountTransaction(
        uuid: 'funding',
        accountId: 1,
        accountUuid: 'account',
        goalUuid: goalUuid ?? occurrence.goalUuid,
        goalOccurrenceKey: linked ? occurrence.uuid : null,
        amount: 10,
        type: 'credit',
        date: occurrence.windowStart,
        deletedAt: deleted ? DateTime(2026) : null,
        created_at: DateTime(2026),
        updated_at: DateTime(2026));

RecurringScheduleRevisionState evaluate(
        SavingsGoal goal, List<GoalOccurrence> rows,
        {List<AccountTransaction> transactions = const [], DateTime? now}) =>
    RecurringGoalService.evaluateScheduleRevision(goal,
        occurrences: rows,
        transactions: transactions,
        now: now ?? DateTime(2026, 8, 1));

void main() {
  test('unstarted pristine future plan keeps its first contribution', () {
    final selected = goal(anchor: DateTime(2027, 1, 1), count: 22);
    final first = row(selected, 0, closed: false);
    final next = row(selected, 1, closed: false);
    final state = evaluate(selected, [first, next]);
    expect(state.canRevise, true);
    expect(state.nextAnchor, DateTime(2027, 1, 1));
    expect(state.preservesFirstCycle, true);
    for (final linked in [true, false]) {
      expect(evaluate(selected, [first], transactions: [funding(first, linked: linked)]).canRevise, false);
    }
    for (final mutate in <void Function(GoalOccurrence)>[
      (e) => e.fulfilledAmount = 1,
      (e) => e.fulfilledAt = DateTime(2026),
      (e) => e.note = 'saved note',
      (e) => e.status = GoalOccurrenceStatus.skipped.name,
    ]) {
      final changed = row(selected, 0, closed: false);
      mutate(changed);
      expect(evaluate(selected, [changed]).preservesFirstCycle, false);
    }
    expect(evaluate(selected, []).canRevise, false);
    expect(evaluate(selected, [first, first]).canRevise, false);
    expect(evaluate(selected, [first], now: DateTime(2027, 1, 1)).canRevise, false);
    final orphan = funding(first)..goalOccurrenceKey = 'missing-cycle';
    expect(evaluate(selected, [first], transactions: [orphan]).canRevise, false);
    selected.scheduleVersion = 2;
    final revisedFirst = row(selected, 0, closed: false);
    final previous = row(selected, 0)
      ..uuid = 'previous-version-cycle'
      ..scheduleVersion = 1
      ..windowStart = DateTime(2026, 6, 2)
      ..dueDate = DateTime(2026, 7, 1);
    expect(evaluate(selected, [revisedFirst, previous],
        transactions: [funding(previous)]).preservesFirstCycle, true);
  });

  // No widget binding, Get registration, service instance or DB initialization
  // is needed to evaluate detached records.
  test('pure detached readiness needs exactly one closed current cycle', () {
    final selected = goal();
    final history = [for (var i = 0; i < 3; i++) row(selected, i)];
    final state = evaluate(selected, history);
    expect(state.canRevise, true);
    expect(state.nextAnchor, DateTime(2026, 9, 5));
    expect(state.message,
        'Past cycles and their transactions will stay unchanged.');
    expect(evaluate(selected, history.take(2).toList()).canRevise, false);
    expect(evaluate(selected, [...history, row(selected, 2)]).canRevise, false);
    final missing = evaluate(selected, []);
    expect(missing.message,
        'Current cycle status could not be verified. Retry before changing the schedule.');
  });

  test(
      'open and prior-version historical cycles retain exact blockers/messages',
      () {
    final selected = goal();
    final current = [
      row(selected, 2),
      row(selected, 1, closed: false),
      row(selected, 0, closed: false)
    ];
    final state = evaluate(selected, current);
    expect(state.canRevise, false);
    expect(state.unresolvedOccurrences.map((e) => e.dueDate),
        [DateTime(2026, 6, 5), DateTime(2026, 7, 5)]);
    expect(state.message,
        'Resolve 2 open cycles, starting with 5 Jun 2026 before changing or finishing this plan. Review cycle history to mark it complete or skip it.');
    final prior = row(selected, 0, closed: false)..scheduleVersion = 0;
    expect(
        evaluate(selected, [row(selected, 1), row(selected, 2), prior])
            .unresolvedOccurrences
            .single
            .uuid,
        prior.uuid);
    expect(
        evaluate(selected, [
          row(selected, 0),
          row(selected, 1),
          row(selected, 2, closed: false)
        ]).message,
        contains('the open cycle due 5 Aug 2026'));
  });

  test('only pristine unfunded future placeholders can be ignored', () {
    final selected = goal();
    final closed = [for (var i = 0; i < 3; i++) row(selected, i)];
    final future = row(selected, 3, closed: false);
    expect(evaluate(selected, [...closed, future]).canRevise, true);
    for (final linked in [true, false]) {
      final state = evaluate(selected, [...closed, future],
          transactions: [funding(future, linked: linked)]);
      expect(state.canRevise, false);
      expect(state.unresolvedOccurrences.single.uuid, future.uuid);
    }
    for (final mutate in <void Function(GoalOccurrence)>[
      (e) => e.fulfilledAmount = 1,
      (e) => e.fulfilledAt = DateTime(2026),
      (e) => e.note = 'user note',
    ]) {
      final meaningful = row(selected, 3, closed: false);
      mutate(meaningful);
      expect(evaluate(selected, [...closed, meaningful]).canRevise, false);
    }
    expect(
        evaluate(selected, [...closed, future],
            transactions: [funding(future, deleted: true)]).canRevise,
        true);
  });

  test('full detached snapshot ignores unrelated goals and tombstones', () {
    final selected = goal();
    final history = [for (var i = 0; i < 3; i++) row(selected, i)];
    final future = row(selected, 3, closed: false);
    final unrelated = row(selected, 0, closed: false)
      ..goalUuid = 'another-goal';
    final deleted = row(selected, 0, closed: false)..deletedAt = DateTime(2026);
    final result = evaluate(selected, [
      ...history,
      future,
      unrelated,
      deleted
    ], transactions: [
      funding(future, goalUuid: 'another-goal', linked: false)
    ]);
    expect(result.canRevise, true);
    final deletedCurrent = row(selected, 2)..deletedAt = DateTime(2026);
    expect(
        evaluate(selected, [history[0], history[1], deletedCurrent]).canRevise,
        false);
  });

  test(
      'one-time finished invalid and exhausted plans preserve rejection messages',
      () {
    final oneTime = goal()..goalMode = GoalMode.oneTime.name;
    expect(evaluate(oneTime, []).message,
        'This goal does not have a recurring schedule.');
    final finished = goal()..completed = true;
    expect(evaluate(finished, []).message,
        'Reopen this finished plan before changing its schedule, corpus, or funding rules.');
    final invalid = goal()..cycleTargetAmount = 0;
    expect(evaluate(invalid, []).canRevise, false);
    final finite = goal(count: 3);
    expect(
        evaluate(finite, [for (var i = 0; i < 3; i++) row(finite, i)]).message,
        'This plan has no later cycle. Reopen the final cycle before changing its schedule.');
  });

  test('month-end leap cycle next anchor uses existing calendar calculations',
      () {
    final selected = goal(anchor: DateTime(2028, 1, 31));
    final state = evaluate(selected, [row(selected, 0), row(selected, 1)],
        now: DateTime(2028, 2, 1));
    expect(state.canRevise, true);
    expect(state.nextAnchor, DateTime(2028, 3, 31));
  });

  test('input lists and every supplied object remain unchanged', () {
    final selected = goal();
    final rows = [
      row(selected, 2),
      row(selected, 1, closed: false),
      row(selected, 0, closed: false)
    ];
    final transactions = [funding(rows.last)];
    String all() => jsonEncode({
          'goal': selected.toJson(),
          'rows': rows.map((e) => e.toJson()).toList(),
          'transactions': transactions.map((e) => e.toJson()).toList()
        });
    final before = all();
    final state = evaluate(selected, rows, transactions: transactions);
    expect(all(), before);
    expect(() => state.unresolvedOccurrences.clear(), throwsUnsupportedError);
  });

  test('pure evaluation with actual Hive open performs zero persistence writes',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('pure-revision-hive-');
    try {
      Hive.init(directory.path);
      final box = await Hive.openBox<Map>('revision-sentinel');
      final selected = goal();
      final history = [for (var i = 0; i < 3; i++) row(selected, i)];
      await box.put('goal', selected.toJson());
      await box
          .put('rows', {'values': history.map((e) => e.toJson()).toList()});
      await box.put('outbox', {'pending': 'keep'});
      await box.flush();
      Future<Map<String, List<int>>> bytes() async => {
            for (final f in directory.listSync().whereType<File>())
              if (f.path.endsWith('.hive')) f.path: await f.readAsBytes(),
          };
      final before = await bytes();
      for (var i = 0; i < 3; i++) {
        final detachedGoal =
            SavingsGoal.fromJson(Map<String, dynamic>.from(box.get('goal')!));
        final detachedRows = (box.get('rows')!['values'] as List)
            .map((e) => GoalOccurrence.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        expect(evaluate(detachedGoal, detachedRows).canRevise, true);
      }
      expect(await bytes(), before);
      expect(box.get('outbox'), {'pending': 'keep'});
      await box.close();
    } finally {
      await Hive.close();
      await directory.delete(recursive: true);
    }
  });
}
