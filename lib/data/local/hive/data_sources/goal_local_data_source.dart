import 'package:hive/hive.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/data/local/hive/data_sources/uuid_box_upsert.dart';

class GoalLocalDataSource {
  GoalLocalDataSource(this._box);

  final Box<SavingsGoal> _box;
  Future<void>? _repairFuture;

  Future<void> _ensureLegacyRecordsRepaired() {
    return _repairFuture ??= repairUuidEntities<SavingsGoal>(
      box: _box,
      uuidOf: (goal) => goal.uuid,
      idOf: (goal) => goal.id,
      setId: (goal, id) => goal.id = id,
      updatedAtOf: (goal) => goal.updated_at,
    );
  }

  Future<List<SavingsGoal>> fetchAll({bool includeArchived = false}) async {
    await _ensureLegacyRecordsRepaired();
    final goals = _box.values.where((goal) => goal.deletedAt == null).toList();
    if (includeArchived) {
      return goals;
    }
    return goals.where((goal) => goal.archived == false).toList();
  }

  Future<List<SavingsGoal>> fetchActiveNonCompleted() async {
    await _ensureLegacyRecordsRepaired();
    final goals = _box.values
        .where((goal) =>
            goal.deletedAt == null && !goal.archived && !goal.completed)
        .toList();
    goals.sort((a, b) => b.created_at.compareTo(a.created_at));
    return goals;
  }

  Future<int> upsert(SavingsGoal goal, {bool bumpTimestamp = true}) async {
    await _ensureLegacyRecordsRepaired();
    if (bumpTimestamp) {
      goal.touch();
    }
    return upsertUuidEntity<SavingsGoal>(
      box: _box,
      entity: goal,
      uuidOf: (item) => item.uuid,
      idOf: (item) => item.id,
      setId: (item, id) => item.id = id,
    );
  }

  Future<void> delete(int id) async {
    await _box.delete(id);
  }

  Future<void> deleteByUuid(String uuid) async {
    await _ensureLegacyRecordsRepaired();
    final keys = <dynamic>[];
    for (final key in _box.keys) {
      if (_box.get(key)?.uuid == uuid) keys.add(key);
    }
    if (keys.isNotEmpty) await _box.deleteAll(keys);
  }

  Future<List<SavingsGoal>> fetchArchived() async {
    await _ensureLegacyRecordsRepaired();
    return _box.values
        .where((goal) => goal.deletedAt == null && goal.archived)
        .toList();
  }

  Future<SavingsGoal?> getByUuid(String uuid) async {
    await _ensureLegacyRecordsRepaired();
    try {
      return _box.values.firstWhere((goal) => goal.uuid == uuid);
    } catch (_) {
      return null;
    }
  }

  Future<List<SavingsGoal>> fetchRecentlyUpdated() async {
    await _ensureLegacyRecordsRepaired();
    final goals = _box.values.where((goal) => goal.deletedAt == null).toList();
    goals.sort((a, b) => b.updated_at.compareTo(a.updated_at));
    return goals;
  }

  Future<void> clear() async {
    await _box.clear();
  }

  Future<void> bulkInsert(List<SavingsGoal> goals) async {
    for (final goal in goals) {
      await upsert(goal, bumpTimestamp: false);
    }
  }
}
