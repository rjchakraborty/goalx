import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

/// Carries the exact intent/session that produced a cloud revision conflict.
class GoalUndoCloudConflict extends StateError {
  final String ownerUid;
  final int ownerEpoch;
  final Map<String, dynamic> receipt;

  GoalUndoCloudConflict(
      {required this.ownerUid,
      required this.ownerEpoch,
      required Map<dynamic, dynamic> intent})
      : receipt =
            Map<String, dynamic>.from(jsonDecode(jsonEncode(intent)) as Map),
        super('Goal Undo conflicts with another cloud revision.');
}

class SyncOutboxContract {
  const SyncOutboxContract._();

  static const String goalUndoEntity = 'goalUndo';
  static String goalUndoKey(String uuid) => 'goalUndo:$uuid';

  static bool isGoalUndo(Map<dynamic, dynamic>? entry) =>
      entry?['entity'] == goalUndoEntity;

  static void validateGoalUndo(Map<dynamic, dynamic> receipt, String ownerUid) {
    if (!isGoalUndo(receipt) ||
        receipt['userId'] != ownerUid ||
        ownerUid.isEmpty ||
        receipt['uuid'] is! String ||
        receipt['documents'] is! List ||
        (receipt['documents'] as List).isEmpty) {
      throw StateError('Invalid goal Undo owner or documents.');
    }
    final goalUuid = receipt['uuid'];
    final seen = <String>{};
    var goals = 0;
    for (final raw in receipt['documents'] as List) {
      if (raw is! Map || raw['deleted'] is! Map || raw['restored'] is! Map) {
        throw StateError('Invalid goal Undo document.');
      }
      final deleted = raw['deleted'] as Map;
      final restored = raw['restored'] as Map;
      final uuid = raw['uuid'];
      if (uuid is! String ||
          !seen.add(uuid) ||
          deleted['uuid'] != uuid ||
          restored['uuid'] != uuid ||
          deleted['deletedAt'] == null ||
          restored['deletedAt'] != null) {
        throw StateError('Invalid goal Undo revision.');
      }
      if (raw['collection'] == 'savings_goals' && uuid == goalUuid) {
        goals++;
      } else if (raw['collection'] != 'goal_occurrences' ||
          deleted['goalUuid'] != goalUuid ||
          restored['goalUuid'] != goalUuid) {
        throw StateError('Invalid goal Undo relationship.');
      }
    }
    if (goals != 1 ||
        (receipt['documents'] as List).first['collection'] != 'savings_goals') {
      throw StateError('Goal Undo must restore its parent first.');
    }
    if (receipt.containsKey('cloudResolution')) {
      validateGoalUndoCloudResolution(receipt);
    }
  }

  static void validateGoalUndoCloudResolution(Map<dynamic, dynamic> receipt) {
    final resolution = receipt['cloudResolution'];
    final documents = receipt['documents'] as List;
    if (resolution is! List || resolution.length != documents.length) {
      throw StateError('Invalid goal Undo cloud resolution.');
    }
    for (var i = 0; i < documents.length; i++) {
      final selected = resolution[i];
      final original = documents[i] as Map;
      if (selected is! Map ||
          selected['data'] is! Map ||
          selected['collection'] != original['collection'] ||
          selected['uuid'] != original['uuid'] ||
          selected['data']['uuid'] != original['uuid'] ||
          (selected['collection'] == 'goal_occurrences' &&
              selected['data']['goalUuid'] != receipt['uuid'])) {
        throw StateError('Invalid goal Undo cloud target.');
      }
    }
  }

  /// A captured dialog cannot resolve another intent, including a newer Undo
  /// for the same goal or an already committed local resolution.
  static bool samePendingGoalUndo(
      Map<dynamic, dynamic> a, Map<dynamic, dynamic> b) {
    if (a.containsKey('cloudResolution') ||
        b.containsKey('cloudResolution') ||
        a['entity'] != b['entity'] ||
        a['userId'] != b['userId'] ||
        a['uuid'] != b['uuid'] ||
        a['documents'] is! List ||
        b['documents'] is! List) {
      return false;
    }
    final left = a['documents'] as List;
    final right = b['documents'] as List;
    if (left.length != right.length) {
      return false;
    }
    for (var i = 0; i < left.length; i++) {
      if (left[i]['collection'] != right[i]['collection'] ||
          left[i]['uuid'] != right[i]['uuid'] ||
          !sameUndoDocument(
              left[i]['deleted'] as Map, right[i]['deleted'] as Map) ||
          !sameUndoDocument(
              left[i]['restored'] as Map, right[i]['restored'] as Map)) {
        return false;
      }
    }
    return true;
  }

  /// A concurrent recovery may acknowledge only its exact selected phase.
  static bool sameGoalUndoCloudResolution(
      Map<dynamic, dynamic> a, Map<dynamic, dynamic> b) {
    final left = Map<dynamic, dynamic>.from(a)..remove('cloudResolution');
    final right = Map<dynamic, dynamic>.from(b)..remove('cloudResolution');
    if (!samePendingGoalUndo(left, right) ||
        a['cloudResolution'] is! List ||
        b['cloudResolution'] is! List) {
      return false;
    }
    final x = a['cloudResolution'] as List;
    final y = b['cloudResolution'] as List;
    if (x.length != y.length) {
      return false;
    }
    for (var i = 0; i < x.length; i++) {
      if (x[i]['collection'] != y[i]['collection'] ||
          x[i]['uuid'] != y[i]['uuid'] ||
          !sameUndoDocument(x[i]['data'] as Map, y[i]['data'] as Map)) {
        return false;
      }
    }
    return true;
  }

