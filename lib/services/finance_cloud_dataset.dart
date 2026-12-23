import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:collection/collection.dart';

import 'finance_owner_guard.dart';
import 'financial_sync_operation.dart';
import 'sync_outbox_contract.dart';

class FinanceCloudGenerationChanged extends StateError {
  FinanceCloudGenerationChanged(
      this.ownerUid, this.expectedGeneration, this.actualGeneration)
      : super(
            'Cloud finance changed. Reload the saved dataset before syncing.');
  final String ownerUid;
  final String expectedGeneration;
  final String actualGeneration;
}

/// One owner-bound pointer. Every transaction must read its fence before writes.
class FinanceCloudLease {
  FinanceCloudLease._(this._dataset, this.ownerUid, this.activeGeneration);
  final FinanceCloudDataset _dataset;
  final String ownerUid;
  final String activeGeneration;

  DocumentReference<Map<String, dynamic>> get root =>
      _dataset._root(ownerUid, activeGeneration);

  Future<void> assertCurrent(Transaction transaction) async {
    _dataset._assertOwner(ownerUid);
    final snapshot = await transaction.get(_dataset._control(ownerUid));
    _check(snapshot.data());
    _dataset._assertOwner(ownerUid);
  }

  Future<void> assertStillCurrent() async {
    _dataset._assertOwner(ownerUid);
    final snapshot = await _dataset
        ._control(ownerUid)
        .get(const GetOptions(source: Source.server));
    _check(snapshot.data());
    _dataset._assertOwner(ownerUid);
  }

  void _check(Map<String, dynamic>? data) {
    final state = FinanceCloudDataset.validateControl(data);
    if (state['phase'] != 'ready' ||
        state['activeGeneration'] != activeGeneration) {
      throw FinanceCloudGenerationChanged(
          ownerUid, activeGeneration, state['activeGeneration'] as String);
    }
  }
}

/// Publishes a frozen restore only after all five server datasets match it.
/// Old generations remain intact; no partial restore is exposed to readers.
class FinanceCloudDataset {
  FinanceCloudDataset(
      {FirebaseFirestore? firestore, FinanceOwnerGuard? ownerGuard})
      : _firestoreOverride = firestore,
        _ownerGuard = ownerGuard ?? FinanceOwnerGuard.instance;

  final FirebaseFirestore? _firestoreOverride;
  final FinanceOwnerGuard _ownerGuard;
  FirebaseFirestore get _firestore =>
      _firestoreOverride ?? FirebaseFirestore.instance;

  static final _generationPattern = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
  static bool _generation(Object? value) =>
      value is String && _generationPattern.hasMatch(value);

  /// Snapshot proof retains transport and ledger metadata as well as values.
  /// Firestore may decode an integral double as int; that is the only coercion.
  static bool sameSnapshot(Map? left, Map? right) {
    Object? canonical(Object? value) {
      if (value is Map) {
        final keys = value.keys.cast<String>().toList()..sort();
        return {for (final key in keys) key: canonical(value[key])};
      }
      if (value is List) {
        return value.map(canonical).toList(growable: false);
      }
      return value;
    }

    // Dart numeric equality handles equivalent int/double encodings without
    // rounding distinct 64-bit integer IDs through a double conversion.
    return const DeepCollectionEquality()
        .equals(canonical(left), canonical(right));
  }

  static Map<String, dynamic> validateControl(Map<String, dynamic>? data) {
    if (data == null) {
      return {
        'version': 1,
        'activeGeneration': 'legacy',
        'stagingGeneration': null,
        'phase': 'ready',
        'restoreHash': null,
      };
    }
    final active = data['activeGeneration'];
    final staging = data['stagingGeneration'];
    if (data['version'] != 1 ||
        (active != 'legacy' && !_generation(active)) ||
        !((data['phase'] == 'ready' &&
                staging == null &&
                data['restoreHash'] == null) ||
            (data['phase'] == 'staging' &&
                _generation(staging) &&
                staging != active &&
                data['restoreHash'] is String &&
                RegExp(r'^[0-9a-f]{64}$')
                    .hasMatch(data['restoreHash'] as String)))) {
      throw StateError('Invalid cloud finance dataset state.');
    }
    return Map<String, dynamic>.from(data);
  }

