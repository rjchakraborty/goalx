import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/modules/billing/controllers/credit_controller.dart';
import 'package:goal_x/services/saathi_callable_client.dart';

SaathiAllowanceSnapshot allowance(int remaining, {DateTime? resetAt}) =>
    SaathiAllowanceSnapshot(
        dayKey: '2026-10-22',
        limit: 50,
        remaining: remaining,
        reserved: 0,
        spent: 50 - remaining,
        resetAt:
            resetAt ?? DateTime.now().toUtc().add(const Duration(days: 1)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('Server-owned usage ledger compatibility', () {
    test('permanent receipts preserve source and reject foreign or malformed grants', () {
      final id = List.filled(64, 'a').join();
      final receipt = <String, dynamic>{'version': 1, 'ownerUid': 'a',
        'grantId': 'welcome-1', 'source': 'welcome', 'credits': 17,
        'createdAt': Timestamp.fromDate(DateTime.utc(2026, 10, 25))};
      final entry = SaathiUsageEntry.fromGrant(id, 'a', receipt);
      expect(entry.delta, 17);
      expect(entry.grantSource, 'welcome');
      expect(entry.balanceAfter, isNull);
      for (final changes in [<String, dynamic>{'ownerUid': 'b'},
        {'version': 2}, {'credits': 0}, {'credits': 1.5},
        {'credits': 9007199254740992}, {'source': 'unknown'}, {'createdAt': null}]) {
        expect(() => SaathiUsageEntry.fromGrant(id, 'a', {...receipt, ...changes}), throwsFormatException);
      }
    });
    Map<String, dynamic> grant() => {
          'type': 'testingGrant',
          'dayKey': '2026-10-25',
          'delta': 10000,
          'balanceAfter': 10050,
          'createdAt': Timestamp.fromDate(DateTime.utc(2026, 10, 25)),
        };

    test('legacy grant without duplicate ID remains visible', () {
      final entry = SaathiUsageEntry.fromData('testing-legacy', grant());
      expect(entry.delta, 10000);
      expect(entry.balanceAfter, 10050);
      expect(entry.id, 'testing-legacy');
    });

    test('explicit binding must match and invalid grants remain rejected', () {
      expect(
          SaathiUsageEntry.fromData('testing-current',
              {...grant(), 'grantId': 'testing-current'}).type,
          'testingGrant');
      for (final invalid in [
        {...grant(), 'grantId': 'testing-other'},
        {...grant(), 'grantId': null},
        {...grant(), 'delta': 0},
        {...grant(), 'balanceAfter': 100001},
        {...grant(), 'createdAt': '2026-10-25'},
      ]) {
        expect(() => SaathiUsageEntry.fromData('testing-legacy', invalid),
            throwsFormatException);
      }
      expect(() => SaathiUsageEntry.fromData('ordinary-id', grant()),
          throwsFormatException);
    });

    test('usage still requires request binding and exact charge arithmetic', () {
      final usage = {
        ...grant(),
        'type': 'usage',
        'requestId': 'request-one',
        'feature': 'chat',
        'model': 'recorded-model',
        'creditsSpent': 1,
        'delta': -1,
        'balanceAfter': 49,
      };
      expect(SaathiUsageEntry.fromData('request-one', usage).delta, -1);
      for (final invalid in [
        {...usage}..remove('requestId'),
        {...usage, 'requestId': 'other'},
        {...usage, 'delta': -2},
      ]) {
        expect(() => SaathiUsageEntry.fromData('request-one', invalid),
            throwsFormatException);
      }
    });
  });
  late _Auth auth;
  setUp(() {
    Get.testMode = true;
    auth = _Auth();
    auth.firebaseUser.value = _User('a');
    Get.put<FirebaseController>(auth);
  });
  tearDown(() => Get.reset());

  for (final recovers in [true, false]) {
    testWidgets('transient allowance read retries once; recovery=$recovers', (tester) async {
      var reads = 0;
      final controller = Get.put(CreditController(
        readAllowance: () async {
          reads++;
          if (reads == 1 || !recovers) {
            throw FirebaseFunctionsException(code: 'resource-exhausted', message: 'capacity');
          }
          return allowance(43);
        },
        watchLatestUsage: (_) => const Stream.empty(),
      ));
      await tester.pump();
      expect(controller.balance.value, isNull);
      await tester.pump(const Duration(seconds: 4));
      expect(reads, 1);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(reads, 2);
      expect(controller.balance.value?.remaining, recovers ? 43 : null);
      await tester.pump(const Duration(minutes: 1));
      expect(reads, 2);
      controller.onClose();
    });
  }

  testWidgets('sign-out cancels transient allowance retry', (tester) async {
    var reads = 0;
    final controller = Get.put(CreditController(
      readAllowance: () async {
        reads++;
        throw FirebaseFunctionsException(code: 'internal', message: 'transport');
      },
      watchLatestUsage: (_) => const Stream.empty(),
    ));
    await tester.pump();
    auth.firebaseUser.value = null;
    await tester.pump(const Duration(seconds: 6));
    expect(reads, 1);
    expect(controller.balance.value, isNull);
    controller.onClose();
  });

  testWidgets('permission failure does not retry allowance', (tester) async {
    var reads = 0;
    final controller = Get.put(CreditController(
      readAllowance: () async {
        reads++;
        throw FirebaseFunctionsException(code: 'permission-denied', message: 'denied');
      },
      watchLatestUsage: (_) => const Stream.empty(),
    ));
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));
    expect(reads, 1);
    expect(controller.balance.value, isNull);
    controller.onClose();
  });

  testWidgets('owner change cancels prior transient retry', (tester) async {
    var reads = 0;
    final controller = Get.put(CreditController(
      readAllowance: () async {
        reads++;
        if (reads == 1) throw FirebaseFunctionsException(code: 'unavailable', message: 'capacity');
        return allowance(17);
      },
      watchLatestUsage: (_) => const Stream.empty(),
    ));
    await tester.pump();
    auth.firebaseUser.value = _User('b');
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(reads, 2);
    expect(controller.balance.value?.remaining, 17);
    controller.onClose();
  });

  testWidgets('midnight transient recovery does not add a second retry', (tester) async {
    var reads = 0;
    final controller = Get.put(CreditController(
      readAllowance: () async {
        reads++;
        if (reads == 1) {
          return allowance(0,
              resetAt: DateTime.now().toUtc().add(const Duration(seconds: 1)));
        }
        throw FirebaseFunctionsException(code: 'internal', message: 'transport');
      },
      watchLatestUsage: (_) => const Stream.empty(),
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));
    expect(reads, 3);
    expect(controller.balance.value, isNull);
    controller.onClose();
  });

  testWidgets('permanent grant signals start only for wallet contract and refresh authority', (tester) async {
    final grants = StreamController<String?>.broadcast(sync: true);
    var walletEnabled = false;
    var grantWatches = 0;
    var reads = 0;
    final controller = Get.put(CreditController(
      readAllowance: () async {
        reads++;
        if (!walletEnabled) return allowance(40);
        return SaathiAllowanceSnapshot(dayKey: '2026-10-25', limit: 67,
          remaining: 57, reserved: 0, spent: 10, dailyAvailable: 40,
          durableAvailable: 17, resetAt: DateTime.now().toUtc().add(const Duration(days: 1)));
      },
      watchLatestUsage: (_) => const Stream.empty(),
      watchLatestGrants: (_) { grantWatches++; return grants.stream; },
    ));
    await tester.pump();
    expect(grantWatches, 0);
    walletEnabled = true;
    await controller.refreshBalance();
    expect(grantWatches, 1);
    final before = reads;
    grants.add('grant-1'); grants.add('grant-1');
    await tester.pump(const Duration(milliseconds: 250));
    expect(reads, before + 1);
    expect(controller.durableCreditsRemaining, 17);
    // A rollback must discard an already queued grant invalidation, while
    // allowing a later wallet response to establish a fresh subscription.
    grants.add('queued-before-rollback');
    walletEnabled = false;
    await controller.refreshBalance();
    final afterRollback = reads;
    expect(grants.hasListener, isFalse);
    grants.add('after-rollback');
    await tester.pump(const Duration(milliseconds: 300));
    expect(reads, afterRollback);
    expect(controller.totalCredits, 40);
    walletEnabled = true;
    await controller.refreshBalance();
    expect(grantWatches, 2);
    expect(grants.hasListener, isTrue);
    final beforeSignOut = reads;
    auth.firebaseUser.value = null;
    await tester.pump();
    grants.add('grant-2');
    await tester.pump(const Duration(milliseconds: 300));
    expect(reads, beforeSignOut);
    expect(controller.balance.value, isNull);
    await Get.delete<CreditController>();
    await grants.close();
  });

  testWidgets(
      'live peer usage coalesces and rereads authoritative reservations',
      (tester) async {
    final changes = StreamController<String?>.broadcast(sync: true);
    var remaining = 40;
    var reads = 0;
    var historyReads = 0;
    final controller = Get.put(CreditController(
      readAllowance: () async {
        reads++;
        return allowance(remaining);
      },
      watchLatestUsage: (uid) {
        expect(uid, 'a');
        return changes.stream;
      },
      readLedger: (_) async {
        historyReads++;
        return [];
      },
    ));
    await tester.pump();
    expect(reads, 1);
    remaining = 23; // Includes reservations absent from ledger balanceAfter.
    changes.add('first');
    changes.add('second');
    changes.add('second');
    await tester.pump(const Duration(milliseconds: 249));
    expect(reads, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(reads, 2);
    expect(controller.totalCredits, 23);
    changes.add('second');
    await tester.pump(const Duration(milliseconds: 300));
    expect(reads, 2);
    expect(historyReads, 0);
    await Get.delete<CreditController>();
    await changes.close();
  });

  testWidgets(
      'owner change cancels queued usage refresh and prior subscription',
      (tester) async {
    final old = StreamController<String?>.broadcast(sync: true);
    final next = StreamController<String?>.broadcast(sync: true);
    final owners = <String>[];
    var reads = 0;
    final controller = Get.put(CreditController(
      readAllowance: () async => allowance(++reads == 1 ? 40 : 15),
      watchLatestUsage: (uid) {
        owners.add(uid);
        return uid == 'a' ? old.stream : next.stream;
      },
    ));
    await tester.pump();
    old.add('old-spend');
    auth.firebaseUser.value = _User('b');
    await tester.pump();
    expect(old.hasListener, isFalse);
    old.add('late-old-spend');
    await tester.pump(const Duration(milliseconds: 300));
    expect(owners, ['a', 'b']);
    expect(reads, 2);
    expect(controller.totalCredits, 15);
    next.add('new-spend');
    auth.firebaseUser.value = null;
    await tester.pump(const Duration(milliseconds: 300));
    expect(next.hasListener, isFalse);
    expect(reads, 2);
    expect(controller.balance.value, isNull);
    await Get.delete<CreditController>();
    await old.close();
    await next.close();
  });

  testWidgets('usage arriving during a read queues fresh server authority',
      (tester) async {
    final changes = StreamController<String?>.broadcast(sync: true);
    final first = Completer<SaathiAllowanceSnapshot>();
    var reads = 0;
    final controller = Get.put(CreditController(
      readAllowance: () =>
          ++reads == 1 ? first.future : Future.value(allowance(20)),
      watchLatestUsage: (_) => changes.stream,
    ));
    changes.add('peer-spend');
    await tester.pump(const Duration(milliseconds: 250));
    expect(reads, 1);
    first.complete(allowance(40));
    await tester.pump();
    expect(reads, 2);
    expect(controller.totalCredits, 20);
    await Get.delete<CreditController>();
    await changes.close();
  });

  testWidgets('listener failure retains balance and lifecycle fallback',
      (tester) async {
    final changes = StreamController<String?>.broadcast(sync: true);
    var remaining = 40;
    final controller = Get.put(CreditController(
      readAllowance: () async => allowance(remaining),
      watchLatestUsage: (_) => changes.stream,
    ));
    await tester.pump();
    changes.addError(StateError('offline'));
    await tester.pump();
    expect(controller.totalCredits, 40);
    remaining = 30;
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    expect(controller.totalCredits, 30);
    changes.add('queued');
    await Get.delete<CreditController>();
    expect(changes.hasListener, isFalse);
    await tester.pump(const Duration(milliseconds: 300));
    await changes.close();
  });

  test(
      'startup, foreground and explicit balance reads never fetch hidden history',
      () async {
    var reads = 0;
    var historyReads = 0;
    final controller = Get.put(CreditController(
      watchLatestUsage: (_) => const Stream.empty(),
      readAllowance: () async {
        reads++;
        return allowance(40);
      },
      readLedger: (_) async {
        historyReads++;
        return [];
      },
    ));
    await pumpEventQueue();
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await pumpEventQueue();
    await controller.refreshBalance();
    expect(reads, 3);
    expect(historyReads, 0);
    controller.openUsageHistory();
    await pumpEventQueue();
    expect(historyReads, 1);
    await controller.refreshBalance();
    await pumpEventQueue();
    expect(historyReads, 2);
    controller.closeUsageHistory();
    await controller.refreshBalance();
    expect(historyReads, 2);
  });

  test(
      'overlapping lifecycle reads join; explicit spend refresh queues one newer read',
      () async {
    final requests = <Completer<SaathiAllowanceSnapshot>>[];
    final controller = Get.put(CreditController(
        watchLatestUsage: (_) => const Stream.empty(),
        readAllowance: () {
          final gate = Completer<SaathiAllowanceSnapshot>();
          requests.add(gate);
          return gate.future;
        }));
    for (var i = 0; i < 5; i++) {
      controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    }
    expect(requests, hasLength(1));
    final refresh = controller.refreshBalance();
    final joined = controller.refreshBalance();
    expect(identical(refresh, joined), isTrue);
    requests.first.complete(allowance(40));
    await pumpEventQueue();
    expect(requests, hasLength(2));
    requests.last.complete(allowance(30));
    await refresh;
    expect(controller.totalCredits, 30);
  });

  test('peer spend is reread on next resume without a local allowance cache',
      () async {
    var serverRemaining = 40;
    final controller = Get.put(CreditController(
        watchLatestUsage: (_) => const Stream.empty(),
        readAllowance: () async => allowance(serverRemaining)));
    await pumpEventQueue();
    serverRemaining = 25;
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(controller.totalCredits, 25);
  });

  test('late allowance from previous owner cannot publish or block new owner',
      () async {
    final old = Completer<SaathiAllowanceSnapshot>();
    var reads = 0;
    final controller = Get.put(CreditController(
        watchLatestUsage: (_) => const Stream.empty(),
        readAllowance: () =>
            ++reads == 1 ? old.future : Future.value(allowance(15))));
    auth.firebaseUser.value = _User('b');
    await pumpEventQueue();
    expect(controller.totalCredits, 15);
    old.complete(allowance(50));
    await pumpEventQueue();
    expect(controller.totalCredits, 15);
  });

  test('late history from previous owner is rejected', () async {
    final old = Completer<List<SaathiUsageEntry>>();
    final owners = <String>[];
    final controller = Get.put(CreditController(
      watchLatestUsage: (_) => const Stream.empty(),
      readAllowance: () async => allowance(20),
      readLedger: (uid) {
        owners.add(uid);
        return uid == 'a' ? old.future : Future.value([]);
      },
    ));
    await pumpEventQueue();
    controller.openUsageHistory();
    auth.firebaseUser.value = _User('b');
    await pumpEventQueue();
    old.complete([
      SaathiUsageEntry(
          id: 'old',
          type: 'usage',
          dayKey: '2026-10-22',
          delta: -1,
          balanceAfter: 10,
          createdAt: DateTime.now())
    ]);
    await pumpEventQueue();
    expect(owners, ['a', 'b']);
    expect(controller.recentLedger, isEmpty);
    controller.closeUsageHistory();
  });

  test('expired old-owner response cannot start a new-owner retry', () async {
    final old = Completer<SaathiAllowanceSnapshot>();
    var reads = 0;
    final controller = Get.put(CreditController(
        watchLatestUsage: (_) => const Stream.empty(),
        readAllowance: () =>
            ++reads == 1 ? old.future : Future.value(allowance(15))));
    auth.firebaseUser.value = _User('b');
    await pumpEventQueue();
    old.complete(allowance(50,
        resetAt: DateTime.now().toUtc().subtract(const Duration(seconds: 1))));
    await pumpEventQueue();
    expect(reads, 2);
    expect(controller.totalCredits, 15);
  });

  test('history failure does not clear authoritative allowance; retry works',
      () async {
    var fails = true;
    final controller = Get.put(CreditController(
      watchLatestUsage: (_) => const Stream.empty(),
      readAllowance: () async => allowance(31),
      readLedger: (_) async {
        if (fails) throw StateError('offline');
        return [];
      },
    ));
    await pumpEventQueue();
    controller.openUsageHistory();
    await pumpEventQueue();
    expect(controller.ledgerUnavailable.value, isTrue);
    expect(controller.totalCredits, 31);
    fails = false;
    await controller.refreshLedger();
    expect(controller.ledgerUnavailable.value, isFalse);
    expect(controller.isHistoryLoading.value, isFalse);
    controller.closeUsageHistory();
  });

  test('slow history cannot swallow a later post-spend balance refresh',
      () async {
    final history = Completer<List<SaathiUsageEntry>>();
    var reads = 0;
    final controller = Get.put(CreditController(
      watchLatestUsage: (_) => const Stream.empty(),
      readAllowance: () async => allowance(++reads == 1 ? 40 : 30),
      readLedger: (_) => history.future,
    ));
    controller.openUsageHistory();
    await pumpEventQueue();
    await controller.refreshBalance();
    expect(controller.totalCredits, 30);
    history.complete([]);
    controller.closeUsageHistory();
    await pumpEventQueue();
  });

  test('expired responses never grant credits locally', () async {
    var reads = 0;
    final controller = Get.put(CreditController(
        watchLatestUsage: (_) => const Stream.empty(),
        readAllowance: () async {
          reads++;
          return allowance(50,
              resetAt:
                  DateTime.now().toUtc().subtract(const Duration(seconds: 1)));
        }));
    await pumpEventQueue();
    expect(reads, 2);
    expect(controller.balance.value, isNull);
    expect(controller.errorMessage.value, isNotNull);
  });

  for (final recover in [true, false]) {
    testWidgets('midnight failure retries once; recovery=$recover', (tester) async {
      var reads = 0;
      final controller = Get.put(CreditController(
        watchLatestUsage: (_) => const Stream.empty(),
        readAllowance: () async {
          reads++;
          if (reads == 1) {
            return allowance(1,
                resetAt: DateTime.now().toUtc().add(const Duration(seconds: 1)));
          }
          if (reads == 2 || !recover) throw StateError('offline');
          return allowance(50);
        },
      ));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(reads, 2);
      expect(controller.balance.value, isNull);
      await tester.pump(const Duration(seconds: 30));
      expect(reads, 3);
      expect(controller.balance.value?.remaining, recover ? 50 : null);
      await tester.pump(const Duration(minutes: 2));
      expect(reads, 3);
      await Get.delete<CreditController>();
    });
  }

  testWidgets('sign-out cancels pending midnight recovery', (tester) async {
    var reads = 0;
    Get.put(CreditController(
      watchLatestUsage: (_) => const Stream.empty(),
      readAllowance: () async {
        if (++reads == 1) {
          return allowance(1,
              resetAt: DateTime.now().toUtc().add(const Duration(seconds: 1)));
        }
        throw StateError('offline');
      },
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(reads, 2);
    auth.firebaseUser.value = null;
    await tester.pump(const Duration(minutes: 1));
    expect(reads, 2);
    await Get.delete<CreditController>();
  });

  test('server failure clears allowance and explicit retry restores it',
      () async {
    var fails = true;
    final controller = Get.put(CreditController(
        watchLatestUsage: (_) => const Stream.empty(),
        readAllowance: () async {
          if (fails) throw StateError('offline');
          return allowance(12);
        }));
    await pumpEventQueue();
    expect(controller.balance.value, isNull);
    fails = false;
    await controller.refreshBalance();
    expect(controller.totalCredits, 12);
  });
}

class _Auth extends FirebaseController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _User implements User {
  _User(this.uid);
  @override
  final String uid;
  @override
  bool get isAnonymous => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
