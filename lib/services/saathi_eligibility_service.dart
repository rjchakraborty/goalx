import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:get/get.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/widgets/account_privacy_dialogs.dart';
import 'flow_diagnostics.dart';

class SaathiEligibilityService {
  SaathiEligibilityService._();
  static final instance = SaathiEligibilityService._();

  static const String _deviceLocalKey = 'saathi_adult_confirmed_v1';
  static String _ownerLocalKey(String uid) => 'saathi_adult_confirmed_v1_$uid';

  Future<void>? _confirmation;
  String? _confirmationKey;
  final Map<String, bool> _memoryConfirmations = <String, bool>{};

  bool _isConfirmedLocally(String? uid) {
    final ownerKey = uid == null ? _deviceLocalKey : _ownerLocalKey(uid);
    if (_memoryConfirmations[ownerKey] == true ||
        _memoryConfirmations[_deviceLocalKey] == true) {
      return true;
    }
    try {
      final storage = StorageManager();
      if (storage.readData<bool>(ownerKey) == true ||
          storage.readData<bool>(_deviceLocalKey) == true) {
        return true;
      }
    } catch (_) {
      // Storage may not be initialized in unit tests.
    }
    return false;
  }

  Future<void> _persistConfirmedLocally(String? uid) async {
    final ownerKey = uid == null ? _deviceLocalKey : _ownerLocalKey(uid);
    _memoryConfirmations[ownerKey] = true;
    _memoryConfirmations[_deviceLocalKey] = true;
    try {
      final storage = StorageManager();
      await storage.writeData(ownerKey, true);
      await storage.writeData(_deviceLocalKey, true);
    } catch (_) {
      // Keep in-memory confirmation when local storage isn't mounted.
    }
  }

  /// Populate local cache from an existing owner-specific Firestore record
  /// without showing a dialog or blocking offline sessions.
  Future<void> prefetchAdultConfirmation(String uid) async {
    final flow = FlowDiagnostics('sara.eligibility_prefetch');
    if (_isConfirmedLocally(uid)) {
      flow.event('local_hit');
      return;
    }
    try {
      final record = await _readConfirmation(uid);
      if (record.data()?['adultConfirmed'] == true &&
          record.data()?['policyVersion'] == 1) {
        await _persistConfirmedLocally(uid);
      }
      flow.event('read_completed');
    } on FirebaseException {
      flow.event('unavailable');
    } on StateError {
      flow.event('owner_changed');
    } catch (_) {
      flow.event('unavailable');
    }
  }

  Future<void> ensureAdult(String? uid) async {
    if (_isConfirmedLocally(uid)) {
      return;
    }
    final key = uid ?? '__local_guest__';
    while (_confirmation != null && _confirmationKey != key) {
      try {
        await _confirmation;
      } catch (_) {
        // Previous owner failure does not block a different session.
      }
      _requireIdentity(uid);
    }
    _confirmationKey = key;
    final confirmation = _confirmation ??= _ensureAdult(uid).whenComplete(() {
      _confirmation = null;
      _confirmationKey = null;
    });
    await confirmation;
    _requireIdentity(uid);
  }

  Future<DocumentSnapshot<Map<String, dynamic>>> _readConfirmation(
      String uid) async {
    _requireIdentity(uid);
    final reference =
        FirebaseFirestore.instance.doc('users/$uid/saathi_eligibility/access');
    try {
      final cached = await reference.get(const GetOptions(source: Source.cache));
      _requireIdentity(uid);
      if (!cached.metadata.hasPendingWrites &&
          cached.data()?['adultConfirmed'] == true &&
          cached.data()?['policyVersion'] == 1) {
        return cached;
      }
    } on FirebaseException {
      // Cache miss; fall through to server read if online.
    }
    _requireIdentity(uid);
    final record = await reference.get();
    _requireIdentity(uid);
    return record;
  }

  Future<void> _ensureAdult(String? uid) async {
    if (_isConfirmedLocally(uid)) return;

    if (uid != null && uid.isNotEmpty) {
      try {
        final record = await _readConfirmation(uid);
        if (record.data()?['adultConfirmed'] == true &&
            record.data()?['policyVersion'] == 1) {
          await _persistConfirmedLocally(uid);
          return;
        }
      } on FirebaseException {
        // Offline or network unavailable: continue locally without blocking.
      }
    }

    final confirmed = await Get.dialog<bool>(const SaathiAdultDialog());
    _requireIdentity(uid);
    if (confirmed != true) {
      throw StateError(
          'Please confirm that you are 18 or older to use GoalX’s AI guidance.');
    }

    // Persist locally first so offline and signed-out users unlock Sara immediately.
    await _persistConfirmedLocally(uid);

    if (uid != null && uid.isNotEmpty) {
      try {
        final reference = FirebaseFirestore.instance
            .doc('users/$uid/saathi_eligibility/access');
        await FirebaseFirestore.instance.runTransaction((transaction) async {
          _requireIdentity(uid);
          final existing = await transaction.get(reference);
          _requireIdentity(uid);
          if (existing.data()?['adultConfirmed'] == true &&
              existing.data()?['policyVersion'] == 1) return;
          if (existing.exists) return;
          transaction.set(reference, {
            'adultConfirmed': true,
            'policyVersion': 1,
            'confirmedAt': FieldValue.serverTimestamp(),
          });
        });
      } on FirebaseException {
        // Best-effort Firestore mirror; local confirmation remains authoritative offline.
      }
    }
    _requireIdentity(uid);
  }

  void _requireIdentity(String? uid) {
    if (uid == null) return;
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Your account changed. Please try again.');
    }
  }
}
