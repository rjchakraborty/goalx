import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/services/gemini_chat_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/chatbot_action_executor.dart';
import 'package:goal_x/modules/backup_restore/backup_restore_manager.dart';
import 'package:goal_x/services/app_refresh_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';
import 'package:hive/hive.dart';

class _FailingGoalOutboxService extends SyncOutboxService {
  @override
  Future<void> drain() async {}

  @override
  Future<void> markDirty(String entity, String uuid) async {
    throw StateError('outbox unavailable');
  }
}

class _NonDrainingGoalOutboxService extends SyncOutboxService {
  @override
  Future<void> drain() async {}
}

class _GoalControllerWithFailingRefresh extends GoalController {
  bool failRefresh = true;
  int refreshCalls = 0;

  @override
  Future<List<SavingsGoal>> fetchGoals() async {
    refreshCalls++;
    if (failRefresh) throw StateError('goal list refresh unavailable');
    return super.fetchGoals();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory storageDirectory;

  setUpAll(() async {
    FinanceOwnerGuard.enableUnitTestBypass();
    storageDirectory = await Directory.systemTemp.createTemp(
      'goalx_recurring_persistence_test_',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      pathProviderChannel,
      (_) async => storageDirectory.path,
    );
    await DBHelper.mInstance.clearFinanceData();
  });

  setUp(() async {
    Get.reset();
    await DBHelper.mInstance.clearFinanceData();
    await HiveInitializer.instance.syncOutboxBox.clear();
  });

  tearDown(Get.reset);

  test(
      'Saathi parsed retirement proposal persists step-up without moving money',
      () async {
    Get.testMode = true;
    Get.put<AppRefreshService>(AppRefreshService());
    Get.put<TransactionController>(TransactionController());
    Get.put<SyncOutboxService>(_NonDrainingGoalOutboxService());
    Get.put<GoalController>(GoalController());
    final response = GeminiChatService().parseResponseForTesting(jsonEncode({
      'mode': 'chat',
      'message':
          'Review monthly retirement contributions with a yearly increase.',
      'actions': [
        {
          'type': 'create_goal',
          'payload': {
            'title': 'Retirement from chat',
            'goalMode': 'recurringContribution',
            'cycleTargetAmount': 200000,
            'recurrenceFrequency': 'monthly',
            'recurrenceInterval': 1,
            'recurrenceAnchorDate': '2099-01-31',
            'recurrenceEndType': 'endDate',
            'recurrenceEndDate': '2101-01-31',
            'stepUpPercent': 10,
            'stepUpIntervalMonths': 12,
            'remindersEnabled': false,
          }
        }
      ]
    }));
    expect(await DBHelper.mInstance.getAllGoals(), isEmpty);
    final result = await ChatbotActionExecutor().executeAll(response.actions);
    expect(result.success, isTrue, reason: result.details.toString());
    final saved = (await DBHelper.mInstance.getAllGoals()).single;
    expect(saved.stepUpPercent, 10);
    expect(saved.stepUpIntervalMonths, 12);
    expect(saved.recurrenceEndDate, DateTime(2101, 1, 31));
    expect(
        GoalScheduleService.contributionTargetOn(saved, DateTime(2100, 1, 31)),
        220000);
    expect(
        GoalScheduleService.contributionTargetOn(saved, DateTime(2101, 1, 31)),
        242000);
    expect(await DBHelper.mInstance.getAllTransactionsForGoalUuid(saved.uuid),
        isEmpty);
    final replay = await ChatbotActionExecutor().executeAll(response.actions);
    expect(replay.success, isFalse);
    expect((await DBHelper.mInstance.getAllGoals()).length, 1);
  });

  test(
      'step-up materialization, backup restore and rejected edit preserve money and history',
      () async {
    final goal = _recurringGoal(uuid: 'step-up-persisted')
      ..goalMode = GoalMode.recurringContribution.name
      ..cycleTargetAmount = 5000
      ..targetAmount = 5000
      ..overallTargetAmount = null
      ..recurrenceAnchorDate = DateTime(2025, 1, 31)
      ..recurrenceEndType = 'ongoing'
      ..stepUpPercent = 10
      ..stepUpIntervalMonths = 1
      ..stepUpAnchorDate = DateTime(2025, 1, 31);
    await DBHelper.mInstance.putGoal(goal);
    final service = RecurringGoalService();
    final occurrence =
        await service.ensureCurrentOccurrence(goal, now: DateTime(2025, 3, 31));
    expect(occurrence!.targetAmount, 6050);
    expect(
        (await DBHelper.mInstance.getGoalOccurrences(goal.uuid))
            .map((item) => item.targetAmount)
            .toList()
          ..sort(),
        [5000, 5500, 6050]);
    expect(await DBHelper.mInstance.getAllTransactionsForGoalUuid(goal.uuid),
        isEmpty);
    final before =
        (await DBHelper.mInstance.getGoalByUuid(goal.uuid))!.toJson();
    final edit = SavingsGoal.fromJson(before)
      ..stepUpPercent = 15
      ..scheduleVersion = 2;
    await expectLater(GoalController().updateGoal(edit), throwsStateError);
    expect(
        (await DBHelper.mInstance.getGoalByUuid(goal.uuid))!.stepUpPercent, 10);
    // The revision inspection may materialize additional overdue cycles, but
    // it must never change a previously stored target or create a transaction.
    expect(
        (await DBHelper.mInstance.getGoalOccurrenceByUuid(occurrence.uuid))!
            .targetAmount,
        6050);
    final backupPath = await BackupRestoreManager.instance.createBackup();
    final content = await File(backupPath).readAsString();
    expect((jsonDecode(content) as Map)['version'], 5);
    expect(
        await BackupRestoreManager.instance.restoreBackupFromContent(content),
        isTrue);
    final restored = (await DBHelper.mInstance.getGoalByUuid(goal.uuid))!;
    expect(restored.stepUpPercent, 10);
    expect(restored.stepUpIntervalMonths, 1);
    expect(restored.stepUpAnchorDate, DateTime(2025, 1, 31));
    expect(
        (await DBHelper.mInstance.getGoalOccurrenceByUuid(occurrence.uuid))!
            .targetAmount,
        6050);
    expect(await DBHelper.mInstance.getAllTransactionsForGoalUuid(goal.uuid),
        isEmpty);
    await BackupRestoreManager.instance.removeBackup(backupPath);
  });

  tearDownAll(() async {
    await DBHelper.mInstance.clearFinanceData();
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    await storageDirectory.delete(recursive: true);
  });

  test('new recurring goal is removed when durable outbox write fails',
      () async {
    Get.put<SyncOutboxService>(_FailingGoalOutboxService());
    final goal = _recurringGoal(uuid: 'goal-outbox-rollback');

    await expectLater(GoalController().addGoal(goal), throwsStateError);

    expect(await DBHelper.mInstance.getGoalByUuid(goal.uuid), isNull);
  });

  test('failed one-time goal update restores the stored goal', () async {
    final original = _oneTimeGoal(uuid: 'goal-edit-rollback');
    await DBHelper.mInstance.putGoal(original);
    final cached = (await DBHelper.mInstance.getGoalByUuid(original.uuid))!;
    final before = cached.toJson();
    final candidate = SavingsGoal.fromJson(before)
      ..id = cached.id
      ..currentAmount = cached.currentAmount
      ..completed = true
      ..title = 'Changed name'
      ..targetAmount = cached.targetAmount + 1000
      ..targetDate = cached.targetDate!.add(const Duration(days: 1));
    Get.put<SyncOutboxService>(_FailingGoalOutboxService());

    await expectLater(GoalController().updateGoal(candidate), throwsStateError);

    final stored = (await DBHelper.mInstance.getGoalByUuid(original.uuid))!;
    expect(stored.toJson(), before);
    expect(cached.toJson(), before);
    expect(candidate.completed, isTrue);
    expect(candidate.title, 'Changed name');
    expect(HiveInitializer.instance.syncOutboxBox.isEmpty, isTrue);
  });

  test(
      'postcommit refresh failure keeps one durable goal edit and outbox entry',
      () async {
    final account = _account(uuid: 'account-postcommit-refresh');
    final goal = _oneTimeGoal(uuid: 'goal-postcommit-refresh');
    final transaction = _transaction(
      uuid: 'transaction-postcommit-refresh',
      accountUuid: account.uuid,
      goalUuid: goal.uuid,
    );
    await DBHelper.mInstance.putAccount(account);
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putTransaction(transaction);
    Get.put<AppRefreshService>(AppRefreshService());
    final transactionController =
        Get.put<TransactionController>(TransactionController());
    await transactionController.fetchTransactions();
    final accountBefore =
        (await DBHelper.mInstance.getAccountByUuid(account.uuid))!.toJson();
    final transactionBefore =
        (await DBHelper.mInstance.getTransactionByUuid(transaction.uuid))!
            .toJson();
    final balanceEventsBefore =
        await DBHelper.mInstance.getAccountBalanceEvents();
    expect(HiveInitializer.instance.ledgerMutationBox.isEmpty, isTrue);
    expect(HiveInitializer.instance.syncOutboxBox.isEmpty, isTrue);

    final candidate = SavingsGoal.fromJson(goal.toJson())
      ..id = goal.id
      ..title = 'Updated emergency fund'
      ..targetAmount = 101000;
    final controller = _GoalControllerWithFailingRefresh();
    Get.put<SyncOutboxService>(_NonDrainingGoalOutboxService());

    expect(await controller.updateGoal(candidate),
        GoalUpdateResult.refreshPending);
    expect(controller.refreshCalls, 1);
    final stored = (await DBHelper.mInstance.getGoalByUuid(goal.uuid))!;
    expect(stored.title, candidate.title);
    expect(stored.targetAmount, candidate.targetAmount);
    expect(stored.uuid, goal.uuid);
    final outbox = HiveInitializer.instance.syncOutboxBox.values.toList();
    expect(outbox, hasLength(1));
    expect(outbox.single['entity'], 'goal');
    expect(outbox.single['uuid'], goal.uuid);
    expect(
      (await DBHelper.mInstance.getAccountByUuid(account.uuid))!.toJson(),
      accountBefore,
    );
    expect(
      (await DBHelper.mInstance.getTransactionByUuid(transaction.uuid))!
          .toJson(),
      transactionBefore,
    );
    expect(await DBHelper.mInstance.getAccountBalanceEvents(),
        balanceEventsBefore);
    expect(HiveInitializer.instance.ledgerMutationBox.isEmpty, isTrue);

    controller.failRefresh = false;
    final refreshed = await controller.fetchGoals();
    expect(controller.refreshCalls, 2);
    expect(refreshed.single.uuid, goal.uuid);
    expect(refreshed.single.title, candidate.title);
    expect(controller.goals.single.currentAmount, 1000);
    expect(HiveInitializer.instance.syncOutboxBox.length, 1);
    expect(
      (await DBHelper.mInstance.getAccountByUuid(account.uuid))!.toJson(),
      accountBefore,
    );
    expect(
      (await DBHelper.mInstance.getTransactionByUuid(transaction.uuid))!
          .toJson(),
      transactionBefore,
    );
    expect(HiveInitializer.instance.ledgerMutationBox.isEmpty, isTrue);
  });

  test('restore rejects duplicate transaction UUIDs before replacing data',
      () async {
    final sentinel = _oneTimeGoal(uuid: 'goal-sentinel');
    await DBHelper.mInstance.putGoal(sentinel);
    final account = _account(uuid: 'account-restore');
    final goal = _oneTimeGoal(uuid: 'goal-restore');
    final first = _transaction(
      uuid: 'transaction-duplicate',
      accountUuid: account.uuid,
      goalUuid: goal.uuid,
    );
    final duplicate = _transaction(
      uuid: first.uuid,
      accountUuid: account.uuid,
      goalUuid: goal.uuid,
      amount: 2000,
    );

    final restored = await DBHelper.mInstance.restoreBackupData(
      [goal],
      [account],
      [first, duplicate],
    );

    expect(restored, isFalse);
    expect(await DBHelper.mInstance.getGoalByUuid(sentinel.uuid), isNotNull);
  });

  test('partial v4 backup cannot replace populated finance data', () async {
    final goal = _oneTimeGoal(uuid: 'goal-partial-backup-sentinel');
    final account = _account(uuid: 'account-partial-backup-sentinel');
    final transaction = _transaction(
      uuid: 'transaction-partial-backup-sentinel',
      accountUuid: account.uuid,
      goalUuid: goal.uuid,
    );
    final event = {
      'uuid': 'event-partial-backup-sentinel',
      'accountUuid': account.uuid,
      'previousBalance': 0,
      'newBalance': 9000,
    };
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putAccount(account);
    await DBHelper.mInstance.putTransaction(transaction);
    await DBHelper.mInstance.addAccountBalanceEvent(event);

    final restored = await BackupRestoreManager.instance
        .restoreBackupFromContent(jsonEncode({
      'version': 4,
      'timestamp': DateTime(2026, 10, 6).toIso8601String(),
      'storage': {
        'currency': {
          'name': 'US Dollar',
          'symbol': r'$',
          'exchangeRateToUSD': 1.0,
        },
        'preferences': <String, dynamic>{},
      },
      'database': {
        'goalOccurrences': <dynamic>[],
      },
    }));

    expect(
        (await DBHelper.mInstance.getGoalByUuid(goal.uuid))?.uuid, goal.uuid);
    expect(
        (await DBHelper.mInstance.getAccountByUuid(account.uuid))
            ?.currentBalance,
        9000);
    expect(
        (await DBHelper.mInstance.getTransactionByUuid(transaction.uuid))
            ?.amount,
        1000);
    expect(await DBHelper.mInstance.getAccountBalanceEvents(), [event]);
    expect(restored, isFalse);
  });

  test('partial legacy backup cannot replace populated finance data', () async {
    final account = _account(uuid: 'account-partial-legacy-sentinel');
    await DBHelper.mInstance.putAccount(account);

    final restored = await BackupRestoreManager.instance
        .restoreBackupFromContent(_legacyBackupJson({
      'goals': <dynamic>[],
    }, version: 3));

    expect((await DBHelper.mInstance.getAccountByUuid(account.uuid))?.uuid,
        account.uuid);
    expect(restored, isFalse);
  });

  test('legacy restore cannot discard current balance-event history', () async {
    final account = _account(uuid: 'account-legacy-event-sentinel');
    final event = {
      'uuid': 'event-legacy-sentinel',
      'accountUuid': account.uuid,
      'previousBalance': 0,
      'newBalance': 9000,
    };
    await DBHelper.mInstance.putAccount(account);
    await DBHelper.mInstance.addAccountBalanceEvent(event);

    final restored = await BackupRestoreManager.instance
        .restoreBackupFromContent(_legacyBackupJson(_emptyLegacyDatabase));

    expect((await DBHelper.mInstance.getAccountByUuid(account.uuid))?.uuid,
        account.uuid);
    expect(await DBHelper.mInstance.getAccountBalanceEvents(), [event]);
    expect(restored, isFalse);
  });

  test('legacy restore cannot discard a deleted occurrence tombstone',
      () async {
    final goal = _recurringGoal(uuid: 'goal-legacy-occurrence-sentinel');
    final window = GoalScheduleService.currentWindow(
      goal,
      DateTime(2026, 8, 1),
    )!;
    final occurrence = GoalScheduleService.occurrenceForWindow(goal, window)
      ..deletedAt = DateTime(2026, 8, 2);
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putGoalOccurrence(occurrence);

    final restored = await BackupRestoreManager.instance
        .restoreBackupFromContent(_legacyBackupJson(_emptyLegacyDatabase));

    expect(
        (await DBHelper.mInstance.getGoalByUuid(goal.uuid))?.uuid, goal.uuid);
    expect(
      (await DBHelper.mInstance.getAllGoalOccurrences(includeDeleted: true))
          .map((item) => item.uuid),
      contains(occurrence.uuid),
    );
    expect(restored, isFalse);
  });

  test('complete legacy backup restores when newer history is absent',
      () async {
    final goal = _oneTimeGoal(uuid: 'goal-complete-legacy');
    final account = _account(uuid: 'account-complete-legacy');

    final restored = await BackupRestoreManager.instance
        .restoreBackupFromContent(_legacyBackupJson({
      'goals': [goal.toJson()],
      'archivedGoals': <dynamic>[],
      'accounts': [account.toJson()],
      'transactions': <dynamic>[],
    }));

    expect(restored, isTrue);
    expect(
        (await DBHelper.mInstance.getGoalByUuid(goal.uuid))?.uuid, goal.uuid);
    expect((await DBHelper.mInstance.getAccountByUuid(account.uuid))?.uuid,
        account.uuid);
  });

  test('preference failure after finance commit reports the replacement',
      () async {
    await GetStorage.init();
    final oldAccount = _account(uuid: 'account-before-preference-error');
    final newAccount = _account(uuid: 'account-after-preference-error');
    final newGoal = _oneTimeGoal(uuid: 'goal-after-preference-error');
    await DBHelper.mInstance.putAccount(oldAccount);

    final storage = GetStorage();
    await storage.write('theme_mode', 'dark');
    final stopFailing = storage.listenKey('theme_mode', (_) {
      throw StateError('controlled preference write failure');
    });
    try {
      final result =
          await BackupRestoreManager.instance.restoreBackupFromContentResult(
              jsonEncode({
                'version': 4,
                'timestamp': DateTime(2026, 10, 6).toIso8601String(),
                'storage': {
                  'currency': {
                    'name': 'US Dollar',
                    'symbol': r'$',
                    'exchangeRateToUSD': 1.0,
                  },
                  'preferences': {'theme_mode': 'light'},
                },
                'database': {
                  'goals': [newGoal.toJson()],
                  'archivedGoals': <dynamic>[],
                  'accounts': [newAccount.toJson()],
                  'transactions': <dynamic>[],
                  'accountBalanceEvents': <dynamic>[],
                  'goalOccurrences': <dynamic>[],
                },
              }),
              authoritativeRestoreUserId: 'test-owner');

      expect(
          await DBHelper.mInstance.getAccountByUuid(oldAccount.uuid), isNull);
      expect((await DBHelper.mInstance.getAccountByUuid(newAccount.uuid))?.uuid,
          newAccount.uuid);
      expect((await DBHelper.mInstance.getGoalByUuid(newGoal.uuid))?.uuid,
          newGoal.uuid);
      expect(
        HiveInitializer.instance.syncOutboxBox.values
            .where(SyncOutboxContract.isAuthoritativeRestoreMarker),
        hasLength(1),
      );
      expect(result.financeRestored, isTrue);
      expect(result.warning, contains('Some settings may not have been saved'));
    } finally {
      stopFailing();
    }
  });

  test('restore accepts a one-time transaction without a cycle key', () async {
    final account = _account(uuid: 'account-one-time-restore');
    final oneTimeGoal = SavingsGoal(
      title: 'Emergency fund',
      type: GoalType.emergency.name,
      targetAmount: 50000,
      targetDate: DateTime(2026, 12, 31),
      priority: Priority.high.name,
    );
    final transaction = AccountTransaction(
      accountId: account.id,
      accountUuid: account.uuid,
      amount: 1000,
      date: DateTime(2026, 7, 20),
      type: TransactionType.credit.name,
      goalUuid: oneTimeGoal.uuid,
    );

    final restored = await DBHelper.mInstance.restoreBackupData(
      [oneTimeGoal],
      [account],
      [transaction],
    );

    expect(restored, isTrue);
    expect(
      (await DBHelper.mInstance.getTransactionByUuid(transaction.uuid))
          ?.goalOccurrenceKey,
      isNull,
    );
  });

  test('confirmed signed-in restore replaces stale outbox with cloud marker',
      () async {
    await HiveInitializer.instance.syncOutboxBox.add({
      'entity': 'goal',
      'uuid': 'old-local-change',
      'createdAt': DateTime(2026, 7, 1).toIso8601String(),
    });

    final restored = await DBHelper.mInstance.restoreBackupData(
      [_oneTimeGoal(uuid: 'goal-authoritative-restore')],
      [_account(uuid: 'account-authoritative-restore')],
      const [],
      authoritativeRestoreUserId: 'firebase-user-1',
    );

    expect(restored, isTrue);
    final entries = HiveInitializer.instance.syncOutboxBox.values.toList();
    expect(entries, hasLength(1));
    expect(
      SyncOutboxContract.isAuthoritativeRestoreMarker(entries.single),
      isTrue,
    );
    expect(
      SyncOutboxContract.authoritativeRestoreUserId(entries.single),
      'firebase-user-1',
    );
    final snapshot = entries.single['snapshot'];
    expect(snapshot, isA<Map>(),
        reason: 'A later retry must not reconstruct the confirmed backup '
            'from mutable live records.');
    expect(entries.single['restoreId'], isA<String>());
    expect(entries.single['snapshotHash'], isA<String>());
    final confirmedAccount = (snapshot as Map)['accounts'] as List;
    final capturedBalance = (confirmedAccount.single as Map)['currentBalance'];
    final live = (await DBHelper.mInstance.getAllAccountsForSync()).single;
    live.currentBalance += 7;
    await DBHelper.mInstance.putAccount(live);
    final persisted = HiveInitializer.instance.syncOutboxBox.values
        .singleWhere(SyncOutboxContract.isAuthoritativeRestoreMarker);
    expect(((persisted['snapshot'] as Map)['accounts'] as List).single,
        containsPair('currentBalance', capturedBalance));
    var transport = await Hive.openBox<Map>('confirmed-restore-reopen');
    await transport.put('marker', persisted);
    await transport.flush();
    await transport.close();
    transport = await Hive.openBox<Map>('confirmed-restore-reopen');
    final recovered = SyncOutboxContract.authoritativeRestoreSnapshot(
        transport.get('marker')!, 'firebase-user-1');
    expect(recovered['accounts']!.single['currentBalance'], capturedBalance);
    expect(transport.get('marker')!['restoreId'], persisted['restoreId']);
    await transport.deleteFromDisk();
  });

  test('failed authoritative restore rolls finance and outbox back together',
      () async {
    final sentinel = _oneTimeGoal(uuid: 'goal-restore-rollback-sentinel');
    await DBHelper.mInstance.putGoal(sentinel);
    final previousOutboxEntry = {
      'entity': 'goal',
      'uuid': sentinel.uuid,
      'createdAt': DateTime(2026, 7, 1).toIso8601String(),
    };
    await HiveInitializer.instance.syncOutboxBox.add(previousOutboxEntry);

    final restored = await DBHelper.mInstance.restoreBackupData(
      [_oneTimeGoal(uuid: 'goal-restore-rollback-new')],
      [_account(uuid: 'account-restore-rollback-new')],
      const [],
      balanceEvents: [
        {
          'uuid': 'balance-event-rollback',
          'accountUuid': 'account-restore-rollback-new',
          'previousBalance': 0,
          'newBalance': 100,
          'unsupportedValue': Object(),
        },
      ],
      authoritativeRestoreUserId: 'firebase-user-1',
    );

    expect(restored, isFalse);
    expect(await DBHelper.mInstance.getGoalByUuid(sentinel.uuid), isNotNull);
    final entries = HiveInitializer.instance.syncOutboxBox.values.toList();
    expect(entries, hasLength(1));
    expect(Map<String, dynamic>.from(entries.single), previousOutboxEntry);
  });

  test('restore rejects invalid or duplicate balance events before mutation',
      () async {
    final sentinel = _oneTimeGoal(uuid: 'goal-balance-validation-sentinel');
    await DBHelper.mInstance.putGoal(sentinel);
    final goal = _oneTimeGoal(uuid: 'goal-balance-validation-new');
    final account = _account(uuid: 'account-balance-validation');
    final validEvent = {
      'uuid': 'balance-event-duplicate',
      'accountUuid': account.uuid,
      'previousBalance': 100,
      'newBalance': 200,
    };

    expect(
      await DBHelper.mInstance.restoreBackupData(
        [goal],
        [account],
        const [],
        balanceEvents: [validEvent, Map<String, dynamic>.from(validEvent)],
      ),
      isFalse,
    );
    expect(await DBHelper.mInstance.getGoalByUuid(sentinel.uuid), isNotNull);

    expect(
      await DBHelper.mInstance.restoreBackupData(
        [goal],
        [account],
        const [],
        balanceEvents: [
          {
            'uuid': 'balance-event-orphan',
            'accountUuid': 'account-not-in-backup',
            'previousBalance': 0,
            'newBalance': double.infinity,
          },
        ],
      ),
      isFalse,
    );
    expect(await DBHelper.mInstance.getGoalByUuid(sentinel.uuid), isNotNull);
  });

  test('downloaded balance-event tombstones stay synced but out of active data',
      () async {
    await DBHelper.mInstance.addAccountBalanceEvent({
      'uuid': 'balance-event-live',
      'accountUuid': 'account-balance-events',
      'previousBalance': 100,
      'newBalance': 200,
      'createdAt': DateTime(2026, 7, 1).toIso8601String(),
    });
    await DBHelper.mInstance.addAccountBalanceEvent({
      'uuid': 'balance-event-deleted',
      'accountUuid': 'account-balance-events',
      'previousBalance': 200,
      'newBalance': 300,
      'createdAt': DateTime(2026, 7, 2).toIso8601String(),
      'deletedAt': DateTime(2026, 7, 20).toIso8601String(),
      'updatedAt': DateTime(2026, 7, 20).toIso8601String(),
    });

    expect(
      (await DBHelper.mInstance.getAccountBalanceEvents())
          .map((item) => item['uuid']),
      ['balance-event-live'],
    );
    expect(
      (await DBHelper.mInstance.getAccountBalanceEventsForSync())
          .map((item) => item['uuid'])
          .toSet(),
      {'balance-event-live', 'balance-event-deleted'},
    );
  });

  test('restore and finance clear preserve a pending ledger journal', () async {
    final sentinel = _oneTimeGoal(uuid: 'goal-journal-sentinel');
    await DBHelper.mInstance.putGoal(sentinel);
    await DBHelper.mInstance.putLedgerMutation({
      'accountUuid': 'account-old-dataset',
      'beforeBalance': 1000,
      'transactionUuid': 'transaction-old-dataset',
    });

    final restored = await DBHelper.mInstance.restoreBackupData(
      [_oneTimeGoal(uuid: 'goal-new-dataset')],
      [_account(uuid: 'account-new-dataset')],
      const [],
    );

    expect(restored, isFalse);
    expect(await DBHelper.mInstance.getGoalByUuid(sentinel.uuid), isNotNull);
    expect(await DBHelper.mInstance.getLedgerMutations(), isNotEmpty);

    await expectLater(DBHelper.mInstance.clearFinanceData(), throwsStateError);
    expect(await DBHelper.mInstance.getLedgerMutations(), isNotEmpty);
    expect(await DBHelper.mInstance.getGoalByUuid(sentinel.uuid), isNotNull);
    // This deliberately incomplete journal cannot recover; remove this test
    // fixture explicitly rather than using the production clear operation.
    await HiveInitializer.instance.ledgerMutationBox.clear();
  });

  test('generated v4 backup omits orphan occurrence tombstones and restores',
      () async {
    final goal = _recurringGoal(uuid: 'goal-deleted-before-backup');
    final window = GoalScheduleService.currentWindow(
      goal,
      DateTime(2026, 8, 1),
    )!;
    final occurrence = GoalScheduleService.occurrenceForWindow(goal, window);
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putGoalOccurrence(occurrence);
    await DBHelper.mInstance.addAccountBalanceEvent({
      'uuid': 'orphan-balance-event-before-backup',
      'accountUuid': 'account-not-in-backup',
      'previousBalance': 0,
      'newBalance': 100,
      'createdAt': DateTime(2026, 8, 1).toIso8601String(),
    });

    final deletedAt = DateTime(2026, 8, 2);
    goal.deletedAt = deletedAt;
    occurrence.deletedAt = deletedAt;
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putGoalOccurrence(occurrence);

    final backupPath = await BackupRestoreManager.instance.createBackup();
    final content = await File(backupPath).readAsString();
    final json = jsonDecode(content) as Map<String, dynamic>;
    final database = json['database'] as Map<String, dynamic>;

    expect(database['goals'], isEmpty);
    expect(database['archivedGoals'], isEmpty);
    expect(database['goalOccurrences'], isEmpty);
    expect(database['accountBalanceEvents'], isEmpty);
    expect(
      await BackupRestoreManager.instance.restoreBackupFromContent(content),
      isTrue,
    );

    await BackupRestoreManager.instance.removeBackup(backupPath);
  });

  test('restore accepts deterministic occurrence and rejects forged identity',
      () async {
    final goal = _recurringGoal(uuid: 'goal-restore-occurrence');
    final account = _account(uuid: 'account-occurrence');
    final window = GoalScheduleService.currentWindow(
      goal,
      DateTime(2026, 8, 1),
    )!;
    final valid = GoalScheduleService.occurrenceForWindow(goal, window);

    expect(
      await DBHelper.mInstance.restoreBackupData(
        [goal],
        [account],
        const [],
        goalOccurrences: [valid],
      ),
      isTrue,
    );

    final forged = GoalOccurrence.fromJson(valid.toJson())
      ..uuid = '00000000-0000-5000-8000-000000000000';
    expect(
      await DBHelper.mInstance.restoreBackupData(
        [goal],
        [account],
        const [],
        goalOccurrences: [forged],
      ),
      isFalse,
    );
    expect(
      await DBHelper.mInstance.getGoalOccurrenceByUuid(valid.uuid),
      isNotNull,
    );

    final malformedSkipped = GoalOccurrence.fromJson(valid.toJson())
      ..status = GoalOccurrenceStatus.skipped.name
      ..fulfilledAt = null;
    expect(
      await DBHelper.mInstance.restoreBackupData(
        [goal],
        [account],
        const [],
        goalOccurrences: [malformedSkipped],
      ),
      isFalse,
    );
  });

  test('moving a transaction materializes the open destination cycle',
      () async {
    final setup = await _storeOpenAugustTransaction();
    final septemberWindow = GoalScheduleService.currentWindow(
      setup.goal,
      DateTime(2026, 9, 1),
    )!;

    final result = await LedgerService().update(
      oldTransaction: setup.transaction,
      newAmount: setup.transaction.amount,
      newType: setup.transaction.type,
      newDate: DateTime(2026, 9, 1),
      newNote: 'Moved to September',
    );

    expect(result.isSuccess, isTrue);
    expect(
        result.transaction?.goalOccurrenceKey, septemberWindow.occurrenceUuid);
    expect(
      await DBHelper.mInstance
          .getGoalOccurrenceByUuid(septemberWindow.occurrenceUuid),
      isNotNull,
    );
    expect(
        (await DBHelper.mInstance.getAccountByUuid(setup.account.uuid))
            ?.currentBalance,
        9000);
  });

  test('moving a transaction into a closed cycle is rejected', () async {
    final setup = await _storeOpenAugustTransaction();
    final septemberWindow = GoalScheduleService.currentWindow(
      setup.goal,
      DateTime(2026, 9, 1),
    )!;
    final closed = GoalScheduleService.occurrenceForWindow(
      setup.goal,
      septemberWindow,
    )
      ..status = GoalOccurrenceStatus.skipped.name
      ..fulfilledAt = DateTime(2026, 9, 5);
    await DBHelper.mInstance.putGoalOccurrence(closed);

    final result = await LedgerService().update(
      oldTransaction: setup.transaction,
      newAmount: setup.transaction.amount,
      newType: setup.transaction.type,
      newDate: DateTime(2026, 9, 1),
    );

    expect(result.isSuccess, isFalse);
    expect(result.error, contains('destination cycle'));
    final persisted =
        await DBHelper.mInstance.getTransactionByUuid(setup.transaction.uuid);
    expect(persisted?.goalOccurrenceKey, setup.transaction.goalOccurrenceKey);
    expect(
        (await DBHelper.mInstance.getAccountByUuid(setup.account.uuid))
            ?.currentBalance,
        9000);
  });

  test('implicitly derived occurrence cannot fund a closed cycle', () async {
    final setup = await _storeOpenAugustTransaction();
    final occurrence = await DBHelper.mInstance.getGoalOccurrenceByUuid(
      setup.transaction.goalOccurrenceKey!,
    );
    occurrence!
      ..status = GoalOccurrenceStatus.fulfilled.name
      ..fulfilledAmount = occurrence.targetAmount
      ..fulfilledAt = DateTime(2026, 8, 5);
    await DBHelper.mInstance.putGoalOccurrence(occurrence);

    final result = await LedgerService().record(
      account: setup.account,
      goalUuid: setup.goal.uuid,
      amount: 500,
      date: DateTime(2026, 8, 2),
      type: TransactionType.credit,
    );

    expect(result.isSuccess, isFalse);
    expect(result.error, contains('Reopen this cycle'));
    expect(
        (await DBHelper.mInstance.getAccountByUuid(setup.account.uuid))
            ?.currentBalance,
        9000);
  });

  test('editing an open prior-version transaction migrates its cycle key',
      () async {
    final setup = await _storeOpenAugustTransaction();
    setup.goal.scheduleVersion = 2;
    await DBHelper.mInstance.putGoal(setup.goal);
    final revisedWindow = GoalScheduleService.currentWindow(
      setup.goal,
      setup.transaction.date,
    )!;

    final result = await LedgerService().update(
      oldTransaction: setup.transaction,
      newAmount: 1200,
      newType: setup.transaction.type,
      newDate: setup.transaction.date,
      newNote: 'Revised schedule allocation',
    );

    expect(result.isSuccess, isTrue);
    expect(result.transaction?.goalOccurrenceKey, revisedWindow.occurrenceUuid);
    expect(
      await DBHelper.mInstance
          .getGoalOccurrenceByUuid(revisedWindow.occurrenceUuid),
      isNotNull,
    );
  });

  test(
      'current-version closure locks an older cycle transaction until reopened',
      () async {
    final setup = await _storeOpenAugustTransaction();
    setup.goal.scheduleVersion = 2;
    await DBHelper.mInstance.putGoal(setup.goal);
    final currentWindow = GoalScheduleService.currentWindow(
      setup.goal,
      setup.transaction.date,
    )!;
    final closedCurrent = GoalScheduleService.occurrenceForWindow(
      setup.goal,
      currentWindow,
    )
      ..status = GoalOccurrenceStatus.fulfilled.name
      ..fulfilledAmount = setup.goal.effectiveCycleTarget
      ..fulfilledAt = DateTime(2026, 8, 5);
    await DBHelper.mInstance.putGoalOccurrence(closedCurrent);

    final locked = await LedgerService().update(
      oldTransaction: setup.transaction,
      newAmount: 1200,
      newType: setup.transaction.type,
      newDate: setup.transaction.date,
      newNote: 'Must remain locked',
    );

    expect(locked.isSuccess, isFalse);
    expect(locked.error, contains('Reopen this recurring cycle'));
    expect(
      (await DBHelper.mInstance.getTransactionByUuid(setup.transaction.uuid))
          ?.goalOccurrenceKey,
      setup.transaction.goalOccurrenceKey,
    );
    expect(
      (await DBHelper.mInstance.getAccountByUuid(setup.account.uuid))
          ?.currentBalance,
      9000,
    );

    final reopened = await RecurringGoalService().reopenCurrent(
      setup.goal,
      now: setup.transaction.date,
    );
    expect(reopened.isSuccess, isTrue);

    final migrated = await LedgerService().update(
      oldTransaction: setup.transaction,
      newAmount: 1200,
      newType: setup.transaction.type,
      newDate: setup.transaction.date,
      newNote: 'Migrated after reopen',
    );

    expect(migrated.isSuccess, isTrue);
    expect(
        migrated.transaction?.goalOccurrenceKey, currentWindow.occurrenceUuid);
    expect(
      (await DBHelper.mInstance
              .getGoalOccurrenceByUuid(currentWindow.occurrenceUuid))
          ?.resolvedStatus,
      GoalOccurrenceStatus.open,
    );
  });

  test('schedule revision is rejected while overdue cycles remain open',
      () async {
    final today = DateTime.now();
    final anchor = DateTime(today.year, today.month - 2, 1);
    final goal = SavingsGoal(
      uuid: 'goal-overdue-revision-guard',
      title: 'Home loan EMI',
      type: GoalType.loanPrepayment.name,
      targetAmount: 25000,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringObligation.name,
      cycleTargetAmount: 25000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: anchor,
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      scheduleVersion: 1,
      created_at: anchor,
    );
    await DBHelper.mInstance.putGoal(goal);
    final candidate = SavingsGoal.fromJson(goal.toJson())
      ..id = goal.id
      ..recurrenceAnchorDate = DateTime(today.year, today.month + 1, 15)
      ..scheduleVersion = 2;

    await expectLater(
      GoalController().updateGoal(candidate),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('Resolve'),
        ),
      ),
    );

    final persisted = await DBHelper.mInstance.getGoalByUuid(goal.uuid);
    expect(persisted?.scheduleVersion, 1);
    expect(persisted?.recurrenceAnchorDate, anchor);
    final occurrences = await DBHelper.mInstance.getGoalOccurrences(goal.uuid);
    expect(occurrences.length, greaterThanOrEqualTo(3));
    expect(
        occurrences.where((item) => !item.isClosed).length, occurrences.length);
  });

  test('finished recurring goal rejects corpus changes until reopened',
      () async {
    final goal = _recurringGoal(uuid: 'goal-completed-corpus-lock')
      ..completed = true
      ..targetAmount = 12000
      ..overallTargetAmount = 12000;
    await DBHelper.mInstance.putGoal(goal);
    final candidate = SavingsGoal.fromJson(goal.toJson())
      ..id = goal.id
      ..targetAmount = 18000
      ..overallTargetAmount = 18000;

    await expectLater(
      GoalController().updateGoal(candidate),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('Reopen this finished plan'),
        ),
      ),
    );

    final persisted = await DBHelper.mInstance.getGoalByUuid(goal.uuid);
    expect(persisted?.completed, isTrue);
    expect(persisted?.overallTargetAmount, 12000);
  });

  test('corpus completion is rejected while the current cycle is open',
      () async {
    final now = DateTime.now();
    final account = _account(uuid: 'account-open-corpus-completion');
    final goal = SavingsGoal(
      uuid: 'goal-open-corpus-completion',
      title: 'Monthly investment',
      type: GoalType.investment.name,
      targetAmount: 1000,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 1000,
      overallTargetAmount: 1000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: now.add(const Duration(days: 1)),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: now,
    );
    await DBHelper.mInstance.putAccount(account);
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putTransaction(
      _transaction(
        uuid: 'transaction-open-corpus-completion',
        accountUuid: account.uuid,
        goalUuid: goal.uuid,
        amount: 1000,
      )..date = now,
    );
    final candidate = SavingsGoal.fromJson(goal.toJson())
      ..id = goal.id
      ..completed = true;

    await expectLater(
      GoalController().updateGoal(candidate),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('Resolve'),
        ),
      ),
    );

    expect(
      (await DBHelper.mInstance.getGoalByUuid(goal.uuid))?.completed,
      isFalse,
    );
  });

  test('finished recurring goal locks record, edit, and delete funding',
      () async {
    final setup = await _storeOpenAugustTransaction();
    setup.goal.completed = true;
    await DBHelper.mInstance.putGoal(setup.goal);
    final ledger = LedgerService();

    final recorded = await ledger.record(
      account: setup.account,
      goalUuid: setup.goal.uuid,
      amount: 100,
      date: setup.transaction.date,
      type: TransactionType.credit,
      goalOccurrenceKey: setup.transaction.goalOccurrenceKey,
    );
    final edited = await ledger.update(
      oldTransaction: setup.transaction,
      newAmount: 1200,
      newType: setup.transaction.type,
      newDate: setup.transaction.date,
    );
    final deleted = await ledger.delete(setup.transaction);

    expect(recorded.isSuccess, isFalse);
    expect(recorded.error, contains('Reopen this recurring plan'));
    expect(edited.isSuccess, isFalse);
    expect(edited.error, contains('Reopen this recurring plan'));
    expect(deleted.isSuccess, isFalse);
    expect(deleted.error, contains('Reopen this recurring plan'));
    final persisted =
        await DBHelper.mInstance.getTransactionByUuid(setup.transaction.uuid);
    expect(persisted?.deletedAt, isNull);
    expect(persisted?.amount, setup.transaction.amount);
    expect(
      (await DBHelper.mInstance.getAccountByUuid(setup.account.uuid))
          ?.currentBalance,
      9000,
    );
  });
}

