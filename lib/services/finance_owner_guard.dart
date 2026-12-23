import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:hive/hive.dart';
import 'package:flutter/foundation.dart';

import '../data/local/hive/hive_box_names.dart';
import '../data/local/hive/hive_initializer.dart';
import '../models/account.dart';
import '../models/account_transaction.dart';
import '../models/conversation_state.dart';
import '../models/goal_occurrence.dart';
import '../models/savings_goal.dart';
import '../models/user_profile.dart';
import '../storage/storage_manager.dart';
import 'account_deletion_request.dart';

/// A typed Hive box viewed only through operations needed at an owner boundary.
/// Keeping the original keys and values avoids a lossy JSON/backup conversion.
class FinanceOwnerDataBox {
  FinanceOwnerDataBox._(
      this.name, this._keys, this._get, this._put, this._clear, this._flush);

  static FinanceOwnerDataBox fromBox<T>(String name, Box<T> box) =>
      FinanceOwnerDataBox._(
        name,
        () => box.keys.toList(growable: false),
        box.get,
        (key, value) => box.put(key, value as T),
        box.clear,
        box.flush,
      );

  final String name;
  final List<dynamic> Function() _keys;
  final dynamic Function(dynamic) _get;
  final Future<void> Function(dynamic, dynamic) _put;
  final Future<int> Function() _clear;
  final Future<void> Function() _flush;

  List<Map<String, dynamic>> rows() => [
        for (final key in _keys())
          <String, dynamic>{'key': key, 'value': _get(key)},
      ];

  bool matchesKeys(List<Map<String, dynamic>> rows) {
    final keys = _keys();
    final expected = rows.map((row) => row['key']).toList();
    return keys.length == expected.length &&
        keys.toSet().length == keys.length &&
        keys.toSet().containsAll(expected);
  }

  Future<void> clear() async {
    await _clear();
    await _flush();
  }

  Future<void> restore(List<Map<String, dynamic>> rows) async {
    for (final row in rows) {
      await _put(row['key'], row['value']);
    }
    await _flush();
    if (!matchesKeys(rows)) {
      throw StateError('Finance owner archive could not be restored.');
    }
  }
}

class FinanceOwnerStore {
  FinanceOwnerStore({
    required this.stateBox,
    required this.archiveBox,
    required this.dataBoxes,
  });

  final Box<Map> stateBox;
  final Box<Map> archiveBox;
  final List<FinanceOwnerDataBox> dataBoxes;

  static Future<FinanceOwnerStore> fromHiveInitializer() async {
    await HiveInitializer.instance.init();
    final hive = HiveInitializer.instance;
    return FinanceOwnerStore(
      stateBox: hive.financeOwnerStateBox,
      archiveBox: hive.financeOwnerArchiveBox,
      dataBoxes: [
        FinanceOwnerDataBox.fromBox(HiveBoxNames.savingsGoals, hive.goalBox),
        FinanceOwnerDataBox.fromBox(HiveBoxNames.accounts, hive.accountBox),
        FinanceOwnerDataBox.fromBox(
            HiveBoxNames.transactions, hive.transactionBox),
        FinanceOwnerDataBox.fromBox(
            HiveBoxNames.userProfiles, hive.userProfileBox),
        FinanceOwnerDataBox.fromBox(
            HiveBoxNames.conversations, hive.conversationBox),
        FinanceOwnerDataBox.fromBox(
            HiveBoxNames.ledgerMutations, hive.ledgerMutationBox),
        FinanceOwnerDataBox.fromBox(
            HiveBoxNames.syncOutbox, hive.syncOutboxBox),
        FinanceOwnerDataBox.fromBox(
            HiveBoxNames.accountBalanceEvents, hive.accountBalanceEventBox),
        FinanceOwnerDataBox.fromBox(
            HiveBoxNames.goalOccurrences, hive.goalOccurrenceBox),
        FinanceOwnerDataBox.fromBox(
            HiveBoxNames.reviewedActionReceipts, hive.reviewedActionReceiptBox),
      ],
    );
  }

  bool get hasAnyRows => dataBoxes.any((box) => box.rows().isNotEmpty);

  /// Legacy boxes carry no owner marker. A single matching stored profile is
  /// the only safe automatic adoption signal; other rows stay quarantined.
  bool hasUnambiguousProfileOwner(String? uid) {
    if (uid == null) return false;
    final profileBox = dataBoxes.singleWhere(
      (box) => box.name == HiveBoxNames.userProfiles,
    );
    final owners = profileBox
        .rows()
        .map((row) => row['value'])
        .whereType<UserProfile>()
        .map((profile) => profile.firebaseUid)
        .where((owner) => owner.isNotEmpty)
        .toSet();
    return owners.length == 1 && owners.single == uid;
  }
}

class _FinancialLease {
  _FinancialLease(this.guard);
  final FinanceOwnerGuard guard;
  bool active = true;
}

class _OwnerLease {
  _OwnerLease(this.uid, this.epoch);
  final String uid;
  final int epoch;
  bool active = true;
}

/// Fences every local finance session to its resolved Firebase Auth UID.
/// The owner transition is replayable because its source snapshot is durable
/// before any of the unpartitioned Hive boxes are cleared.
class FinanceOwnerGuard {
  FinanceOwnerGuard._({
    FinanceOwnerStore? store,
    String? Function()? currentAuthUid,
  })  : _store = store,
        _currentAuthUid =
            currentAuthUid ?? (() => FirebaseAuth.instance.currentUser?.uid);

  static final FinanceOwnerGuard instance = FinanceOwnerGuard._();
  static bool _unitTestBypass = false;

  /// Allows DBHelper-only model tests to run without the app bootstrap.
  /// Assertions are stripped from release builds, so this cannot bypass the
  /// production owner fence.
  @visibleForTesting
  static void enableUnitTestBypass() {
    assert(() {
      _unitTestBypass = true;
      return true;
    }());
  }

  /// Uses real temporary Hive boxes in focused state-machine tests.
  FinanceOwnerGuard.forTesting({
    required FinanceOwnerStore store,
    required String? Function() currentAuthUid,
  }) : this._(store: store, currentAuthUid: currentAuthUid);

  static final Object _leaseZoneKey = Object();
  static final Object _financialZoneKey = Object();
  Future<void> _financialTail = Future<void>.value();
  static const String _stateKey = 'state';
  static const String _active = 'active';
  static const String _closing = 'closing';
  static const String _switching = 'switching';
  static const String _unknownLegacyOwner = '__goalx_legacy_unknown_owner__';
  static const String _acceptedDeletionKey = 'acceptedDeletion';
  static const String _deletionRequestKey = 'deletionRequest';
  static const String _deletedOwnerPrefix = 'deletedOwner:';

