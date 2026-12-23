import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/models/user_profile.dart';
import 'package:goal_x/data/local/hive/data_sources/uuid_box_upsert.dart';

class UserProfileLocalDataSource {
  UserProfileLocalDataSource(this._box);

  final Box<UserProfile> _box;
  Future<void>? _repairFuture;

  Future<void> _ensureLegacyRecordsRepaired() {
    return _repairFuture ??= repairUuidEntities<UserProfile>(
      box: _box,
      uuidOf: (profile) => profile.uuid,
      idOf: (profile) => profile.id,
      setId: (profile, id) => profile.id = id,
      updatedAtOf: (profile) => profile.updatedAt,
    );
  }

  Future<UserProfile?> getByFirebaseUid(String firebaseUid) async {
    await _ensureLegacyRecordsRepaired();
    try {
      return _box.values
          .firstWhere((profile) => profile.firebaseUid == firebaseUid);
    } catch (_) {
      return null;
    }
  }

  Future<UserProfile?> getByUuid(String uuid) async {
    await _ensureLegacyRecordsRepaired();
    try {
      return _box.values.firstWhere((profile) => profile.uuid == uuid);
    } catch (_) {
      return null;
    }
  }

  Future<UserProfile> upsert(UserProfile profile,
      {bool bumpTimestamp = true}) async {
    await _ensureLegacyRecordsRepaired();
    if (bumpTimestamp) {
      profile.touch();
    }
    await upsertUuidEntity<UserProfile>(
      box: _box,
      entity: profile,
      uuidOf: (item) => item.uuid,
      idOf: (item) => item.id,
      setId: (item, id) => item.id = id,
    );
    return profile;
  }

  /// Keep one local profile per Firebase identity when a new device adopts the
  /// cloud profile UUID. Write the replacement before removing stale rows.
  Future<UserProfile> upsertRemote(UserProfile profile) async {
    await _ensureLegacyRecordsRepaired();
    return runSerializedBoxWrite<UserProfile, UserProfile>(_box, () async {
      final newerLocalEdit = _box.values.any((existing) =>
          existing.firebaseUid == profile.firebaseUid &&
          existing.needsSync &&
          existing.updatedAt.isAfter(profile.updatedAt));
      if (newerLocalEdit) {
        throw StateError('Local profile changed during cloud hydration.');
      }
      await upsertUuidEntityUnlocked<UserProfile>(
        box: _box,
        entity: profile,
        uuidOf: (item) => item.uuid,
        idOf: (item) => item.id,
        setId: (item, id) => item.id = id,
      );
      final staleKeys = _box.keys.where((key) {
        final existing = _box.get(key);
        return existing != null &&
            existing.firebaseUid == profile.firebaseUid &&
            existing.uuid != profile.uuid;
      }).toList(growable: false);
      if (staleKeys.isNotEmpty) await _box.deleteAll(staleKeys);
      return profile;
    });
  }

  /// Do not let a completed upload clear an edit made while it was in flight.
  Future<bool> markSyncedIfUnchanged(UserProfile committed) async {
    await _ensureLegacyRecordsRepaired();
    return runSerializedBoxWrite<UserProfile, bool>(_box, () async {
      for (final key in _box.keys.whereType<int>()) {
        final current = _box.get(key);
        if (current == null ||
            current.firebaseUid != committed.firebaseUid ||
            current.uuid != committed.uuid) {
          continue;
        }
        if (!current.needsSync ||
            !mapEquals(current.toFirebaseJson(), committed.toFirebaseJson())) {
          return false;
        }
        current.lastSyncAt = DateTime.now();
        current.needsSync = false;
        await _box.put(key, current);
        return true;
      }
      return false;
    });
  }

  Future<List<UserProfile>> fetchAll() async {
    await _ensureLegacyRecordsRepaired();
    return _box.values.toList();
  }

  Future<void> delete(int id) async {
    await _box.delete(id);
  }

  Future<void> clear() async {
    await _box.clear();
  }
}