Future<
    ({
      Account account,
      SavingsGoal goal,
      AccountTransaction transaction,
    })> _storeOpenAugustTransaction() async {
  final account = _account(uuid: 'account-ledger');
  final goal = _recurringGoal(uuid: 'goal-ledger');
  final augustWindow = GoalScheduleService.currentWindow(
    goal,
    DateTime(2026, 8, 1),
  )!;
  final occurrence = GoalScheduleService.occurrenceForWindow(
    goal,
    augustWindow,
  );
  final transaction = _transaction(
    uuid: 'transaction-ledger',
    accountUuid: account.uuid,
    goalUuid: goal.uuid,
    goalOccurrenceKey: occurrence.uuid,
  );
  await DBHelper.mInstance.putAccount(account);
  await DBHelper.mInstance.putGoal(goal);
  await DBHelper.mInstance.putGoalOccurrence(occurrence);
  await DBHelper.mInstance.putTransaction(transaction);
  return (account: account, goal: goal, transaction: transaction);
}

Account _account({required String uuid}) => Account(
      uuid: uuid,
      name: 'Salary account',
      accountType: AccountType.bankSavings.name,
      currentBalance: 9000,
    );

SavingsGoal _oneTimeGoal({required String uuid}) => SavingsGoal(
      uuid: uuid,
      title: 'Emergency fund',
      type: GoalType.emergency.name,
      targetAmount: 100000,
      targetDate: DateTime(2027, 1, 31),
      priority: Priority.high.name,
    );

