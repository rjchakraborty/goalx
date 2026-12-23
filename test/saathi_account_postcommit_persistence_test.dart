import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/services/chatbot_action_executor.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:hive/hive.dart';

// Execute production addAccount and markDirty against temporary real Hive.
// Inject only the postcommit refresh fault; cloud upload is outside this test.
class _RefreshFailingAccountController extends AccountController {
  @override
  // Startup refresh is deliberately omitted to isolate the awaited write path.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<void> fetchAccounts() async {
    throw StateError('injected postcommit refresh failure');
  }
}

class _OfflineOutbox extends SyncOutboxService {
  @override
  // Retain real durable intents without starting a Firebase upload.
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<void> drain() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory directory;

  setUpAll(() async {
    Get.testMode = true;
    FinanceOwnerGuard.enableUnitTestBypass();
    directory = await Directory.systemTemp.createTemp('goalx_action_commit_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    await DBHelper.mInstance.clearFinanceData();
    Get.put<AccountController>(_RefreshFailingAccountController());
    Get.put<SyncOutboxService>(_OfflineOutbox());
  });

  tearDownAll(() async {
    Get.reset();
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  setUp(() async {
    await DBHelper.mInstance.clearFinanceData();
    await HiveInitializer.instance.syncOutboxBox.clear();
    await HiveInitializer.instance.reviewedActionReceiptBox.clear();
  });

  test('invalid account balance fields cannot create records or outbox intents',
      () async {
    for (final fields in <Map<String, dynamic>>[
      {'recordedBalance': 20000.75},
      {'currentBalance': 20000.75},
      {'balance': '200'},
      {'balance': null},
      {'balance': double.nan},
      {'balance': double.infinity},
      {'balance': 200, 'initialBalance': 300},
    ]) {
      final result = await ChatbotActionExecutor().execute(ChatbotAction(
        type: ChatbotActionType.createAccount,
        payload: {'name': 'Invalid balance', 'type': 'bankSavings', ...fields},
      ));
      expect(result.success, isFalse);
      expect(await DBHelper.mInstance.getAllAccountsForSync(), isEmpty);
      expect(HiveInitializer.instance.syncOutboxBox.length, 0);
    }
  });

  test('supported account balances preserve zero decimals and legacy aliases',
      () async {
    final cases = <Map<String, dynamic>>[
      {},
      {'balance': 0},
      {'balance': 20000.75},
      {'initialBalance': 25.5},
      {'balance': 100, 'initialBalance': 100},
    ];
    for (var i = 0; i < cases.length; i++) {
      final fields = cases[i];
      final name = 'Supported balance $i';
      final result = await ChatbotActionExecutor().execute(ChatbotAction(
        type: ChatbotActionType.createAccount,
        payload: {'name': name, 'type': 'bankSavings', ...fields},
      ));
      expect(result.success, isTrue);
      final rows = await DBHelper.mInstance.getAllAccountsForSync();
      expect(rows.singleWhere((row) => row.name == name).currentBalance,
          fields['balance'] ?? fields['initialBalance'] ?? 0);
    }
    expect(HiveInitializer.instance.syncOutboxBox.length, cases.length);
  });

  test('postcommit account refresh cannot report a durable save as unapplied',
      () async {
    const action = ChatbotAction(
      type: ChatbotActionType.createAccount,
      payload: {'name': 'Repair account', 'balance': 1000},
    );
    final executor = ChatbotActionExecutor();

    final first = await executor.executeAll([action]);
    expect(first.success, isTrue);
    final firstRows = await DBHelper.mInstance.getAllAccountsForSync();
    expect(firstRows, hasLength(1));
    expect(firstRows.single.currentBalance, 1000);
    expect(HiveInitializer.instance.syncOutboxBox.length, 1);

    expect(AccountController.to.lastAddedAccountUuid, firstRows.single.uuid);
  });

  test('reviewed account commit rejects replay and survives disk reopen',
      () async {
    const origin = ReviewedActionOrigin(
        ownerUid: 'owner',
        conversationId: 'conversation',
        messageStorageId: 'message');
    final hive = HiveInitializer.instance;
    final guard = FinanceOwnerGuard.forTesting(
      currentAuthUid: () => origin.ownerUid,
      store: FinanceOwnerStore(
        stateBox: hive.financeOwnerStateBox,
        archiveBox: hive.financeOwnerArchiveBox,
        dataBoxes: [
          FinanceOwnerDataBox.fromBox(HiveBoxNames.reviewedActionReceipts,
              hive.reviewedActionReceiptBox)
        ],
      ),
    );
    await guard.initializeWithResolvedAuth(origin.ownerUid);
    final store = ReviewedActionReceiptStore(
        box: hive.reviewedActionReceiptBox, ownerGuard: guard);
    final receipt = await store.prepare(
        origin: origin,
        rawActionIndex: 0,
        action: const ChatbotAction(
            type: ChatbotActionType.createAccount,
            payload: {'name': 'Repair account', 'balance': 1000}));
    final commit =
        store.commitFor(origin: origin, rawActionIndex: 0, receipt: receipt);
    final account = Account(
        uuid: receipt.targetUuid,
        name: 'Repair account',
        accountType: 'bankSavings',
        currentBalance: 1000);
    await AccountController.to.addReviewedAccount(account, commit);
    expect((await store.read(origin, 0))!.state, ReviewedActionState.committed);
    await expectLater(AccountController.to.addReviewedAccount(account, commit),
        throwsStateError);
    final rows = await DBHelper.mInstance.getAllAccountsForSync();
    expect(rows, hasLength(1));
    expect(rows.single.uuid, receipt.targetUuid);
    expect(rows.every((row) => row.name == 'Repair account'), isTrue);
    expect(rows.every((row) => row.currentBalance == 1000), isTrue);

    await HiveInitializer.instance.accountBox.close();
    await HiveInitializer.instance.syncOutboxBox.close();
    final reopenedAccounts = await Hive.openBox<Account>(HiveBoxNames.accounts);
    final reopenedOutbox = await Hive.openBox<Map>(HiveBoxNames.syncOutbox);
    await hive.reviewedActionReceiptBox.close();
    final reopenedReceipts =
        await Hive.openBox<Map>(HiveBoxNames.reviewedActionReceipts);
    expect(reopenedAccounts.length, 1);
    expect(reopenedOutbox.length, 1);
    expect(reopenedReceipts.get(receipt.operationId)!['state'], 'committed');
    final accountUuids = reopenedAccounts.values.map((row) => row.uuid).toSet();
    expect(
        reopenedOutbox.values.map((row) => row['uuid']).toSet(), accountUuids);
    expect(reopenedOutbox.values.every((row) => row['entity'] == 'account'),
        isTrue);
  });
}
