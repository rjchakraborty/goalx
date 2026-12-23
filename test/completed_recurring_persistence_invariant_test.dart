import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:hive/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory storageDirectory;

  setUpAll(() async {
    FinanceOwnerGuard.enableUnitTestBypass();
    storageDirectory = await Directory.systemTemp.createTemp(
      'goalx_completed_recurring_invariant_test_',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      pathProviderChannel,
      (_) async => storageDirectory.path,
    );
    await DBHelper.mInstance.clearFinanceData();
  });

  setUp(() async {
    await DBHelper.mInstance.clearFinanceData();
    await HiveInitializer.instance.syncOutboxBox.clear();
  });

  tearDownAll(() async {
    await DBHelper.mInstance.clearFinanceData();
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    await storageDirectory.delete(recursive: true);
  });

  test('finite recurring completion requires its final cycle to be closed', () {
    final completedAt = DateTime(2026, 3, 1, 12);
    final goal = _finiteGoal(
      uuid: 'goal-finite-complete',
      completedAt: completedAt,
    );
    final first = _closedOccurrence(goal, 0, completedAt: DateTime(2026, 1, 5));
    final finalOccurrence =
        _closedOccurrence(goal, 1, completedAt: DateTime(2026, 2, 5));

    expect(
      DBHelper.isCompletedRecurringStateConsistent(
        goal: goal,
        transactions: const [],
        occurrences: [first, finalOccurrence],
      ),
      isTrue,
    );

    final reopenedFinal = GoalOccurrence.fromJson(finalOccurrence.toJson())
      ..status = GoalOccurrenceStatus.open.name
      ..fulfilledAmount = 0
      ..fulfilledAt = null;
    expect(
      DBHelper.isCompletedRecurringStateConsistent(
        goal: goal,
        transactions: const [],
        occurrences: [first, reopenedFinal],
      ),
      isFalse,
    );
  });

  test('completed corpus permits only an empty future placeholder', () {
    final completedAt = DateTime(2026, 2, 6, 12);
    final goal = _corpusGoal(
      uuid: 'goal-corpus-placeholder',
      completedAt: completedAt,
    );
    final current =
        _closedOccurrence(goal, 0, completedAt: DateTime(2026, 2, 5));
    final futureWindow = GoalScheduleService.windowForIndex(goal, 1)!;
    final future = GoalScheduleService.occurrenceForWindow(goal, futureWindow)
      ..updatedAt = completedAt.add(const Duration(days: 1));
    final funding = _transaction(
      uuid: 'transaction-corpus-placeholder',
      goal: goal,
      occurrence: current,
      amount: 1000,
      updatedAt: DateTime(2026, 2, 5, 10),
    );

    expect(
      DBHelper.isCompletedRecurringStateConsistent(
        goal: goal,
        transactions: [funding],
        occurrences: [current, future],
      ),
      isTrue,
    );

    final linkedFuture = _transaction(
      uuid: 'transaction-linked-future',
      goal: goal,
      occurrence: future,
      amount: 1,
      updatedAt: completedAt.add(const Duration(days: 1)),
    );
    expect(
      DBHelper.isCompletedRecurringStateConsistent(
        goal: goal,
        transactions: [funding, linkedFuture],
        occurrences: [current, future],
      ),
      isFalse,
    );
  });

  test('note-bearing future occurrence reopens and remains persisted',
      () async {
    final completedAt = DateTime(2026, 2, 6, 12);
    final goal = _corpusGoal(
      uuid: 'goal-corpus-noted-future',
      completedAt: completedAt,
    );
    final current =
        _closedOccurrence(goal, 0, completedAt: DateTime(2026, 2, 5));
    final futureWindow = GoalScheduleService.windowForIndex(goal, 1)!;
    final future = GoalScheduleService.occurrenceForWindow(goal, futureWindow)
      ..note = 'Discuss this cycle with family'
      ..updatedAt = completedAt.subtract(const Duration(minutes: 30));
    final funding = _transaction(
      uuid: 'transaction-corpus-noted-future',
      goal: goal,
      occurrence: current,
      amount: 1000,
      updatedAt: DateTime(2026, 2, 5, 10),
    );
    await DBHelper.mInstance.putAccount(
      _account(funding.accountUuid),
      bumpTimestamp: false,
    );
    await DBHelper.mInstance.putGoal(goal, bumpTimestamp: false);
    await DBHelper.mInstance.putGoalOccurrence(current, bumpTimestamp: false);
    await DBHelper.mInstance.putGoalOccurrence(future, bumpTimestamp: false);
    await DBHelper.mInstance.putTransaction(funding, bumpTimestamp: false);

    final reopened =
        await DBHelper.mInstance.reopenInconsistentCompletedRecurringGoals();

    expect(reopened.map((item) => item.uuid), [goal.uuid]);
    expect(
      (await DBHelper.mInstance.getGoalByUuid(goal.uuid))?.completed,
      isFalse,
    );
    expect(
      (await DBHelper.mInstance.getGoalOccurrenceByUuid(future.uuid))?.note,
      'Discuss this cycle with family',
    );
  });

  test('completed corpus rejects underfunded cross-record state', () {
    final completedAt = DateTime(2026, 2, 6, 12);
    final goal = _corpusGoal(
      uuid: 'goal-corpus-underfunded',
      completedAt: completedAt,
    );
    final current =
        _closedOccurrence(goal, 0, completedAt: DateTime(2026, 2, 5));
    final funding = _transaction(
      uuid: 'transaction-corpus-underfunded',
      goal: goal,
      occurrence: current,
      amount: 999,
      updatedAt: DateTime(2026, 2, 5, 10),
    );

    expect(
      DBHelper.isCompletedRecurringStateConsistent(
        goal: goal,
        transactions: [funding],
        occurrences: [current],
      ),
      isFalse,
    );
  });

  test('invalid completed backup is rejected before replacing local data',
      () async {
    final sentinel = SavingsGoal(
      uuid: 'goal-restore-sentinel',
      title: 'Keep me',
      type: GoalType.emergency.name,
      targetAmount: 50000,
      targetDate: DateTime(2027, 1, 1),
      priority: Priority.high.name,
    );
    await DBHelper.mInstance.putGoal(sentinel);

    final completedAt = DateTime(2026, 2, 6, 12);
    final goal = _corpusGoal(
      uuid: 'goal-invalid-restore',
      completedAt: completedAt,
    );
    final occurrence =
        _closedOccurrence(goal, 0, completedAt: DateTime(2026, 2, 5));
    final account = _account('account-invalid-restore');
    final underfunded = _transaction(
      uuid: 'transaction-invalid-restore',
      goal: goal,
      occurrence: occurrence,
      amount: 500,
      updatedAt: DateTime(2026, 2, 5, 10),
      accountUuid: account.uuid,
    );

    final restored = await DBHelper.mInstance.restoreBackupData(
      [goal],
      [account],
      [underfunded],
      goalOccurrences: [occurrence],
    );

    expect(restored, isFalse);
    expect(await DBHelper.mInstance.getGoalByUuid(sentinel.uuid), isNotNull);
    expect(await DBHelper.mInstance.getGoalByUuid(goal.uuid), isNull);
  });

  test('sync repair reopens the goal and preserves every child record',
      () async {
    final completedAt = DateTime(2026, 2, 6, 12);
    final goal = _corpusGoal(
      uuid: 'goal-sync-repair',
      completedAt: completedAt,
    );
    final occurrence =
        _closedOccurrence(goal, 0, completedAt: DateTime(2026, 2, 5));
    final transaction = _transaction(
      uuid: 'transaction-sync-repair',
      goal: goal,
      occurrence: occurrence,
      amount: 500,
      updatedAt: completedAt.add(const Duration(hours: 2)),
    );
    final account = _account(transaction.accountUuid);
    await DBHelper.mInstance.putAccount(account, bumpTimestamp: false);
    await DBHelper.mInstance.putGoal(goal, bumpTimestamp: false);
    await DBHelper.mInstance
        .putGoalOccurrence(occurrence, bumpTimestamp: false);
    await DBHelper.mInstance.putTransaction(transaction, bumpTimestamp: false);

    final reopened =
        await DBHelper.mInstance.reopenInconsistentCompletedRecurringGoals();

    expect(reopened.map((item) => item.uuid), [goal.uuid]);
    final repaired = await DBHelper.mInstance.getGoalByUuid(goal.uuid);
    expect(repaired?.completed, isFalse);
    expect(repaired!.updated_at.isAfter(transaction.updated_at), isTrue);
    expect(
      (await DBHelper.mInstance.getTransactionByUuid(transaction.uuid))?.amount,
      500,
    );
    expect(
      (await DBHelper.mInstance.getGoalOccurrenceByUuid(occurrence.uuid))
          ?.resolvedStatus,
      GoalOccurrenceStatus.fulfilled,
    );
  });

  test('sync repair leaves a valid completed plan unchanged', () async {
    final completedAt = DateTime(2026, 2, 6, 12);
    final goal = _corpusGoal(
      uuid: 'goal-sync-valid',
      completedAt: completedAt,
    );
    final occurrence =
        _closedOccurrence(goal, 0, completedAt: DateTime(2026, 2, 5));
    final transaction = _transaction(
      uuid: 'transaction-sync-valid',
      goal: goal,
      occurrence: occurrence,
      amount: 1000,
      updatedAt: DateTime(2026, 2, 5, 10),
    );
    await DBHelper.mInstance.putAccount(
      _account(transaction.accountUuid),
      bumpTimestamp: false,
    );
    await DBHelper.mInstance.putGoal(goal, bumpTimestamp: false);
    await DBHelper.mInstance
        .putGoalOccurrence(occurrence, bumpTimestamp: false);
    await DBHelper.mInstance.putTransaction(transaction, bumpTimestamp: false);

    expect(
      await DBHelper.mInstance.reopenInconsistentCompletedRecurringGoals(),
      isEmpty,
    );
    expect(
      (await DBHelper.mInstance.getGoalByUuid(goal.uuid))?.completed,
      isTrue,
    );
  });
}