  FinanceOwnerStore? _store;
  final String? Function() _currentAuthUid;
  Future<void>? _initialization;
  bool _initialized = false;
  String _phase = _closing;
  String? _ownerUid;
  String? _snapshotId;
  bool _clearStarted = false;
  int _epoch = 0;
  int _activeLeases = 0;
  Completer<void>? _leasesFinished;
  final List<Completer<void>> _settledWaiters = [];
  Object? _transitionFailure;
  bool _archiveCleanupPending = false;
  Map<String, dynamic>? _acceptedDeletion;
  AccountDeletionRequest? _deletionRequest;
  final _deletionRecoveryState =
      ValueNotifier<AccountDeletionResolution?>(null);
  final Set<String> _deletedOwnerHashes = {};
  bool _preserveArchivesAfterDeletion = false;

  String? get acceptedDeletionUid => _acceptedDeletion?['uid'] as String?;
  bool get hasPendingAcceptedDeletion => _acceptedDeletion != null;
  AccountDeletionRequest? get pendingDeletionRequest => _deletionRequest;
  bool get hasPendingDeletionRequest => _deletionRequest != null;
  ValueListenable<AccountDeletionResolution?> get deletionRecoveryState =>
      _deletionRecoveryState;

  void _notifyDeletionRecovery() {
    _deletionRecoveryState.value = hasPendingAcceptedDeletion
        ? AccountDeletionResolution.accepted
        : hasPendingDeletionRequest
            ? AccountDeletionResolution.unconfirmed
            : null;
  }

  bool deletionBlockedFor(String uid) =>
      uid.isNotEmpty &&
      (acceptedDeletionUid == uid ||
          _deletedOwnerHashes.contains(_ownerHash(uid)));

  String _ownerHash(String uid) => sha256.convert(utf8.encode(uid)).toString();

  bool get isTransitioning {
    if (!_initialized && identical(this, instance) && _unitTestBypass) {
      return false;
    }
    return !_initialized || _phase != _active || hasPendingDeletionRequest;
  }

  int get sessionEpoch => _epoch;

  /// Presentation status only; retained ownership never proves deletion intent.
  bool get hasStoredOwner => _initialized && _ownerUid != null;

  /// Includes a write already admitted before sign-out entered its closing
  /// phase. New callers still fail assertActive; they cannot borrow this lease.
  String? get mutationOwnerUid {
    assertActive();
    return _ownerUid;
  }

  bool get archiveCleanupPending => _archiveCleanupPending;

  String? get activeOwnerUid {
    final uid = _ownerUid;
    return uid != null && isActiveFor(uid) ? uid : null;
  }

  bool isActiveFor(String uid) =>
      _initialized &&
      _phase == _active &&
      uid.isNotEmpty &&
      !deletionBlockedFor(uid) &&
      !hasPendingDeletionRequest &&
      _ownerUid == uid &&
      _authUid() == uid;

  String? _authUid() {
    try {
      return _currentAuthUid();
    } catch (_) {
      return null;
    }
  }

  void assertActive({bool readOnly = false}) {
    if (!_initialized && identical(this, instance) && _unitTestBypass) return;
    final inherited = Zone.current[_leaseZoneKey] as _OwnerLease?;
    if (inherited != null && inherited.active) {
      assertOwner(inherited.uid);
      return;
    }
    if (!_initialized || _phase != _active || hasPendingDeletionRequest) {
      throw StateError('Local finance is waiting for account verification.');
    }
    final uid = _ownerUid;
    if (uid == null) {
      if (readOnly && _authUid() == null && !_store!.hasAnyRows) return;
      throw StateError('Sign in before changing local finance data.');
    }
    assertOwner(uid);
  }

  void assertOwner(String uid) {
    if (!_initialized ||
        hasPendingDeletionRequest ||
        deletionBlockedFor(uid) ||
        _ownerUid != uid ||
        _authUid() != uid) {
      throw StateError('Local finance belongs to another account.');
    }
    if (_phase == _active) return;
    final lease = Zone.current[_leaseZoneKey] as _OwnerLease?;
    if (_phase == _closing &&
        lease != null &&
        lease.active &&
        lease.uid == uid &&
        lease.epoch == _epoch) {
      return;
    }
    throw StateError('Local finance is changing accounts.');
  }

  Future<T> runActive<T>(Future<T> Function() operation,
      {bool readOnly = false}) async {
    final inherited = Zone.current[_leaseZoneKey] as _OwnerLease?;
    if (inherited != null && inherited.active) {
      // An operation that began before closing may finish its nested DB work.
      // beginTransition waits for that outer lease before archiving any rows.
      return runOwned(inherited.uid, operation);
    }
    assertActive(readOnly: readOnly);
    final uid = _ownerUid;
    if (uid == null) return operation();
    return runOwned(uid, operation);
  }

  Future<T> runOwned<T>(String uid, Future<T> Function() operation) async {
    final inherited = Zone.current[_leaseZoneKey] as _OwnerLease?;
    if (inherited != null && inherited.active && inherited.uid == uid) {
      assertOwner(uid);
      return operation();
    }
    if (!isActiveFor(uid)) {
      throw StateError('Local finance belongs to another account.');
    }
    final lease = _OwnerLease(uid, _epoch);
    _activeLeases++;
    try {
      return await runZoned(
        operation,
        zoneValues: {_leaseZoneKey: lease},
      );
    } finally {
      lease.active = false;
      _activeLeases--;
      if (_activeLeases == 0) {
        _leasesFinished?.complete();
        _leasesFinished = null;
      }
    }
  }

  Future<T> runFinancialOwned<T>(String uid, Future<T> Function() operation) =>
      runOwned(uid, () => runFinancial(operation));

  /// Preserve pending operations and every owner box before installing a
  /// different cloud dataset. Older archives remain available for recovery.
  Future<String> archiveForCloudDatasetChange(String ownerUid) async {
    if (!_initialized && _initialization == null) {
      await initializeWithResolvedAuth(_authUid());
    }
    await waitUntilSettled();
    return runFinancialOwned(ownerUid, () async {
      assertOwner(ownerUid);
      if (_store == null) {
        throw StateError('Finance owner archive storage is unavailable.');
      }
      final snapshotId = await _archiveCurrent(ownerUid);
      final manifest = _store!.archiveBox.get('$snapshotId:manifest')!;
      await _store!.archiveBox.put('$snapshotId:manifest', {
        ...manifest,
        'preserveForCloudDatasetChange': true,
      });
      await _store!.archiveBox.flush();
      return snapshotId;
    });
  }

