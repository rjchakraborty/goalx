import 'sync_outbox_contract.dart';

class SyncConflictResolver {
  const SyncConflictResolver._();

  /// Returns whether a normal local upload may replace the remote document.
  /// Authoritative backup restores bypass this resolver explicitly.
  static bool shouldUpload({
    required Map<String, dynamic> local,
    required Map<String, dynamic>? remote,
    required String updatedAtField,
  }) {
    if (remote == null) return true;

    final localDeleted = local['deletedAt'] != null;
    final remoteDeleted = remote['deletedAt'] != null;
    // A stale active copy must never resurrect a cloud tombstone. An explicit
    // Normal uploads have no explicit Undo authority.
    if (remoteDeleted && !localDeleted) return false;

    final localUpdatedAt = _relevantTimestamp(local, updatedAtField);
    final remoteUpdatedAt = _relevantTimestamp(remote, updatedAtField);
    if (localUpdatedAt == null) return false;
    if (remoteUpdatedAt == null) return true;
    return localUpdatedAt.isAfter(remoteUpdatedAt);
  }

  /// A receipt may revive only its captured tombstone. A retry can acknowledge
  /// the exact restored document, never a different/newer active revision.
  static bool shouldUploadGoalUndo({
    required Map<String, dynamic> deleted,
    required Map<String, dynamic> restored,
    required Map<String, dynamic>? remote,
    required String updatedAtField,
  }) {
    if (deleted['deletedAt'] == null ||
        restored['deletedAt'] != null ||
        deleted['uuid'] != restored['uuid']) {
      throw StateError('Invalid goal Undo revision.');
    }
    if (remote != null &&
        SyncOutboxContract.sameUndoDocument(restored, remote)) {
      return false;
    }
    if (remote == null) return true;
    if (remote['deletedAt'] != null) {
      if (SyncOutboxContract.sameUndoDocument(deleted, remote)) return true;
    } else if (shouldUpload(
        local: deleted, remote: remote, updatedAtField: updatedAtField)) {
      // The deletion may not have reached the server before Undo. It cannot
      // overwrite an intervening edit, even if Undo's timestamp is newer.
      final baseline = Map<String, dynamic>.from(deleted)
        ..remove('deletedAt')
        ..remove(updatedAtField);
      final active = Map<String, dynamic>.from(remote)
        ..remove('deletedAt')
        ..remove(updatedAtField);
      if (SyncOutboxContract.sameUndoDocument(baseline, active, local: true)) {
        return true;
      }
    }
    throw StateError('Goal Undo conflicts with another cloud revision.');
  }

  static DateTime? _relevantTimestamp(
    Map<String, dynamic> document,
    String updatedAtField,
  ) {
    DateTime? latest;
    for (final value in [
      document[updatedAtField],
      document['deletedAt'],
      document['updatedAt'],
      document['updated_at'],
      document['createdAt'],
      document['created_at'],
    ]) {
      final timestamp = _parseTimestamp(value);
      if (timestamp != null && (latest == null || timestamp.isAfter(latest))) {
        latest = timestamp;
      }
    }
    return latest;
  }

  static DateTime? _parseTimestamp(Object? value) {
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    return null;
  }
}
