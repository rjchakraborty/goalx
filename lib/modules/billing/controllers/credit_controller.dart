import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/services/saathi_callable_client.dart';
import 'package:goal_x/services/flow_diagnostics.dart';

class SaathiUsageEntry {
  const SaathiUsageEntry({
    required this.id,
    required this.type,
    required this.dayKey,
    required this.delta,
    required this.balanceAfter,
    this.feature,
    this.model,
    this.grantSource,
    required this.createdAt,
  });

  final String id;
  final String type;
  final String dayKey;
  final int delta;
  final int? balanceAfter;
  final String? grantSource;
  final String? feature;
  final String? model;
  final DateTime createdAt;

  factory SaathiUsageEntry.fromGrant(String id, String uid, Map<String, dynamic>? data) {
    final credits = data?['credits'];
    final created = data?['createdAt'];
    final source = data?['source'];
    if (data == null || data['version'] != 1 || data['ownerUid'] != uid ||
        data['grantId'] is! String || (data['grantId'] as String).isEmpty ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
        credits is! int || credits <= 0 || credits > 9007199254740991 ||
        created is! Timestamp ||
        !const ['testing', 'welcome', 'coupon', 'campaign', 'bonus', 'purchase', 'migration'].contains(source)) {
      throw const FormatException('Invalid Sara extra-credit grant.');
    }
    final date = created.toDate().toUtc();
    return SaathiUsageEntry(id: 'extra-$id', type: 'durableGrant',
      dayKey: date.toIso8601String().substring(0, 10), delta: credits,
      balanceAfter: null, grantSource: source as String, createdAt: date);
  }

  factory SaathiUsageEntry.fromDocument(
      DocumentSnapshot<Map<String, dynamic>> document) {
    return SaathiUsageEntry.fromData(document.id, document.data());
  }

  factory SaathiUsageEntry.fromData(String id, Map<String, dynamic>? data) {
    final type = data?['type'];
    final delta = data?['delta'];
    final balanceAfter = data?['balanceAfter'];
    final credits = data?['creditsSpent'];
    final created = data?['createdAt'];
    if (data == null ||
        (type != 'dailyGrant' && type != 'testingGrant' && type != 'usage') ||
        data['dayKey'] is! String ||
        delta is! int ||
        balanceAfter is! int ||
        balanceAfter < 0 ||
        created is! Timestamp) {
      throw const FormatException('Invalid Sara usage entry.');
    }
    if (type == 'dailyGrant') {
      if (delta != 50 || balanceAfter != 50) {
        throw const FormatException('Invalid Sara daily grant.');
      }
    } else if (type == 'testingGrant') {
      // Earlier server-owned grants use the document ID without duplicating it
      // in grantId. A supplied binding must still match; this is display only.
      if ((data.containsKey('grantId') && data['grantId'] != id) ||
          !id.startsWith('testing-') ||
          delta <= 0 ||
          delta > 99950 ||
          balanceAfter > 100000) {
        throw const FormatException('Invalid Sara testing grant.');
      }
    } else if (data['requestId'] != id ||
        data['feature'] is! String ||
        data['model'] is! String ||
        credits is! int ||
        credits < 1 ||
        delta != -credits) {
      throw const FormatException('Invalid Sara usage charge.');
    }
    return SaathiUsageEntry(
      id: id,
      type: type as String,
      dayKey: data['dayKey'] as String,
      delta: delta,
      balanceAfter: balanceAfter,
      feature: data['feature'] as String?,
      model: data['model'] as String?,
      createdAt: created.toDate(),
    );
  }
}

/// Server-only allowance reader. No device clock, local grant, or client spend.
class CreditController extends GetxController with WidgetsBindingObserver {
  static CreditController get to => Get.find();

  CreditController({
    Future<SaathiAllowanceSnapshot> Function()? readAllowance,
    Future<List<SaathiUsageEntry>> Function(String uid)? readLedger,
    Stream<String?> Function(String uid)? watchLatestUsage,
    Stream<String?> Function(String uid)? watchLatestGrants,
    this.autoFetchOnInit = true,
  })  : _readAllowance = readAllowance,
        _readLedger = readLedger,
        _watchLatestUsage = watchLatestUsage ?? _watchServerUsage,
        _watchLatestGrants = watchLatestGrants ?? _watchServerGrants;

