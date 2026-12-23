import 'dart:async';

import 'package:hive/hive.dart';

typedef EntityUuid<T> = String Function(T entity);
typedef EntityId<T> = int Function(T entity);
typedef SetEntityId<T> = void Function(T entity, int id);
typedef EntityUpdatedAt<T> = DateTime Function(T entity);

final Map<Box<dynamic>, Future<void>> _boxWriteTails =
    Map<Box<dynamic>, Future<void>>.identity();

/// Stores UUID-backed entities on positive integer Hive keys.
///
/// GoalX historically used `id == 0` as its unsaved sentinel while Hive's
/// first auto-increment key is also `0`. That made the first record look new
/// forever. This helper keeps local IDs positive and collapses same-UUID rows.
Future<int> upsertUuidEntity<T>({
  required Box<T> box,
  required T entity,
  required EntityUuid<T> uuidOf,
  required EntityId<T> idOf,
  required SetEntityId<T> setId,
}) {
  return _serializeBoxWrite<int>(box, () async {
    return upsertUuidEntityUnlocked<T>(
      box: box,
      entity: entity,
      uuidOf: uuidOf,
      idOf: idOf,
      setId: setId,
    );
  });
}

/// Call only while holding [runSerializedBoxWrite] for this box.
Future<int> upsertUuidEntityUnlocked<T>({
  required Box<T> box,
  required T entity,
  required EntityUuid<T> uuidOf,
  required EntityId<T> idOf,
  required SetEntityId<T> setId,
}) async {
  final uuid = uuidOf(entity);
  final matchingKeys = <int>[];

  for (final rawKey in box.keys) {
    if (rawKey is! int) continue;
    final existing = box.get(rawKey);
    if (existing != null && uuidOf(existing) == uuid) {
      matchingKeys.add(rawKey);
    }
  }

  final requestedId = idOf(entity);
  int? canonicalKey;
  if (requestedId > 0) {
    final occupant = box.get(requestedId);
    if (occupant == null || uuidOf(occupant) == uuid) {
      canonicalKey = requestedId;
    }
  }

  if (canonicalKey == null) {
    final positiveMatches = matchingKeys.where((key) => key > 0).toList()
      ..sort();
    if (positiveMatches.isNotEmpty) {
      canonicalKey = positiveMatches.first;
    }
  }

  canonicalKey ??= _nextPositiveKey(box);
  setId(entity, canonicalKey);
  await box.put(canonicalKey, entity);

  final duplicateKeys =
      matchingKeys.where((key) => key != canonicalKey).toList(growable: false);
  if (duplicateKeys.isNotEmpty) {
    await box.deleteAll(duplicateKeys);
  }
  return canonicalKey;
}

Future<R> _serializeBoxWrite<R>(
  Box<dynamic> box,
  Future<R> Function() operation,
) async {
  final predecessor = _boxWriteTails[box] ?? Future<void>.value();
  final release = Completer<void>();
  final tail = release.future;
  _boxWriteTails[box] = tail;

  try {
    // A failed write must not permanently block later mutations.
    await predecessor.catchError((Object _) {});
    return await operation();
  } finally {
    release.complete();
    if (identical(_boxWriteTails[box], tail)) {
      _boxWriteTails.remove(box);
    }
  }
}

Future<R> runSerializedBoxWrite<T, R>(
  Box<T> box,
  Future<R> Function() operation,
) =>
    _serializeBoxWrite<R>(box, operation);

/// Repairs legacy key-zero and same-UUID duplicates in place.
///
/// The newest entity wins; its contents are moved to one positive key.
Future<void> repairUuidEntities<T>({
  required Box<T> box,
  required EntityUuid<T> uuidOf,
  required EntityId<T> idOf,
  required SetEntityId<T> setId,
  required EntityUpdatedAt<T> updatedAtOf,
}) async {
  final groups = <String, List<MapEntry<int, T>>>{};
  for (final rawKey in box.keys.toList(growable: false)) {
    if (rawKey is! int) continue;
    final entity = box.get(rawKey);
    if (entity == null) continue;
    groups.putIfAbsent(uuidOf(entity), () => <MapEntry<int, T>>[]).add(
          MapEntry(rawKey, entity),
        );
  }

  for (final entries in groups.values) {
    final needsRepair = entries.length > 1 ||
        entries.single.key <= 0 ||
        idOf(entries.single.value) != entries.single.key;
    if (!needsRepair) continue;

    var winner = entries.first;
    for (final candidate in entries.skip(1)) {
      final candidateTime = updatedAtOf(candidate.value);
      final winnerTime = updatedAtOf(winner.value);
      if (candidateTime.isAfter(winnerTime) ||
          (candidateTime.isAtSameMomentAs(winnerTime) &&
              candidate.key > winner.key)) {
        winner = candidate;
      }
    }

    setId(winner.value, winner.key > 0 ? winner.key : 0);
    await upsertUuidEntity<T>(
      box: box,
      entity: winner.value,
      uuidOf: uuidOf,
      idOf: idOf,
      setId: setId,
    );
  }
}

int _nextPositiveKey<T>(Box<T> box) {
  var next = 1;
  for (final rawKey in box.keys) {
    if (rawKey is int && rawKey >= next) {
      next = rawKey + 1;
    }
  }
  return next;
}