  static void validateManifest(Map<String, dynamic>? data,
      {required String ownerUid,
      required String snapshotHash,
      required Map<String, int> counts}) {
    if (data == null ||
        data.length != 7 ||
        data['version'] != 1 ||
        data['ownerUid'] != ownerUid ||
        data['snapshotHash'] != snapshotHash ||
        (data['previousGeneration'] != 'legacy' &&
            !_generation(data['previousGeneration'])) ||
        !const ['staging', 'sealed'].contains(data['state']) ||
        data['createdAt'] is! String ||
        DateTime.tryParse(data['createdAt'] as String) == null ||
        data['counts'] is! Map ||
        (data['counts'] as Map).length != counts.length ||
        !(data['counts'] as Map).keys.every(counts.containsKey) ||
        counts.length != SyncOutboxContract.restoreCollections.length ||
        !SyncOutboxContract.restoreCollections.every(counts.containsKey) ||
        counts.values.any((value) => value < 0) ||
        (data['counts'] as Map)
            .values
            .any((value) => value is! int || value < 0) ||
        !FinancialSyncOperation.same(
            Map<String, dynamic>.from(data['counts'] as Map), counts)) {
      throw StateError(
          'The staged finance backup does not match this restore.');
    }
  }

  void _assertOwner(String ownerUid) {
    if (ownerUid.isEmpty || ownerUid.contains('/')) {
      throw StateError('Invalid finance owner.');
    }
    _ownerGuard.assertOwner(ownerUid);
  }

  DocumentReference<Map<String, dynamic>> _user(String ownerUid) =>
      _firestore.collection('users').doc(ownerUid);
  DocumentReference<Map<String, dynamic>> _control(String ownerUid) =>
      _user(ownerUid).collection('finance_state').doc('current');
  DocumentReference<Map<String, dynamic>> _root(
          String ownerUid, String generation) =>
      generation == 'legacy'
          ? _user(ownerUid)
          : _user(ownerUid).collection('finance_generations').doc(generation);

  Future<FinanceCloudLease> open(String ownerUid) async {
    _assertOwner(ownerUid);
    final snapshot =
        await _control(ownerUid).get(const GetOptions(source: Source.server));
    _assertOwner(ownerUid);
    final state = validateControl(snapshot.data());
    if (state['phase'] != 'ready') {
      throw StateError('A confirmed backup restore is still being saved.');
    }
    return FinanceCloudLease._(
        this, ownerUid, state['activeGeneration'] as String);
  }