  void assertCloudDatasetArchive(String ownerUid, String archiveId) {
    assertOwner(ownerUid);
    final manifest = _store?.archiveBox.get('$archiveId:manifest');
    if (manifest?['ownerUid'] != ownerUid ||
        manifest?['preserveForCloudDatasetChange'] != true ||
        _readArchive(archiveId) == null) {
      throw StateError(
          'The previous cloud dataset archive cannot be verified.');
    }
  }

  /// Serialize whole financial plans, local commits and sync installation.
  /// Owner leases still fence the wait and the admitted work during sign-out.
  Future<T> runFinancial<T>(Future<T> Function() operation,
          {bool readOnly = false}) =>
      runActive(() async {
        final inherited = Zone.current[_financialZoneKey] as _FinancialLease?;
        if (inherited?.active == true && identical(inherited?.guard, this)) {
          return operation();
        }
        final predecessor = _financialTail;
        final release = Completer<void>();
        _financialTail = release.future;
        final lease = _FinancialLease(this);
        try {
          await predecessor;
          assertActive(readOnly: readOnly);
          return await runZoned(operation,
              zoneValues: {_financialZoneKey: lease});
        } finally {
          lease.active = false;
          release.complete();
        }
      }, readOnly: readOnly);

  /// Fire-and-forget sync cannot borrow its initiating write's serial token.
  Future<T> detachedFinancial<T>(Future<T> Function() operation) =>
      runZoned(operation,
          zoneValues: {_financialZoneKey: null, _leaseZoneKey: null});

  Future<void> waitUntilSettled() async {
    if (!_initialized) {
      final initializing = _initialization;
      if (initializing == null) {
        throw StateError('Finance owner has not been initialized.');
      }
      await initializing;
    }
    if (_transitionFailure != null) {
      throw StateError('Finance owner transition needs recovery.');
    }
    if (_phase == _active) return;
    final waiter = Completer<void>();
    _settledWaiters.add(waiter);
    await waiter.future;
  }

  Future<void> waitUntilActiveFor(String? uid) async {
    await waitUntilSettled();
    if (uid == null) {
      if (_ownerUid == null && _authUid() == null) return;
    } else if (isActiveFor(uid)) {
      return;
    }
    throw StateError('Local finance belongs to another account.');
  }

  Future<void> initializeWithResolvedAuth(String? uid,
          {Future<void> Function(String expectedUid)? signOutAcceptedOwner,
          Future<AccountDeletionResolution> Function(
                  AccountDeletionRequest request)?
              resolveDeletionRequest}) =>
      _initialization ??= _initialize(uid,
              signOutAcceptedOwner: signOutAcceptedOwner,
              resolveDeletionRequest: resolveDeletionRequest)
          .catchError((Object error) {
        _initialization = null;
        throw error;
      });

  Future<void> _initialize(String? uid,
      {Future<void> Function(String expectedUid)? signOutAcceptedOwner,
      Future<AccountDeletionResolution> Function(
              AccountDeletionRequest request)?
          resolveDeletionRequest}) async {
    if (_authUid() != uid) {
      throw StateError('Firebase Auth changed during finance startup.');
    }
    _store ??= await FinanceOwnerStore.fromHiveInitializer();
    _loadDeletionMetadata();
    if (hasPendingDeletionRequest && hasPendingAcceptedDeletion) {
      if (_deletionRequest!.uid != acceptedDeletionUid ||
          _deletionRequest!.sourceSnapshotId !=
              _acceptedDeletion!['sourceSnapshotId']) {
        throw const AccountDeletionUncertain();
      }
      // Acceptance was durably written before a crash interrupted proof removal.
      await _clearDeletionRequest();
    }
    if (uid != null && deletionBlockedFor(uid)) {
      _phase = _closing;
      if (signOutAcceptedOwner == null) {
        throw StateError(
            'Deletion was accepted. Local sign-out needs recovery.');
      }
      // The callback must check this expected UID before changing Auth.
      if (_authUid() == uid) await signOutAcceptedOwner(uid);
      uid = _authUid();
      if (uid != null && deletionBlockedFor(uid)) {
        throw StateError(
            'Deletion was accepted. Local sign-out needs recovery.');
      }
    }
    final raw = _store!.stateBox.get(_stateKey);
    if (raw == null) {
      _initialized = true;
      if (!_store!.hasAnyRows) {
        await _publishActive(uid);
      } else if (_store!.hasUnambiguousProfileOwner(uid)) {
        await _publishActive(uid);
      } else {
        // Distinct from a signed-out empty session, so reconciliation always
        // quarantines these ambiguous rows before exposing any account.
        _ownerUid = _unknownLegacyOwner;
        _phase = _closing;
        await _persistState();
        final snapshotId = await _archiveCurrent(null);
        _snapshotId = snapshotId;
        _phase = _switching;
        await _persistState();
        await _finishSwitch(uid);
      }
      return;
    }

    final phase = raw['phase'];
    final owner = raw['ownerUid'];
    final snapshot = raw['snapshotId'];
    final clearStarted = raw['clearStarted'];
    if (phase is! String ||
        !const {_active, _closing, _switching}.contains(phase) ||
        (owner != null && owner is! String) ||
        (snapshot != null && snapshot is! String) ||
        (clearStarted != null && clearStarted is! bool) ||
        (phase == _switching && snapshot == null)) {
      throw StateError('Local finance owner metadata is invalid.');
    }
    _initialized = true;
    _phase = phase;
    _ownerUid = owner as String?;
    _snapshotId = snapshot as String?;
    _clearStarted = clearStarted == true;

    final request = _deletionRequest;
    if (request != null) {
      if (_phase != _switching ||
          _ownerUid != request.uid ||
          _snapshotId != request.sourceSnapshotId ||
          _clearStarted ||
          resolveDeletionRequest == null) {
        throw const AccountDeletionUncertain();
      }
      // A failed local flush never authorizes the first network dispatch. Retry
      // this persistence before any status/cancellation operation as well.
      await _persistDeletionRequest();
      final resolution = await resolveDeletionRequest(request);
      if (_deletionRequest == null || !_deletionRequest!.matches(request)) {
        throw const AccountDeletionUncertain();
      }
      if (resolution == AccountDeletionResolution.accepted) {
        await markDeletionAccepted(request.uid);
        return _initialize(_authUid(),
            signOutAcceptedOwner: signOutAcceptedOwner,
            resolveDeletionRequest: resolveDeletionRequest);
      }
      if (resolution == AccountDeletionResolution.cancelled) {
        await cancelDeletionRequest(request);
        await _finishSwitch(_authUid());
        // Surface authoritative non-acceptance in the existing startup retry UI.
        throw const AccountDeletionCancelled();
      }
      throw const AccountDeletionUncertain();
    }

    if (_phase == _active && hasPendingAcceptedDeletion) {
      if (_ownerUid == acceptedDeletionUid) {
        throw StateError('A deleted owner was committed as active.');
      }
      // The replacement rows already belong to the durable active owner.
      // Finish this local cleanup before archiving those rows for a different
      // Auth UID; the deletion's captured source must remain immutable.
      _phase = _closing;
      final ambiguous = await _removeDeletedMilestones(_ownerUid);
      await _completeAcceptedDeletion(ambiguous);
      if (_authUid() != uid) {
        throw StateError('Firebase Auth changed during deletion recovery.');
      }
      if (_ownerUid == uid) {
        _publishMemory(uid);
        _preserveArchivesAfterDeletion = false;
        return;
      }
    }
    if (_phase == _active && _ownerUid == uid) {
      _transitionFailure = null;
      _signalSettled();
      return;
    }
    if (_phase == _closing && _ownerUid == uid) {
      // Auth cannot have changed yet: the snapshot is made after closing.
      await _publishActive(uid);
      return;
    }
    if (_phase == _switching) {
      await _finishSwitch(uid);
      return;
    }

    // A provider or process changed Auth outside the normal wrapper.
    _phase = _closing;
    _clearStarted = false;
    await _persistState();
    final snapshotId = await _archiveCurrent(_ownerUid);
    _snapshotId = snapshotId;
    _phase = _switching;
    await _persistState();
    await _finishSwitch(uid);
  }

