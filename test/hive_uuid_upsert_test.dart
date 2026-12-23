import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/adapters/savings_goal_adapter.dart';
import 'package:goal_x/data/local/hive/data_sources/goal_local_data_source.dart';
import 'package:goal_x/models/savings_goal.dart';

void main() {
  late Directory tempDirectory;
  late String boxName;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('goalx-hive-test-');
    Hive.init(tempDirectory.path);
    if (!Hive.isAdapterRegistered(SavingsGoalAdapter.typeIdValue)) {
      Hive.registerAdapter(SavingsGoalAdapter());
    }
    boxName = 'goals_${DateTime.now().microsecondsSinceEpoch}';
  });

  tearDown(() async {
    if (Hive.isBoxOpen(boxName)) {
      await Hive.box<SavingsGoal>(boxName).close();
    }
    await Hive.deleteBoxFromDisk(boxName);
    await tempDirectory.delete(recursive: true);
  });

  test('first insert uses a positive ID and same UUID updates in place',
      () async {
    var box = await Hive.openBox<SavingsGoal>(boxName);
    var source = GoalLocalDataSource(box);
    final goal = _goal(
      updatedAt: DateTime.utc(2026, 7, 13, 1),
    );

    final firstId = await source.upsert(goal, bumpTimestamp: false);
    expect(firstId, greaterThan(0));
    expect(box.containsKey(0), isFalse);
    expect(box.length, 1);

    goal.monthlyCommitment = 6000;
    goal.checkInDay = 5;
    goal.updated_at = DateTime.utc(2026, 7, 13, 2);
    final updatedId = await source.upsert(goal, bumpTimestamp: false);
    expect(updatedId, firstId);
    expect(box.length, 1);

    await box.close();
    box = await Hive.openBox<SavingsGoal>(boxName);
    source = GoalLocalDataSource(box);
    final reopened = await source.fetchAll();

    expect(reopened, hasLength(1));
    expect(reopened.single.id, firstId);
    expect(reopened.single.monthlyCommitment, 6000);
    expect(reopened.single.checkInDay, 5);
  });

  test('legacy key-zero and same-UUID duplicates keep the newest state',
      () async {
    final box = await Hive.openBox<SavingsGoal>(boxName);
    final stale = _goal(updatedAt: DateTime.utc(2026, 7, 13, 1));
    final current = _goal(
      updatedAt: DateTime.utc(2026, 7, 13, 2),
      monthlyCommitment: 6000,
      checkInDay: 5,
    )..id = 1;
    final duplicate = _goal(
      updatedAt: DateTime.utc(2026, 7, 13, 2),
      monthlyCommitment: 6000,
      checkInDay: 5,
    )..id = 2;

    await box.put(0, stale);
    await box.put(1, current);
    await box.put(2, duplicate);

    final repaired = await GoalLocalDataSource(box).fetchAll();

    expect(repaired, hasLength(1));
    expect(repaired.single.id, greaterThan(0));
    expect(repaired.single.monthlyCommitment, 6000);
    expect(repaired.single.checkInDay, 5);
    expect(box.containsKey(0), isFalse);
    expect(box.length, 1);
  });
}

SavingsGoal _goal({
  required DateTime updatedAt,
  double? monthlyCommitment,
  int? checkInDay,
}) {
  return SavingsGoal(
    uuid: 'goal-uuid',
    title: 'Emergency fund',
    type: GoalType.emergency.name,
    targetAmount: 50000,
    targetDate: DateTime.utc(2027, 1, 1),
    priority: Priority.high.name,
    created_at: DateTime.utc(2026, 7, 13),
    updated_at: updatedAt,
    monthlyCommitment: monthlyCommitment,
    checkInDay: checkInDay,
  );
}