  /// Compare all business fields, not just counts or timestamps. Hive encodes
  /// DateTime at millisecond precision; only local recovery permits that loss.
  static bool sameUndoDocument(Map<dynamic, dynamic> a, Map<dynamic, dynamic> b,
      {bool local = false}) {
    final keys = {...a.keys, ...b.keys}..remove('id');
    for (final key in keys) {
      final left = a[key];
      final right = b[key];
      if (left == right) continue;
      const dates = {
        'deletedAt',
        'updated_at',
        'created_at',
        'updatedAt',
        'createdAt',
        'targetDate',
        'pulseStartedAt',
        'recurrenceAnchorDate',
        'recurrenceEndDate',
        'windowStart',
        'dueDate',
        'fulfilledAt'
      };
      final x = dates.contains(key) && left is String
          ? DateTime.tryParse(left)
          : null;
      final y = dates.contains(key) && right is String
          ? DateTime.tryParse(right)
          : null;
      if (x != null &&
          y != null &&
          (local
              ? x.millisecondsSinceEpoch == y.millisecondsSinceEpoch
              : x.isAtSameMomentAs(y))) {
        continue;
      }
      return false;
    }
    return true;
  }

  static const String authoritativeRestoreEntity = 'authoritativeRestore';
  static const String authoritativeRestoreUuid =
      '__authoritative_finance_restore__';

  static Map<String, dynamic> authoritativeRestoreMarker({
    required String userId,
    DateTime? createdAt,
    Map<String, List<Map<String, dynamic>>>? snapshot,
    String? restoreId,
  }) {
    final marker = <String, dynamic>{
      'entity': authoritativeRestoreEntity,
      'uuid': authoritativeRestoreUuid,
      'userId': userId,
      'createdAt': (createdAt ?? DateTime.now()).toIso8601String(),
    };
    if (snapshot != null) {
      // JSON detaches all nested maps from Hive/model objects before persisting.
      final frozen = jsonDecode(jsonEncode(snapshot)) as Map<String, dynamic>;
      marker.addAll({
        'snapshotVersion': 1,
        'restoreId': restoreId ?? const Uuid().v4(),
        'snapshot': frozen,
        'snapshotHash': _restoreHash(frozen),
      });
      authoritativeRestoreSnapshot(marker, userId);
    }
    return marker;
  }

  static const restoreCollections = <String>{
    'savings_goals',
    'accounts',
    'goal_occurrences',
    'transactions',
    'account_balance_events',
  };

  /// Legacy owner-only markers cannot establish which dataset was confirmed.
  /// Never upgrade them by capturing whatever happens to be live on retry.
  static Map<String, List<Map<String, dynamic>>> authoritativeRestoreSnapshot(
      Map<dynamic, dynamic> marker, String ownerUid) {
    final snapshot = marker['snapshot'];
    if (!isAuthoritativeRestoreMarker(marker) ||
        ownerUid.isEmpty ||
        marker['userId'] != ownerUid ||
        marker['snapshotVersion'] != 1 ||
        marker['restoreId'] is! String ||
        !RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
            .hasMatch(marker['restoreId'] as String) ||
        snapshot is! Map ||
        snapshot.length != restoreCollections.length ||
        !restoreCollections.every(snapshot.containsKey) ||
        marker['snapshotHash'] != _restoreHash(snapshot)) {
      throw StateError('This pending backup restore needs its original backup '
          'selected and confirmed again. No new cloud writes were attempted.');
    }
    final detached = jsonDecode(jsonEncode(snapshot)) as Map<String, dynamic>;
    final result = <String, List<Map<String, dynamic>>>{};
    for (final collection in restoreCollections) {
      final records = detached[collection];
      final seen = <String>{};
      if (records is! List) throw StateError('Invalid restore snapshot.');
      result[collection] = records.map((raw) {
        if (raw is! Map<String, dynamic> ||
            raw['uuid'] is! String ||
            (raw['uuid'] as String).trim().isEmpty ||
            !seen.add(raw['uuid'] as String)) {
          throw StateError('Invalid restore snapshot identity.');
        }
        return raw;
      }).toList(growable: false);
    }
    return result;
  }

  static String _restoreHash(Map snapshot) {
    Object? canonical(Object? value) {
      if (value is Map) {
        final keys = value.keys.cast<String>().toList()..sort();
        return {for (final key in keys) key: canonical(value[key])};
      }
      if (value is List) return value.map(canonical).toList(growable: false);
      return value;
    }

    return sha256
        .convert(utf8.encode(jsonEncode(canonical(snapshot))))
        .toString();
  }

  static bool isAuthoritativeRestoreMarker(Map<dynamic, dynamic>? entry) =>
      entry?['entity'] == authoritativeRestoreEntity &&
      entry?['uuid'] == authoritativeRestoreUuid &&
      entry?['userId'] is String &&
      (entry!['userId'] as String).trim().isNotEmpty;

  static bool sameAuthoritativeRestore(
          Map<dynamic, dynamic>? before, Map<dynamic, dynamic>? current) =>
      isAuthoritativeRestoreMarker(before) &&
      isAuthoritativeRestoreMarker(current) &&
      before!['snapshotVersion'] == 1 &&
      current!['snapshotVersion'] == 1 &&
      before['restoreId'] is String &&
      before['restoreId'] == current['restoreId'] &&
      before['snapshotHash'] is String &&
      before['snapshotHash'] == current['snapshotHash'] &&
      before['userId'] == current['userId'];

  static String? authoritativeRestoreUserId(Map<dynamic, dynamic>? entry) =>
      isAuthoritativeRestoreMarker(entry) ? entry!['userId'] as String : null;
}