  Future<void> beginTransition({
    Future<void> Function()? beforeArchive,
    bool allowSignedOutRecovery = false,
  }) async {
    if (!_initialized) {
      throw StateError('Finance owner has not been initialized.');
    }
    if (_phase == _switching) {
      throw StateError('Previous finance owner transition is unresolved.');
    }
    final authAtStart = _authUid();
    // A revoked SDK session can disappear before the user signs in again.
    // Explicit sign-in may quarantine that known owner's rows, but must still
    // drain admitted work and reject unresolved deletion or identity changes.
    final recoveringSignedOutOwner = allowSignedOutRecovery &&
        !isTransitioning &&
        authAtStart == null &&
        _ownerUid != null &&
        _ownerUid!.isNotEmpty &&
        _ownerUid != _unknownLegacyOwner &&
        !hasPendingAcceptedDeletion &&
        !deletionBlockedFor(_ownerUid!) &&
        !_store!.stateBox.containsKey(_deletionRequestKey) &&
        beforeArchive == null;
    if (_phase != _active ||
        (authAtStart != _ownerUid && !recoveringSignedOutOwner)) {
      throw StateError('Local finance owner is not settled.');
    }
    _phase = _closing;
    _clearStarted = false;
    _transitionFailure = null;
    try {
      await _persistState();
      if (_activeLeases > 0) {
        _leasesFinished ??= Completer<void>();
        await _leasesFinished!.future;
      }
      if (_authUid() != authAtStart) {
        throw StateError('Firebase Auth changed before finance was archived.');
      }
      if (beforeArchive != null) {
        final owner = _ownerUid;
        if (owner == null) {
          throw StateError('Cannot sync finance without a signed-in owner.');
        }
        final lease = _OwnerLease(owner, _epoch);
        try {
          await runZoned(beforeArchive, zoneValues: {_leaseZoneKey: lease});
        } catch (_) {
          // Auth has not changed and no archive/clear has started. An upload
          // failure must leave the old owner's local records usable for retry.
          await _publishActive(owner);
          rethrow;
        } finally {
          lease.active = false;
        }
      }
      _snapshotId = await _archiveCurrent(_ownerUid);
      _phase = _switching;
      await _persistState();
    } catch (error) {
      if (_phase != _active) {
        _transitionFailure = error;
        _signalFailure();
      }
      rethrow;
    }
  }

  Future<void> reconcileAfterAuth(String? uid) async {
    if (!_initialized || _phase != _switching) {
      throw StateError('No archived finance transition to reconcile.');
    }
    if (_authUid() != uid) {
      throw StateError('Firebase Auth changed during finance reconciliation.');
    }
    try {
      await _finishSwitch(uid);
    } catch (error) {
      _transitionFailure = error;
      _signalFailure();
      rethrow;
    }
  }

  Future<AccountDeletionRequest> prepareDeletionRequest(String uid) async {
    if (!_initialized ||
        _phase != _switching ||
        _ownerUid != uid ||
        uid.isEmpty ||
        _snapshotId == null ||
        _clearStarted ||
        hasPendingAcceptedDeletion) {
      throw const AccountDeletionUncertain();
    }
    if (_deletionRequest != null &&
        (_deletionRequest!.uid != uid ||
            _deletionRequest!.sourceSnapshotId != _snapshotId)) {
      throw const AccountDeletionUncertain();
    }
    _deletionRequest ??= AccountDeletionRequest.create(uid, _snapshotId!);
    _notifyDeletionRecovery();
    await _persistDeletionRequest();
    return _deletionRequest!;
  }

  Future<void> _persistDeletionRequest() async {
    await _store!.stateBox.put(_deletionRequestKey, _deletionRequest!.toMap());
    await _store!.stateBox.flush();
  }

  Future<void> _clearDeletionRequest() async {
    await _store!.stateBox.delete(_deletionRequestKey);
    await _store!.stateBox.flush();
    _deletionRequest = null;
    _notifyDeletionRecovery();
  }

  /// Only a verified cancellation, not a timeout/not-found response, calls this.
  Future<void> cancelDeletionRequest(AccountDeletionRequest request) async {
    if (_deletionRequest == null ||
        !_deletionRequest!.matches(request) ||
        hasPendingAcceptedDeletion) {
      throw const AccountDeletionUncertain();
    }
    await _clearDeletionRequest();
  }

  Future<void> resumeDeletionRequest(
      {required Future<AccountDeletionResolution> Function(
              AccountDeletionRequest request)
          resolveDeletionRequest,
      required Future<void> Function(String expectedUid)
          signOutAcceptedOwner}) async {
    if (_store == null || !hasPendingDeletionRequest) {
      throw const AccountDeletionUncertain();
    }
    _phase = _closing;
    _transitionFailure = null;
    try {
      await _initialize(_authUid(),
          signOutAcceptedOwner: signOutAcceptedOwner,
          resolveDeletionRequest: resolveDeletionRequest);
    } catch (error) {
      _transitionFailure = error;
      _signalFailure();
      rethrow;
    }
  }