SavingsGoal _finiteGoal({
  required String uuid,
  required DateTime completedAt,
}) =>
    SavingsGoal(
      uuid: uuid,
      title: 'Two school fees',
      type: GoalType.education.name,
      targetAmount: 1000,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringObligation.name,
      cycleTargetAmount: 1000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 1, 5),
      recurrenceEndType: RecurrenceEndType.occurrenceCount.name,
      recurrenceCount: 2,
      created_at: DateTime(2026, 1, 1),
      updated_at: completedAt,
      completed: true,
    );

SavingsGoal _corpusGoal({
  required String uuid,
  required DateTime completedAt,
}) =>
    SavingsGoal(
      uuid: uuid,
      title: 'Monthly investment',
      type: GoalType.investment.name,
      targetAmount: 1000,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 1000,
      overallTargetAmount: 1000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 2, 5),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: DateTime(2026, 2, 1),
      updated_at: completedAt,
      completed: true,
    );

GoalOccurrence _closedOccurrence(
  SavingsGoal goal,
  int index, {
  required DateTime completedAt,
}) {
  final window = GoalScheduleService.windowForIndex(goal, index)!;
  return GoalScheduleService.occurrenceForWindow(goal, window)
    ..status = GoalOccurrenceStatus.fulfilled.name
    ..fulfilledAmount = goal.effectiveCycleTarget
    ..fulfilledAt = completedAt
    ..updatedAt = completedAt;
}

AccountTransaction _transaction({
  required String uuid,
  required SavingsGoal goal,
  required GoalOccurrence occurrence,
  required double amount,
  required DateTime updatedAt,
  String accountUuid = 'account-sync-invariant',
}) =>
    AccountTransaction(
      uuid: uuid,
      accountId: 1,
      accountUuid: accountUuid,
      amount: amount,
      date: occurrence.windowStart,
      type: TransactionType.credit.name,
      goalUuid: goal.uuid,
      goalOccurrenceKey: occurrence.uuid,
      created_at: updatedAt,
      updated_at: updatedAt,
    );

Account _account(String uuid) => Account(
      uuid: uuid,
      name: 'Salary account',
      accountType: AccountType.bankSavings.name,
      currentBalance: 50000,
    );