  final bool autoFetchOnInit;
  final Future<SaathiAllowanceSnapshot> Function()? _readAllowance;
  final Future<List<SaathiUsageEntry>> Function(String uid)? _readLedger;
  final Stream<String?> Function(String uid) _watchLatestUsage;
  final Stream<String?> Function(String uid) _watchLatestGrants;

  final Rxn<SaathiAllowanceSnapshot> balance = Rxn<SaathiAllowanceSnapshot>();
  final RxList<SaathiUsageEntry> recentLedger = <SaathiUsageEntry>[].obs;
  final RxBool isLoading = false.obs;
  final RxBool ledgerUnavailable = false.obs;
  final RxBool isHistoryLoading = false.obs;
  final RxnString errorMessage = RxnString();

  Timer? _resetTimer;
  Timer? _usageRefreshTimer;
  Timer? _allowanceRetryTimer;
  bool _allowanceRetryUsed = false;
  StreamSubscription<String?>? _usageSubscription;
  StreamSubscription<String?>? _grantSubscription;
  int _authGeneration = 0;
  int _balanceRequestEpoch = 0;
  int _ledgerRequestEpoch = 0;
  Worker? _authWorker;
  Future<void>? _balanceInFlight;
  Future<void>? _ledgerInFlight;
  bool _balanceRefreshAgain = false;
  bool _ledgerRefreshAgain = false;
  int _historyReaders = 0;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    _authWorker =
        ever(FirebaseController.to.firebaseUser, (_) => _handleAuthChange());
    _handleAuthChange();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _resetTimer?.cancel();
    _usageRefreshTimer?.cancel();
    _allowanceRetryTimer?.cancel();
    unawaited(_usageSubscription?.cancel());
    unawaited(_grantSubscription?.cancel());
    _authWorker?.dispose();
    _authGeneration++;
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && isAvailableForUser) {
      refreshBalance(force: false);
    }
  }

  bool get isAvailableForUser {
    final user = FirebaseController.to.firebaseUser.value;
    return user != null && !user.isAnonymous;
  }

  int get totalCredits => balance.value?.remaining ?? 0;
  int get dailyCreditsRemaining => balance.value?.dailyRemaining ?? 0;
  int get durableCreditsRemaining => balance.value?.durableRemaining ?? 0;

  void _handleAuthChange() {
    _authGeneration++;
    _balanceRequestEpoch++;
    _ledgerRequestEpoch++;
    _resetTimer?.cancel();
    _usageRefreshTimer?.cancel();
    _allowanceRetryTimer?.cancel();
    _allowanceRetryUsed = false;
    unawaited(_usageSubscription?.cancel());
    _usageSubscription = null;
    unawaited(_grantSubscription?.cancel());
    _grantSubscription = null;
    _balanceInFlight = null;
    _ledgerInFlight = null;
    _balanceRefreshAgain = false;
    _ledgerRefreshAgain = false;
    isLoading.value = false;
    isHistoryLoading.value = false;
    balance.value = null;
    recentLedger.clear();
    ledgerUnavailable.value = false;
    errorMessage.value = null;
    if (!autoFetchOnInit || _readAllowance == null) {
      return;
    }
    if (isAvailableForUser) {
      refreshBalance(force: false);
      final uid = FirebaseController.to.firebaseUser.value!.uid;
      final generation = _authGeneration;
      _usageSubscription = _watchLatestUsage(uid).distinct().listen((_) {
        // The immutable owner-only ledger is an invalidation signal, never a
        // credit grant. Only the callable knows about concurrent reservations.
        if (generation != _authGeneration) return;
        _usageRefreshTimer?.cancel();
        _usageRefreshTimer = Timer(const Duration(milliseconds: 250), () {
          if (generation == _authGeneration &&
              FirebaseController.to.firebaseUser.value?.uid == uid) {
            unawaited(refreshBalance());
          }
        });
      }, onError: (Object _) {
        // Realtime availability must not discard an authoritative balance.
        // Foreground, day-reset and explicit usage refreshes still operate.
      });
    }
  }

  static Stream<String?> _watchServerUsage(String uid) async* {
    yield* FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('saathi_usage_ledger')
        .orderBy('createdAt', descending: true)
        .limit(1)
        .snapshots(includeMetadataChanges: true)
        .where((snapshot) =>
            !snapshot.metadata.isFromCache &&
            !snapshot.metadata.hasPendingWrites)
        .map((snapshot) =>
            snapshot.docs.isEmpty ? null : snapshot.docs.single.id);
  }

  static Stream<String?> _watchServerGrants(String uid) => FirebaseFirestore.instance
      .collection('users').doc(uid).collection('saathi_credit_grants')
      .orderBy('createdAt', descending: true).limit(1)
      .snapshots(includeMetadataChanges: true)
      .where((snapshot) => !snapshot.metadata.isFromCache && !snapshot.metadata.hasPendingWrites)
      .map((snapshot) => snapshot.docs.isEmpty ? null : snapshot.docs.single.id);

  void _watchGrantsForWallet(String uid, int generation) {
    if (_grantSubscription != null) return;
    _grantSubscription = _watchLatestGrants(uid).distinct().listen((_) {
      if (generation != _authGeneration || balance.value?.durableAvailable == null) return;
      _usageRefreshTimer?.cancel();
      _usageRefreshTimer = Timer(const Duration(milliseconds: 250), () {
        if (generation == _authGeneration && balance.value?.durableAvailable != null &&
            FirebaseController.to.firebaseUser.value?.uid == uid) {
          unawaited(refreshBalance());
        }
      });
    }, onError: (Object _) {
      // A missed invalidation must never replace the authoritative balance.
    });
  }

  /// Ordinary lifecycle reads join an existing read. Explicit refreshes after
  /// usage queue one follow-up, since the in-flight response may predate spend.
  Future<void> refreshBalance({bool force = true}) {
    if (!isAvailableForUser || _readAllowance == null) return Future.value();
    final pending = _balanceInFlight;
    if (pending != null) {
      if (force) _balanceRefreshAgain = true;
      return pending;
    }
    final completion = Completer<void>();
    _balanceInFlight = completion.future;
    final generation = _authGeneration;
    unawaited(_refreshBalance(generation).whenComplete(() {
      if (generation == _authGeneration) _balanceInFlight = null;
      completion.complete();
    }));
    return completion.future;
  }

  Future<void> _refreshBalance(int generation) async {
    final readAllowance = _readAllowance;
    final uid = FirebaseController.to.firebaseUser.value?.uid;
    if (!isAvailableForUser || uid == null || readAllowance == null) return;
    _allowanceRetryTimer?.cancel();
    final requestEpoch = ++_balanceRequestEpoch;
    isLoading.value = true;
    errorMessage.value = null;
    try {
      do {
        _balanceRefreshAgain = false;
        var snapshot = await readAllowance();
        if (generation != _authGeneration ||
            requestEpoch != _balanceRequestEpoch ||
            FirebaseController.to.firebaseUser.value?.uid != uid) {
          return;
        }
        if (!snapshot.resetAt.isAfter(DateTime.now().toUtc())) {
          // A response generated just before UTC midnight may arrive after it.
          snapshot = await readAllowance();
          if (!snapshot.resetAt.isAfter(DateTime.now().toUtc())) {
            throw const FormatException('Stale Sara allowance response.');
          }
        }
        if (generation != _authGeneration ||
            requestEpoch != _balanceRequestEpoch ||
            FirebaseController.to.firebaseUser.value?.uid != uid) {
          return;
        }
        balance.value = snapshot;
        _allowanceRetryUsed = false;
        if (snapshot.durableAvailable != null) {
          _watchGrantsForWallet(uid, generation);
        } else {
          final subscription = _grantSubscription;
          _grantSubscription = null;
          unawaited(subscription?.cancel());
        }
        _scheduleReset(snapshot.resetAt);
      } while (_balanceRefreshAgain);
      // A history request must not hold allowance refresh admission open: a
      // later spend still needs a fresh server read even if history is slow.
      if (_historyReaders > 0) unawaited(refreshLedger());
    } catch (error) {
      if (generation == _authGeneration &&
          requestEpoch == _balanceRequestEpoch) {
        balance.value = null;
        errorMessage.value =
            'Sara allowance is unavailable. Check your connection and try again.';
        if (!_allowanceRetryUsed && error is FirebaseFunctionsException &&
            const {'unavailable', 'deadline-exceeded', 'resource-exhausted',
              'internal'}.contains(error.code)) {
          // Cloud Run may reject a read while its zero-idle instance starts.
          // Retry only this server-owned read once, never generation or Apply.
          _allowanceRetryUsed = true;
          _allowanceRetryTimer = Timer(const Duration(seconds: 5), () {
            if (generation == _authGeneration &&
                requestEpoch == _balanceRequestEpoch && isAvailableForUser &&
                FirebaseController.to.firebaseUser.value?.uid == uid) {
              unawaited(refreshBalance(force: false));
            }
          });
        }
      }
    } finally {
      if (generation == _authGeneration &&
          requestEpoch == _balanceRequestEpoch) {
        isLoading.value = false;
      }
    }
  }

  void openUsageHistory() {
    _historyReaders++;
    unawaited(refreshLedger());
  }

  void closeUsageHistory() {
    if (_historyReaders > 0) _historyReaders--;
  }

  Future<void> refreshLedger() {
    if (!isAvailableForUser) return Future.value();
    final pending = _ledgerInFlight;
    if (pending != null) {
      _ledgerRefreshAgain = true;
      return pending;
    }
    final completion = Completer<void>();
    _ledgerInFlight = completion.future;
    final generation = _authGeneration;
    unawaited(_refreshLedger(generation).whenComplete(() {
      if (generation == _authGeneration) _ledgerInFlight = null;
      completion.complete();
    }));
    return completion.future;
  }

  static Future<List<SaathiUsageEntry>> _readServerLedger(String uid, {required bool includeGrants}) async {
    final timing = FlowDiagnostics('sara.usage_history');
    try {
      final owner = FirebaseFirestore.instance.collection('users').doc(uid);
      final snapshots = await Future.wait([
        owner
          .collection('saathi_usage_ledger')
          .orderBy('createdAt', descending: true)
          .limit(50)
          .get(const GetOptions(source: Source.server)),
        if (includeGrants) owner.collection('saathi_credit_grants')
            .orderBy('createdAt', descending: true).limit(50)
            .get(const GetOptions(source: Source.server)),
      ]);
      timing.event('server_read_completed');
      final entries = snapshots.first.docs
          .map(SaathiUsageEntry.fromDocument)
          .toList();
      if (includeGrants) {
        entries.addAll(snapshots.last.docs.map((doc) =>
            SaathiUsageEntry.fromGrant(doc.id, uid, doc.data())));
        entries.sort((a, b) {
          final time = b.createdAt.compareTo(a.createdAt);
          return time == 0 ? a.id.compareTo(b.id) : time;
        });
      }
      timing.event('entries_decoded');
      return entries.take(50).toList(growable: false);
    } catch (error, stack) {
      // Report only the sanitized type/code, never owner or ledger contents.
      timing.event('failed', error: error, stackTrace: stack);
      rethrow;
    }
  }

  Future<void> _refreshLedger(int generation) async {
    final uid = FirebaseController.to.firebaseUser.value?.uid;
    if (!isAvailableForUser || uid == null) return;
    final requestEpoch = ++_ledgerRequestEpoch;
    isHistoryLoading.value = true;
    try {
      do {
        _ledgerRefreshAgain = false;
        final entries = await (_readLedger?.call(uid) ?? _readServerLedger(uid,
            includeGrants: balance.value?.durableAvailable != null));
        if (generation != _authGeneration ||
            requestEpoch != _ledgerRequestEpoch ||
            FirebaseController.to.firebaseUser.value?.uid != uid) {
          return;
        }
        recentLedger.assignAll(entries);
        ledgerUnavailable.value = false;
      } while (_ledgerRefreshAgain && _historyReaders > 0);
    } catch (_) {
      if (generation == _authGeneration &&
          requestEpoch == _ledgerRequestEpoch) {
        recentLedger.clear();
        ledgerUnavailable.value = true;
      }
    } finally {
      if (generation == _authGeneration &&
          requestEpoch == _ledgerRequestEpoch) {
        isHistoryLoading.value = false;
      }
    }
  }

  void _scheduleReset(DateTime resetAt) {
    _resetTimer?.cancel();
    final delay = resetAt.difference(DateTime.now().toUtc());
    _resetTimer = Timer(
      delay.isNegative ? const Duration(minutes: 1) : delay,
      _refreshAfterReset,
    );
  }

  Future<void> _refreshAfterReset() async {
    final generation = _authGeneration;
    await refreshBalance();
    if (generation != _authGeneration || !isAvailableForUser ||
        balance.value != null || _allowanceRetryUsed) {
      return;
    }
    // A transient midnight failure must not require navigation to recover.
    // One bounded server retry avoids polling indefinitely while offline.
    _resetTimer = Timer(const Duration(seconds: 30), () {
      if (generation == _authGeneration && isAvailableForUser) {
        unawaited(refreshBalance(force: false));
      }
    });
  }
}
