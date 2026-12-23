import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/adapters/user_profile_adapter.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/models/user_profile.dart';
import 'package:goal_x/services/finance_owner_guard.dart';

// Real-Hive boundary checks. These do not establish Firebase provider success.
void main() {
  late Directory directory;
  late Box<Map> state;
  late Box<Map> archives;
  late Box<UserProfile> profiles;
  late Map<String, Box<Map>> boxes;
  late FinanceOwnerStore store;
  late FinanceOwnerGuard guard;
  String? sdkUid;
  late String originalProfileUuid;

  FinanceOwnerGuard newGuard() =>
      FinanceOwnerGuard.forTesting(store: store, currentAuthUid: () => sdkUid);

  Future<void> expectOriginalRows() async {
    for (final box in boxes.values) {
      expect(box.toMap(), {
        7: {
          'owner': 'owner-a',
          'amount': 37,
          'nested': [10, 20]
        }
      });
    }
    expect(profiles.length, 1);
    expect(profiles.get(3)!.firebaseUid, 'owner-a');
    expect(profiles.get(3)!.uuid, originalProfileUuid);
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('owner-auth-recovery-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(UserProfileAdapter.typeIdValue)) {
      Hive.registerAdapter(UserProfileAdapter());
    }
    state = await Hive.openBox<Map>(HiveBoxNames.financeOwnerState);
    archives = await Hive.openBox<Map>(HiveBoxNames.financeOwnerArchive);
    profiles = await Hive.openBox<UserProfile>(HiveBoxNames.userProfiles);
    boxes = {};
    for (final name in [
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
      boxes[name] = await Hive.openBox<Map>(name);
    }
    store =
        FinanceOwnerStore(stateBox: state, archiveBox: archives, dataBoxes: [
      for (final entry in boxes.entries)
        FinanceOwnerDataBox.fromBox(entry.key, entry.value),
      FinanceOwnerDataBox.fromBox(HiveBoxNames.userProfiles, profiles),
    ]);
    sdkUid = 'owner-a';
    guard = newGuard();
    await guard.initializeWithResolvedAuth(sdkUid);
    final profile = UserProfile(
        firebaseUid: 'owner-a',
        name: 'Stored owner',
        preferredCurrency: 'INR',
        createdAt: DateTime.utc(2026));
    originalProfileUuid = profile.uuid;
    await profiles.put(3, profile);
    for (final box in boxes.values) {
      await box.put(7, {
        'owner': 'owner-a',
        'amount': 37,
        'nested': [10, 20]
      });
    }
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('lost SDK identity remains closed without explicit sign-in recovery',
      () async {
    sdkUid = null;
    expect(guard.hasStoredOwner, isTrue);
    await expectLater(guard.beginTransition(), throwsStateError);
    expect(() => guard.assertOwner('owner-a'), throwsStateError);
    expect(archives.isEmpty, isTrue);
    await expectOriginalRows();
  });

  test('explicit recovery archives before the same owner can return', () async {
    sdkUid = null;
    await guard.beginTransition(allowSignedOutRecovery: true);
    expect(guard.isTransitioning, isTrue);
    expect(archives.isNotEmpty, isTrue);
    expect(() => guard.assertOwner('owner-a'), throwsStateError);
    await expectOriginalRows();
    sdkUid = 'owner-a';
    await guard.reconcileAfterAuth(sdkUid);
    expect(guard.isActiveFor('owner-a'), isTrue);
    await expectOriginalRows();
  });

  test('a different authenticated owner receives none of the old rows',
      () async {
    sdkUid = null;
    await guard.beginTransition(allowSignedOutRecovery: true);
    sdkUid = 'owner-b';
    await guard.reconcileAfterAuth(sdkUid);
    expect(guard.isActiveFor('owner-b'), isTrue);
    expect(boxes.values.every((box) => box.isEmpty), isTrue);
    expect(profiles.isEmpty, isTrue);
    expect(archives.values.any((row) => row['ownerUid'] == 'owner-a'), isTrue);
  });

  test('failed credentials keep signed-out data empty and retain recovery',
      () async {
    sdkUid = null;
    await guard.beginTransition(allowSignedOutRecovery: true);
    await guard.reconcileAfterAuth(null);
    expect(boxes.values.every((box) => box.isEmpty), isTrue);
    expect(profiles.isEmpty, isTrue);
    await guard.beginTransition();
    sdkUid = 'owner-a';
    await guard.reconcileAfterAuth(sdkUid);
    await expectOriginalRows();
  });

  test('admitted work drains before recovery archives and new work is denied',
      () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final work = guard.runOwned('owner-a', () async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    sdkUid = null;
    final recovery = guard.beginTransition(allowSignedOutRecovery: true);
    await Future<void>.delayed(Duration.zero);
    expect(guard.isTransitioning, isTrue);
    expect(archives.isEmpty, isTrue);
    await expectLater(guard.runOwned('owner-a', () async {}), throwsStateError);
    release.complete();
    await work;
    await recovery;
    sdkUid = 'owner-a';
    await guard.reconcileAfterAuth(sdkUid);
    await expectOriginalRows();
  });

  test('a new SDK identity during lease drain aborts before archiving',
      () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final work = guard.runOwned('owner-a', () async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    sdkUid = null;
    final recovery = guard.beginTransition(allowSignedOutRecovery: true);
    final rejected = expectLater(recovery, throwsStateError);
    await Future<void>.delayed(Duration.zero);
    sdkUid = 'owner-b';
    release.complete();
    await work;
    await rejected;
    expect(archives.isEmpty, isTrue);
    await expectOriginalRows();
  });

  test('non-null mismatched SDK identity is never granted recovery', () async {
    sdkUid = 'owner-b';
    await expectLater(
        guard.beginTransition(allowSignedOutRecovery: true), throwsStateError);
    expect(archives.isEmpty, isTrue);
    await expectOriginalRows();
  });

  test('recovery cannot run an upload hook without the old credential',
      () async {
    sdkUid = null;
    var invoked = false;
    await expectLater(
        guard.beginTransition(
            allowSignedOutRecovery: true,
            beforeArchive: () async {
              invoked = true;
            }),
        throwsStateError);
    expect(invoked, isFalse);
    expect(archives.isEmpty, isTrue);
    await expectOriginalRows();
  });

  test('an unknown pending deletion marker prevents signed-out recovery',
      () async {
    await state.put('deletionRequest', {'unrecognized': true});
    sdkUid = null;
    await expectLater(
        guard.beginTransition(allowSignedOutRecovery: true), throwsStateError);
    expect(archives.isEmpty, isTrue);
    expect(state.get('deletionRequest'), {'unrecognized': true});
    await expectOriginalRows();
  });

  test('restart after archiving does not expose old rows while signed out',
      () async {
    sdkUid = null;
    await guard.beginTransition(allowSignedOutRecovery: true);
    final restarted = newGuard();
    await restarted.initializeWithResolvedAuth(null);
    expect(restarted.hasStoredOwner, isFalse);
    expect(boxes.values.every((box) => box.isEmpty), isTrue);
    expect(profiles.isEmpty, isTrue);
    await restarted.beginTransition();
    sdkUid = 'owner-a';
    await restarted.reconcileAfterAuth(sdkUid);
    expect(restarted.hasStoredOwner, isTrue);
    await expectOriginalRows();
  });
}
