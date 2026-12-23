import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/firebase_sync_service.dart';

void main() {
  SavingsGoal goal(String id) => SavingsGoal.fromJson({
        'uuid': id,
        'title': 'Savings',
        'targetAmount': 1000,
        'created_at': '2026-10-01T00:00:00.000',
        'updated_at': '2026-10-02T00:00:00.000',
      });

  test('an unchanged checked goal needs no second finalization', () {
    final saved = goal('saved');
    final checked = {saved.uuid: jsonEncode(saved.toJson())};
    expect(FirebaseSyncService.goalFinalizationDocuments([saved],
        checkedParents: checked), isEmpty);
    expect(FirebaseSyncService.goalFinalizationDocuments([saved]), hasLength(1));
  });

  test('new and changed goals still require finalization', () {
    final saved = goal('saved');
    final checked = {saved.uuid: jsonEncode(saved.toJson())};
    saved.targetAmount = 1200;
    final pending = FirebaseSyncService.goalFinalizationDocuments(
        [saved, goal('new')], checkedParents: checked);
    expect(pending.map((entry) => entry.key), ['saved', 'new']);
    expect(pending.first.value['targetAmount'], 1200);
  });

  test('completed recurring final state cannot reuse an open parent', () {
    final saved = goal('recurring')
      ..goalMode = GoalMode.recurringContribution.name
      ..completed = true;
    final parent = saved.toJson()
      ..['completed'] = false
      ..['updated_at'] = saved.updated_at
          .subtract(const Duration(microseconds: 1)).toIso8601String();
    final pending = FirebaseSyncService.goalFinalizationDocuments([saved],
        checkedParents: {saved.uuid: jsonEncode(parent)});
    expect(pending, hasLength(1));
    expect(pending.single.value['completed'], isTrue);
    expect(pending.single.value['updated_at'], saved.toJson()['updated_at']);
  });

  test('deletion after the parent phase cannot be skipped', () {
    final saved = goal('deleted');
    final checked = {saved.uuid: jsonEncode(saved.toJson())};
    saved.deletedAt = DateTime(2026, 10, 3);
    expect(FirebaseSyncService.goalFinalizationDocuments([saved],
        checkedParents: checked), hasLength(1));
  });

  test('a checked different UUID cannot suppress a finalization', () {
    final saved = goal('original');
    expect(FirebaseSyncService.goalFinalizationDocuments([saved],
        checkedParents: {'other': jsonEncode(saved.toJson())}), hasLength(1));
  });
}