SavingsGoal _recurringGoal({required String uuid}) => SavingsGoal(
      uuid: uuid,
      title: 'Monthly investment',
      type: GoalType.investment.name,
      targetAmount: 1000,
      targetDate: null,
      priority: Priority.medium.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 1000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 8, 5),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: DateTime(2026, 8, 1),
    );

AccountTransaction _transaction({
  required String uuid,
  required String accountUuid,
  required String goalUuid,
  double amount = 1000,
  String? goalOccurrenceKey,
}) =>
    AccountTransaction(
      uuid: uuid,
      accountId: 1,
      accountUuid: accountUuid,
      amount: amount,
      date: DateTime(2026, 8, 1),
      type: TransactionType.credit.name,
      goalUuid: goalUuid,
      goalOccurrenceKey: goalOccurrenceKey,
    );

Map<String, dynamic> get _emptyLegacyDatabase => {
      'goals': <dynamic>[],
      'archivedGoals': <dynamic>[],
      'accounts': <dynamic>[],
      'transactions': <dynamic>[],
    };

String _legacyBackupJson(Map<String, dynamic> database, {int version = 1}) =>
    jsonEncode({
      'version': version,
      'timestamp': DateTime(2026, 10, 6).toIso8601String(),
      'storage': {
        'currency': {
          'name': 'US Dollar',
          'symbol': r'$',
          'exchangeRateToUSD': 1.0,
        },
        'preferences': <String, dynamic>{},
      },
      'database': database,
    });