  /// Only acknowledged acceptance (submission or verified recovery) may erase.
  Future<void> markDeletionAccepted(String uid) async {
    if (!_initialized ||
        _phase != _switching ||
        _ownerUid != uid ||
        uid.isEmpty ||
        _snapshotId == null) {
      throw StateError('Deletion acceptance has no closed owner snapshot.');
    }
    if (_deletionRequest != null &&
        (_deletionRequest!.uid != uid ||
            _deletionRequest!.sourceSnapshotId != _snapshotId)) {
      throw const AccountDeletionUncertain();
    }
    if (acceptedDeletionUid != null && acceptedDeletionUid != uid) {
      throw StateError('Another accepted deletion needs recovery.');
    }
    // Set the memory fence before any fallible Hive operation. In particular,
    // a failed put/flush must not make Auth's finally republish this owner.
    _acceptedDeletion ??= <String, dynamic>{
      'version': 1,
      'uid': uid,
      'sourceSnapshotId': _snapshotId,
      'captured': false,
      'snapshotIds': <String>[],
      'goalUuids': <String>[],
    };
    _notifyDeletionRecovery();
    await _persistDeletionIntent();
    if (hasPendingDeletionRequest) await _clearDeletionRequest();
    await _captureDeletionTargets();
  }

  /// Retries local work only; never resubmits the server deletion request.
  Future<void> resumeAcceptedDeletionCleanup(
      {required Future<void> Function(String expectedUid)
          signOutAcceptedOwner}) async {
    if (_store == null ||
        (!hasPendingAcceptedDeletion && _deletedOwnerHashes.isEmpty)) {
      throw StateError('No accepted deletion needs local recovery.');
    }
    _phase = _closing;
    _transitionFailure = null;
    try {
      if (hasPendingAcceptedDeletion) await _persistDeletionIntent();
      await _initialize(_authUid(), signOutAcceptedOwner: signOutAcceptedOwner);
    } catch (error) {
      _transitionFailure = error;
      _signalFailure();
      rethrow;
    }
  }

