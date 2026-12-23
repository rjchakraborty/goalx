import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/services/sync_outbox_service.dart';

class _OfflineOperationOutbox extends SyncOutboxService {
  bool failOperationWrite = false;

  @override
  // Preserve real Hive writes; no Firebase provider is simulated.
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<void> drain() async {}

  @override
  Future<void> ensureOperationDirty(String entity, String uuid,
      {required String operationId}) async {
    if (failOperationWrite) throw StateError('injected outbox write failure');
    return super.ensureOperationDirty(entity, uuid, operationId: operationId);
  }

  @override
  Future<void> ensureFinancialOperation(Map<String, dynamic> operation) async {
    if (failOperationWrite) throw StateError('injected outbox write failure');
    return super.ensureFinancialOperation(operation);
  }
}

class _FailingPresentationAccountController extends AccountController {
  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<void> fetchAccounts() async {
    throw StateError('injected presentation failure');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  const origin = ReviewedActionOrigin(
    ownerUid: 'receipt-owner',
    conversationId: 'conversation',
    messageStorageId: 'message',
  );
  late Directory directory;
  late ReviewedActionReceiptStore receipts;
  late ReviewedActionReceipt receipt;
  late ReviewedActionCommit commit;
  late Account account;
  late SavingsGoal goal;
  late _OfflineOperationOutbox outbox;

  setUpAll(() async {
    Get.testMode = true;
    FinanceOwnerGuard.enableUnitTestBypass();
    directory = await Directory.systemTemp.createTemp('goalx-action-journal-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    await HiveInitializer.instance.init();
  });

  setUp(() async {
    Get.reset();
    // Previous fault cases intentionally retain unrecoverable fixture journals.
    // Reset those fixtures before the production clear guard is exercised.
    await HiveInitializer.instance.ledgerMutationBox.clear();
    await HiveInitializer.instance.reviewedActionReceiptBox.clear();
    await DBHelper.mInstance.clearFinanceData();
    final hive = HiveInitializer.instance;
    await hive.syncOutboxBox.clear();
    await hive.reviewedActionReceiptBox.clear();
    // Receipt ownership uses the actual guard state machine. DBHelper's model
    // test bypass and path provider remain explicit controlled boundaries.
    final ownerState = await Hive.openBox<Map>('receipt-test-owner-state');
    final ownerArchive = await Hive.openBox<Map>('receipt-test-owner-archive');
    await ownerState.clear();
    await ownerArchive.clear();
    final guard = FinanceOwnerGuard.forTesting(
      currentAuthUid: () => origin.ownerUid,
      store: FinanceOwnerStore(
        stateBox: ownerState,
        archiveBox: ownerArchive,
        dataBoxes: [
          FinanceOwnerDataBox.fromBox(
              'receipts', hive.reviewedActionReceiptBox),
        ],
      ),
    );
    await guard.initializeWithResolvedAuth(origin.ownerUid);
    receipts = ReviewedActionReceiptStore(
        box: hive.reviewedActionReceiptBox, ownerGuard: guard);
    account = Account(
        uuid: 'account',
        name: 'Savings',
        accountType: 'bankSavings',
        currentBalance: 1000);
    goal = SavingsGoal(
        uuid: 'goal',
        title: 'Goal',
        type: 'custom',
        priority: 'medium',
        targetAmount: 500,
        targetDate: DateTime.utc(2030));
    await DBHelper.mInstance.putAccount(account);
    await DBHelper.mInstance.putGoal(goal);
    receipt = await receipts.prepare(
      origin: origin,
      rawActionIndex: 0,
      action: const ChatbotAction(
        type: ChatbotActionType.addTransaction,
        payload: {
          'accountUuid': 'account',
          'goalUuid': 'goal',
          'amount': 100.125
        },
      ),
    );
    commit =
        receipts.commitFor(origin: origin, rawActionIndex: 0, receipt: receipt);
    outbox = _OfflineOperationOutbox();
    Get.put<SyncOutboxService>(outbox);
  });

  tearDown(Get.reset);

  tearDownAll(() async {
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  AccountTransaction transaction([double amount = 100.125]) =>
      AccountTransaction(
        uuid: receipt.targetUuid,
        accountUuid: account.uuid,
        accountId: account.id,
        accountName: account.name,
        goalUuid: goal.uuid,
        amount: amount,
        type: 'credit',
        date: DateTime.utc(2026, 10, 8),
      );

  Future<int> crashJournal(
      {required bool committed,
      required bool wroteTx,
      Map<String, dynamic>? beforeTransaction}) async {
    final tx = transaction();
    account.currentBalance = 899.875;
    await DBHelper.mInstance.putAccount(account);
    if (wroteTx) await DBHelper.mInstance.putTransaction(tx);
    return DBHelper.mInstance.putLedgerMutation({
      'phase': committed ? 'committed' : 'prepared',
      'operationId': 'crash-operation',
      'accountUuid': account.uuid,
      'beforeBalance': 1000.0,
      'transactionUuid': tx.uuid,
      'beforeTransaction': beforeTransaction,
      'beforeTransactionId': 0,
      if (committed) 'afterTransaction': tx.toJson(),
      'reviewedAction': commit.toJournal(),
    });
  }

  test(
      'postcommit presentation failure keeps exact ledger and committed receipt',
      () async {
    Get.put<AccountController>(_FailingPresentationAccountController());
    final result = await LedgerService(receiptStore: receipts).record(
      account: account,
      goalUuid: goal.uuid,
      amount: 100.125,
      date: DateTime.utc(2026, 10, 8),
      type: TransactionType.credit,
      reviewedAction: commit,
    );
    expect(result.isSuccess, isTrue);
    expect(
        (await DBHelper.mInstance.getAccountByUuid(account.uuid))!
            .currentBalance,
        1100.125);
    final rows = await DBHelper.mInstance.getAllTransactions();
    expect(rows, hasLength(1));
    expect(rows.single.uuid, receipt.targetUuid);
    expect(rows.single.amount, 100.125);
    expect(
        (await receipts.read(origin, 0))!.state, ReviewedActionState.committed);
    expect(HiveInitializer.instance.ledgerMutationBox.isEmpty, isTrue);
    expect(HiveInitializer.instance.syncOutboxBox.length, 1);
  });

  test(
      'outbox failure after commit retains journal and recovery never reverses it',
      () async {
    outbox.failOperationWrite = true;
    final result = await LedgerService(receiptStore: receipts).record(
      account: account,
      goalUuid: goal.uuid,
      amount: 100.125,
      date: DateTime.utc(2026, 10, 8),
      type: TransactionType.credit,
      reviewedAction: commit,
    );
    expect(result.isSuccess, isTrue);
    expect(result.warning, contains('Sync will retry'));
    expect(HiveInitializer.instance.ledgerMutationBox.values.single['phase'],
        'committed');
    expect(
        (await receipts.read(origin, 0))!.state, ReviewedActionState.committed);
    outbox.failOperationWrite = false;
    final restarted = LedgerService(receiptStore: receipts);
    await Future.wait([
      restarted.recoverPendingMutations(),
      restarted.recoverPendingMutations()
    ]);
    expect(HiveInitializer.instance.ledgerMutationBox.isEmpty, isTrue);
    expect(HiveInitializer.instance.syncOutboxBox.length, 1);
    expect(
        (await DBHelper.mInstance.getAccountByUuid(account.uuid))!
            .currentBalance,
        1100.125);
    expect(await DBHelper.mInstance.getAllTransactions(), hasLength(1));
  });

  for (final wroteTx in [false, true]) {
    test('prepared crash with wroteTx=$wroteTx rolls back exact preimage',
        () async {
      await crashJournal(committed: false, wroteTx: wroteTx);
      await LedgerService(receiptStore: receipts).recoverPendingMutations();
      expect(
          (await DBHelper.mInstance.getAccountByUuid(account.uuid))!
              .currentBalance,
          1000);
      expect(await DBHelper.mInstance.getAllTransactions(), isEmpty);
      expect((await receipts.read(origin, 0))!.state,
          ReviewedActionState.notApplied);
      expect(HiveInitializer.instance.ledgerMutationBox.isEmpty, isTrue);
      expect(HiveInitializer.instance.syncOutboxBox.isEmpty, isTrue);
    });
  }

  test('committed crash repairs receipt and deduplicates existing sync intent',
      () async {
    await crashJournal(committed: true, wroteTx: true);
    await outbox.ensureOperationDirty('transaction', receipt.targetUuid,
        operationId: 'crash-operation');
    await LedgerService(receiptStore: receipts).recoverPendingMutations();
    expect(
        (await receipts.read(origin, 0))!.state, ReviewedActionState.committed);
    expect(HiveInitializer.instance.syncOutboxBox.length, 1);
    expect(await DBHelper.mInstance.getAllTransactions(), hasLength(1));
    expect(
        (await DBHelper.mInstance.getAccountByUuid(account.uuid))!
            .currentBalance,
        899.875);
  });

  test(
      'wrong receipt acknowledgment remains pending and never rolls back commit',
      () async {
    final key = await crashJournal(committed: true, wroteTx: true);
    final journal = Map<String, dynamic>.from(
        HiveInitializer.instance.ledgerMutationBox.get(key)!);
    journal['reviewedAction'] = {...commit.toJournal(), 'payloadHash': 'wrong'};
    await DBHelper.mInstance.updateLedgerMutation(key, journal);
    await expectLater(
        LedgerService(receiptStore: receipts).recoverPendingMutations(),
        throwsStateError);
    expect(HiveInitializer.instance.ledgerMutationBox.length, 1);
    expect(
        (await DBHelper.mInstance.getAccountByUuid(account.uuid))!
            .currentBalance,
        899.875);
    expect(await DBHelper.mInstance.getAllTransactions(), hasLength(1));
    expect(
        (await receipts.read(origin, 0))!.state, ReviewedActionState.prepared);
  });

  test('prepared journal with wrong receipt cannot change finance preimages',
      () async {
    final key = await crashJournal(committed: false, wroteTx: true);
    final journal = Map<String, dynamic>.from(
        HiveInitializer.instance.ledgerMutationBox.get(key)!);
    journal['reviewedAction'] = {...commit.toJournal(), 'payloadHash': 'wrong'};
    await DBHelper.mInstance.updateLedgerMutation(key, journal);
    await expectLater(
        LedgerService(receiptStore: receipts).recoverPendingMutations(),
        throwsStateError);
    expect(
        (await DBHelper.mInstance.getAccountByUuid(account.uuid))!
            .currentBalance,
        899.875);
    expect(await DBHelper.mInstance.getAllTransactions(), hasLength(1));
    expect(HiveInitializer.instance.ledgerMutationBox.length, 1);
    expect(HiveInitializer.instance.syncOutboxBox.isEmpty, isTrue);
  });

  test('committed journal with missing finance cannot acknowledge a receipt',
      () async {
    await crashJournal(committed: true, wroteTx: false);
    await expectLater(
        LedgerService(receiptStore: receipts).recoverPendingMutations(),
        throwsStateError);
    expect(
        (await receipts.read(origin, 0))!.state, ReviewedActionState.prepared);
    expect(HiveInitializer.instance.ledgerMutationBox.length, 1);
    expect(HiveInitializer.instance.syncOutboxBox.isEmpty, isTrue);
  });

  for (final committed in [false, true]) {
    test('edit crash committed=$committed preserves exact selected outcome',
        () async {
      final original = transaction();
      await DBHelper.mInstance.putTransaction(original);
      final editReceipt = await receipts.prepare(
        origin: origin,
        rawActionIndex: 1,
        action: ChatbotAction(
            type: ChatbotActionType.updateTransaction,
            payload: {'transactionUuid': original.uuid, 'amount': 200.25}),
      );
      final editCommit = receipts.commitFor(
          origin: origin, rawActionIndex: 1, receipt: editReceipt);
      final edited = AccountTransaction.fromJson(original.toJson())
        ..id = original.id
        ..amount = 200.25;
      account.currentBalance = 799.75;
      await DBHelper.mInstance.putAccount(account);
      await DBHelper.mInstance.putTransaction(edited);
      await DBHelper.mInstance.putLedgerMutation({
        'phase': committed ? 'committed' : 'prepared',
        'operationId': 'edit-crash',
        'accountUuid': account.uuid,
        'beforeBalance': 899.875,
        'transactionUuid': original.uuid,
        'beforeTransaction': original.toJson(),
        'beforeTransactionId': original.id,
        if (committed) 'afterTransaction': edited.toJson(),
        'reviewedAction': editCommit.toJournal(),
      });
      await LedgerService(receiptStore: receipts).recoverPendingMutations();
      expect(
          (await DBHelper.mInstance.getAccountByUuid(account.uuid))!
              .currentBalance,
          committed ? 799.75 : 899.875);
      final rows = await DBHelper.mInstance.getAllTransactions();
      expect(rows, hasLength(1));
      expect(rows.single.uuid, original.uuid);
      expect(rows.single.amount, committed ? 200.25 : 100.125);
      expect(
          (await receipts.read(origin, 1))!.state,
          committed
              ? ReviewedActionState.committed
              : ReviewedActionState.notApplied);
      expect(HiveInitializer.instance.ledgerMutationBox.isEmpty, isTrue);
      expect(HiveInitializer.instance.syncOutboxBox.length, committed ? 1 : 0);
    });
  }

  test('same sync operation cannot target another entity', () async {
    await outbox.ensureOperationDirty('transaction', 'first',
        operationId: 'same');
    await expectLater(
        outbox.ensureOperationDirty('transaction', 'other',
            operationId: 'same'),
        throwsStateError);
    expect(
        HiveInitializer.instance.syncOutboxBox.values.single['uuid'], 'first');
  });
}
