import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/data/local/hive/adapters/savings_goal_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/user_profile_adapter.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/user_profile.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:hive/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory root;
  late Directory hiveDirectory;
  late Box<Map> state;
  late Box<Map> archive;
  late Box<UserProfile> profiles;
  late Box<SavingsGoal> goals;
  late Map<String, Box<Map>> others;
  late FinanceOwnerStore store;
  late FinanceOwnerGuard guard;
  String? authUid;
  var sequence = 0;

  Future<void> open() async {
    Hive.init(hiveDirectory.path);
    state = await Hive.openBox<Map>(HiveBoxNames.financeOwnerState);
    archive = await Hive.openBox<Map>(HiveBoxNames.financeOwnerArchive);
    profiles = await Hive.openBox<UserProfile>(HiveBoxNames.userProfiles);
    goals = await Hive.openBox<SavingsGoal>(HiveBoxNames.savingsGoals);
    others = {};
    for (final name in const [
      HiveBoxNames.accounts,
      HiveBoxNames.transactions,
      HiveBoxNames.conversations,
      HiveBoxNames.ledgerMutations,
      HiveBoxNames.syncOutbox,
      HiveBoxNames.accountBalanceEvents,
      HiveBoxNames.goalOccurrences,
      HiveBoxNames.reviewedActionReceipts,
    ]) {
      others[name] = await Hive.openBox<Map>(name);
    }
    store = FinanceOwnerStore(stateBox: state, archiveBox: archive, dataBoxes: [
      FinanceOwnerDataBox.fromBox(HiveBoxNames.savingsGoals, goals),
      FinanceOwnerDataBox.fromBox(HiveBoxNames.userProfiles, profiles),
      for (final entry in others.entries)
        FinanceOwnerDataBox.fromBox(entry.key, entry.value),
    ]);
    guard = FinanceOwnerGuard.forTesting(
        store: store, currentAuthUid: () => authUid);
  }

  Future<void> reopen() async {
    await Hive.close();
    await open();
  }

  Future<void> seedOwner(String uid, List<String> uuids,
      {bool pending = false}) async {
    await profiles.put(
        7,
        UserProfile(
            firebaseUid: uid,
            name: 'Stored owner',
            preferredCurrency: 'USD',
            createdAt: DateTime.utc(2026),
            updatedAt: DateTime.utc(2026)));
    for (var i = 0; i < uuids.length; i++) {
      final goal = SavingsGoal(
          uuid: uuids[i],
          title: uuids[i],
          type: 'custom',
          targetAmount: 100,
          targetDate: DateTime.utc(2027),
          priority: 'high',
          created_at: DateTime.utc(2026),
          updated_at: DateTime.utc(2026));
      goal.id = i + 11;
      if (uuids[i] == 'archived-a') {
        goal.archived = true;
        goal.deletedAt = DateTime.utc(2026, 2);
      }
      await goals.put(goal.id, goal);
    }
    await others[HiveBoxNames.accounts]!
        .put(23, {'uuid': 'account-$uid', 'balance': 148.25, 'localId': 23});
    if (pending) {
      await others[HiveBoxNames.ledgerMutations]!
          .put('journal', {'owner': uid, 'amount': 2.345, 'complete': false});
      await others[HiveBoxNames.syncOutbox]!
          .put('outbox', {'owner': uid, 'uuid': 'pending-$uid'});
      await others[HiveBoxNames.reviewedActionReceipts]!
          .put('receipt', {'owner': uid, 'reviewed': true});
    }
  }

  Future<void> switchTo(String? uid) async {
    await guard.beginTransition();
    authUid = uid;
    await guard.reconcileAfterAuth(uid);
  }

  Future<void> accept() async {
    await guard.beginTransition();
    await guard.markDeletionAccepted('owner-a');
    expect(guard.acceptedDeletionUid, 'owner-a');
    expect(guard.deletionBlockedFor('owner-a'), isTrue);
    expect(guard.isActiveFor('owner-a'), isFalse);
  }

  Future<void> filesExclude(Iterable<String> uuids) async {
    for (final suffix in ['gs', 'bak']) {
      final values = jsonDecode(
          await File('${root.path}/GetStorage.$suffix').readAsString()) as Map;
      for (final uuid in uuids) {
        expect(values.containsKey('goal_milestone_$uuid'), isFalse);
      }
      expect(values['theme_mode'], 'dark');
      expect(values['goal_milestone_unrelated'], 75);
    }
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('goalx-deleted-owner-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (_) async => root.path);
    await GetStorage.init();
    if (!Hive.isAdapterRegistered(SavingsGoalAdapter.typeIdValue)) {
      Hive.registerAdapter(SavingsGoalAdapter());
    }
    if (!Hive.isAdapterRegistered(UserProfileAdapter.typeIdValue)) {
      Hive.registerAdapter(UserProfileAdapter());
    }
  });

  setUp(() async {
    await GetStorage().erase();
    await StorageManager().writeData('theme_mode', 'dark');
    await StorageManager().writeData('goal_milestone_unrelated', 75);
    hiveDirectory = await Directory('${root.path}/hive-${sequence++}').create();
    authUid = 'owner-a';
    await open();
    await seedOwner('owner-a', ['a-only', 'archived-a']);
    await guard.initializeWithResolvedAuth(authUid);
    await StorageManager().writeData('goal_milestone_a-only', 25);
    await StorageManager().writeData('goal_milestone_archived-a', 50);
  });

  tearDown(() async {
    await Hive.close();
    await hiveDirectory.delete(recursive: true);
    await GetStorage().erase();
  });

  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, null);
    await root.delete(recursive: true);
  });

  test(
      'accepted sign-out clears exact keys durably and restart cannot republish',
      () async {
    await accept();
    authUid = null;
    await guard.reconcileAfterAuth(null);
    await filesExclude(['a-only', 'archived-a']);
    expect(profiles.isEmpty && goals.isEmpty, isTrue);
    expect(archive.isEmpty, isTrue);
    expect(guard.hasPendingAcceptedDeletion, isFalse);
    expect(guard.deletionBlockedFor('owner-a'), isTrue);
    authUid = 'owner-a';
    await guard.resumeAcceptedDeletionCleanup(
        signOutAcceptedOwner: (expected) async {
      expect(expected, 'owner-a');
      authUid = null;
    });
    expect(guard.hasPendingAcceptedDeletion, isFalse);
    final completed = _stable(state.toMap());
    await reopen();
    await guard.initializeWithResolvedAuth(null);
    expect(_stable(state.toMap()), completed);
    authUid = 'owner-a';
    await reopen();
    await expectLater(
        guard.initializeWithResolvedAuth(authUid,
            signOutAcceptedOwner: (expected) async {
          expect(expected, 'owner-a');
          throw StateError('Sign-out failed');
        }),
        throwsStateError);
    expect(guard.isActiveFor('owner-a'), isFalse);
    await guard.initializeWithResolvedAuth(authUid,
        signOutAcceptedOwner: (expected) async {
      expect(authUid, expected);
      authUid = null;
    });
    expect(guard.deletionBlockedFor('owner-a'), isTrue);
    expect(guard.hasPendingAcceptedDeletion, isFalse);
  });

  test(
      'sign-out failure retains accepted fence and retry never needs a request',
      () async {
    await accept();
    await expectLater(guard.reconcileAfterAuth('owner-a'), throwsStateError);
    await reopen();
    await expectLater(
        guard.initializeWithResolvedAuth(authUid,
            signOutAcceptedOwner: (_) async =>
                throw StateError('Sign-out failed')),
        throwsStateError);
    expect(guard.acceptedDeletionUid, 'owner-a');
    expect(guard.isActiveFor('owner-a'), isFalse);
    await guard.resumeAcceptedDeletionCleanup(
        signOutAcceptedOwner: (expected) async {
      expect(authUid, expected);
      authUid = null;
    });
    await filesExclude(['a-only', 'archived-a']);
    expect(guard.hasPendingAcceptedDeletion, isFalse);
  });

  test('accepted deletion erases only its cloud dataset marker durably',
      () async {
    await state.put('cloudDataset:owner-a', {
      'generation': 'deleted-generation',
      'archiveId': 'deleted-archive',
    });
    final peerMarker = {
      'generation': 'peer-generation',
      'archiveId': 'peer-archive'
    };
    await state.put('cloudDataset:owner-b', peerMarker);
    await accept();
    authUid = null;
    await guard.reconcileAfterAuth(null);
    expect(state.get('cloudDataset:owner-a'), isNull);
    expect(state.get('cloudDataset:owner-b'), peerMarker);
    final tombstoneKey = state.keys
        .where((key) => key.toString().startsWith('deletedOwner:'))
        .single;
    final tombstone = Map.from(state.get(tombstoneKey)!);
    expect(tombstone, {'version': 1, 'ambiguousMarkersPreserved': 0});
    expect(guard.deletionBlockedFor('owner-a'), isTrue);
    await reopen();
    await guard.initializeWithResolvedAuth(null);
    expect(state.get('cloudDataset:owner-a'), isNull);
    expect(state.get('cloudDataset:owner-b'), peerMarker);
    expect(state.get(tombstoneKey), tombstone);
    expect(guard.deletionBlockedFor('owner-a'), isTrue);
  });

  test(
      'ordinary sign-out retains dataset markers; confirmed discard removes only selected owner',
      () async {
    final marker = {'generation': 'old', 'archiveId': 'archive'};
    await state.put('cloudDataset:owner-a', marker);
    await state.put('cloudDataset:owner-b', marker);
    await switchTo(null);
    expect(state.get('cloudDataset:owner-a'), marker);
    expect(state.get('cloudDataset:owner-b'), marker);
    await guard.discardArchivedOwner('owner-a');
    expect(state.get('cloudDataset:owner-a'), isNull);
    expect(state.get('cloudDataset:owner-b'), marker);
    await reopen();
    await guard.initializeWithResolvedAuth(null);
    expect(state.get('cloudDataset:owner-a'), isNull);
    expect(state.get('cloudDataset:owner-b'), marker);
  });

  test('uncompleted accepted deletion retains dataset metadata for recovery',
      () async {
    final marker = {'generation': 'old', 'archiveId': 'archive'};
    await state.put('cloudDataset:owner-a', marker);
    await accept();
    await expectLater(guard.reconcileAfterAuth('owner-a'), throwsStateError);
    expect(state.get('cloudDataset:owner-a'), marker);
    expect(guard.hasPendingAcceptedDeletion, isTrue);
    expect(guard.deletionBlockedFor('owner-a'), isTrue);
  });

  test('failed accepted intent persistence still fences same owner in memory',
      () async {
    await guard.beginTransition();
    await state.close();
    await expectLater(
        guard.markDeletionAccepted('owner-a'), throwsA(isA<HiveError>()));
    expect(guard.acceptedDeletionUid, 'owner-a');
    expect(guard.hasPendingAcceptedDeletion, isTrue);
    expect(guard.isActiveFor('owner-a'), isFalse);
    await expectLater(guard.reconcileAfterAuth('owner-a'), throwsStateError);
  });

  test('runtime sign-out recovery failure releases existing settled waiters',
      () async {
    await accept();
    final started = Completer<void>();
    final release = Completer<void>();
    final retry =
        guard.resumeAcceptedDeletionCleanup(signOutAcceptedOwner: (_) async {
      started.complete();
      await release.future;
      throw StateError('Sign-out failed');
    });
    final retryFailure = expectLater(retry, throwsStateError);
    await started.future.timeout(const Duration(seconds: 1));
    final waiter = expectLater(
        guard.waitUntilSettled().timeout(const Duration(seconds: 1)),
        throwsStateError);
    release.complete();
    await retryFailure;
    await waiter;
    await expectLater(guard.waitUntilSettled(), throwsStateError);
  });

  test('failed backup write preserves intent/source and close-reopen retries',
      () async {
    await accept();
    authUid = null;
    final backup = File('${root.path}/GetStorage.bak');
    await backup.delete();
    final blocked = await Directory(backup.path).create();
    try {
      await expectLater(
          guard.reconcileAfterAuth(null), throwsA(isA<FileSystemException>()));
      expect(guard.hasPendingAcceptedDeletion, isTrue);
      expect(state.get('state')!['phase'], 'switching');
      expect(
          archive.values.where((v) => v['ownerUid'] == 'owner-a'), isNotEmpty);
    } finally {
      await blocked.delete();
    }
    await reopen();
    await guard.initializeWithResolvedAuth(null);
    await filesExclude(['a-only', 'archived-a']);
    expect(guard.hasPendingAcceptedDeletion, isFalse);
  });

  test(
      'active disk state plus partial archive purge replays without source manifest',
      () async {
    await accept();
    final intent = Map.from(state.get('acceptedDeletion')!);
    final ids = List<String>.from(intent['snapshotIds'] as List);
    authUid = null;
    // Persist the exact interrupted boundary: replacement boxes and active
    // state committed, but the captured source purge only partly reached disk.
    for (final box in store.dataBoxes) {
      await box.clear();
    }
    await state.put('state', {
      'phase': 'active',
      'ownerUid': null,
      'snapshotId': null,
      'clearStarted': false,
    });
    await state.flush();
    await archive.delete('${ids.single}:manifest');
    await archive.delete('${ids.single}:${HiveBoxNames.accounts}');
    await archive.flush();
    await reopen();
    await guard.initializeWithResolvedAuth(null);
    expect(archive.isEmpty, isTrue);
    expect(guard.hasPendingAcceptedDeletion, isFalse);
    expect(guard.deletionBlockedFor('owner-a'), isTrue);
    await filesExclude(['a-only', 'archived-a']);
  });

  test('other owner pending rows and unknown UUID collisions are preserved',
      () async {
    await goals.put(99, _goal('shared'));
    await StorageManager().writeData('goal_milestone_shared', 25);
    await switchTo('owner-b');
    await seedOwner('owner-b', ['b-only', 'shared'], pending: true);
    await switchTo('owner-a');
    final bId = archive.get('owner:owner-b')!['snapshotId'] as String;
    const unknownId = '00000000000000000000000000000001';
    for (final name in store.dataBoxes.map((box) => box.name)) {
      await archive.put(
          '$unknownId:$name', Map.from(archive.get('$bId:$name')!));
    }
    await archive.put('$unknownId:manifest',
        Map.from(archive.get('$bId:manifest')!)..['ownerUid'] = null);
    await archive.flush();
    final unrelated = _stable(archive.toMap());
    await accept();
    authUid = null;
    await guard.reconcileAfterAuth(null);
    expect(_stable(archive.toMap()), unrelated);
    expect(GetStorage().read<int>('goal_milestone_shared'), 25);
    await filesExclude(['a-only', 'archived-a']);
    final tombstone = state.values
        .singleWhere((v) => v.containsKey('ambiguousMarkersPreserved'));
    expect(tombstone['ambiguousMarkersPreserved'], 1);
    await reopen();
    await guard.initializeWithResolvedAuth(null);
    expect(_stable(archive.toMap()), unrelated);
    await switchTo('owner-b');
    expect(
        others[HiveBoxNames.ledgerMutations]!.get('journal')!['amount'], 2.345);
    expect(others[HiveBoxNames.syncOutbox]!.get('outbox')!['uuid'],
        'pending-owner-b');
    expect(
        others[HiveBoxNames.reviewedActionReceipts]!
            .get('receipt')!['reviewed'],
        isTrue);
  });

  for (final committedOwner in <String?>[null, 'owner-b']) {
    test(
        'committed $committedOwner with pending deletion recovers under different Auth',
        () async {
      await switchTo('owner-b');
      await seedOwner('owner-b', ['b-only'], pending: true);
      await switchTo('owner-c');
      await seedOwner('owner-c', ['c-only'], pending: true);
      await switchTo('owner-a');
      await accept();
      final intent = state.get('acceptedDeletion')!;
      final source = intent['sourceSnapshotId'] as String;
      final bId = archive.get('owner:owner-b')!['snapshotId'] as String;
      final bRows = {
        for (final key in archive.keys)
          if (key is String && key.startsWith('$bId:'))
            key: Map.from(archive.get(key)!)
      };
      for (final box in store.dataBoxes) {
        await box.clear();
        if (committedOwner != null) {
          final rows = (archive.get('$bId:${box.name}')!['rows'] as List)
              .map((row) => Map<String, dynamic>.from(row as Map))
              .toList();
          await box.restore(rows);
        }
      }
      await state.put('state', {
        'phase': 'active',
        'ownerUid': committedOwner,
        'snapshotId': null,
        'clearStarted': false,
      });
      await state.flush();
      await archive.delete('$source:manifest');
      await archive.flush();
      authUid = committedOwner == null ? 'owner-b' : 'owner-c';
      await reopen();
      await guard.initializeWithResolvedAuth(authUid);
      expect(guard.isActiveFor(authUid!), isTrue);
      expect(guard.hasPendingAcceptedDeletion, isFalse);
      expect(guard.deletionBlockedFor('owner-a'), isTrue);
      expect(others[HiveBoxNames.syncOutbox]!.get('outbox')!['uuid'],
          'pending-$authUid');
      expect(_stable({for (final key in bRows.keys) key: archive.get(key)}),
          _stable(bRows));
      if (committedOwner != null) {
        final latestB = archive.get('owner:owner-b')!['snapshotId'] as String;
        expect(
            _stable(
                archive.get('$latestB:${HiveBoxNames.syncOutbox}')!['rows']),
            _stable([
              {
                'key': 'outbox',
                'value': {'owner': 'owner-b', 'uuid': 'pending-owner-b'}
              }
            ]));
      }
      await filesExclude(['a-only', 'archived-a']);
    });
  }

  test('acceptance after external Auth change never signs out the new owner',
      () async {
    await switchTo('owner-b');
    await seedOwner('owner-b', ['b-only'], pending: true);
    await switchTo('owner-a');
    await guard.beginTransition();
    authUid = 'owner-b';
    await guard.markDeletionAccepted('owner-a');
    await reopen();
    var signOutCalls = 0;
    await guard.initializeWithResolvedAuth('owner-b',
        signOutAcceptedOwner: (_) async {
      signOutCalls++;
      authUid = null;
    });
    expect(signOutCalls, 0);
    expect(authUid, 'owner-b');
    expect(guard.isActiveFor('owner-b'), isTrue);
    expect(others[HiveBoxNames.syncOutbox]!.get('outbox')!['uuid'],
        'pending-owner-b');
    expect(guard.deletionBlockedFor('owner-a'), isTrue);
  });

  test(
      'older owned generation goals are captured before every owned snapshot is purged',
      () async {
    await goals.put(55, _goal('old-only'));
    await StorageManager().writeData('goal_milestone_old-only', 25);
    await guard.beginTransition();
    final oldId = archive.get('owner:owner-a')!['snapshotId'] as String;
    final oldRows = {
      for (final key in archive.keys)
        if (key is String && key.startsWith('$oldId:'))
          key: Map.from(archive.get(key)!)
    };
    authUid = 'owner-b';
    await guard.reconcileAfterAuth(authUid);
    await seedOwner('owner-b', ['b-only'], pending: true);
    await switchTo('owner-a');
    await goals.delete(55);
    for (final entry in oldRows.entries) {
      await archive.put(entry.key, entry.value);
    }
    await archive.flush();
    await accept();
    final intent = state.get('acceptedDeletion')!;
    expect(intent['snapshotIds'], hasLength(2));
    expect(intent['goalUuids'], contains('old-only'));
    authUid = null;
    await guard.reconcileAfterAuth(null);
    await filesExclude(['a-only', 'archived-a', 'old-only']);
    expect(archive.keys.where((key) => key.toString().startsWith('$oldId:')),
        isEmpty);
    expect(archive.get('owner:owner-b'), isNotNull);
  });

  test('malformed durable intent fails closed without changing rows', () async {
    final before = _stable(goals.toMap());
    await state.put('acceptedDeletion', {'version': 99, 'uid': 'owner-a'});
    await state.flush();
    await reopen();
    await expectLater(
        guard.initializeWithResolvedAuth('owner-a'), throwsStateError);
    expect(guard.isActiveFor('owner-a'), isFalse);
    expect(_stable(goals.toMap()), before);
  });
}

SavingsGoal _goal(String uuid) => SavingsGoal(
    uuid: uuid,
    title: uuid,
    type: 'custom',
    targetAmount: 100,
    targetDate: DateTime.utc(2027),
    priority: 'high',
    created_at: DateTime.utc(2026),
    updated_at: DateTime.utc(2026));

String _stable(dynamic value) {
  dynamic canonical(dynamic v) {
    if (v is SavingsGoal) return canonical({...v.toJson(), 'localId': v.id});
    if (v is UserProfile) {
      return canonical({...v.toFirebaseJson(), 'localId': v.id});
    }
    if (v is DateTime) {
      return {'dateEpochMilliseconds': v.millisecondsSinceEpoch};
    }
    if (v is List) return v.map(canonical).toList();
    if (v is Map) {
      final keys = v.keys.toList()
        ..sort((a, b) => a.toString().compareTo(b.toString()));
      return {
        for (final key in keys) '${key.runtimeType}:$key': canonical(v[key])
      };
    }
    return v;
  }

  return jsonEncode(canonical(value));
}
