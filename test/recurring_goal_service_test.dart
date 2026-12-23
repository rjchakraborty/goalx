import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/app_refresh_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:hive/hive.dart';

class _FailingSyncOutboxService extends SyncOutboxService {
  @override
  Future<void> drain() async {}

  @override
  Future<void> markDirty(String entity, String uuid) async {
    throw StateError('outbox unavailable');
  }
}

class _RecordingSyncOutboxService extends SyncOutboxService {
  final dirty = <String>[];

  @override
  Future<void> drain() async {}

  @override
  Future<void> markDirty(String entity, String uuid) async {
    dirty.add('$entity:$uuid');
  }
}

class _FailSecondSyncOutboxService extends SyncOutboxService {
  final dirty = <String>[];
  var _calls = 0;

  @override
  Future<void> drain() async {}

  @override
  Future<void> markDirty(String entity, String uuid) async {
    _calls += 1;
    if (_calls == 2) throw StateError('second outbox write unavailable');
    dirty.add('$entity:$uuid');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory storageDirectory;

  setUpAll(() async {
    FinanceOwnerGuard.enableUnitTestBypass();
    storageDirectory = await Directory.systemTemp.createTemp(
      'goalx_recurring_goal_service_test_',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      pathProviderChannel,
      (_) async => storageDirectory.path,
    );
    await DBHelper.mInstance.clearFinanceData();
  });

  setUp(() async {
    Get.reset();
    await DBHelper.mInstance.clearFinanceData();
  });

  tearDown(Get.reset);

  test('goal deletion preserves older retired occurrence tombstones for scoped Undo', () async {
    final retiredAt = DateTime(2026, 8, 1);
    final deleteAt = DateTime(2026, 10, 12);
    final retired = GoalOccurrence(goalUuid: 'undo-parent', cycleKey: 'old',
      windowStart: DateTime(2026, 7, 1), dueDate: DateTime(2026, 7, 31),
      targetAmount: 5000, deletedAt: retiredAt, updatedAt: retiredAt);
    final active = GoalOccurrence(goalUuid: 'undo-parent', cycleKey: 'current',
      windowStart: DateTime(2026, 10, 1), dueDate: DateTime(2026, 10, 31), targetAmount: 5000);
    await DBHelper.mInstance.putGoalOccurrence(retired, bumpTimestamp: false);
    await DBHelper.mInstance.putGoalOccurrence(active, bumpTimestamp: false);
    final original = retired.toJson();
    await RecurringGoalService().setOccurrencesDeleted('undo-parent', deleteAt);
    expect((await DBHelper.mInstance.getGoalOccurrenceByUuid(retired.uuid))!.toJson(), original);
    expect((await DBHelper.mInstance.getGoalOccurrenceByUuid(active.uuid))!.deletedAt, deleteAt);
  });

  tearDownAll(() async {
    await DBHelper.mInstance.clearFinanceData();
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    await storageDirectory.delete(recursive: true);
  });

  test('oldest persisted overdue obligation is fulfilled before upcoming cycle',
      () async {
    final goal = SavingsGoal(
      uuid: 'goal-home-loan',
      title: 'Home loan EMI',
      type: GoalType.loanPrepayment.name,
      targetAmount: 0,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringObligation.name,
      cycleTargetAmount: 32000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 6, 5),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: DateTime(2026, 6, 1),
    );
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putTransaction(
      AccountTransaction(
        uuid: 'transaction-home-loan-reserve',
        accountId: 1,
        accountUuid: 'account-salary',
        amount: 64000,
        date: DateTime(2026, 6, 1),
        type: TransactionType.credit.name,
        goalUuid: goal.uuid,
      ),
    );

    final service = RecurringGoalService();
    final now = DateTime(2026, 8, 1);
    final firstSnapshot = await service.snapshot(goal, now: now);

    expect(firstSnapshot, isNotNull);
    expect(firstSnapshot!.window.dueDate, DateTime(2026, 6, 5));
    expect(firstSnapshot.occurrence?.resolvedStatus, GoalOccurrenceStatus.open);
    expect(firstSnapshot.recordedAmount, 64000);
    expect(firstSnapshot.funded, isTrue);

    final persistedBefore = await DBHelper.mInstance.getGoalOccurrences(
      goal.uuid,
    );
    expect(
      persistedBefore.map((item) => item.dueDate),
      orderedEquals([
        DateTime(2026, 6, 5),
        DateTime(2026, 7, 5),
        DateTime(2026, 8, 5),
      ]),
    );

    final fulfilled = await service.fulfillCurrent(goal, now: now);

    expect(fulfilled.isSuccess, isTrue);
    expect(fulfilled.occurrence?.dueDate, DateTime(2026, 6, 5));
    expect(
        fulfilled.occurrence?.resolvedStatus, GoalOccurrenceStatus.fulfilled);
    final persistedOldest = await DBHelper.mInstance.getGoalOccurrenceByUuid(
      firstSnapshot.window.occurrenceUuid,
    );
    expect(persistedOldest?.resolvedStatus, GoalOccurrenceStatus.fulfilled);
    expect(persistedOldest?.fulfilledAmount, 32000);

    final nextSnapshot = await service.snapshot(goal, now: now);

    expect(nextSnapshot, isNotNull);
    expect(nextSnapshot!.window.dueDate, DateTime(2026, 7, 5));
    expect(nextSnapshot.window.dueDate, isNot(DateTime(2026, 8, 5)));
    expect(nextSnapshot.availableReserve, 32000);
    expect(nextSnapshot.funded, isTrue);
  });

