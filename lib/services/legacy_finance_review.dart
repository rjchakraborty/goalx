import 'finance_cloud_dataset.dart';
import 'sync_outbox_contract.dart';

enum LegacyFinanceReviewChoice { cloud, device }

/// A review of older operations whose financial before-images are unavailable.
/// The owner, session, cloud generation and full local state must still match
/// before either explicit resolution can replace financial records.
class LegacyFinanceReview extends StateError {
  LegacyFinanceReview({
    required this.ownerUid,
    required this.ownerEpoch,
    required this.generation,
    required Map<String, List<Map<String, dynamic>>> snapshot,
    required List<Map<String, dynamic>> pendingOperations,
  })  : _snapshot = _copySnapshot(snapshot),
        _pendingOperations = _copyRows(pendingOperations),
        super('Review older changes before syncing your financial records.') {
    if (ownerUid.trim().isEmpty ||
        ownerEpoch < 0 ||
        generation.trim().isEmpty) {
      throw ArgumentError('A finance review requires an active owner session.');
    }
    if (_snapshot.length != SyncOutboxContract.restoreCollections.length ||
        !SyncOutboxContract.restoreCollections.every(_snapshot.containsKey)) {
      throw ArgumentError('A finance review requires all financial records.');
    }
    for (final rows in _snapshot.values) {
      final identities = <String>{};
      if (rows.any((row) =>
          row['uuid'] is! String ||
          (row['uuid'] as String).trim().isEmpty ||
          !identities.add(row['uuid'] as String))) {
        throw ArgumentError(
            'A finance review requires unique record identities.');
      }
    }
  }

  final String ownerUid;
  final int ownerEpoch;
  final String generation;
  final Map<String, List<Map<String, dynamic>>> _snapshot;
  final List<Map<String, dynamic>> _pendingOperations;

  Map<String, List<Map<String, dynamic>>> get snapshot =>
      _copySnapshot(_snapshot);
  List<Map<String, dynamic>> get pendingOperations =>
      _copyRows(_pendingOperations);

  bool matches({
    required String ownerUid,
    required int ownerEpoch,
    required String generation,
    required Map<String, List<Map<String, dynamic>>> snapshot,
    required List<Map<String, dynamic>> pendingOperations,
  }) {
    if (this.ownerUid != ownerUid ||
        this.ownerEpoch != ownerEpoch ||
        this.generation != generation) {
      return false;
    }
    try {
      return FinanceCloudDataset.sameSnapshot(_snapshot, snapshot) &&
          FinanceCloudDataset.sameSnapshot(
              {'pending': _pendingOperations}, {'pending': pendingOperations});
    } catch (_) {
      return false;
    }
  }

  static Map<String, List<Map<String, dynamic>>> _copySnapshot(
          Map<String, List<Map<String, dynamic>>> value) =>
      {
        for (final entry in value.entries) entry.key: _copyRows(entry.value),
      };

  static List<Map<String, dynamic>> _copyRows(
          List<Map<String, dynamic>> rows) =>
      [
        for (final row in rows) _detach(row) as Map<String, dynamic>,
      ];

  static Object? _detach(Object? value) {
    if (value is Map) {
      final detached = <String, dynamic>{};
      for (final entry in value.entries) {
        if (entry.key is! String) {
          throw ArgumentError('Invalid financial metadata key.');
        }
        detached[entry.key as String] = _detach(entry.value);
      }
      return detached;
    }
    if (value is List) return value.map(_detach).toList();
    // These values are immutable. Retain exact dates and numeric precision;
    // a JSON roundtrip would lose typed metadata or reject supported dates.
    if (value == null ||
        value is String ||
        value is bool ||
        value is num ||
        value is DateTime) {
      return value;
    }
    throw ArgumentError('Unsupported financial review metadata.');
  }
}
