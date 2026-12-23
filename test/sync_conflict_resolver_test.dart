import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/sync_conflict_resolver.dart';

void main() {
  test('remote tombstone cannot be resurrected by a stale active upload', () {
    final local = {
      'uuid': 'goal-1',
      'updated_at': '2026-07-30T10:00:00.000',
      'deletedAt': null,
    };
    final remote = {
      'uuid': 'goal-1',
      'updated_at': '2026-07-20T10:00:00.000',
      'deletedAt': '2026-07-20T10:00:00.000',
    };

    expect(
      SyncConflictResolver.shouldUpload(
        local: local,
        remote: remote,
        updatedAtField: 'updated_at',
      ),
      isFalse,
    );
  });

  test('only a strictly newer local revision replaces active remote data', () {
    final remote = {
      'uuid': 'account-1',
      'updated_at': '2026-07-20T10:00:00.000',
      'deletedAt': null,
    };
    final olderLocal = {
      'uuid': 'account-1',
      'updated_at': '2026-07-19T10:00:00.000',
      'deletedAt': null,
    };
    final newerLocal = {
      'uuid': 'account-1',
      'updated_at': '2026-07-21T10:00:00.000',
      'deletedAt': null,
    };

    expect(
      SyncConflictResolver.shouldUpload(
        local: olderLocal,
        remote: remote,
        updatedAtField: 'updated_at',
      ),
      isFalse,
    );
    expect(
      SyncConflictResolver.shouldUpload(
        local: newerLocal,
        remote: remote,
        updatedAtField: 'updated_at',
      ),
      isTrue,
    );
  });

  test('balance-event tombstone timestamp wins over original createdAt', () {
    final local = {
      'uuid': 'event-1',
      'createdAt': '2026-07-01T10:00:00.000',
      'deletedAt': null,
    };
    final remote = {
      'uuid': 'event-1',
      'createdAt': '2026-07-01T10:00:00.000',
      'updatedAt': '2026-07-20T10:00:00.000',
      'deletedAt': '2026-07-20T10:00:00.000',
    };

    expect(
      SyncConflictResolver.shouldUpload(
        local: local,
        remote: remote,
        updatedAtField: 'updatedAt',
      ),
      isFalse,
    );
  });

  test('newer deletedAt wins even when remote updated_at is stale', () {
    final localTombstone = {
      'uuid': 'goal-1',
      'updated_at': '2026-07-15T10:00:00.000',
      'deletedAt': '2026-07-15T10:00:00.000',
    };
    final remoteTombstone = {
      'uuid': 'goal-1',
      'updated_at': '2026-07-10T10:00:00.000',
      'deletedAt': '2026-07-20T10:00:00.000',
    };

    expect(
      SyncConflictResolver.shouldUpload(
        local: localTombstone,
        remote: remoteTombstone,
        updatedAtField: 'updated_at',
      ),
      isFalse,
    );
  });
}