  void _loadDeletionMetadata() {
    final pending = _store!.stateBox.get(_deletionRequestKey);
    if (pending != null) {
      final parsed = AccountDeletionRequest.fromMap(pending);
      if (_deletionRequest != null && !_deletionRequest!.matches(parsed)) {
        throw const AccountDeletionUncertain();
      }
      _deletionRequest = parsed;
      _notifyDeletionRecovery();
    }
    final raw = _store!.stateBox.get(_acceptedDeletionKey);
    if (raw != null) {
      final value = Map<String, dynamic>.from(raw);
      final snapshots = value['snapshotIds'];
      final goals = value['goalUuids'];
      bool strings(dynamic items, {bool snapshot = false}) =>
          items is List &&
          items.every((item) =>
              item is String &&
              item.isNotEmpty &&
              (!snapshot || RegExp(r'^[0-9a-f]{32}$').hasMatch(item))) &&
          items.toSet().length == items.length;
      if (value.length != 6 ||
          value['version'] is! int ||
          value['version'] != 1 ||
          value['uid'] is! String ||
          (value['uid'] as String).isEmpty ||
          value['sourceSnapshotId'] is! String ||
          !RegExp(r'^[0-9a-f]{32}$').hasMatch(value['sourceSnapshotId']) ||
          value['captured'] is! bool ||
          !strings(snapshots, snapshot: true) ||
          !strings(goals) ||
          (value['captured'] == true &&
              !(snapshots as List).contains(value['sourceSnapshotId']))) {
        throw StateError('Accepted deletion metadata is invalid.');
      }
      if (_acceptedDeletion != null && acceptedDeletionUid != value['uid']) {
        throw StateError('Accepted deletion owner changed during recovery.');
      }
      _acceptedDeletion = value;
      _notifyDeletionRecovery();
    }
    for (final key in _store!.stateBox.keys) {
      if (key is! String || !key.startsWith(_deletedOwnerPrefix)) continue;
      final hash = key.substring(_deletedOwnerPrefix.length);
      final tombstone = _store!.stateBox.get(key);
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
          tombstone?['version'] is! int ||
          tombstone?['version'] != 1 ||
          tombstone?['ambiguousMarkersPreserved'] is! int ||
          (tombstone!['ambiguousMarkersPreserved'] as int) < 0) {
        throw StateError('Deleted owner metadata is invalid.');
      }
      _deletedOwnerHashes.add(hash);
    }
  }

  Future<void> _persistDeletionIntent() async {
    await _store!.stateBox.put(_acceptedDeletionKey, _acceptedDeletion!);
    await _store!.stateBox.flush();
  }

  Set<String> _goalUuids(List<Map<String, dynamic>> rows) {
    final result = <String>{};
    for (final row in rows) {
      final goal = row['value'];
      if (goal is! SavingsGoal || goal.uuid.isEmpty) {
        throw StateError('Deletion goal ownership cannot be verified.');
      }
      result.add(goal.uuid);
    }
    return result;
  }

  Future<void> _captureDeletionTargets() async {
    final intent = _acceptedDeletion!;
    if (intent['captured'] == true) return;
    final uid = intent['uid'] as String;
    final source = intent['sourceSnapshotId'] as String;
    final snapshots = <String>{};
    final goals = <String>{};
    for (final key in _store!.archiveBox.keys) {
      if (key is! String || !key.endsWith(':manifest')) continue;
      if (_store!.archiveBox.get(key)?['ownerUid'] != uid) continue;
      final id = key.substring(0, key.length - ':manifest'.length);
      final rows = _readArchive(id);
      if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(id) || rows == null) {
        throw StateError('Deleted owner archive needs recovery.');
      }
      snapshots.add(id);
      goals.addAll(_goalUuids(rows[HiveBoxNames.savingsGoals]!));
    }
    if (!snapshots.contains(source)) {
      throw StateError('Deleted owner source snapshot cannot be verified.');
    }
    _acceptedDeletion = {
      ...intent,
      'captured': true,
      'snapshotIds': snapshots.toList()..sort(),
      'goalUuids': goals.toList()..sort(),
    };
    await _persistDeletionIntent();
  }

  Future<int> _removeDeletedMilestones(String? nextUid) async {
    await _captureDeletionTargets();
    _validateDeletionArchiveIdentities();
    final intent = _acceptedDeletion!;
    final targets = Set<String>.from(intent['goalUuids'] as List);
    final ownedSnapshots = Set<String>.from(intent['snapshotIds'] as List);
    final collisions = <String>{};
    if (nextUid != null) {
      final goalBox = _store!.dataBoxes
          .singleWhere((box) => box.name == HiveBoxNames.savingsGoals);
      collisions.addAll(_goalUuids(goalBox.rows()));
    }
    // Also protect unknown/corrupt legacy rows: they are never evidence that
    // an unscoped marker belongs to the confirmed deleted owner.
    for (final key in _store!.archiveBox.keys) {
      if (key is! String || !key.endsWith(':${HiveBoxNames.savingsGoals}')) {
        continue;
      }
      final id =
          key.substring(0, key.length - ':${HiveBoxNames.savingsGoals}'.length);
      if (ownedSnapshots.contains(id)) continue;
      final raw = _store!.archiveBox.get(key)?['rows'];
      try {
        if (raw is! List) throw StateError('Unknown goal archive.');
        collisions.addAll(_goalUuids(raw.map((row) {
          if (row is! Map) throw StateError('Unknown goal archive.');
          return Map<String, dynamic>.from(row);
        }).toList()));
      } catch (_) {
        collisions.addAll(targets);
      }
    }
    for (final uuid in targets.difference(collisions)) {
      await StorageManager().removeData('goal_milestone_$uuid');
    }
    return targets.intersection(collisions).length;
  }

  Future<void> _purgeAcceptedArchives() async {
    _validateDeletionArchiveIdentities();
    final intent = _acceptedDeletion!;
    final uid = intent['uid'] as String;
    final ids = Set<String>.from(intent['snapshotIds'] as List);
    final index = _store!.archiveBox.get('owner:$uid');
    if (index != null && !ids.contains(index['snapshotId'])) {
      throw StateError('Deleted owner archive index changed.');
    }
    final keys = <String>{'owner:$uid'};
    for (final id in ids) {
      final manifest = _store!.archiveBox.get('$id:manifest');
      if (manifest != null && manifest['ownerUid'] != uid) {
        throw StateError('Deleted owner archive identity changed.');
      }
      keys.add('$id:manifest');
      keys.addAll(_store!.dataBoxes.map((box) => '$id:${box.name}'));
    }
    await _store!.archiveBox.deleteAll(keys);
    await _store!.archiveBox.flush();
  }

  Future<void> _completeAcceptedDeletion(int ambiguous) async {
    await _purgeAcceptedArchives();
    final uid = acceptedDeletionUid!;
    final hash = _ownerHash(uid);
    await _store!.stateBox.put('$_deletedOwnerPrefix$hash', {
      'version': 1,
      'ambiguousMarkersPreserved': ambiguous,
    });
    await _store!.stateBox.delete('cloudDataset:$uid');
    await _store!.stateBox.delete(_acceptedDeletionKey);
    await _store!.stateBox.flush();
    _deletedOwnerHashes.add(hash);
    _acceptedDeletion = null;
    _notifyDeletionRecovery();
    _preserveArchivesAfterDeletion = true;
  }

  void _validateDeletionArchiveIdentities() {
    final intent = _acceptedDeletion!;
    final uid = intent['uid'] as String;
    final ids = Set<String>.from(intent['snapshotIds'] as List);
    final index = _store!.archiveBox.get('owner:$uid');
    if (index != null && !ids.contains(index['snapshotId'])) {
      throw StateError('Deleted owner archive index changed.');
    }
    for (final key in _store!.archiveBox.keys) {
      if (key is! String || !key.endsWith(':manifest')) continue;
      final id = key.substring(0, key.length - ':manifest'.length);
      final owner = _store!.archiveBox.get(key)?['ownerUid'];
      if ((ids.contains(id) && owner != uid) ||
          (owner == uid && !ids.contains(id))) {
        throw StateError('Deleted owner archive identity changed.');
      }
    }
  }

  /// Removes every locally archived generation of a confirmed deleted owner.
  /// Unknown legacy archives are deliberately left alone because ownership
  /// cannot be proven from their contents.
  Future<void> discardArchivedOwner(String uid) async {
    if (!_initialized || _phase != _active || _ownerUid == uid || uid.isEmpty) {
      throw StateError('Cannot discard an active finance owner.');
    }
    final keys = <dynamic>{'owner:$uid'};
    for (final key in _store!.archiveBox.keys) {
      if (key is! String || !key.endsWith(':manifest')) continue;
      final manifest = _store!.archiveBox.get(key);
      if (manifest?['ownerUid'] != uid) continue;
      final snapshotId = key.substring(0, key.length - ':manifest'.length);
      keys.add(key);
      for (final box in _store!.dataBoxes) {
        keys.add('$snapshotId:${box.name}');
      }
    }
    await _store!.archiveBox.deleteAll(keys);
    await _store!.archiveBox.flush();
    await _store!.stateBox.delete('cloudDataset:$uid');
    await _store!.stateBox.flush();
  }

  Future<void> _finishSwitch(String? uid) async {
    if (hasPendingDeletionRequest) throw const AccountDeletionUncertain();
    if (uid != null && deletionBlockedFor(uid)) {
      throw StateError('Deletion was accepted. Local sign-out needs recovery.');
    }
    if (hasPendingAcceptedDeletion &&
        _snapshotId != _acceptedDeletion!['sourceSnapshotId']) {
      throw StateError('Accepted deletion source snapshot changed.');
    }
    final sourceSnapshot = _snapshotId;
    if (sourceSnapshot == null) {
      throw StateError('Finance transition has no recoverable archive.');
    }
    final fromRows = _readArchive(sourceSnapshot);
    if (fromRows == null) {
      throw StateError('Finance transition archive is incomplete.');
    }

    if (uid == _ownerUid && !_clearStarted) {
      await _publishActive(uid);
      return;
    }

    final restoreSnapshot = uid == _ownerUid
        ? sourceSnapshot
        : uid == null
            ? null
            : _latestArchiveFor(uid);
    final restoreRows =
        restoreSnapshot == null ? null : _readArchive(restoreSnapshot);
    if (restoreSnapshot != null && restoreRows == null) {
      throw StateError('Saved finance archive is incomplete.');
    }

    // State remains `switching` until every box is cleared and rehydrated.
    // A crash here repeats the operation from immutable archived rows.
    if (!_clearStarted) {
      _clearStarted = true;
      await _persistState();
    }
    for (final box in _store!.dataBoxes) {
      await box.clear();
    }
    if (restoreRows != null) {
      for (final box in _store!.dataBoxes) {
        await box.restore(restoreRows[box.name]!);
      }
    }
    if (_authUid() != uid) {
      throw StateError('Firebase Auth changed during finance reconciliation.');
    }
    await _publishActive(uid);
  }

  Future<void> _publishActive(String? uid) async {
    if (hasPendingDeletionRequest) throw const AccountDeletionUncertain();
    if (uid != null && deletionBlockedFor(uid)) {
      throw StateError('A deleted account cannot become the finance owner.');
    }
    final deleting = hasPendingAcceptedDeletion;
    final ambiguous = deleting ? await _removeDeletedMilestones(uid) : 0;
    if (_authUid() != uid) {
      throw StateError('Firebase Auth changed before owner publication.');
    }
    await _store!.stateBox.put(_stateKey, {
      'phase': _active,
      'ownerUid': uid,
      'snapshotId': null,
      'clearStarted': false,
    });
    await _store!.stateBox.flush();
    if (deleting) {
      // Active state is durable before the source snapshot can disappear. Keep
      // the memory fence closed until all mandatory deletion work settles.
      await _completeAcceptedDeletion(ambiguous);
    }
    if (_authUid() != uid) {
      throw StateError('Firebase Auth changed before owner publication.');
    }
    _publishMemory(uid);
    if (deleting || _preserveArchivesAfterDeletion) {
      // Deletion does not authorize unrelated archive maintenance.
      _preserveArchivesAfterDeletion = false;
      _archiveCleanupPending = false;
      return;
    }
    try {
      await _pruneRedundantArchives();
      _archiveCleanupPending = false;
    } catch (_) {
      // The active owner state is already durable. Keep verified snapshots and
      // retry maintenance on the next settled transition.
      _archiveCleanupPending = true;
    }
  }

  void _publishMemory(String? uid) {
    _ownerUid = uid;
    _snapshotId = null;
    _clearStarted = false;
    _phase = _active;
    _epoch++;
    _transitionFailure = null;
    _signalSettled();
  }

  Future<void> _pruneRedundantArchives() async {
    final keysToDelete = <dynamic>{};
    final manifests = <String, String>{};
    for (final key in _store!.archiveBox.keys) {
      if (key is! String || !key.endsWith(':manifest')) continue;
      final manifest = _store!.archiveBox.get(key);
      final owner = manifest?['ownerUid'];
      if (owner == null &&
          manifest?['counts'] is Map &&
          (manifest!['counts'] as Map).values.every((count) => count == 0)) {
        // Signed-out transitions can snapshot nine empty boxes. They carry no
        // guest or legacy data and are redundant once active state is durable.
        final snapshotId = key.substring(0, key.length - ':manifest'.length);
        keysToDelete.add(key);
        for (final box in _store!.dataBoxes) {
          keysToDelete.add('$snapshotId:${box.name}');
        }
        continue;
      }
      if (owner is! String || owner.isEmpty) continue;
      manifests[key.substring(0, key.length - ':manifest'.length)] = owner;
    }
    for (final entry in manifests.entries) {
      final snapshotId = entry.key;
      final owner = entry.value;
      if (_store!.archiveBox
              .get('$snapshotId:manifest')?['preserveForCloudDatasetChange'] ==
          true) {
        continue;
      }
      final latest = _latestArchiveFor(owner);
      // A missing or invalid index must not cause an older usable archive to
      // be discarded. Unknown legacy snapshots have no owner and are skipped.
      if (latest == null || _readArchive(latest) == null) {
        throw StateError('Finance archive maintenance needs recovery.');
      }
      if (owner != _ownerUid && snapshotId == latest) continue;
      keysToDelete.add('$snapshotId:manifest');
      for (final box in _store!.dataBoxes) {
        keysToDelete.add('$snapshotId:${box.name}');
      }
      if (owner == _ownerUid) keysToDelete.add('owner:$owner');
    }
    if (keysToDelete.isEmpty) return;
    await _store!.archiveBox.deleteAll(keysToDelete);
    await _store!.archiveBox.flush();
  }

  Future<void> _persistState() async {
    await _store!.stateBox.put(_stateKey, {
      'phase': _phase,
      'ownerUid': _ownerUid,
      'snapshotId': _snapshotId,
      'clearStarted': _clearStarted,
    });
    await _store!.stateBox.flush();
  }

  Future<String> _archiveCurrent(String? ownerUid) async {
    final random = Random.secure();
    final snapshotId = List.generate(16, (_) => random.nextInt(256))
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    final counts = <String, int>{};
    final hashes = <String, String>{};
    for (final box in _store!.dataBoxes) {
      final rows = box.rows();
      final contentHash = _hashRows(rows);
      await _store!.archiveBox.put('$snapshotId:${box.name}', {
        'rows': rows,
      });
      counts[box.name] = rows.length;
      hashes[box.name] = contentHash;
      if (!box.matchesKeys(rows) || _hashRows(box.rows()) != contentHash) {
        throw StateError('Finance data changed during archiving.');
      }
    }
    await _store!.archiveBox.flush();
    for (final box in _store!.dataBoxes) {
      final saved = _store!.archiveBox.get('$snapshotId:${box.name}');
      final decoded =
          saved == null ? null : _decodeRows(saved['rows'], counts[box.name]!);
      if (decoded == null || _hashRows(decoded) != hashes[box.name]) {
        throw StateError('Finance owner archive could not be verified.');
      }
    }
    await _store!.archiveBox.put('$snapshotId:manifest', {
      'ownerUid': ownerUid,
      'counts': counts,
      'hashes': hashes,
      'version': 1,
    });
    await _store!.archiveBox.flush();
    if (_readArchive(snapshotId) == null) {
      throw StateError('Finance owner archive is incomplete.');
    }
    if (ownerUid != null) {
      await _store!.archiveBox.put('owner:$ownerUid', {
        'snapshotId': snapshotId,
      });
      await _store!.archiveBox.flush();
    }
    return snapshotId;
  }

  String? _latestArchiveFor(String uid) {
    final value = _store!.archiveBox.get('owner:$uid');
    final snapshotId = value?['snapshotId'];
    return snapshotId is String ? snapshotId : null;
  }

  Map<String, List<Map<String, dynamic>>>? _readArchive(String snapshotId) {
    final manifest = _store!.archiveBox.get('$snapshotId:manifest');
    if (manifest == null || manifest['version'] != 1) return null;
    final rawCounts = manifest['counts'];
    final rawHashes = manifest['hashes'];
    if (rawCounts is! Map || rawHashes is! Map) return null;
    final names = _store!.dataBoxes.map((box) => box.name).toSet();
    bool hasExactNames(Map map, Set<String> expected) =>
        map.length == expected.length && expected.every(map.containsKey);
    // Only the known pre-receipt schema can gain one empty box. Missing or
    // corrupt finance boxes must still quarantine the archive, never erase it.
    const legacyNames = {
      HiveBoxNames.savingsGoals,
      HiveBoxNames.accounts,
      HiveBoxNames.transactions,
      HiveBoxNames.userProfiles,
      HiveBoxNames.conversations,
      HiveBoxNames.ledgerMutations,
      HiveBoxNames.syncOutbox,
      HiveBoxNames.accountBalanceEvents,
      HiveBoxNames.goalOccurrences,
    };
    final legacy = names.length == legacyNames.length + 1 &&
        names.containsAll(legacyNames) &&
        names.contains(HiveBoxNames.reviewedActionReceipts) &&
        hasExactNames(rawCounts, legacyNames) &&
        hasExactNames(rawHashes, legacyNames);
    if (!legacy &&
        (!hasExactNames(rawCounts, names) ||
            !hasExactNames(rawHashes, names))) {
      return null;
    }
    final rows = <String, List<Map<String, dynamic>>>{};
    for (final box in _store!.dataBoxes) {
      if (legacy && box.name == HiveBoxNames.reviewedActionReceipts) {
        rows[box.name] = [];
        continue;
      }
      final count = rawCounts[box.name];
      final saved = _store!.archiveBox.get('$snapshotId:${box.name}');
      if (count is! int || count < 0 || saved == null) return null;
      final decoded = _decodeRows(saved['rows'], count);
      if (decoded == null ||
          (_hashRows(decoded) != rawHashes[box.name] &&
              (box.name != HiveBoxNames.savingsGoals ||
                  !_matchesPreStepUpGoalHash(decoded, rawHashes[box.name])))) {
        return null;
      }
      rows[box.name] = decoded;
    }
    return rows;
  }

  bool _matchesPreStepUpGoalHash(
      List<Map<String, dynamic>> rows, Object? expectedHash) {
    if (expectedHash is! String) return false;
    final canonical = <Map<String, dynamic>>[];
    for (final row in rows) {
      final goal = row['value'];
      // Old adapters supply exactly these disabled defaults. Never hide an
      // enabled rule or altered interval/anchor from integrity verification.
      if (goal is! SavingsGoal ||
          goal.stepUpPercent != null ||
          goal.stepUpIntervalMonths != 12 ||
          goal.stepUpAnchorDate != null) {
        return false;
      }
      final fields = Map<String, dynamic>.from(_canonical(goal) as Map)
        ..remove('stepUpPercent')
        ..remove('stepUpIntervalMonths')
        ..remove('stepUpAnchorDate');
      canonical.add({'key': _canonical(row['key']), 'value': fields});
    }
    return sha256.convert(utf8.encode(jsonEncode(canonical))).toString() ==
        expectedHash;
  }

  List<Map<String, dynamic>>? _decodeRows(dynamic raw, int count) {
    if (raw is! List || raw.length != count) return null;
    final rows = <Map<String, dynamic>>[];
    final keys = <dynamic>{};
    for (final item in raw) {
      if (item is! Map ||
          !item.containsKey('key') ||
          !item.containsKey('value') ||
          item['value'] == null ||
          !keys.add(item['key'])) {
        return null;
      }
      rows.add(<String, dynamic>{
        'key': item['key'],
        'value': item['value'],
      });
    }
    return rows;
  }

  String _hashRows(List<Map<String, dynamic>> rows) {
    final canonical = rows
        .map((row) => <String, dynamic>{
              'key': _canonical(row['key']),
              'value': _canonical(row['value']),
            })
        .toList();
    return sha256.convert(utf8.encode(jsonEncode(canonical))).toString();
  }

  dynamic _canonical(dynamic value) {
    if (value == null || value is String || value is bool || value is num) {
      return value;
    }
    if (value is DateTime) {
      // Hive's built-in DateTime adapter stores millisecond precision.
      return DateTime.fromMillisecondsSinceEpoch(
        value.millisecondsSinceEpoch,
        isUtc: true,
      ).toIso8601String();
    }
    if (value is Account) {
      return _canonicalModel({
        ...value.toJson(),
        'localId': value.id,
      });
    }
    if (value is AccountTransaction) {
      return _canonicalModel({...value.toJson(), 'localId': value.id});
    }
    if (value is SavingsGoal) {
      return _canonicalModel({...value.toJson(), 'localId': value.id});
    }
    if (value is GoalOccurrence) {
      return _canonicalModel({...value.toJson(), 'localId': value.id});
    }
    if (value is ConversationContext) {
      return _canonicalModel({...value.toJson(), 'localId': value.id});
    }
    if (value is UserProfile) {
      return _canonicalModel({
        ...value.toFirebaseJson(),
        'localId': value.id,
        'lastSyncAt': value.lastSyncAt?.toUtc().toIso8601String(),
        'needsSync': value.needsSync,
      });
    }
    if (value is List) return value.map(_canonical).toList();
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return <String, dynamic>{
        for (final key in keys)
          key: _canonical(value.entries
              .firstWhere((entry) => entry.key.toString() == key)
              .value),
      };
    }
    throw StateError('Unsupported local finance archive value.');
  }

  dynamic _canonicalModel(Map<String, dynamic> fields) {
    const dateFields = {
      'availableOn',
      'createdAt',
      'created_at',
      'date',
      'deletedAt',
      'dueDate',
      'embeddingUpdatedAt',
      'fulfilledAt',
      'lastOpenedAt',
      'lastSignInAt',
      'lastSyncAt',
      'maturityDate',
      'pulseStartedAt',
      'recurrenceAnchorDate',
      'recurrenceEndDate',
      'targetDate',
      'updatedAt',
      'updated_at',
      'windowStart',
    };
    return _canonical({
      for (final entry in fields.entries)
        entry.key: dateFields.contains(entry.key) && entry.value is String
            ? DateTime.tryParse(entry.value as String) ?? entry.value
            : entry.value,
    });
  }

  void _signalSettled() {
    for (final waiter in _settledWaiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _settledWaiters.clear();
  }

  void _signalFailure() {
    for (final waiter in _settledWaiters) {
      if (!waiter.isCompleted) {
        waiter.completeError(
          StateError('Finance owner transition needs recovery.'),
        );
      }
    }
    _settledWaiters.clear();
  }
}