  Future<FinanceCloudLease> stageAndPublish(
      String ownerUid, Map<dynamic, dynamic> marker) async {
    _assertOwner(ownerUid);
    final frozen =
        SyncOutboxContract.authoritativeRestoreSnapshot(marker, ownerUid);
    final generation = marker['restoreId'] as String;
    final hash = marker['snapshotHash'] as String;
    final counts = frozen.map((key, value) => MapEntry(key, value.length));
    for (final account in frozen['accounts']!) {
      if (account['syncGeneration'] != generation) {
        throw StateError(
            'Restored accounts require a fresh ledger generation.');
      }
    }
    final control = _control(ownerUid);
    final manifest = _root(ownerUid, generation);
    final alreadyPublished = await _firestore.runTransaction<bool>((tx) async {
      _assertOwner(ownerUid);
      final current = validateControl((await tx.get(control)).data());
      final existing = (await tx.get(manifest)).data();
      if (existing != null) {
        validateManifest(existing,
            ownerUid: ownerUid, snapshotHash: hash, counts: counts);
      }
      if (current['activeGeneration'] == generation &&
          current['phase'] == 'ready') {
        if (existing?['state'] != 'sealed') {
          throw StateError('The published backup manifest is incomplete.');
        }
        return true;
      }
      if (current['phase'] == 'staging') {
        _assertStaging(current, generation, hash);
        if (existing == null ||
            existing['previousGeneration'] != current['activeGeneration']) {
          throw StateError('The pending backup manifest is missing.');
        }
        return false;
      }
      // A cancelled generation cannot be reused after another restore wins.
      if (existing != null &&
          (existing['previousGeneration'] != current['activeGeneration'] ||
              existing['state'] != 'staging')) {
        throw StateError('This backup restore was superseded.');
      }
      _assertOwner(ownerUid);
      tx.set(control, {
        'version': 1,
        'activeGeneration': current['activeGeneration'],
        'stagingGeneration': generation,
        'phase': 'staging',
        'restoreHash': hash,
      });
      if (existing == null) {
        tx.set(manifest, {
          'version': 1,
          'ownerUid': ownerUid,
          'previousGeneration': current['activeGeneration'],
          'snapshotHash': hash,
          'state': 'staging',
          'counts': counts,
          'createdAt': marker['createdAt'],
        });
      }
      return false;
    });
    _assertOwner(ownerUid);
    if (alreadyPublished) {
      return FinanceCloudLease._(this, ownerUid, generation);
    }

    for (final collection in const [
      'savings_goals',
      'accounts',
      'goal_occurrences',
      'transactions',
      'account_balance_events',
    ]) {
      final records = frozen[collection]!;
      final limit = collection == 'transactions' ? 5 : 10;
      for (var offset = 0; offset < records.length; offset += limit) {
        final chunk = records.skip(offset).take(limit).toList(growable: false);
        await _firestore.runTransaction<void>((tx) async {
          _assertOwner(ownerUid);
          final current = validateControl((await tx.get(control)).data());
          final state = (await tx.get(manifest)).data();
          _assertStaging(current, generation, hash);
          validateManifest(state,
              ownerUid: ownerUid, snapshotHash: hash, counts: counts);
          if (state!['state'] == 'sealed') return;
          _assertOwner(ownerUid);
          for (final record in chunk) {
            tx.set(
                manifest.collection(collection).doc(record['uuid'] as String),
                record);
          }
        });
      }
    }

    // Seal before readback so no concurrent staging writer can add an extra
    // record after the verified query. A failed verification remains fenced.
    await _firestore.runTransaction<void>((tx) async {
      _assertOwner(ownerUid);
      final current = validateControl((await tx.get(control)).data());
      final state = (await tx.get(manifest)).data();
      _assertStaging(current, generation, hash);
      validateManifest(state,
          ownerUid: ownerUid, snapshotHash: hash, counts: counts);
      if (state!['previousGeneration'] != current['activeGeneration']) {
        throw StateError('The previous cloud dataset changed.');
      }
      _assertOwner(ownerUid);
      if (state['state'] != 'sealed') tx.update(manifest, {'state': 'sealed'});
    });
    // Server-only reads prevent a queued/offline cache from certifying a restore.
    for (final collection in SyncOutboxContract.restoreCollections) {
      _assertOwner(ownerUid);
      final remote = await manifest
          .collection(collection)
          .get(const GetOptions(source: Source.server));
      final expected = {
        for (final row in frozen[collection]!) row['uuid'] as String: row
      };
      if (remote.docs.length != expected.length ||
          remote.docs.any((doc) =>
              !expected.containsKey(doc.id) ||
              !sameSnapshot(expected[doc.id], doc.data()))) {
        throw StateError('The staged backup is incomplete. Retry saving it.');
      }
    }
    await _firestore.runTransaction<void>((tx) async {
      _assertOwner(ownerUid);
      final current = validateControl((await tx.get(control)).data());
      final state = (await tx.get(manifest)).data();
      validateManifest(state,
          ownerUid: ownerUid, snapshotHash: hash, counts: counts);
      if (current['phase'] == 'ready' &&
          current['activeGeneration'] == generation &&
          state!['state'] == 'sealed') {
        return;
      }
      _assertStaging(current, generation, hash);
      if (state!['state'] != 'sealed' ||
          state['previousGeneration'] != current['activeGeneration']) {
        throw StateError('The backup has not been verified.');
      }
      _assertOwner(ownerUid);
      tx.set(control, {
        'version': 1,
        'activeGeneration': generation,
        'stagingGeneration': null,
        'phase': 'ready',
        'restoreHash': null,
      });
    });
    final lease = FinanceCloudLease._(this, ownerUid, generation);
    await lease.assertStillCurrent();
    return lease;
  }

  /// Leaves unpublished immutable staging rows intact for an exact retry.
  /// Callers must separately reconcile local state before resuming normal sync.
  Future<void> cancelStaging(
      String ownerUid, Map<dynamic, dynamic> marker) async {
    _assertOwner(ownerUid);
    final frozen =
        SyncOutboxContract.authoritativeRestoreSnapshot(marker, ownerUid);
    final generation = marker['restoreId'] as String;
    final hash = marker['snapshotHash'] as String;
    final counts = frozen.map((key, value) => MapEntry(key, value.length));
    await _firestore.runTransaction<void>((tx) async {
      _assertOwner(ownerUid);
      final control = _control(ownerUid);
      final current = validateControl((await tx.get(control)).data());
      final manifest = (await tx.get(_root(ownerUid, generation))).data();
      _assertStaging(current, generation, hash);
      validateManifest(manifest,
          ownerUid: ownerUid, snapshotHash: hash, counts: counts);
      if (manifest!['state'] != 'staging' ||
          manifest['previousGeneration'] != current['activeGeneration']) {
        throw StateError('A sealed backup must finish publishing.');
      }
      _assertOwner(ownerUid);
      tx.set(control, {
        'version': 1,
        'activeGeneration': current['activeGeneration'],
        'stagingGeneration': null,
        'phase': 'ready',
        'restoreHash': null,
      });
    });
    _assertOwner(ownerUid);
  }

  static void _assertStaging(
      Map<String, dynamic> state, String generation, String hash) {
    if (state['phase'] != 'staging' ||
        state['stagingGeneration'] != generation ||
        state['restoreHash'] != hash) {
      throw StateError('Another backup restore changed cloud finance.');
    }
  }
}
