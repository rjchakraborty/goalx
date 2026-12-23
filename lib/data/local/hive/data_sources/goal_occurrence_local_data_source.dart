import 'package:goal_x/data/local/hive/data_sources/uuid_box_upsert.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:hive/hive.dart';

class GoalOccurrenceLocalDataSource {
  GoalOccurrenceLocalDataSource(this._box);

  final Box<GoalOccurrence> _box;
  Future<void>? _repairFuture;

  Future<void> _ensureRepaired() =>
      _repairFuture ??= repairUuidEntities<GoalOccurrence>(
        box: _box,
        uuidOf: (item) => item.uuid,
        idOf: (item) => item.id,
        setId: (item, id) => item.id = id,
        updatedAtOf: (item) => item.updatedAt,
      );

  Future<List<GoalOccurrence>> fetchAll({bool includeDeleted = false}) async {
    await _ensureRepaired();
    final values = _box.values.toList();
    if (includeDeleted) return values;
    return values.where((item) => item.deletedAt == null).toList();
  }

  Future<List<GoalOccurrence>> fetchForGoal(String goalUuid) async {
    final values = await fetchAll();
    final result = values.where((item) => item.goalUuid == goalUuid).toList();
    result.sort((a, b) => a.dueDate.compareTo(b.dueDate));
    return result;
  }

  Future<GoalOccurrence?> getByCycleKey(
      String goalUuid, String cycleKey) async {
    final values = await fetchForGoal(goalUuid);
    for (final item in values) {
      if (item.cycleKey == cycleKey) return item;
    }
    return null;
  }

  Future<GoalOccurrence?> getByUuid(String uuid) async {
    await _ensureRepaired();
    for (final item in _box.values) {
      if (item.uuid == uuid) return item;
    }
    return null;
  }

  Future<int> upsert(GoalOccurrence occurrence,
      {bool bumpTimestamp = true}) async {
    await _ensureRepaired();
    if (bumpTimestamp) occurrence.touch();
    return upsertUuidEntity<GoalOccurrence>(
      box: _box,
      entity: occurrence,
      uuidOf: (item) => item.uuid,
      idOf: (item) => item.id,
      setId: (item, id) => item.id = id,
    );
  }

  Future<void> deleteByUuid(String uuid) async {
    await _ensureRepaired();
    final keys = <dynamic>[];
    for (final key in _box.keys) {
      final occurrence = _box.get(key);
      if (occurrence?.uuid == uuid) keys.add(key);
    }
    if (keys.isNotEmpty) await _box.deleteAll(keys);
  }

  Future<void> clear() => _box.clear();
}
