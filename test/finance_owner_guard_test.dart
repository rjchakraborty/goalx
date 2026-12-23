import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/adapters/account_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/user_profile_adapter.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/user_profile.dart';
import 'package:goal_x/services/finance_owner_guard.dart';

void main() {
  late Directory directory;
  late Box<Map> stateBox;
  late Box<Map> archiveBox;
  late Box<UserProfile> profileBox;
  late Map<String, Box<Map>> otherBoxes;
  late FinanceOwnerStore store;
  String? authUid;

  FinanceOwnerGuard guard() => FinanceOwnerGuard.forTesting(
        store: store,
        currentAuthUid: () => authUid,
      );

  Future<void> reopenFromDisk() async {
    await Hive.close();
    Hive.init(directory.path);
    stateBox = await Hive.openBox<Map>(HiveBoxNames.financeOwnerState);
    archiveBox = await Hive.openBox<Map>(HiveBoxNames.financeOwnerArchive);
    profileBox = await Hive.openBox<UserProfile>(HiveBoxNames.userProfiles);
    otherBoxes = {};
    for (final name in const [
      HiveBoxNames.savingsGoals,
      HiveBoxNames.accounts,
      HiveBoxNames.transactions,
      HiveBoxNames.conversations,
      HiveBoxNames.ledgerMutations,
      HiveBoxNames.syncOutbox,
      HiveBoxNames.accountBalanceEvents,
      HiveBoxNames.goalOccurrences,
      HiveBoxNames.reviewedActionReceipts,
    ]) {
      otherBoxes[name] = await Hive.openBox<Map>(name);
    }
    store = FinanceOwnerStore(
      stateBox: stateBox,
      archiveBox: archiveBox,
      dataBoxes: [
        for (final entry in otherBoxes.entries)
          FinanceOwnerDataBox.fromBox(entry.key, entry.value),
        FinanceOwnerDataBox.fromBox(HiveBoxNames.userProfiles, profileBox),
      ],
    );
  }

  UserProfile profile(String uid) => UserProfile(
        firebaseUid: uid,
        name: 'Test owner',
        preferredCurrency: 'INR',
        createdAt: DateTime.utc(2026),
      );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('goalx-finance-owner-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(UserProfileAdapter.typeIdValue)) {
      Hive.registerAdapter(UserProfileAdapter());
    }
    if (!Hive.isAdapterRegistered(AccountAdapter.typeIdValue)) {
      Hive.registerAdapter(AccountAdapter());
    }
    await reopenFromDisk();
    authUid = null;
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('uninitialized guard fails closed; matching legacy profile adopts',
      () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    await otherBoxes[HiveBoxNames.accounts]!.put(7, {'uuid': 'account-a'});

    final ownerGuard = guard();
    expect(() => ownerGuard.assertActive(), throwsStateError);
    await ownerGuard.initializeWithResolvedAuth(authUid);

    expect(ownerGuard.isActiveFor('owner-a'), isTrue);
    expect(otherBoxes[HiveBoxNames.accounts]!.get(7)!['uuid'], 'account-a');
    expect(archiveBox.values.where((entry) => entry['version'] == 1), isEmpty);
  });

  test('ambiguous ownerless rows are archived and never shown to new UID',
      () async {
    authUid = 'owner-b';
    await profileBox.put(1, profile('owner-a'));
    await otherBoxes[HiveBoxNames.accounts]!.put(7, {'uuid': 'account-a'});
    await otherBoxes[HiveBoxNames.conversations]!
        .put(8, {'userId': 'owner-a', 'transcript': 'private'});

    final ownerGuard = guard();
    await ownerGuard.initializeWithResolvedAuth(authUid);

    expect(ownerGuard.isActiveFor('owner-b'), isTrue);
    expect(profileBox.isEmpty, isTrue);
    expect(otherBoxes.values.every((box) => box.isEmpty), isTrue);
    expect(
      archiveBox.values
          .where((entry) => entry['version'] == 1)
          .single['ownerUid'],
      isNull,
    );
  });

  test('failed sign-out and same-UID linking retain exact local rows',
      () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    await otherBoxes[HiveBoxNames.accounts]!.put(7, {'uuid': 'account-a'});
    await otherBoxes[HiveBoxNames.syncOutbox]!.put(3, {'uuid': 'pending-a'});
    final ownerGuard = guard();
    await ownerGuard.initializeWithResolvedAuth(authUid);

    await ownerGuard.beginTransition();
    expect(ownerGuard.isTransitioning, isTrue);
    expect(() => ownerGuard.assertOwner('owner-a'), throwsStateError);
    await expectLater(ownerGuard.beginTransition(), throwsStateError);
    await ownerGuard.reconcileAfterAuth('owner-a');

    expect(ownerGuard.isActiveFor('owner-a'), isTrue);
    expect(otherBoxes[HiveBoxNames.accounts]!.get(7)!['uuid'], 'account-a');
    expect(otherBoxes[HiveBoxNames.syncOutbox]!.get(3)!['uuid'], 'pending-a');
    expect(profileBox.get(1)!.firebaseUid, 'owner-a');
  });

  test('guest to existing UID stays separate and old UID restores later',
      () async {
    authUid = 'guest-a';
    await profileBox.put(1, profile('guest-a'));
    await otherBoxes[HiveBoxNames.accounts]!.put(7, {'uuid': 'guest-account'});
    await otherBoxes[HiveBoxNames.conversations]!
        .put(8, {'userId': 'guest-a', 'transcript': 'private'});
    final ownerGuard = guard();
    await ownerGuard.initializeWithResolvedAuth(authUid);

    await ownerGuard.beginTransition();
    authUid = 'existing-b';
    await ownerGuard.reconcileAfterAuth(authUid);
    expect(ownerGuard.isActiveFor('existing-b'), isTrue);
    expect(otherBoxes.values.every((box) => box.isEmpty), isTrue);
    expect(profileBox.isEmpty, isTrue);

    await profileBox.put(2, profile('existing-b'));
    await otherBoxes[HiveBoxNames.accounts]!
        .put(9, {'uuid': 'existing-account'});
    await ownerGuard.beginTransition();
    authUid = 'guest-a';
    await ownerGuard.reconcileAfterAuth(authUid);

    expect(ownerGuard.isActiveFor('guest-a'), isTrue);
    expect(otherBoxes[HiveBoxNames.accounts]!.get(7)!['uuid'], 'guest-account');
    expect(otherBoxes[HiveBoxNames.accounts]!.get(9), isNull);
    expect(
        otherBoxes[HiveBoxNames.conversations]!.get(8)!['userId'], 'guest-a');
    expect(profileBox.get(1)!.firebaseUid, 'guest-a');
    expect(profileBox.get(2), isNull);
  });

  test('restart replays a partial clear from the verified archive', () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    await otherBoxes[HiveBoxNames.accounts]!.put(7, {'uuid': 'account-a'});
    await otherBoxes[HiveBoxNames.transactions]!.put(8, {'uuid': 'tx-a'});
    final first = guard();
    await first.initializeWithResolvedAuth(authUid);
    await first.beginTransition();

    final pending = Map<dynamic, dynamic>.from(stateBox.get('state')!);
    pending['clearStarted'] = true;
    await stateBox.put('state', pending);
    await otherBoxes[HiveBoxNames.accounts]!.clear();
    await reopenFromDisk();
    final restarted = guard();
    await restarted.initializeWithResolvedAuth(authUid);

    expect(restarted.isActiveFor('owner-a'), isTrue);
    expect(otherBoxes[HiveBoxNames.accounts]!.get(7)!['uuid'], 'account-a');
    expect(otherBoxes[HiveBoxNames.transactions]!.get(8)!['uuid'], 'tx-a');
    expect(profileBox.get(1)!.firebaseUid, 'owner-a');
  });

  test('transition waits an existing lease and rejects new work', () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    final ownerGuard = guard();
    await ownerGuard.initializeWithResolvedAuth(authUid);
    final started = Completer<void>();
    final release = Completer<void>();
    final oldWork = ownerGuard.runOwned('owner-a', () async {
      started.complete();
      await release.future;
      expect(ownerGuard.mutationOwnerUid, 'owner-a');
      await ownerGuard.runActive(() async {
        ownerGuard.assertActive();
        ownerGuard.assertOwner('owner-a');
        return otherBoxes[HiveBoxNames.accounts]!
            .put(4, {'uuid': 'settled-before-archive'});
      });
    });
    await started.future;
    final transitioning = ownerGuard.beginTransition();
    await Future<void>.delayed(Duration.zero);
    expect(ownerGuard.isTransitioning, isTrue);
    await expectLater(
      ownerGuard.runOwned('owner-a', () async {}),
      throwsStateError,
    );
    release.complete();
    await oldWork;
    await transitioning;
    expect(otherBoxes[HiveBoxNames.accounts]!.get(4)!['uuid'],
        'settled-before-archive');
    await ownerGuard.reconcileAfterAuth('owner-a');
    expect(ownerGuard.isActiveFor('owner-a'), isTrue);
  });

  test('sign-out final sync sees settled writes while new work is fenced',
      () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    final ownerGuard = guard();
    await ownerGuard.initializeWithResolvedAuth(authUid);
    final started = Completer<void>();
    final release = Completer<void>();
    final pendingWrite = ownerGuard.runOwned('owner-a', () async {
      started.complete();
      await release.future;
      await otherBoxes[HiveBoxNames.accounts]!
          .put(4, {'uuid': 'settled-account'});
      await otherBoxes[HiveBoxNames.syncOutbox]!
          .put(5, {'uuid': 'settled-account'});
    });
    await started.future;

    var finalSyncSawSettledWrite = false;
    final transition = ownerGuard.beginTransition(beforeArchive: () async {
      finalSyncSawSettledWrite =
          otherBoxes[HiveBoxNames.accounts]!.get(4)?['uuid'] ==
                  'settled-account' &&
              otherBoxes[HiveBoxNames.syncOutbox]!.get(5)?['uuid'] ==
                  'settled-account';
      await ownerGuard.runOwned('owner-a', () async {
        await otherBoxes[HiveBoxNames.syncOutbox]!.delete(5);
      });
    });
    await Future<void>.delayed(Duration.zero);
    await expectLater(
      ownerGuard.runActive(() async {}),
      throwsStateError,
    );
    expect(() => ownerGuard.mutationOwnerUid, throwsStateError);
    release.complete();
    await pendingWrite;
    await transition;
    expect(finalSyncSawSettledWrite, isTrue);

    authUid = null;
    await ownerGuard.reconcileAfterAuth(null);
    expect(otherBoxes[HiveBoxNames.accounts]!.isEmpty, isTrue);
    await ownerGuard.beginTransition();
    authUid = 'owner-a';
    await ownerGuard.reconcileAfterAuth('owner-a');
    expect(
        otherBoxes[HiveBoxNames.accounts]!.get(4)!['uuid'], 'settled-account');
    expect(otherBoxes[HiveBoxNames.syncOutbox]!.isEmpty, isTrue);
  });

  test('external transaction retries retain only the admitted closing lease',
      () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    final ownerGuard = guard();
    await ownerGuard.initializeWithResolvedAuth(authUid);
    late Future<void> Function(int) retry;
    final heldDataset = Object();
    final datasetKey = Object();
    await ownerGuard.beginTransition(beforeArchive: () async {
      await runZoned(() async {
        retry = Zone.current.bindUnaryCallback((int attempt) async {
          ownerGuard.assertOwner('owner-a');
          expect(Zone.current[datasetKey], same(heldDataset));
          await ownerGuard.runFinancialOwned('owner-a', () async {
            await otherBoxes[HiveBoxNames.accounts]!
                .put(4, {'uuid': 'same-account', 'attempt': attempt});
          });
        });
        // A platform/JavaScript callback without binding cannot borrow the
        // final-sync lease. New operations remain fenced while closing.
        expect(() => Zone.root.run(() => ownerGuard.assertOwner('owner-a')),
            throwsStateError);
        await Zone.root.run(() => retry(1));
        await Zone.root.run(() => retry(2));
      }, zoneValues: {datasetKey: heldDataset});
    });
    await expectLater(Zone.root.run(() => retry(3)), throwsStateError);
    authUid = null;
    await ownerGuard.reconcileAfterAuth(null);
    expect(otherBoxes[HiveBoxNames.accounts]!.isEmpty, isTrue);
    await expectLater(Zone.root.run(() => retry(4)), throwsStateError);
    await ownerGuard.beginTransition();
    authUid = 'owner-a';
    await ownerGuard.reconcileAfterAuth(authUid);
    expect(otherBoxes[HiveBoxNames.accounts]!.get(4),
        {'uuid': 'same-account', 'attempt': 2});
  });

  test(
      'financial work serializes, nested work reenters and detached work waits',
      () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    final ownerGuard = guard();
    await ownerGuard.initializeWithResolvedAuth(authUid);
    final started = Completer<void>();
    final release = Completer<void>();
    final order = <String>[];
    late Future<void> detached;
    final first = ownerGuard.runFinancial(() async {
      order.add('first');
      await ownerGuard.runFinancial(() async => order.add('nested'));
      detached = ownerGuard.detachedFinancial(
          () => ownerGuard.runFinancial(() async => order.add('detached')));
      started.complete();
      await release.future;
      order.add('first-end');
    });
    await started.future;
    final second = ownerGuard.runFinancial(() async => order.add('second'));
    await Future<void>.delayed(Duration.zero);
    expect(order, ['first', 'nested']);
    release.complete();
    await first;
    await detached;
    await second;
    expect(order, ['first', 'nested', 'first-end', 'detached', 'second']);
  });

  test('failed final sync restores active owner without deleting rows',
      () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    await otherBoxes[HiveBoxNames.accounts]!
        .put(4, {'uuid': 'unsynced-account'});
    final ownerGuard = guard();
    await ownerGuard.initializeWithResolvedAuth(authUid);

    await expectLater(
      ownerGuard.beginTransition(beforeArchive: () async {
        await ownerGuard.runOwned('owner-a', () async {});
        throw StateError('cloud unavailable');
      }),
      throwsStateError,
    );
    expect(ownerGuard.isActiveFor('owner-a'), isTrue);
    expect(
        otherBoxes[HiveBoxNames.accounts]!.get(4)!['uuid'], 'unsynced-account');
    await ownerGuard.runActive(() async {
      await otherBoxes[HiveBoxNames.syncOutbox]!.put(5, {'uuid': 'retry'});
    });
    expect(otherBoxes[HiveBoxNames.syncOutbox]!.get(5)!['uuid'], 'retry');
  });

  test('pre-receipt archive restores finance and starts with no receipts',
      () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    await otherBoxes[HiveBoxNames.accounts]!.put(3, {'uuid': 'legacy-account'});
    store = FinanceOwnerStore(
      stateBox: stateBox,
      archiveBox: archiveBox,
      dataBoxes: store.dataBoxes
          .where((box) => box.name != HiveBoxNames.reviewedActionReceipts)
          .toList(),
    );
    final legacyGuard = guard();
    await legacyGuard.initializeWithResolvedAuth(authUid);
    await legacyGuard.beginTransition();
    authUid = null;
    await legacyGuard.reconcileAfterAuth(null);
    await reopenFromDisk();
    authUid = 'owner-a';
    await guard().initializeWithResolvedAuth(authUid);
    expect(
        otherBoxes[HiveBoxNames.accounts]!.get(3)!['uuid'], 'legacy-account');
    expect(otherBoxes[HiveBoxNames.reviewedActionReceipts]!.isEmpty, isTrue);
  });

  test('missing finance box in legacy archive remains quarantined', () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    await otherBoxes[HiveBoxNames.accounts]!.put(3, {'uuid': 'legacy-account'});
    store = FinanceOwnerStore(
      stateBox: stateBox,
      archiveBox: archiveBox,
      dataBoxes: store.dataBoxes
          .where((box) => box.name != HiveBoxNames.reviewedActionReceipts)
          .toList(),
    );
    final legacyGuard = guard();
    await legacyGuard.initializeWithResolvedAuth(authUid);
    await legacyGuard.beginTransition();
    authUid = null;
    await legacyGuard.reconcileAfterAuth(null);
    final snapshotId = archiveBox.get('owner:owner-a')!['snapshotId'];
    final manifestKey = '$snapshotId:manifest';
    final manifest = Map<String, dynamic>.from(archiveBox.get(manifestKey)!);
    manifest['counts'] = Map.from(manifest['counts'] as Map)
      ..remove(HiveBoxNames.transactions);
    manifest['hashes'] = Map.from(manifest['hashes'] as Map)
      ..remove(HiveBoxNames.transactions);
    await archiveBox.put(manifestKey, manifest);
    await reopenFromDisk();
    authUid = 'owner-a';
    final restarted = guard();
    await expectLater(
        restarted.initializeWithResolvedAuth(authUid), throwsStateError);
    expect(restarted.isActiveFor('owner-a'), isFalse);
    expect(otherBoxes[HiveBoxNames.accounts]!.isEmpty, isTrue);
    expect(archiveBox.get('$snapshotId:${HiveBoxNames.accounts}'), isNotNull);
  });

  test('confirmed deletion discards every archive of deleted owner', () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    final ownerGuard = guard();
    await ownerGuard.initializeWithResolvedAuth(authUid);
    await ownerGuard.beginTransition();
    authUid = null;
    await ownerGuard.reconcileAfterAuth(null);
    expect(
        archiveBox.values.where((entry) => entry['version'] == 1), isNotEmpty);

    await ownerGuard.discardArchivedOwner('owner-a');
    expect(archiveBox.values.where((entry) => entry['version'] == 1), isEmpty);
    expect(archiveBox.get('owner:owner-a'), isNull);
    expect(otherBoxes.values.every((box) => box.isEmpty), isTrue);
    expect(profileBox.isEmpty, isTrue);
  });

  test('cancelled transitions leave no redundant owner archives', () async {
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    await otherBoxes[HiveBoxNames.accounts]!.put(3, {'uuid': 'account-a'});
    final ownerGuard = guard();
    await ownerGuard.initializeWithResolvedAuth(authUid);

    for (var attempt = 0; attempt < 3; attempt++) {
      await ownerGuard.beginTransition();
      await ownerGuard.reconcileAfterAuth('owner-a');
    }
    expect(ownerGuard.archiveCleanupPending, isFalse);
    expect(archiveBox.values.where((entry) => entry['version'] == 1), isEmpty);

    await ownerGuard.beginTransition();
    authUid = null;
    await ownerGuard.reconcileAfterAuth(null);
    expect(archiveBox.values.where((entry) => entry['version'] == 1),
        hasLength(1));
    expect(otherBoxes[HiveBoxNames.accounts]!.isEmpty, isTrue);
  });

  test(
      'typed account archive retains persisted balance and identity after disk restart',
      () async {
    const typedBoxName = 'task39_typed_accounts';
    var typedBox = await Hive.openBox<Account>(typedBoxName);
    final account = Account(
      name: 'Term deposit',
      accountType: AccountType.fixedDeposit.name,
      currentBalance: 12500.75,
      interestRate: 7.25,
      penalty: 1.5,
      lockingPeriod: 18,
      maturityDate: DateTime.utc(2028, 3, 1),
    )..id = 42;
    await typedBox.put(42, account);
    authUid = 'owner-a';
    await profileBox.put(1, profile('owner-a'));
    store = FinanceOwnerStore(
      stateBox: stateBox,
      archiveBox: archiveBox,
      dataBoxes: [
        ...store.dataBoxes,
        FinanceOwnerDataBox.fromBox(typedBoxName, typedBox),
      ],
    );
    final first = guard();
    await first.initializeWithResolvedAuth(authUid);
    await first.beginTransition();
    authUid = null;
    await first.reconcileAfterAuth(null);
    expect(typedBox.isEmpty, isTrue);

    await reopenFromDisk();
    typedBox = await Hive.openBox<Account>(typedBoxName);
    store = FinanceOwnerStore(
      stateBox: stateBox,
      archiveBox: archiveBox,
      dataBoxes: [
        ...store.dataBoxes,
        FinanceOwnerDataBox.fromBox(typedBoxName, typedBox),
      ],
    );
    authUid = 'owner-a';
    final restarted = guard();
    await restarted.initializeWithResolvedAuth(authUid);

    final restored = typedBox.get(42)!;
    expect(restored.id, 42);
    expect(restored.currentBalance, 12500.75);
    expect(restored.name, 'Term deposit');
    expect(restored.accountType, AccountType.fixedDeposit.name);
    // AccountAdapter preserves persisted yield and maturity metadata across restarts.
    expect(restored.interestRate, 7.25);
    expect(restored.penalty, 1.5);
    expect(restored.lockingPeriod, 18);
    expect(restored.maturityDate, DateTime.utc(2028, 3, 1));
  });
}
