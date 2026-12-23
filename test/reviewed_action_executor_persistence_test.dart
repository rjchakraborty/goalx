import 'dart:io';
import 'dart:convert';
import 'package:goal_x/models/account_transaction.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/services/chatbot_action_executor.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/reviewed_goal_update.dart';
import 'package:goal_x/services/reviewed_record_update.dart';
import 'package:goal_x/services/reviewed_goal_update_journal.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';

// Skip unrelated application startup; all financial reads/writes and controller
// refresh methods are inherited production code, against real temporary Hive.
class _Accounts extends AccountController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _Goals extends GoalController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _Transactions extends TransactionController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _Home extends HomeController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _OfflineOutbox extends SyncOutboxService {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  Future<void> drain() async {}
}

class _SecondWriteFaultOutbox extends _OfflineOutbox {
  int calls = 0;
  @override
  Future<void> markDirty(String entity, String uuid) async {
    if (++calls == 2) throw StateError('Injected second action outbox failure');
    await super.markDirty(entity, uuid);
  }
}

class _CommitReceiptFault extends ReviewedActionReceiptStore {
  _CommitReceiptFault({required super.box, required super.ownerGuard});
  bool failCommit = true;
  @override
  Future<ReviewedActionReceipt> recordOutcome({required ReviewedActionOrigin origin,
    required int rawActionIndex, required String payloadHash, required ReviewedActionState state}) {
    if (failCommit && state == ReviewedActionState.committed) {
      failCommit = false;
      throw StateError('Injected interruption before durable receipt acknowledgement');
    }
    return super.recordOutcome(origin: origin, rawActionIndex: rawActionIndex,
        payloadHash: payloadHash, state: state);
  }
}

