import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/adapters/savings_goal_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/user_profile_adapter.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/user_profile.dart';
import 'package:goal_x/services/finance_owner_guard.dart';

dynamic sortedJson(dynamic value) {
  if (value is List) return value.map(sortedJson).toList();
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return {for (final key in keys) key: sortedJson(value[key])};
  }
  return value;
}

void main() {
  late Directory directory;
  late FinanceOwnerStore store;
  late Box<SavingsGoal> goals;
  late Box<UserProfile> profiles;
  String? authUid;

  Future<void> openStore() async {
    Hive.init(directory.path);
    goals = await Hive.openBox<SavingsGoal>(HiveBoxNames.savingsGoals);
    profiles = await Hive.openBox<UserProfile>(HiveBoxNames.userProfiles);
    final boxes = <FinanceOwnerDataBox>[
      FinanceOwnerDataBox.fromBox(HiveBoxNames.savingsGoals, goals),
      FinanceOwnerDataBox.fromBox(HiveBoxNames.userProfiles, profiles),
    ];
    for (final name in [
      HiveBoxNames.accounts,
      HiveBoxNames.transactions,
      HiveBoxNames.conversations,
      HiveBoxNames.ledgerMutations,
      HiveBoxNames.syncOutbox,
      HiveBoxNames.accountBalanceEvents,
      HiveBoxNames.goalOccurrences,
      HiveBoxNames.reviewedActionReceipts,
    ]) {
      boxes.add(
          FinanceOwnerDataBox.fromBox(name, await Hive.openBox<Map>(name)));
    }
    store = FinanceOwnerStore(
      stateBox: await Hive.openBox<Map>(HiveBoxNames.financeOwnerState),
      archiveBox: await Hive.openBox<Map>(HiveBoxNames.financeOwnerArchive),
      dataBoxes: boxes,
    );
  }

  FinanceOwnerGuard guard() => FinanceOwnerGuard.forTesting(
        store: store,
        currentAuthUid: () => authUid,
      );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('goalx-legacy-goal-');
    if (!Hive.isAdapterRegistered(SavingsGoalAdapter.typeIdValue)) {
      Hive.registerAdapter(SavingsGoalAdapter());
    }
    if (!Hive.isAdapterRegistered(UserProfileAdapter.typeIdValue)) {
      Hive.registerAdapter(UserProfileAdapter());
    }
    await openStore();
    authUid = 'owner-a';
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  for (final mutation in [
    'none',
    'pre-receipt',
    'current-enabled',
    'amount',
    'percentage',
    'interval',
    'anchor'
  ]) {
    test('pre-step-up archive after disk restart: $mutation', () async {
      final date = DateTime.utc(2026);
      final goal = SavingsGoal(
        uuid: 'legacy-goal',
        title: 'Legacy saving',
        type: 'investment',
        targetAmount: 5000,
        targetDate: DateTime.utc(2027),
        priority: 'medium',
        created_at: date,
        updated_at: date,
      )..id = 9;
      if (mutation == 'current-enabled') {
        goal.goalMode = GoalMode.recurringContribution.name;
        goal.cycleTargetAmount = 5000;
        goal.recurrenceFrequency = RecurrenceFrequency.monthly.name;
        goal.recurrenceAnchorDate = date;
        goal.recurrenceEndType = RecurrenceEndType.ongoing.name;
        goal.stepUpPercent = 10;
        goal.stepUpIntervalMonths = 1;
        goal.stepUpAnchorDate = date;
      }
      await goals.put(9, goal);
      await profiles.put(
          1,
          UserProfile(
            firebaseUid: 'owner-a',
            name: 'Archive owner',
            preferredCurrency: 'INR',
            createdAt: date,
          ));
      if (mutation == 'pre-receipt') {
        store = FinanceOwnerStore(
          stateBox: store.stateBox,
          archiveBox: store.archiveBox,
          dataBoxes: store.dataBoxes
              .where((box) => box.name != HiveBoxNames.reviewedActionReceipts)
              .toList(),
        );
      }
      final first = guard();
      await first.initializeWithResolvedAuth(authUid);
      await first.beginTransition();
      authUid = null;
      await first.reconcileAfterAuth(null);

      final id = store.archiveBox.get('owner:owner-a')!['snapshotId'];
      final manifestKey = '$id:manifest';
      final manifest =
          Map<String, dynamic>.from(store.archiveBox.get(manifestKey)!);
      // Digest produced before step-up fields existed. This is not a new digest
      // accepted after corruption: every mutated case must remain quarantined.
      final oldFields = {...goal.toJson(), 'localId': goal.id}
        ..remove('stepUpPercent')
        ..remove('stepUpIntervalMonths')
        ..remove('stepUpAnchorDate');
      final oldRows = [
        {'key': 9, 'value': oldFields}
      ];
      if (mutation != 'current-enabled') {
        manifest['hashes'] = Map.from(manifest['hashes'] as Map)
          ..[HiveBoxNames.savingsGoals] = sha256
              .convert(
                utf8.encode(jsonEncode(sortedJson(oldRows))),
              )
              .toString();
      }
      await store.archiveBox.put(manifestKey, manifest);

      final archived = Map<String, dynamic>.from(
        store.archiveBox.get('$id:${HiveBoxNames.savingsGoals}')!,
      );
      final saved = (archived['rows'] as List).single['value'] as SavingsGoal;
      if (mutation == 'amount') saved.targetAmount = 5001;
      if (mutation == 'percentage') saved.stepUpPercent = 10;
      if (mutation == 'interval') saved.stepUpIntervalMonths = 1;
      if (mutation == 'anchor') saved.stepUpAnchorDate = DateTime.utc(2026);
      await store.archiveBox.put('$id:${HiveBoxNames.savingsGoals}', archived);
      await Hive.close();
      await openStore();
      authUid = 'owner-a';
      final restarted = guard();
      if (['none', 'pre-receipt', 'current-enabled'].contains(mutation)) {
        await restarted.initializeWithResolvedAuth(authUid);
        expect(restarted.isActiveFor('owner-a'), isTrue);
        expect(goals.get(9)!.targetAmount, 5000);
        expect(goals.get(9)!.stepUpPercent,
            mutation == 'current-enabled' ? 10 : null);
        expect(goals.get(9)!.stepUpIntervalMonths,
            mutation == 'current-enabled' ? 1 : 12);
        expect(goals.get(9)!.stepUpAnchorDate,
            mutation == 'current-enabled' ? date : null);
      } else {
        await expectLater(
          restarted.initializeWithResolvedAuth(authUid),
          throwsStateError,
        );
        expect(restarted.isActiveFor('owner-a'), isFalse);
        expect(goals.isEmpty, isTrue);
        expect(store.archiveBox.get(manifestKey), isNotNull);
      }
    });
  }
}
