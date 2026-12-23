import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_storage/get_storage.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/services/chatbot_action_executor.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/services/reviewed_preference_update.dart';
import 'package:goal_x/storage/storage_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory root;
  late ReviewedActionReceiptStore store;
  late Box<Map> receipts;
  const origin = ReviewedActionOrigin(
      ownerUid: 'owner', conversationId: 'chat', messageStorageId: 'message');
  const action =
      ChatbotAction(type: ChatbotActionType.updatePreferences, payload: {
    'patch': {'smartSuggestions': false}
  });
  String? uid = 'owner';

  Future<void> open() async {
    Hive.init(root.path);
    receipts = await Hive.openBox<Map>('receipts');
    final guard = FinanceOwnerGuard.forTesting(
        currentAuthUid: () => uid,
        store: FinanceOwnerStore(
            stateBox: await Hive.openBox<Map>('owner'),
            archiveBox: await Hive.openBox<Map>('archive'),
            dataBoxes: [FinanceOwnerDataBox.fromBox('receipts', receipts)]));
    await guard.initializeWithResolvedAuth(uid);
    store = ReviewedActionReceiptStore(box: receipts, ownerGuard: guard);
  }

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('reviewed_preferences_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => root.path);
    await GetStorage.init();
  });
  setUp(() async {
    uid = 'owner';
    await GetStorage().erase();
    await open();
  });
  tearDown(() async {
    await receipts.clear();
    await Hive.close();
  });
  tearDownAll(() async {
    await GetStorage().erase();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await root.delete(recursive: true);
  });
  Future<ReviewedPreferenceUpdate> prepare() async {
    await store.preparePreferenceProposal(
        origin: origin, action: action, isCurrent: () => true);
    final receipt = (await store.read(origin, 0))!;
    return ReviewedPreferenceUpdate.restore(
        plan: receipt.mutationPlan!,
        action: action,
        origin: origin,
        rawActionIndex: 0);
  }

  Future<ChatbotActionExecutionResult> execute(ReviewedPreferenceUpdate update,
          {bool current = true}) =>
      ChatbotActionExecutor().executeReviewedBatch(
          entries: const [
            IndexedChatbotAction(rawActionIndex: 0, action: action)
          ],
          origin: origin,
          receiptStore: store,
          preferenceUpdates: {0: update},
          isCurrent: () => current);

  test('strict patch rejects arbitrary keys, mixed groups and coerced values',
      () {
    for (final patch in [
      <String, dynamic>{},
      {'ownerUid': 'another'},
      {'smartSuggestions': 'false'},
      {'currency': 'BTC'},
      {'currency': 'USD', 'notificationsEnabled': true},
      {'milestonesEnabled': null}
    ]) {
      expect(() => ReviewedPreferencePatch({'patch': patch}),
          throwsFormatException);
    }
  });
  test(
      'private proposal persists without applying; one Apply survives reopen and replay',
      () async {
    final update = await prepare();
    expect(StorageManager().goalPreferenceValues(), isEmpty);
    expect((await store.read(origin, 0))!.attemptStarted, false);
    await Hive.close();
    await open();
    expect((await execute(update)).success, true);
    expect(StorageManager().isAiSuggestionsEnabled(), false);
    await StorageManager().persistGoalPreferences(smartSuggestions: true);
    await Hive.close();
    await open();
    expect((await execute(update)).success, true);
    expect(StorageManager().isAiSuggestionsEnabled(), true,
        reason: 'Committed replay cannot overwrite a later manual change');
    expect(
        (await store.reviewState(
                origin: origin,
                entries: const [
                  IndexedChatbotAction(rawActionIndex: 0, action: action)
                ],
                reviewedActionContractVersion: 3))
            .applied,
        true);
  });
  test('interruption after settings flush reconciles original operation once',
      () async {
    final update = await prepare();
    final receipt = (await store.read(origin, 0))!;
    await store.beginAttempt(
        origin: origin, rawActionIndex: 0, payloadHash: receipt.payloadHash);
    await update.apply(isCurrent: () => true);
    await Hive.close();
    await open();
    expect((await execute(update)).success, true);
    expect((await store.read(origin, 0))!.state, ReviewedActionState.committed);
    expect(receipts.length, 1);
  });
  test('stale baseline and conversation changes cannot apply', () async {
    final update = await prepare();
    expect((await execute(update, current: false)).success, false);
    await StorageManager().persistGoalPreferences(smartSuggestions: true);
    expect((await execute(update)).success, false);
    expect(StorageManager().isAiSuggestionsEnabled(), true);
  });
  test('stored plan cannot be copied to another origin', () async {
    final update = await prepare();
    expect(
        () => ReviewedPreferenceUpdate.restore(
            plan: update.plan,
            action: action,
            origin: const ReviewedActionOrigin(
                ownerUid: 'another',
                conversationId: 'chat',
                messageStorageId: 'message'),
            rawActionIndex: 0),
        throwsStateError);
  });
  test('settings cannot share a batch with financial actions', () async {
    final update = await prepare();
    final result = await ChatbotActionExecutor().executeReviewedBatch(
        entries: const [
          IndexedChatbotAction(rawActionIndex: 0, action: action),
          IndexedChatbotAction(
              rawActionIndex: 1,
              action: ChatbotAction(
                  type: ChatbotActionType.createAccount,
                  payload: {'name': 'New'}))
        ],
        origin: origin,
        receiptStore: store,
        preferenceUpdates: {0: update});
    expect(result.success, false);
    expect(StorageManager().goalPreferenceValues(), isEmpty);
    expect((await store.read(origin, 0))!.attemptStarted, false);
  });
}