  test(
      'overdue contribution can be fulfilled and reopened later by occurrence UUID',
      () async {
    final goal = SavingsGoal(
      uuid: 'goal-monthly-investment',
      title: 'Monthly investment',
      type: GoalType.investment.name,
      targetAmount: 6000,
      targetDate: null,
      priority: Priority.medium.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 6000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 6, 5),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      carryForward: true,
      created_at: DateTime(2026, 6, 1),
    );
    await DBHelper.mInstance.putGoal(goal);

    final service = RecurringGoalService();
    final now = DateTime(2026, 8, 1);
    final overdueSnapshot = await service.snapshot(goal, now: now);

    expect(overdueSnapshot, isNotNull);
    expect(overdueSnapshot!.window.dueDate, DateTime(2026, 6, 5));
    expect(overdueSnapshot.window.dueDate.isBefore(now), isTrue);
    expect(
        overdueSnapshot.occurrence?.resolvedStatus, GoalOccurrenceStatus.open);
    expect(overdueSnapshot.status, GoalOccurrenceStatus.overdue);

    await DBHelper.mInstance.putTransaction(
      AccountTransaction(
        uuid: 'transaction-monthly-investment',
        accountId: 1,
        accountUuid: 'account-salary',
        amount: 6000,
        date: now,
        type: TransactionType.credit.name,
        goalUuid: goal.uuid,
      ),
    );
    final fundedSnapshot = await service.snapshot(goal, now: now);

    expect(fundedSnapshot, isNotNull);
    expect(fundedSnapshot!.window.occurrenceUuid,
        overdueSnapshot.window.occurrenceUuid);
    expect(fundedSnapshot.recordedAmount, 6000);
    expect(fundedSnapshot.funded, isTrue);

    final fulfilled = await service.fulfillCurrent(goal, now: now);

    expect(fulfilled.isSuccess, isTrue);
    expect(fulfilled.occurrence?.uuid, overdueSnapshot.window.occurrenceUuid);
    expect(
        fulfilled.occurrence?.resolvedStatus, GoalOccurrenceStatus.fulfilled);
    final nextSnapshot = await service.snapshot(goal, now: now);
    expect(nextSnapshot, isNotNull);
    expect(nextSnapshot!.window.dueDate, DateTime(2026, 7, 5));

    final reopened = await service.reopenOccurrence(
      goal,
      overdueSnapshot.window.occurrenceUuid,
    );

    expect(reopened.isSuccess, isTrue);
    expect(reopened.occurrence?.uuid, overdueSnapshot.window.occurrenceUuid);
    expect(reopened.occurrence?.resolvedStatus, GoalOccurrenceStatus.open);
    expect(reopened.occurrence?.fulfilledAmount, 0);
    expect(reopened.occurrence?.fulfilledAt, isNull);
    final persistedReopened = await DBHelper.mInstance.getGoalOccurrenceByUuid(
      overdueSnapshot.window.occurrenceUuid,
    );
    expect(persistedReopened?.resolvedStatus, GoalOccurrenceStatus.open);
    expect(persistedReopened?.fulfilledAmount, 0);
    expect(persistedReopened?.fulfilledAt, isNull);

    final resurfaced = await service.snapshot(goal, now: now);
    expect(resurfaced?.window.occurrenceUuid,
        overdueSnapshot.window.occurrenceUuid);
  });

  test('cycle status rolls back when its sync outbox write fails', () async {
    final goal = SavingsGoal(
      uuid: 'goal-rollback',
      title: 'Monthly reserve',
      type: GoalType.custom.name,
      targetAmount: 5000,
      targetDate: null,
      priority: Priority.medium.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 5000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 8, 5),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: DateTime(2026, 8, 1),
    );
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putTransaction(
      AccountTransaction(
        uuid: 'transaction-rollback',
        accountId: 1,
        accountUuid: 'account-salary',
        amount: 5000,
        date: DateTime(2026, 8, 1),
        type: TransactionType.credit.name,
        goalUuid: goal.uuid,
      ),
    );

    final service = RecurringGoalService();
    final before = await service.snapshot(goal, now: DateTime(2026, 8, 4));
    expect(before?.funded, isTrue);
    expect(before?.occurrence?.resolvedStatus, GoalOccurrenceStatus.open);

    Get.put<SyncOutboxService>(_FailingSyncOutboxService());

    await expectLater(
      service.fulfillCurrent(goal, now: DateTime(2026, 8, 4)),
      throwsStateError,
    );
    final persisted = await DBHelper.mInstance.getGoalOccurrenceByUuid(
      before!.window.occurrenceUuid,
    );
    expect(persisted?.resolvedStatus, GoalOccurrenceStatus.open);
    expect(persisted?.fulfilledAmount, 0);
    expect(persisted?.fulfilledAt, isNull);
  });

  test('a closed cycle from a superseded schedule cannot be reopened',
      () async {
    final goal = SavingsGoal(
      uuid: 'goal-revised-plan',
      title: 'Monthly reserve',
      type: GoalType.custom.name,
      targetAmount: 5000,
      targetDate: null,
      priority: Priority.medium.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 5000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 8, 5),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      scheduleVersion: 2,
      created_at: DateTime(2026, 8, 1),
    );
    final previousCycle = GoalOccurrence(
      uuid: 'previous-plan-cycle',
      goalUuid: goal.uuid,
      cycleKey: 'v1:2026-08-05',
      windowStart: DateTime(2026, 8, 1),
      dueDate: DateTime(2026, 8, 5),
      targetAmount: 5000,
      status: GoalOccurrenceStatus.fulfilled.name,
      fulfilledAmount: 5000,
      fulfilledAt: DateTime(2026, 8, 5),
      scheduleVersion: 1,
    );
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putGoalOccurrence(previousCycle);

    final result = await RecurringGoalService().reopenOccurrence(
      goal,
      previousCycle.uuid,
    );

    expect(result.isSuccess, isFalse);
    expect(result.message, contains('previous schedule'));
    final persisted = await DBHelper.mInstance.getGoalOccurrenceByUuid(
      previousCycle.uuid,
    );
    expect(persisted?.resolvedStatus, GoalOccurrenceStatus.fulfilled);
    expect(persisted?.fulfilledAmount, 5000);
  });

  test('funding advances to the next open occurrence after a cycle closes',
      () async {
    final goal = SavingsGoal(
      uuid: 'goal-next-open-cycle',
      title: 'Monthly investment',
      type: GoalType.investment.name,
      targetAmount: 5000,
      targetDate: null,
      priority: Priority.medium.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 5000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 8, 5),
      recurrenceEndType: RecurrenceEndType.occurrenceCount.name,
      recurrenceCount: 2,
      created_at: DateTime(2026, 8, 1),
    );
    await DBHelper.mInstance.putGoal(goal);
    final service = RecurringGoalService();
    final now = DateTime(2026, 8, 4);
    final first = await service.snapshot(goal, now: now);
    await DBHelper.mInstance.putTransaction(
      AccountTransaction(
        uuid: 'transaction-next-open-cycle',
        accountId: 1,
        accountUuid: 'account-salary',
        amount: 5000,
        date: DateTime(2026, 8, 2),
        type: TransactionType.credit.name,
        goalUuid: goal.uuid,
        goalOccurrenceKey: first!.window.occurrenceUuid,
      ),
    );

    final fulfilled = await service.fulfillCurrent(goal, now: now);
    final next = await service.ensureNextOpenOccurrence(goal, now: now);

    expect(fulfilled.isSuccess, isTrue);
    expect(next, isNotNull);
    expect(next!.dueDate, DateTime(2026, 9, 5));
    expect(next.resolvedStatus, GoalOccurrenceStatus.open);
    expect(next.uuid, isNot(first.window.occurrenceUuid));
  });

  test('revision readiness reports every open cycle through the boundary',
      () async {
    final goal = SavingsGoal(
      uuid: 'goal-revision-backlog',
      title: 'Home loan EMI',
      type: GoalType.loanPrepayment.name,
      targetAmount: 32000,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringObligation.name,
      cycleTargetAmount: 32000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 6, 5),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: DateTime(2026, 6, 1),
    );
    await DBHelper.mInstance.putGoal(goal);

    final state = await RecurringGoalService().inspectScheduleRevision(
      goal,
      now: DateTime(2026, 8, 1),
    );

    expect(state.canRevise, isFalse);
    expect(state.unresolvedOccurrences, hasLength(3));
    expect(
      state.unresolvedOccurrences.map((item) => item.dueDate),
      orderedEquals([
        DateTime(2026, 6, 5),
        DateTime(2026, 7, 5),
        DateTime(2026, 8, 5),
      ]),
    );
    expect(state.message, contains('3 open cycles'));
    expect(state.message, contains('5 Jun 2026'));
  });

  test(
      'multiple prior-version overdue and funded cycles block another revision',
      () async {
    final goal = SavingsGoal(
      uuid: 'goal-multiple-prior-version-blockers',
      title: 'Family reserve',
      type: GoalType.custom.name,
      targetAmount: 10000,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 10000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 8, 10),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      scheduleVersion: 3,
      created_at: DateTime(2026, 7, 1),
    );
    final overduePrior = GoalOccurrence(
      uuid: 'prior-v1-overdue',
      goalUuid: goal.uuid,
      cycleKey: 'v1:2026-07-10',
      windowStart: DateTime(2026, 7, 1),
      dueDate: DateTime(2026, 7, 10),
      targetAmount: 10000,
      scheduleVersion: 1,
    );
    final fundedFuturePrior = GoalOccurrence(
      uuid: 'prior-v2-funded-future',
      goalUuid: goal.uuid,
      cycleKey: 'v2:2026-09-10',
      windowStart: DateTime(2026, 8, 11),
      dueDate: DateTime(2026, 9, 10),
      targetAmount: 10000,
      scheduleVersion: 2,
    );
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putGoalOccurrence(overduePrior);
    await DBHelper.mInstance.putGoalOccurrence(fundedFuturePrior);
    await DBHelper.mInstance.putTransaction(
      AccountTransaction(
        uuid: 'prior-v2-linked-funding',
        accountId: 1,
        accountUuid: 'account-family-reserve',
        amount: 4000,
        date: DateTime(2026, 8, 1),
        type: TransactionType.credit.name,
        goalUuid: goal.uuid,
        goalOccurrenceKey: fundedFuturePrior.uuid,
      ),
    );
    final service = RecurringGoalService();
    final current = await service.ensureCurrentOccurrence(
      goal,
      now: DateTime(2026, 8, 1),
    );
    current!
      ..status = GoalOccurrenceStatus.skipped.name
      ..fulfilledAt = DateTime(2026, 8, 1);
    await DBHelper.mInstance.putGoalOccurrence(current);

    final state = await service.inspectScheduleRevision(
      goal,
      now: DateTime(2026, 8, 1),
    );

    expect(state.canRevise, isFalse);
    expect(
      state.unresolvedOccurrences.map((item) => item.uuid).toSet(),
      {'prior-v1-overdue', 'prior-v2-funded-future'},
    );
    expect(state.message, contains('2 open cycles'));
  });

  test('schedule revision tombstones its unfunded future placeholder',
      () async {
    final now = DateTime(2026, 8, 4);
    final goal = SavingsGoal(
      uuid: 'goal-retire-future-placeholder',
      title: 'Monthly investment',
      type: GoalType.investment.name,
      targetAmount: 5000,
      targetDate: null,
      priority: Priority.medium.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 5000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 8, 5),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: DateTime(2026, 8, 1),
    );
    await DBHelper.mInstance.putGoal(goal);
    final service = RecurringGoalService();
    final current = await service.ensureCurrentOccurrence(goal, now: now);
    current!
      ..status = GoalOccurrenceStatus.skipped.name
      ..fulfilledAt = now;
    await DBHelper.mInstance.putGoalOccurrence(current);
    final placeholder = await service.ensureNextOpenOccurrence(goal, now: now);
    expect(placeholder?.dueDate, DateTime(2026, 9, 5));

    final revised = SavingsGoal.fromJson(goal.toJson())
      ..id = goal.id
      ..cycleTargetAmount = 6000
      ..recurrenceAnchorDate = placeholder!.dueDate
      ..scheduleVersion = 2;
    final cleanup = await service.retireSupersededFuturePlaceholders(
      previousGoal: goal,
      revisedGoal: revised,
      now: now,
    );

    expect(cleanup.retiredOccurrenceUuids, [placeholder.uuid]);
    expect(
      (await DBHelper.mInstance.getGoalOccurrenceByUuid(placeholder.uuid))
          ?.deletedAt,
      isNotNull,
    );
    expect(
      (await DBHelper.mInstance.getGoalOccurrenceByUuid(current.uuid))
          ?.resolvedStatus,
      GoalOccurrenceStatus.skipped,
    );
    expect(
      (await service.history(revised, now: DateTime(2026, 10, 1)))
          .map((item) => item.uuid),
      isNot(contains(placeholder.uuid)),
    );
  });

  test('future occurrence with user meaning blocks revision cleanup', () async {
    final now = DateTime(2026, 8, 4);
    final goal = SavingsGoal(
      uuid: 'goal-preserve-meaningful-future',
      title: 'School fees',
      type: GoalType.education.name,
      targetAmount: 15000,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringObligation.name,
      cycleTargetAmount: 15000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 8, 10),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: DateTime(2026, 8, 1),
    );
    await DBHelper.mInstance.putGoal(goal);
    final service = RecurringGoalService();
    final current = await service.ensureCurrentOccurrence(goal, now: now);
    current!
      ..status = GoalOccurrenceStatus.skipped.name
      ..fulfilledAt = now;
    await DBHelper.mInstance.putGoalOccurrence(current);
    final meaningful = await service.ensureNextOpenOccurrence(goal, now: now);
    meaningful!.note = 'Family confirmed this payment date';
    await DBHelper.mInstance.putGoalOccurrence(meaningful);

    final state = await service.inspectScheduleRevision(goal, now: now);

    expect(state.canRevise, isFalse);
    expect(state.unresolvedOccurrences.map((item) => item.uuid),
        contains(meaningful.uuid));
    expect(
      (await DBHelper.mInstance.getGoalOccurrenceByUuid(meaningful.uuid))
          ?.deletedAt,
      isNull,
    );
    final laterRevision = SavingsGoal.fromJson(goal.toJson())
      ..id = goal.id
      ..recurrenceAnchorDate = meaningful.dueDate
      ..scheduleVersion = 2;
    expect(
      (await service.history(laterRevision, now: now)).map((item) => item.uuid),
      contains(meaningful.uuid),
    );
  });

  for (final failOutbox in [false, true]) {
    test('unstarted first placeholder is replaced safely, outbox failure=$failOutbox', () async {
      final today = DateTime.now();
      final anchor = DateTime(today.year + 1, 1, 1);
      final goal = SavingsGoal(uuid: 'unstarted-future', title: 'Future plan',
          type: GoalType.investment.name, targetAmount: 605, targetDate: null,
          priority: Priority.medium.name, goalMode: GoalMode.recurringContribution.name,
          cycleTargetAmount: 605, recurrenceFrequency: RecurrenceFrequency.monthly.name,
          recurrenceAnchorDate: anchor, recurrenceEndType: RecurrenceEndType.occurrenceCount.name,
          recurrenceCount: 22);
      await DBHelper.mInstance.putGoal(goal);
      final service = Get.put(RecurringGoalService());
      final first = (await service.ensureCurrentOccurrence(goal))!;
      Get.put<SyncOutboxService>(failOutbox
          ? _FailingSyncOutboxService() : _RecordingSyncOutboxService());
      final revised = SavingsGoal.fromJson(goal.toJson())
        ..id = goal.id
        ..cycleTargetAmount = 650
        ..scheduleVersion = goal.scheduleVersion + 1;
      if (failOutbox) {
        await expectLater(GoalController().updateGoal(revised), throwsStateError);
      } else {
        await GoalController().updateGoal(revised);
      }
      final actual = (await DBHelper.mInstance.getGoalByUuid(goal.uuid))!;
      expect(actual.cycleTargetAmount, failOutbox ? 605 : 650);
      expect(actual.recurrenceAnchorDate, anchor);
      expect(actual.recurrenceCount, 22);
      final previous = (await DBHelper.mInstance.getGoalOccurrenceByUuid(first.uuid))!;
      expect(previous.deletedAt == null, failOutbox);
      expect(previous.status, GoalOccurrenceStatus.open.name);
      if (!failOutbox) {
        final replacement = (await service.ensureCurrentOccurrence(actual))!;
        expect(replacement.uuid, isNot(first.uuid));
        expect(replacement.dueDate, anchor);
        expect(replacement.targetAmount, 650);
        expect(replacement.status, GoalOccurrenceStatus.open.name);
      }
    });
  }

  test('goal update retires placeholder and publishes both outbox keys',
      () async {
    final today = DateTime.now();
    final now = DateTime(today.year, today.month, today.day);
    final goal = SavingsGoal(
      uuid: 'goal-controller-placeholder-cleanup',
      title: 'Monthly reserve',
      type: GoalType.investment.name,
      targetAmount: 5000,
      targetDate: null,
      priority: Priority.medium.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 5000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: now.add(const Duration(days: 1)),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: now,
    );
    await DBHelper.mInstance.putGoal(goal);
    final service = Get.put(RecurringGoalService());
    final current = await service.ensureCurrentOccurrence(goal, now: now);
    current!
      ..status = GoalOccurrenceStatus.skipped.name
      ..fulfilledAt = now;
    await DBHelper.mInstance.putGoalOccurrence(current);
    final placeholder = await service.ensureNextOpenOccurrence(goal, now: now);
    final outbox = Get.put<SyncOutboxService>(_RecordingSyncOutboxService())
        as _RecordingSyncOutboxService;
    Get.put(AppRefreshService());
    final transactionController = Get.put(TransactionController());
    await transactionController.fetchTransactions();

    final revised = SavingsGoal.fromJson(goal.toJson())
      ..id = goal.id
      ..cycleTargetAmount = 6000
      ..recurrenceAnchorDate = placeholder!.dueDate
      ..scheduleVersion = 2;
    await GoalController().updateGoal(revised);

    expect(
      (await DBHelper.mInstance.getGoalByUuid(goal.uuid))?.scheduleVersion,
      2,
    );
    expect(
      (await DBHelper.mInstance.getGoalOccurrenceByUuid(placeholder.uuid))
          ?.deletedAt,
      isNotNull,
    );
    expect(outbox.dirty, contains('goalOccurrence:${placeholder.uuid}'));
    expect(outbox.dirty, contains('goal:${goal.uuid}'));
  });

  test('failed cleanup outbox write rolls back goal and placeholder', () async {
    final today = DateTime.now();
    final now = DateTime(today.year, today.month, today.day);
    final goal = SavingsGoal(
      uuid: 'goal-controller-cleanup-rollback',
      title: 'Monthly reserve',
      type: GoalType.investment.name,
      targetAmount: 5000,
      targetDate: null,
      priority: Priority.medium.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 5000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: now.add(const Duration(days: 1)),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: now,
    );
    await DBHelper.mInstance.putGoal(goal);
    final service = Get.put(RecurringGoalService());
    final current = await service.ensureCurrentOccurrence(goal, now: now);
    current!
      ..status = GoalOccurrenceStatus.skipped.name
      ..fulfilledAt = now;
    await DBHelper.mInstance.putGoalOccurrence(current);
    final placeholder = await service.ensureNextOpenOccurrence(goal, now: now);
    Get.put<SyncOutboxService>(_FailingSyncOutboxService());

    final revised = SavingsGoal.fromJson(goal.toJson())
      ..id = goal.id
      ..cycleTargetAmount = 6000
      ..recurrenceAnchorDate = placeholder!.dueDate
      ..scheduleVersion = 2;

    await expectLater(
      GoalController().updateGoal(revised),
      throwsStateError,
    );
    expect(
      (await DBHelper.mInstance.getGoalByUuid(goal.uuid))?.scheduleVersion,
      1,
    );
    final restored =
        await DBHelper.mInstance.getGoalOccurrenceByUuid(placeholder.uuid);
    expect(restored?.deletedAt, isNull);
    expect(restored?.resolvedStatus, GoalOccurrenceStatus.open);
  });

  test('partial outbox failure publishes newer compensating writes', () async {
    final today = DateTime.now();
    final now = DateTime(today.year, today.month, today.day);
    final goal = SavingsGoal(
      uuid: 'goal-controller-partial-outbox-rollback',
      title: 'Monthly reserve',
      type: GoalType.investment.name,
      targetAmount: 5000,
      targetDate: null,
      priority: Priority.medium.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 5000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: now.add(const Duration(days: 1)),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: now,
    );
    await DBHelper.mInstance.putGoal(goal);
    final originalGoalUpdatedAt = goal.updated_at;
    final service = Get.put(RecurringGoalService());
    final current = await service.ensureCurrentOccurrence(goal, now: now);
    current!
      ..status = GoalOccurrenceStatus.skipped.name
      ..fulfilledAt = now;
    await DBHelper.mInstance.putGoalOccurrence(current);
    final placeholder = await service.ensureNextOpenOccurrence(goal, now: now);
    final originalOccurrenceUpdatedAt = placeholder!.updatedAt;
    final outbox = Get.put<SyncOutboxService>(_FailSecondSyncOutboxService())
        as _FailSecondSyncOutboxService;

    final revised = SavingsGoal.fromJson(goal.toJson())
      ..id = goal.id
      ..cycleTargetAmount = 6000
      ..recurrenceAnchorDate = placeholder.dueDate
      ..scheduleVersion = 2;

    await expectLater(
      GoalController().updateGoal(revised),
      throwsStateError,
    );
    final restoredGoal = await DBHelper.mInstance.getGoalByUuid(goal.uuid);
    final restoredOccurrence =
        await DBHelper.mInstance.getGoalOccurrenceByUuid(placeholder.uuid);
    expect(restoredGoal?.scheduleVersion, 1);
    expect(restoredGoal!.updated_at.isAfter(originalGoalUpdatedAt), isTrue);
    expect(restoredOccurrence?.deletedAt, isNull);
    expect(
      restoredOccurrence!.updatedAt.isAfter(originalOccurrenceUpdatedAt),
      isTrue,
    );
    expect(
      outbox.dirty
          .where((entry) => entry == 'goalOccurrence:${placeholder.uuid}'),
      hasLength(2),
    );
    expect(outbox.dirty, contains('goal:${goal.uuid}'));
  });

  test('legacy open cycle remains visible and can be explicitly resolved',
      () async {
    final goal = SavingsGoal(
      uuid: 'goal-legacy-open-history',
      title: 'School fees',
      type: GoalType.education.name,
      targetAmount: 15000,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringObligation.name,
      cycleTargetAmount: 15000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 8, 10),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      scheduleVersion: 2,
      created_at: DateTime(2026, 7, 1),
    );
    final legacy = GoalOccurrence(
      uuid: 'legacy-open-cycle',
      goalUuid: goal.uuid,
      cycleKey: 'v1:2026-07-10',
      windowStart: DateTime(2026, 7, 1),
      dueDate: DateTime(2026, 7, 10),
      targetAmount: 15000,
      scheduleVersion: 1,
    );
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putGoalOccurrence(legacy);
    final service = RecurringGoalService();

    final before = await service.history(goal, now: DateTime(2026, 8, 1));
    expect(before.first.uuid, legacy.uuid);
    expect(before.first.isClosed, isFalse);

    final resolved = await service.skipOccurrence(
      goal,
      legacy.uuid,
      now: DateTime(2026, 8, 1),
      note: 'Resolved while reviewing the old schedule',
    );

    expect(resolved.isSuccess, isTrue);
    expect(resolved.occurrence?.resolvedStatus, GoalOccurrenceStatus.skipped);
    final persisted =
        await DBHelper.mInstance.getGoalOccurrenceByUuid(legacy.uuid);
    expect(persisted?.resolvedStatus, GoalOccurrenceStatus.skipped);
    expect(persisted?.fulfilledAt, DateTime(2026, 8, 1));
  });
}