// Keep the component Auth boundary explicit: validate real owner state without
// lending this separate test guard's zone lease to DBHelper's singleton.
// Receipt serialization, controllers, ledger and storage remain production code.
class _ComponentOwnerGuard extends FinanceOwnerGuard {
  _ComponentOwnerGuard({required super.currentAuthUid, required super.store})
      : super.forTesting();
  @override
  Future<T> runOwned<T>(String uid, Future<T> Function() operation) async {
    assertOwner(uid);
    return operation();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  const origin = ReviewedActionOrigin(
      ownerUid: 'owner',
      conversationId: 'conversation',
      messageStorageId: 'message');
  late Directory directory;
  late ReviewedActionReceiptStore store;

  setUpAll(() async {
    Get.testMode = true;
    FinanceOwnerGuard.enableUnitTestBypass();
    directory = await Directory.systemTemp.createTemp('goalx-action-executor-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    await DBHelper.mInstance.clearFinanceData();
    final hive = HiveInitializer.instance;
    final guard = _ComponentOwnerGuard(
      currentAuthUid: () => origin.ownerUid,
      store: FinanceOwnerStore(
        stateBox: hive.financeOwnerStateBox,
        archiveBox: hive.financeOwnerArchiveBox,
        dataBoxes: [
          FinanceOwnerDataBox.fromBox('receipts', hive.reviewedActionReceiptBox)
        ],
      ),
    );
    await guard.initializeWithResolvedAuth(origin.ownerUid);
    store = ReviewedActionReceiptStore(
        box: hive.reviewedActionReceiptBox, ownerGuard: guard);
    Get.put<AccountController>(_Accounts());
    Get.put<GoalController>(_Goals());
    Get.put<TransactionController>(_Transactions());
    Get.put<HomeController>(_Home()
      ..selectedCurrency.value =
          Currency(name: 'INR', symbol: '₹', exchangeRateToUSD: 0.012));
    Get.put<SyncOutboxService>(_OfflineOutbox());
    Get.put<LedgerService>(LedgerService(receiptStore: store));
  });

  tearDownAll(() async {
    Get.reset();
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  Future<void> resetFinance() async {
    final hive = HiveInitializer.instance;
    await hive.reviewedActionReceiptBox.clear();
    await hive.ledgerMutationBox.clear();
    await DBHelper.mInstance.clearFinanceData();
    await hive.syncOutboxBox.clear();
    await AccountController.to.fetchAccounts();
    await GoalController.to.fetchGoals();
    await TransactionController.to.fetchTransactions();
  }

  for (final changeAfterReview in [false, true]) {
    test('deposit review freezes target before Apply; changed=$changeAfterReview', () async {
      await resetFinance();
      final account = Account(name: 'Review account', accountType: 'bankSavings', currentBalance: 0);
      final goal = SavingsGoal(title: 'Review goal', type: 'custom', priority: 'low',
          targetAmount: 100, targetDate: DateTime(2027, 12, 31));
      await DBHelper.mInstance.putAccount(account);
      await DBHelper.mInstance.putGoal(goal);
      final action = ChatbotAction(type: ChatbotActionType.addTransaction,
          payload: {'accountName': account.name, 'goalTitle': goal.title,
            'amount': 1, 'type': 'credit', 'date': '2026-10-25'});
      final entries = [IndexedChatbotAction(rawActionIndex: 0, action: action)];
      final original = jsonEncode(action.toJson());
      final executor = ChatbotActionExecutor();
      await executor.prepareTransactionsForReview(entries: entries, origin: origin,
          receiptStore: store, isCurrent: () => true);
      final receipt = (await store.read(origin, 0))!;
      final frozen = jsonEncode(receipt.mutationPlan);
      expect(receipt.attemptStarted, false);
      expect(receipt.payloadHash, ReviewedActionReceiptStore.hashAction(action));
      expect(receipt.mutationPlan!['action']['payload']['accountUuid'], account.uuid);
      expect(receipt.mutationPlan!['action']['payload']['goalUuid'], goal.uuid);
      expect(await DBHelper.mInstance.getAllTransactions(), isEmpty);
      expect(jsonEncode(action.toJson()), original);
      if (changeAfterReview) {
        account.name = 'Renamed after review';
        await DBHelper.mInstance.putAccount(account);
        await DBHelper.mInstance.putAccount(Account(name: 'Review account',
            accountType: 'bankSavings', currentBalance: 0));
      }
      await executor.prepareTransactionsForReview(entries: entries, origin: origin,
          receiptStore: store, isCurrent: () => true);
      expect(jsonEncode((await store.read(origin, 0))!.mutationPlan), frozen);
      final result = await executor.executeReviewedBatch(entries: entries,
          origin: origin, receiptStore: store);
      expect(result.success, !changeAfterReview, reason: result.message);
      final transactions = await DBHelper.mInstance.getAllTransactions();
      expect(transactions.length, changeAfterReview ? 0 : 1);
      if (!changeAfterReview) {
        expect(transactions.single.accountUuid, account.uuid);
        expect(transactions.single.goalUuid, goal.uuid);
        expect((await executor.executeReviewedBatch(entries: entries,
            origin: origin, receiptStore: store)).success, true);
        expect(await DBHelper.mInstance.getAllTransactions(), hasLength(1));
      }
    });
  }

  SaraFinanceSnapshot recordSnapshot() {
    final hive=HiveInitializer.instance;
    return SaraFinanceSnapshot.fromRecords(ownerUid:origin.ownerUid,
        conversationId:origin.conversationId,sessionEpoch:store.mutationOwnerGuard.sessionEpoch,
        asOf:DateTime.now(),goals:hive.goalBox.values.toList(),accounts:hive.accountBox.values.toList(),
        transactions:hive.transactionBox.values.toList(),occurrences:hive.goalOccurrenceBox.values.toList(),preferences:{});
  }

  for (final patch in <Map<String,dynamic>>[{'name':'Renamed savings','note':'For plans'},
    {'archived':true},{'archived':false},{'remove':true}]) {
    test('reviewed account $patch keeps balance and replays once',() async {
      await resetFinance();
      final account=Account(name:'Savings',accountType:'bankSavings',currentBalance:2500,
          archived:patch['archived']==false);
      await DBHelper.mInstance.putAccount(account);
      final action=ChatbotAction(type:ChatbotActionType.updateAccount,payload:{
        'accountRef':'sr_12345678-1234-4234-8234-123456789012','patch':patch});
      final update=ReviewedRecordUpdate.prepare(snapshot:recordSnapshot(),targetUuid:account.uuid,action:action);
      await store.prepareRecordProposal(origin:origin,action:action,update:update,isCurrent:()=>true);
      Future<ChatbotActionExecutionResult> apply()=>ChatbotActionExecutor().executeReviewedBatch(
          entries:[IndexedChatbotAction(rawActionIndex:0,action:action)],origin:origin,
          receiptStore:store,recordUpdates:{0:update});
      final result=await apply();
      expect(result.success,true,reason:result.message);
      final saved=(await DBHelper.mInstance.getAccountByUuid(account.uuid))!;
      expect(saved.currentBalance,2500);
      expect(ReviewedActionReceiptStore.sameEntity(saved.toJson(),update.plan['accountAfter'] as Map),true);
      final outbox=jsonEncode(HiveInitializer.instance.syncOutboxBox.toMap());
      expect((await apply()).success,true);
      expect(jsonEncode(HiveInitializer.instance.syncOutboxBox.toMap()),outbox);
      expect(HiveInitializer.instance.ledgerMutationBox.isEmpty,true);
    });
  }

  for (final operation in ['account', 'delete', 'correct']) {
    final deleteActivity = operation == 'delete';
    final correctActivity = operation == 'correct';
    test('committed $operation recovers lost acknowledgement once', () async {
      await resetFinance();
      final hive = HiveInitializer.instance;
      final fault = _CommitReceiptFault(box: hive.reviewedActionReceiptBox,
          ownerGuard: store.mutationOwnerGuard);
      await Get.delete<LedgerService>();
      Get.put<LedgerService>(LedgerService(receiptStore: fault));
      try {
        final account = Account(name: 'Savings', accountType: 'bankSavings', currentBalance: 1000);
        await DBHelper.mInstance.putAccount(account);
        var target = account.uuid;
        if (deleteActivity || correctActivity) {
          final goal = SavingsGoal(title: 'Travel', type: 'custom', priority: 'medium', targetAmount: 5000, targetDate: DateTime(2030));
          await DBHelper.mInstance.putGoal(goal);
          final recorded = await LedgerService.to.record(goalUuid: goal.uuid, account: account,
              amount: 250, type: TransactionType.credit, date: DateTime(2026, 10, 1));
          expect(recorded.isSuccess, true);
          target = recorded.transaction!.uuid;
        }
        final action = ChatbotAction(type: correctActivity ? ChatbotActionType.updateTransaction : deleteActivity ? ChatbotActionType.deleteTransaction : ChatbotActionType.updateAccount,
            payload: correctActivity ? {'activityRef': 'sr_12345678-1234-4234-8234-123456789012', 'patch': {'amount': 300}} : deleteActivity ? {'activityRef': 'sr_12345678-1234-4234-8234-123456789012'} : {
              'accountRef': 'sr_12345678-1234-4234-8234-123456789012', 'patch': {'name': 'Renamed savings'}});
        final update = ReviewedRecordUpdate.prepare(snapshot: recordSnapshot(), targetUuid: target, action: action);
        await fault.prepareRecordProposal(origin: origin, action: action, update: update, isCurrent: () => true);
        Future<ChatbotActionExecutionResult> apply() => ChatbotActionExecutor().executeReviewedBatch(
            entries: [IndexedChatbotAction(rawActionIndex: 0, action: action)], origin: origin,
            receiptStore: fault, recordUpdates: {0: update});
        expect((await apply()).success, false);
        expect(hive.ledgerMutationBox.values.single['phase'], 'committed');
        // A new service consumes the durable journal, as at application startup.
        await Get.delete<LedgerService>();
        Get.put<LedgerService>(LedgerService(receiptStore: fault));
        await LedgerService.to.recoverPendingMutations();
        expect((await fault.read(origin, 0))!.state, ReviewedActionState.committed);
        expect(hive.ledgerMutationBox.isEmpty, true);
        expect((await DBHelper.mInstance.getAccountByUuid(account.uuid))!.currentBalance, correctActivity ? 1300 : 1000);
        final outbox = jsonEncode(hive.syncOutboxBox.toMap());
        expect((await apply()).success, true);
        expect(jsonEncode(hive.syncOutboxBox.toMap()), outbox);
        if (correctActivity) {
          expect((await DBHelper.mInstance.getTransactionByUuid(target))!.amount, 300);
        } else if (deleteActivity) {
          expect((await DBHelper.mInstance.getTransactionByUuid(target))!.deletedAt, isNotNull);
        } else {
          expect((await DBHelper.mInstance.getAccountByUuid(target))!.name, 'Renamed savings');
        }
      } finally {
        await Get.delete<LedgerService>();
        Get.put<LedgerService>(LedgerService(receiptStore: store));
      }
    });
  }

  test('reviewed activity removal reverses stored saving exactly once',() async {
    await resetFinance();
    final account=Account(name:'Savings',accountType:'bankSavings',currentBalance:1000);
    final goal=SavingsGoal(title:'Travel',type:'custom',priority:'medium',targetAmount:5000,targetDate:DateTime(2030));
    await DBHelper.mInstance.putAccount(account);
    await DBHelper.mInstance.putGoal(goal);
    final saved=await LedgerService.to.record(goalUuid:goal.uuid,account:account,amount:250,
        type:TransactionType.credit,date:DateTime(2026,10,1));
    expect(saved.isSuccess,true,reason:saved.error);
    final transaction=saved.transaction!;
    final action=ChatbotAction(type:ChatbotActionType.deleteTransaction,payload:{
      'activityRef':'sr_12345678-1234-4234-8234-123456789012'});
    final update=ReviewedRecordUpdate.prepare(snapshot:recordSnapshot(),targetUuid:transaction.uuid,action:action);
    await store.prepareRecordProposal(origin:origin,action:action,update:update,isCurrent:()=>true);
    Future<ChatbotActionExecutionResult> apply()=>ChatbotActionExecutor().executeReviewedBatch(
        entries:[IndexedChatbotAction(rawActionIndex:0,action:action)],origin:origin,
        receiptStore:store,recordUpdates:{0:update});
    final result=await apply();
    expect(result.success,true,reason:result.message);
    expect((await DBHelper.mInstance.getAccountByUuid(account.uuid))!.currentBalance,1000);
    expect((await DBHelper.mInstance.getTransactionByUuid(transaction.uuid))!.deletedAt,isNotNull);
    final outbox=jsonEncode(HiveInitializer.instance.syncOutboxBox.toMap());
    expect((await apply()).success,true);
    expect((await DBHelper.mInstance.getAccountByUuid(account.uuid))!.currentBalance,1000);
    expect(jsonEncode(HiveInitializer.instance.syncOutboxBox.toMap()),outbox);
  });

  for (final stale in [false, true]) {
    test('issued activity correction preserves identity, stale=$stale', () async {
      await resetFinance();
      final account = Account(name: 'Savings', accountType: 'bankSavings', currentBalance: 1000);
      final goal = SavingsGoal(title: 'Travel', type: 'custom', priority: 'medium', targetAmount: 5000, targetDate: DateTime(2030));
      await DBHelper.mInstance.putAccount(account);
      await DBHelper.mInstance.putGoal(goal);
      final saved = await LedgerService.to.record(goalUuid: goal.uuid, account: account,
          amount: 250, type: TransactionType.credit, date: DateTime(2026, 10, 1));
      expect(saved.isSuccess, true, reason: saved.error);
      final transaction = saved.transaction!;
      final action = ChatbotAction(type: ChatbotActionType.updateTransaction, payload: {
        'activityRef': 'sr_12345678-1234-4234-8234-123456789012',
        'patch': {'amount': 300, 'note': 'Corrected saving'}
      });
      final update = ReviewedRecordUpdate.prepare(snapshot: recordSnapshot(), targetUuid: transaction.uuid, action: action);
      await store.prepareRecordProposal(origin: origin, action: action, update: update, isCurrent: () => true);
      if (stale) {
        final changed = await LedgerService.to.update(oldTransaction: transaction,
            newAmount: 275, newType: transaction.type, newDate: transaction.date, newNote: 'Peer correction');
        expect(changed.isSuccess, true, reason: changed.error);
      }
      Future<ChatbotActionExecutionResult> apply() => ChatbotActionExecutor().executeReviewedBatch(
          entries: [IndexedChatbotAction(rawActionIndex: 0, action: action)], origin: origin,
          receiptStore: store, recordUpdates: {0: update});
      final result = await apply();
      expect(result.success, !stale, reason: result.message);
      final actual = (await DBHelper.mInstance.getTransactionByUuid(transaction.uuid))!;
      expect(actual.amount, stale ? 275 : 300);
      expect(actual.note, stale ? 'Peer correction' : 'Corrected saving');
      expect(actual.accountUuid, transaction.accountUuid);
      expect(actual.goalUuid, transaction.goalUuid);
      expect(actual.schemaVersion, transaction.schemaVersion);
      expect((await DBHelper.mInstance.getAccountByUuid(account.uuid))!.currentBalance, stale ? 1275 : 1300);
      final outbox = jsonEncode(HiveInitializer.instance.syncOutboxBox.toMap());
      expect((await apply()).success, !stale);
      expect(jsonEncode(HiveInitializer.instance.syncOutboxBox.toMap()), outbox);
    });
  }

  test('reviewed goal batch reaches controller and journal exactly once',
      () async {
    await resetFinance();
    final hive = HiveInitializer.instance;
    final now = DateTime(2026, 1, 1);
    final goal = SavingsGoal(
        uuid: 'reviewed-existing-goal',
        title: 'Retirement',
        type: 'investment',
        priority: 'medium',
        targetAmount: 5000,
        targetDate: null,
        goalMode: 'recurringContribution',
        cycleTargetAmount: 5000,
        recurrenceFrequency: 'monthly',
        recurrenceAnchorDate: DateTime(2025, 1, 5),
        recurrenceEndType: 'occurrenceCount',
        recurrenceCount: 36,
        created_at: DateTime(2024),
        updated_at: DateTime(2025));
    await DBHelper.mInstance.putGoal(goal, bumpTimestamp: false);
    final window = GoalScheduleService.currentWindow(goal, now)!;
    final closed = GoalScheduleService.occurrenceForWindow(goal, window)
      ..status = 'skipped'
      ..fulfilledAt = now;
    final future = GoalScheduleService.occurrenceForWindow(
        goal, GoalScheduleService.windowForIndex(goal, window.index + 1)!);
    await DBHelper.mInstance.putGoalOccurrence(closed, bumpTimestamp: false);
    await DBHelper.mInstance.putGoalOccurrence(future, bumpTimestamp: false);
    final historyBefore = jsonEncode(closed.toJson());
    const action = ChatbotAction(type: ChatbotActionType.updateGoal, payload: {
      'goalRef': 'sr_12345678-1234-4234-8234-123456789012',
      'patch': {
        'title': 'Retirement plan',
        'cycleTargetAmount': 5500.125,
        'stepUpPercent': 10,
        'stepUpIntervalMonths': 12,
        'remindersEnabled': false,
      },
    });
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: SaraFinanceSnapshot.fromRecords(
            ownerUid: origin.ownerUid,
            conversationId: origin.conversationId,
            sessionEpoch: store.mutationOwnerGuard.sessionEpoch,
            asOf: now,
            goals: hive.goalBox.values.toList(),
            accounts: [],
            transactions: [],
            occurrences: hive.goalOccurrenceBox.values.toList(),
            preferences: {}),
        goalUuid: goal.uuid,
        action: action);
    final entries = IndexedChatbotAction.parse([action.toJson()]);
    final executor = ChatbotActionExecutor();
    final result = await executor.executeReviewedBatch(
        entries: entries,
        origin: origin,
        receiptStore: store,
        goalUpdates: {0: update});
    expect(result.success, isTrue, reason: result.message);
    final persisted = hive.goalBox.values.single;
    expect(persisted.toJson(), update.plan['goalAfter']);
    expect(GoalController.to.goals.single.title, 'Retirement plan');
    expect(persisted.scheduleVersion, 2);
    expect(persisted.cycleTargetAmount, 5500.125);
    expect(persisted.remindersMuted, isTrue);
    expect(jsonEncode(hive.goalOccurrenceBox.get(closed.id)!.toJson()),
        historyBefore);
    expect(hive.goalOccurrenceBox.get(future.id)!.deletedAt, isNotNull);
    final receipt = (await store.read(origin, 0))!;
    expect(receipt.state, ReviewedActionState.committed);
    expect(receipt.targetUuid, goal.uuid);
    expect(hive.syncOutboxBox.length, 2);
    for (final intent in hive.syncOutboxBox.values) {
      ReviewedGoalUpdateJournal.validateUploadIntent(
          intent, origin.ownerUid, hive.reviewedActionReceiptBox);
    }
    Map<String, dynamic> records() => jsonDecode(jsonEncode({
          'goals': hive.goalBox.values.map((v) => v.toJson()).toList(),
          'cycles':
              hive.goalOccurrenceBox.values.map((v) => v.toJson()).toList(),
          'receipts': hive.reviewedActionReceiptBox.toMap(),
          'outbox': hive.syncOutboxBox.toMap(),
        })) as Map<String, dynamic>;
    final beforeRetry = records();
    final retries = await Future.wait([
      for (var i = 0; i < 2; i++)
        executor.executeReviewedBatch(
            entries: entries,
            origin: origin,
            receiptStore: store,
            goalUpdates: {0: update}),
    ]);
    for (final retry in retries) {
      expect(retry.success, isTrue, reason: retry.message);
    }
    expect(records(), beforeRetry);
    expect(hive.transactionBox.isEmpty, isTrue);
    expect(hive.ledgerMutationBox.isEmpty, isTrue);
  });

  test('partial goal/account batch retries only the rolled-back account',
      () async {
    await resetFinance();
    final hive = HiveInitializer.instance;
    final goal = SavingsGoal(
        uuid: 'partial-existing-goal',
        title: 'Travel',
        type: 'purchase',
        priority: 'medium',
        targetAmount: 1000,
        targetDate: DateTime(2030),
        created_at: DateTime(2025),
        updated_at: DateTime(2025));
    await DBHelper.mInstance.putGoal(goal, bumpTimestamp: false);
    const action = ChatbotAction(type: ChatbotActionType.updateGoal, payload: {
      'goalRef': 'sr_12345678-1234-4234-8234-123456789012',
      'patch': {'targetAmount': 1250.567},
    });
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: SaraFinanceSnapshot.fromRecords(
            ownerUid: origin.ownerUid,
            conversationId: origin.conversationId,
            sessionEpoch: store.mutationOwnerGuard.sessionEpoch,
            asOf: DateTime(2026),
            goals: hive.goalBox.values.toList(),
            accounts: [],
            transactions: [],
            occurrences: [],
            preferences: {}),
        goalUuid: goal.uuid,
        action: action);
    final entries = IndexedChatbotAction.parse([
      action.toJson(),
      {'type': 'invalid'},
      {
        'type': 'create_account',
        'payload': {'name': 'Travel account', 'balance': 42.125}
      },
    ]);
    Get.delete<SyncOutboxService>(force: true);
    // Goal edits persist their own versioned intents. Fail the account's first
    // outbox write after the goal has committed, using the existing storage seam.
    Get.put<SyncOutboxService>(_SecondWriteFaultOutbox()..calls = 1);
    try {
      final executor = ChatbotActionExecutor();
      final first = await executor.executeReviewedBatch(
          entries: entries,
          origin: origin,
          receiptStore: store,
          goalUpdates: {0: update});
      expect(first.success, isFalse);
      expect(
          (await store.read(origin, 0))!.state, ReviewedActionState.committed);
      expect(
          (await store.read(origin, 2))!.state, ReviewedActionState.notApplied);
      expect(await DBHelper.mInstance.getAllAccounts(), isEmpty);
      expect(hive.accountBox.values.single.deletedAt, isNotNull);
      expect(hive.accountBox.values.single.uuid,
          (await store.read(origin, 2))!.targetUuid);
      final savedGoal = jsonEncode(hive.goalBox.values.single.toJson());
      final savedReceipt =
          jsonEncode(hive.reviewedActionReceiptBox.get(origin.operationId(0)));
      final savedGoalIntent = jsonEncode(hive.syncOutboxBox.toMap());
      final retries = await Future.wait([
        for (var i = 0; i < 2; i++)
          // A committed goal needs no stale before-state plan to finish the rest.
          executor.executeReviewedBatch(
              entries: entries, origin: origin, receiptStore: store),
      ]);
      for (final retry in retries) {
        expect(retry.success, isTrue, reason: retry.message);
        expect(
            (retry.details!['outcomes'] as List)
                .map((v) => v['rawActionIndex']),
            [0, 2]);
      }
      expect(jsonEncode(hive.goalBox.values.single.toJson()), savedGoal);
      expect(
          jsonEncode(hive.reviewedActionReceiptBox.get(origin.operationId(0))),
          savedReceipt);
      expect(hive.goalBox.values.single.targetAmount, 1250.567);
      expect(hive.accountBox.values.single.currentBalance, 42.125);
      expect(hive.syncOutboxBox.length, 2);
      final oldIntents = jsonDecode(savedGoalIntent) as Map;
      for (final key in oldIntents.keys) {
        expect(hive.syncOutboxBox.get(key), oldIntents[key]);
      }
      expect(hive.transactionBox.isEmpty, isTrue);
    } finally {
      Get.delete<SyncOutboxService>(force: true);
      Get.put<SyncOutboxService>(_OfflineOutbox());
    }
  });

  test('conflicting duplicate creates fail before any receipt or finance write',
      () async {
    await resetFinance();
    final executor = ChatbotActionExecutor();
    for (final type in ['create_goal', 'create_account']) {
      final nameField = type == 'create_goal' ? 'title' : 'name';
      final result = await executor.executeReviewedBatch(
        entries: IndexedChatbotAction.parse([
          {
            'type': type,
            'payload': {nameField: 'Quiet Weekend', 'targetAmount': 125.5},
          },
          {
            'type': type,
            'payload': {
              nameField: ' quiet WEEKEND ',
              'targetAmount': 125.5,
              'priority': 'medium',
            },
          },
        ]),
        origin: origin,
        receiptStore: store,
      );
      expect(result.success, false);
      expect(result.message, contains('repeats the same goal or account'));
      expect(HiveInitializer.instance.reviewedActionReceiptBox.isEmpty, true);
      expect(AccountController.to.accounts, isEmpty);
      expect(GoalController.to.goals, isEmpty);
    }
  });

  test('all four reviewed actions use exact durable targets and reject replay',
      () async {
    final executor = ChatbotActionExecutor();
    final applied = <(ChatbotAction, ReviewedActionCommit)>[];
    Future<ReviewedActionReceipt> apply(
        ChatbotAction action, int rawIndex) async {
      // The test guard is separate from DBHelper's singleton bootstrap. Do not
      // lend its zone lease to DBHelper; full app owner-lease integration is a
      // real Auth/device gate, not this component test's bypass boundary.
      final receipt = await store.prepare(
          origin: origin, rawActionIndex: rawIndex, action: action);
      final commit = store.commitFor(
          origin: origin, rawActionIndex: rawIndex, receipt: receipt);
      final result = await executor.execute(action, reviewedAction: commit);
      expect(result.success, isTrue, reason: result.message);
      expect((await store.read(origin, rawIndex))!.state,
          ReviewedActionState.committed);
      applied.add((action, commit));
      return receipt;
    }

    final accountReceipt = await apply(
        const ChatbotAction(
          type: ChatbotActionType.createAccount,
          payload: {'name': 'Reviewed account', 'balance': 1000},
        ),
        0);
    final goalReceipt = await apply(
        const ChatbotAction(
          type: ChatbotActionType.createGoal,
          payload: {
            'title': 'Reviewed goal',
            'targetAmount': 1000,
            'targetDate': '2030-10-08T00:00:00Z'
          },
        ),
        2); // Raw index1 can be malformed; valid actions retain their own index.
    final transactionReceipt = await apply(
        ChatbotAction(
          type: ChatbotActionType.addTransaction,
          payload: {
            'accountUuid': accountReceipt.targetUuid,
            'goalUuid': goalReceipt.targetUuid,
            'amount': 100.125,
            'type': 'credit',
            'date': '2026-10-08T00:00:00Z'
          },
        ),
        3);
    await apply(
        ChatbotAction(
          type: ChatbotActionType.updateTransaction,
          payload: {
            'transactionUuid': transactionReceipt.targetUuid,
            'amount': 200.25,
            'type': 'credit'
          },
        ),
        4);

    for (final (action, commit) in applied) {
      await executor.execute(action, reviewedAction: commit).then<void>(
          (result) {
        expect(result.success, isFalse);
      }, onError: (Object error, StackTrace stack) {
        expect(error, isA<StateError>());
      });
    }
    final accounts = await DBHelper.mInstance.getAllAccountsForSync();
    final goals = await DBHelper.mInstance.getAllGoalsForSync();
    final transactions = await DBHelper.mInstance.getAllTransactions();
    expect(accounts, hasLength(1));
    expect(accounts.single.uuid, accountReceipt.targetUuid);
    expect(accounts.single.currentBalance, 1200.25);
    expect(goals, hasLength(1));
    expect(goals.single.uuid, goalReceipt.targetUuid);
    expect(transactions, hasLength(1));
    expect(transactions.single.uuid, transactionReceipt.targetUuid);
    expect(transactions.single.amount, 200.25);
    expect(
        LedgerMath.goalProgress(
            transactions.map((t) => (type: t.type, amount: t.amount))),
        200.25);
    expect(GoalController.to.goals.single.currentAmount, 200.25);
    final hive = HiveInitializer.instance;
    expect(hive.reviewedActionReceiptBox.length, 4);
    expect(hive.syncOutboxBox.length, 4);
    expect(hive.ledgerMutationBox.isEmpty, isTrue);
  });

  test('partial account batch retries one rolled-back target and skips commit',
      () async {
    await resetFinance();
    Get.delete<SyncOutboxService>(force: true);
    Get.put<SyncOutboxService>(_SecondWriteFaultOutbox());
    final entries = IndexedChatbotAction.parse([
      {
        'type': 'create_account',
        'payload': {'name': 'First', 'balance': 1234.567}
      },
      {'type': 'invalid'},
      {
        'type': 'create_account',
        'payload': {'name': 'Second', 'balance': 42.125}
      },
    ]);
    final executor = ChatbotActionExecutor();
    final first = await executor.executeReviewedBatch(
        entries: entries, origin: origin, receiptStore: store);
    expect(first.success, isFalse);
    expect((await store.read(origin, 0))!.state, ReviewedActionState.committed);
    final secondReceipt = (await store.read(origin, 2))!;
    expect(secondReceipt.state, ReviewedActionState.notApplied);
    expect(await DBHelper.mInstance.getAllAccounts(), hasLength(1));
    final retries = await Future.wait([
      executor.executeReviewedBatch(
          entries: entries, origin: origin, receiptStore: store),
      executor.executeReviewedBatch(
          entries: entries, origin: origin, receiptStore: store),
    ]);
    for (final retry in retries) {
      expect(retry.success, isTrue, reason: retry.message);
    }
    expect((await store.read(origin, 2))!.targetUuid, secondReceipt.targetUuid);
    final accounts = await DBHelper.mInstance.getAllAccountsForSync();
    expect(accounts, hasLength(2));
    expect(accounts.map((item) => item.currentBalance).toSet(),
        {1234.567, 42.125});
    expect(HiveInitializer.instance.syncOutboxBox.length, 2);
    expect(
        (await executor.executeReviewedBatch(
                entries: entries, origin: origin, receiptStore: store))
            .success,
        isTrue);
    expect(await DBHelper.mInstance.getAllAccountsForSync(), hasLength(2));
    Get.delete<SyncOutboxService>(force: true);
    Get.put<SyncOutboxService>(_OfflineOutbox());
  });

  test(
      'partial funding batch retains first debit and retries only unstarted action',
      () async {
    await resetFinance();
    final account = Account(
        uuid: 'funding-account',
        name: 'Funding',
        accountType: AccountType.bankSavings.name,
        currentBalance: 1000);
    final goal = SavingsGoal(
        uuid: 'funding-goal',
        title: 'Funding goal',
        type: GoalType.custom.name,
        priority: Priority.medium.name,
        targetAmount: 2000,
        targetDate: DateTime(2030, 10, 9));
    await DBHelper.mInstance.putAccount(account);
    await DBHelper.mInstance.putGoal(goal);
    await DBHelper.mInstance.putTransaction(AccountTransaction(
        accountId: account.id,
        accountUuid: account.uuid,
        goalUuid: goal.uuid,
        amount: 1000,
        type: 'credit',
        date: DateTime(2026, 10, 1)));
    await AccountController.to.fetchAccounts();
    await GoalController.to.fetchGoals();
    final entries = IndexedChatbotAction.parse([
      for (var i = 0; i < 2; i++)
        {
          'type': 'add_transaction',
          'payload': {
            'accountUuid': account.uuid,
            'goalUuid': goal.uuid,
            'amount': 600,
            'type': 'debit',
            'date': '2026-10-08T00:00:00Z'
          }
        }
    ]);
    final executor = ChatbotActionExecutor();
    final first = await executor.executeReviewedBatch(
        entries: entries, origin: origin, receiptStore: store);
    expect(first.success, isFalse);
    expect((await store.read(origin, 0))!.state, ReviewedActionState.committed);
    expect((await store.read(origin, 1))!.attemptStarted, isFalse);
    expect(
        (await DBHelper.mInstance.getAccountByUuid(account.uuid))!
            .currentBalance,
        400);
    expect(await DBHelper.mInstance.getAllTransactions(), hasLength(2));
    // A new saving supplies funds before the unstarted withdrawal.
    expect(
        (await LedgerService().record(
                account: account,
                goalUuid: goal.uuid,
                amount: 600,
                date: DateTime(2026, 10, 8),
                type: TransactionType.credit))
            .isSuccess,
        isTrue);
    final retry = await executor.executeReviewedBatch(
        entries: entries, origin: origin, receiptStore: store);
    expect(retry.success, isTrue, reason: retry.message);
    expect(
        (await DBHelper.mInstance.getAccountByUuid(account.uuid))!
            .currentBalance,
        400);
    expect(await DBHelper.mInstance.getAllTransactions(), hasLength(4));
    expect(HiveInitializer.instance.syncOutboxBox.length, 3);
  });

  test('frozen batch plans execute all four action kinds with exact finance',
      () async {
    await resetFinance();
    final executor = ChatbotActionExecutor();
    final creates = IndexedChatbotAction.parse([
      {
        'type': 'create_account',
        'payload': {'name': 'Planned account', 'balance': 1000}
      },
      null,
      {
        'type': 'create_goal',
        'payload': {
          'title': 'Planned goal',
          'targetAmount': 1000,
          'targetDate': '2030-10-08T00:00:00Z'
        }
      },
    ]);
    expect(
        (await executor.executeReviewedBatch(
                entries: creates, origin: origin, receiptStore: store))
            .success,
        isTrue);
    final accountReceipt = (await store.read(origin, 0))!;
    final goalReceipt = (await store.read(origin, 2))!;
    const fundingOrigin = ReviewedActionOrigin(
        ownerUid: 'owner',
        conversationId: 'conversation',
        messageStorageId: 'funding');
    final funding = IndexedChatbotAction.parse([
      {
        'type': 'add_transaction',
        'payload': {
          'accountUuid': accountReceipt.targetUuid,
          'goalUuid': goalReceipt.targetUuid,
          'amount': 100.125,
          'note': '  Planned funding  ',
          'date': '2026-10-08T00:00:00Z'
        }
      }
    ]);
    final funded = await executor.executeReviewedBatch(
        entries: funding, origin: fundingOrigin, receiptStore: store);
    expect(funded.success, isTrue, reason: funded.message);
    final transactionReceipt = (await store.read(fundingOrigin, 0))!;
    const editOrigin = ReviewedActionOrigin(
        ownerUid: 'owner',
        conversationId: 'conversation',
        messageStorageId: 'edit');
    final edits = IndexedChatbotAction.parse([
      {
        'type': 'update_transaction',
        'payload': {
          'transactionUuid': transactionReceipt.targetUuid,
          'amount': 200.25
        }
      }
    ]);
    final edited = await executor.executeReviewedBatch(
        entries: edits, origin: editOrigin, receiptStore: store);
    expect(edited.success, isTrue, reason: edited.message);
    final tx = (await DBHelper.mInstance.getAllTransactions()).single;
    expect(tx.uuid, transactionReceipt.targetUuid);
    expect(tx.amount, 200.25);
    expect(tx.note, 'Planned funding');
    expect((await DBHelper.mInstance.getAllAccounts()).single.currentBalance,
        1200.25);
    expect((await DBHelper.mInstance.getAllGoals()).single.uuid,
        goalReceipt.targetUuid);
    expect(
        (await executor.executeReviewedBatch(
                entries: edits, origin: editOrigin, receiptStore: store))
            .success,
        isTrue);
    expect(await DBHelper.mInstance.getAllTransactions(), hasLength(1));

    // Seed the pre-acknowledgment crash point; the actual created goal and frozen
    // plan remain durable. Reconciliation repairs acknowledgment without creation.
    await HiveInitializer.instance.reviewedActionReceiptBox.put(
        goalReceipt.operationId,
        {...goalReceipt.toMap(), 'state': 'prepared', 'attemptStarted': true});
    expect(
        (await executor.executeReviewedBatch(
                entries: creates, origin: origin, receiptStore: store))
            .success,
        isTrue);
    expect(await DBHelper.mInstance.getAllGoals(), hasLength(1));
    expect((await store.read(origin, 2))!.state, ReviewedActionState.committed);
    const staleOrigin = ReviewedActionOrigin(
        ownerUid: 'owner',
        conversationId: 'conversation',
        messageStorageId: 'stale-edit');
    final stale = await store.prepare(
        origin: staleOrigin, rawActionIndex: 0, action: edits.single.action);
    final originalEditPlan = (await store.read(editOrigin, 0))!.mutationPlan!;
    await store.savePlan(
        origin: staleOrigin,
        rawActionIndex: 0,
        payloadHash: stale.payloadHash,
        mutationPlan: originalEditPlan);
    final rejected = await executor.executeReviewedBatch(
        entries: edits, origin: staleOrigin, receiptStore: store);
    expect(rejected.success, isFalse);
    expect((await store.read(staleOrigin, 0))!.state,
        ReviewedActionState.notApplied);
    expect((await DBHelper.mInstance.getAllAccounts()).single.currentBalance,
        1200.25);
    expect(
        (await DBHelper.mInstance.getAllTransactions()).single.amount, 200.25);
  });
}
