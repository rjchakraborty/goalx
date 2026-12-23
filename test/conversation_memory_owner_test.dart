import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Exercise actual FlutterFire wrappers with controlled native boundaries.
// ignore: depend_on_referenced_packages
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:cloud_firestore_platform_interface/src/pigeon/messages.pigeon.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
// Reject any callable attempt; these controller cases must remain local-only.
// ignore: depend_on_referenced_packages
import 'package:cloud_functions_platform_interface/src/pigeon/messages.pigeon.dart'
    as functions_pigeon;
import 'package:firebase_core/firebase_core.dart' hide FirebaseService;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/firebase/firebase_service.dart';
import 'package:goal_x/firebase_options.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/ai_chatbot_controller.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_navigation.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/conversation_list_controller.dart';
import 'package:goal_x/modules/ai_chatbot/models/conversation.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/models/clarification_question.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_turn.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_journal_bank.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_memory_service.dart';
import 'package:goal_x/modules/ai_chatbot/widgets/clarification_question_card.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/services/saathi_callable_client.dart';
import 'package:goal_x/storage/key_value_store.dart';
import 'package:hive/hive.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  late Directory directory;
  late _ControlledAuth auth;
  late FirebaseAuthPlatform previousAuth;
  late FirebaseController controller;
  late FinanceOwnerGuard guard;
  final attempts = <DocumentReferenceRequest>[];
  final conversationUpdates = <DocumentReferenceRequest>[];
  var callableAttempts = 0;
  const speechChannel = MethodChannel('plugin.csdcorp.com/speech_to_text');
  final speechCalls = <String>[];
  Completer<void>? speechInitializeHold;
  Completer<void>? speechCancelHold;
  Completer<void>? speechPermissionHold;

  Future<void> speechEvent(String method, Object argument) async {
    final completed = Completer<void>();
    binding.channelBuffers.push(
        speechChannel.name,
        const StandardMethodCodec()
            .encodeMethodCall(MethodCall(method, argument)),
        (_) => completed.complete());
    await completed.future;
  }

  Future<void> speechWords(String words, {bool finalResult = false}) =>
      speechEvent(
          'textRecognition',
          jsonEncode({
            'alternates': [
              {'recognizedWords': words, 'confidence': 0.9}
            ],
            'finalResult': finalResult,
          }));
  Completer<void>? sdkHold;
  Completer<void>? sdkEntered;
  Future<void>? pendingSdkCleanup;
  String? sdkHoldOwner;
  final channel = BasicMessageChannel<Object?>(
    'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.documentReferenceSet',
    FirebaseFirestoreHostApi.pigeonChannelCodec,
  );
  final updateChannel = BasicMessageChannel<Object?>(
    'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.documentReferenceUpdate',
    const _OutgoingUpdateCodec(),
  );
  final callableChannel = BasicMessageChannel<Object?>(
    'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call',
    functions_pigeon.CloudFunctionsHostApi.pigeonChannelCodec,
  );

  Future<void> activate(String uid, {bool anonymous = false}) async {
    await guard.beginTransition();
    auth.publish(uid, anonymous: anonymous);
    await guard.reconcileAfterAuth(uid);
    auth.publish(uid, anonymous: anonymous);
    expect(guard.isActiveFor(uid), isTrue);
    expect(controller.firebaseUser.value!.uid, uid);
  }

  Future<ConversationMemoryService> seed(String owner) async {
    await DBHelper.mInstance.saveConversationContext(ConversationContext(
      userId: owner,
      collectedData: jsonEncode({
        'private_answer': '$owner-only',
        ConversationMemoryService.guideProfileKey: {'pace': '$owner-pace'},
      }),
      transcript: jsonEncode([
        {'role': 'user', 'content': '$owner-private-transcript'}
      ]),
    ));
    final service = ConversationMemoryService();
    expect((await service.hydrate())['private_answer'], '$owner-only');
    return service;
  }

  Future<void> seedController(String owner,
      {bool transcript = true,
      String? conversationId,
      String? bindingOwner,
      bool includeUser = false}) async {
    expect(SaathiCallableClient.instance.pending.forUser(owner), isEmpty);
    await DBHelper.mInstance.saveConversationContext(ConversationContext(
      userId: owner,
      collectedData: jsonEncode({
        'owner_marker': owner,
        if (conversationId != null)
          '_conversationBinding': {
            'ownerUid': bindingOwner ?? owner,
            'conversationId': conversationId,
          },
        ConversationMemoryService.guideProfileKey: {'pace': '$owner-pace'},
      }),
      // No question/pending request: actual hydration follows its free local
      // suggestion branch, persisting through both production memory sinks.
      transcript: jsonEncode([
        if (includeUser)
          {
            'role': 'user',
            'text': 'My latest request',
            'storageId': '$owner-user'
          },
        if (transcript)
          {
            'role': 'bot',
            'text': '$owner private statement.',
            'storageId': owner
          }
      ]),
    ));
  }

  Future<ConversationListController> selectConversation(String id) async {
    final list = Get.put(ConversationListController(
      conversationStream: (_) => Stream<List<Conversation>>.value(const []),
    ));
    await _until(() => !list.isLoading.value);
    list.currentConversationId.value = id;
    return list;
  }

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('memory-owner-');
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => directory.path);
    TestFirebaseCoreHostApi.setUp(_ConfiguredCore());
    previousAuth = FirebaseAuthPlatform.instance;
    auth = _ControlledAuth()..publish('memory-bootstrap');
    FirebaseAuthPlatform.instance = auth;
    // Match main.dart: resolve Auth and guard before permanent controllers.
    await FirebaseService.initializeFirebase();
    await GoalXKeyValueStore.initialize();
    await GoalXKeyValueStore().write('ai_suggestions_enabled', false);
    guard = FinanceOwnerGuard.instance;
    await guard.initializeWithResolvedAuth('memory-bootstrap');
    controller = Get.put(FirebaseController());
    await controller.initialize();
    messenger.setMockDecodedMessageHandler<Object?>(channel, (message) async {
      final request =
          (message! as List<Object?>)[1] as DocumentReferenceRequest;
      attempts.add(request);
      if (sdkHoldOwner == null || request.data?['userId'] == sdkHoldOwner) {
        if (sdkEntered != null && !sdkEntered!.isCompleted) {
          sdkEntered!.complete();
        }
        await sdkHold?.future;
      }
      // Reject rather than simulate remote acceptance. No backend is invoked.
      return <Object?>[
        'recording-boundary',
        'No remote operation performed.',
        null
      ];
    });
    messenger.setMockDecodedMessageHandler<Object?>(updateChannel,
        (message) async {
      conversationUpdates
          .add((message! as List<Object?>)[1] as DocumentReferenceRequest);
      return <Object?>[
        'recording-boundary',
        'No remote update performed.',
        null
      ];
    });
    messenger.setMockDecodedMessageHandler<Object?>(callableChannel, (_) async {
      callableAttempts++;
      return <Object?>[
        'recording-boundary',
        'Callable forbidden in this test.',
        null
      ];
    });
  });

  setUp(() {
    speechCalls.clear();
    speechInitializeHold = null;
    speechCancelHold = null;
    speechPermissionHold = null;
    messenger.setMockMethodCallHandler(speechChannel, (call) async {
      speechCalls.add(call.method);
      if (call.method == 'initialize') await speechInitializeHold?.future;
      if (call.method == 'cancel') await speechCancelHold?.future;
      if (call.method == 'has_permission') await speechPermissionHold?.future;
      return true;
    });
    attempts.clear();
    conversationUpdates.clear();
    callableAttempts = 0;
    sdkHold = null;
    sdkEntered = null;
    pendingSdkCleanup = null;
    sdkHoldOwner = null;
  });
  tearDown(() async {
    if (speechInitializeHold?.isCompleted == false) {
      speechInitializeHold!.complete();
    }
    if (speechCancelHold?.isCompleted == false) speechCancelHold!.complete();
    if (speechPermissionHold?.isCompleted == false) {
      speechPermissionHold!.complete();
    }
    if (Get.isRegistered<AIChatbotController>()) {
      await Get.find<AIChatbotController>().stopVoiceInput();
      await Get.delete<AIChatbotController>(force: true);
    }
    if (Get.isRegistered<ConversationListController>()) {
      await Get.delete<ConversationListController>(force: true);
    }
    if (sdkHold != null && !sdkHold!.isCompleted) sdkHold!.complete();
    if (pendingSdkCleanup != null) {
      try {
        await pendingSdkCleanup!.timeout(const Duration(seconds: 3));
      } catch (_) {
        // Drain after a primary failure; retain that assertion/timeout rather
        // than leave an old continuation alive for the next fixture.
      }
    }
    sdkHold = null;
    sdkEntered = null;
    pendingSdkCleanup = null;
  });
  tearDownAll(() async {
    messenger.setMockMethodCallHandler(speechChannel, null);
    await Get.deleteAll(force: true);
    await auth.close();
    FirebaseAuthPlatform.instance = previousAuth;
    await Hive.close();
    messenger.setMockDecodedMessageHandler<Object?>(channel, null);
    messenger.setMockDecodedMessageHandler<Object?>(updateChannel, null);
    messenger.setMockDecodedMessageHandler<Object?>(callableChannel, null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), null);
    await directory.delete(recursive: true);
  });

  test('startup replay leaves a fresh owner without a conversation record', () async {
    await activate('startup-empty-owner');
    final before = _contextsJson();
    final writes = attempts.length;
    await ConversationMemoryService().replayPendingTranscriptOnStartup();
    expect(_contextsJson(), before);
    expect(attempts.length, writes);
    expect(callableAttempts, 0);
  });

  test('startup replay rejects a retained service after owner transition', () async {
    await activate('startup-old-owner');
    final stale = await seed('startup-old-owner');
    await activate('startup-new-owner');
    final before = _contextsJson();
    final archive = _archiveJson();
    final writes = attempts.length;
    await stale.replayPendingTranscriptOnStartup();
    expect(_contextsJson(), before);
    expect(_archiveJson(), archive);
    expect(attempts.length, writes);
    expect(callableAttempts, 0);
  });

  test(
      'a retained owner operation cannot enter the next owner local or SDK path',
      () async {
    const a = 'memory-race-a';
    const b = 'memory-race-b';
    await activate(a);
    final service = await seed(a);
    // Real guard transition: no active A lease is forced past closing.
    await guard.beginTransition();
    auth.publish(b);
    expect(controller.firebaseUser.value!.uid, a);
    await guard.reconcileAfterAuth(b);
    expect(guard.isActiveFor(b), isTrue);
    expect(HiveInitializer.instance.conversationBox.values, isEmpty);
    final archiveBefore = _archiveJson();
    // The cached async ensure yields at the actual owner-ready/publication gap.
    final pending = service.persist(
        {'private_answer': '$a-continuation'}, ConversationState.responding);
    auth.publish(b);
    expect(await pending, isFalse);
    final observation = <String, Object>{
      'activeOwnerIsB': guard.isActiveFor(b),
      'foreignContextsInBLocalBox': HiveInitializer
          .instance.conversationBox.values
          .where((row) => row.userId == a)
          .length,
      'aPayloadAttemptedUnderBPath': attempts
          .where((request) =>
              request.path.startsWith('users/$b/') &&
              request.data?['userId'] == a)
          .length,
      'aArchiveUnchanged': _archiveJson() == archiveBefore,
    };
    // In-memory archive view only; no reopened-archive durability claim.
    // ignore: avoid_print
    print('memory-owner-observation: ${jsonEncode(observation)}');
    expect(observation, {
      'activeOwnerIsB': true,
      'foreignContextsInBLocalBox': 0,
      'aPayloadAttemptedUnderBPath': 0,
      'aArchiveUnchanged': true,
    });
  });

  test(
      'same UID new epoch rejects old instance while replacement remains usable',
      () async {
    const owner = 'memory-same-uid';
    await activate(owner);
    final stale = await seed(owner);
    final epoch = guard.sessionEpoch;
    final before = _contextsJson();
    await activate(owner);
    expect(guard.sessionEpoch, greaterThan(epoch));
    expect(
        await stale.persist(
            {'private_answer': 'stale-epoch'}, ConversationState.responding),
        isFalse);
    expect(_contextsJson(), before);
    expect(attempts, isEmpty);
    expect(stale.snapshot, isEmpty);
    final fresh = ConversationMemoryService();
    expect(
        await fresh
            .persist({'new_session': 'current'}, ConversationState.listening),
        isTrue);
    expect(
        HiveInitializer.instance.conversationBox.values.single
            .collectedDataMap['new_session'],
        'current');
    expect(attempts.single.data?['userId'], owner);
  });

  test(
      'local tool journal survives A to B to A selection and a fresh memory service',
      () async {
    const owner = 'journal-switch-owner';
    await activate(owner);
    var memory = await seed(owner);
    final turn = SaraToolTurn.start(
        ownerUid: owner,
        conversationId: 'chat-a',
        sourceKey: 'source-a',
        snapshotRevision: 'a' * 64,
        asOf: DateTime(2026, 10, 21),
        initialPrompt: 'PRIVATE-PAID-PROMPT');
    Map<String, dynamic> selected(String id) => {
          'transcript': '[]',
          '_conversationBinding': {'ownerUid': owner, 'conversationId': id}
        };
    expect(
        await memory.replaceConversation(
            selected('chat-a'), ConversationState.listening,
            isCurrent: () => true),
        true);
    expect(await memory.setSaraToolTurn(turn.toJson()), true);
    expect(
        await memory.replaceConversation({
          ...selected('chat-b'),
          // A remote snapshot cannot replace the local bank or inject a journal.
          '_saraToolTurn': {'forged': true}, '_saraToolTurns': {'forged': true}
        }, ConversationState.listening, isCurrent: () => true),
        true);
    expect(memory.snapshot.containsKey('_saraToolTurn'), false);
    expect(
        SaraToolJournalBank.fromLocal(memory.snapshot['_saraToolTurns'],
                ownerUid: owner)
            .forConversation('chat-a')!
            .toJson(),
        turn.toJson());
    memory.invalidate();
    memory = ConversationMemoryService();
    await memory.hydrate();
    expect(
        await memory.replaceConversation(
            selected('chat-a'), ConversationState.listening,
            isCurrent: () => true),
        true);
    expect(memory.snapshot['_saraToolTurn'], turn.toJson());
    await memory.syncSnapshotToCloud();
    expect(attempts, isNotEmpty);
    for (final request in attempts) {
      expect(jsonEncode(request.data), isNot(contains('PRIVATE-PAID-PROMPT')));
      expect(jsonEncode(request.data), isNot(contains('_saraToolTurns')));
    }
    await HiveInitializer.instance.conversationBox.flush();
    final copy = await Directory.systemTemp.createTemp('tool-journal-reopen-');
    try {
      await File(HiveInitializer.instance.conversationBox.path!)
          .copy('${copy.path}/journal_copy.hive');
      final reopened = await Hive.openBox<ConversationContext>('journal_copy',
          path: copy.path);
      expect(reopened.values.single.collectedDataMap['_saraToolTurn'],
          turn.toJson());
      await reopened.close();
    } finally {
      await copy.delete(recursive: true);
    }
    expect(await memory.reset(syncToCloud: false), true);
    expect(memory.snapshot.containsKey('_saraToolTurn'), false);
    expect(
        await memory.replaceConversation(
            selected('chat-a'), ConversationState.listening,
            isCurrent: () => true),
        true);
    expect(memory.snapshot['_saraToolTurn'], turn.toJson());
    expect(
        await memory.forgetSaraToolConversation('chat-a',
            isCurrent: () => true),
        true);
    expect(
        await memory.replaceConversation(
            selected('chat-a'), ConversationState.listening,
            isCurrent: () => true),
        true);
    expect(memory.snapshot.containsKey('_saraToolTurn'), false);
    expect(memory.snapshot.containsKey('_saraToolTurns'), false);
  });

  test(
      'completed lookup retirement has exact durable proof and cannot change its identity',
      () async {
    const owner = 'lookup-retirement-owner';
    await activate(owner);
    final memory = await seed(owner);
    final pending = SaathiCallableClient.instance.pending;
    final request = (await pending.getOrCreate(
            uid: owner,
            feature: 'chat',
            sourceKey: 'source-a:tool:1',
            requestHash: 'a' * 64))
        .request;
    Future<bool> retire(
            {String? resultHash, String? uid, bool current = true}) =>
        memory.recordSaraLookupRetirement(
            ownerUid: uid ?? owner,
            requestId: request.requestId,
            sourceKey: request.sourceKey,
            requestHash: request.requestHash,
            resultHash: resultHash ?? 'b' * 64,
            isCurrent: () => current,
            protectedRequestIds: {request.requestId});
    expect(await retire(), true);
    expect(await retire(), true);
    expect(await retire(resultHash: 'c' * 64), false);
    expect(await retire(uid: 'different-owner'), false);
    expect(await retire(current: false), false);
    final stored = HiveInitializer.instance.conversationBox.values.single;
    expect(
        ConversationMemoryService.hasSaraLookupRetirement(
            stored.collectedDataMap,
            ownerUid: owner,
            requestId: request.requestId,
            sourceKey: request.sourceKey,
            requestHash: request.requestHash,
            resultHash: 'b' * 64),
        true);
    // Recording the outcome alone does not acknowledge an unknown/live request.
    expect(pending.forUser(owner).single.requestId, request.requestId);
    await memory.reset(syncToCloud: false);
    await memory.replaceConversation({
      'transcript': '[]',
      '_conversationBinding': {
        'ownerUid': owner,
        'conversationId': 'another-chat'
      }
    }, ConversationState.listening, isCurrent: () => true);
    await HiveInitializer.instance.conversationBox.flush();
    final copy =
        await Directory.systemTemp.createTemp('lookup-retirement-reopen-');
    try {
      await File(HiveInitializer.instance.conversationBox.path!)
          .copy('${copy.path}/retirement_copy.hive');
      final reopened = await Hive.openBox<ConversationContext>(
          'retirement_copy',
          path: copy.path);
      expect(
          ConversationMemoryService.hasSaraLookupRetirement(
              reopened.values.single.collectedDataMap,
              ownerUid: owner,
              requestId: request.requestId,
              sourceKey: request.sourceKey,
              requestHash: request.requestHash,
              resultHash: 'b' * 64),
          true);
      await reopened.close();
    } finally {
      await copy.delete(recursive: true);
    }
    await memory.syncSnapshotToCloud();
    expect(jsonEncode(attempts.map((request) => request.data).toList()),
        isNot(contains('_saraLookupRetirements')));
    await pending.remove(owner, request.requestId);
  });

  test('missing app attestation cannot retire or acknowledge a pending lookup',
      () async {
    expect(FirebaseAppCheckService.isActivated, false);
    const owner = 'controller-unattested-recovery';
    await activate(owner);
    await seedController(owner,
        conversationId: 'selected-chat', includeUser: true);
    await selectConversation('selected-chat');
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    final pending = SaathiCallableClient.instance.pending;
    final request = (await pending.getOrCreate(
            uid: owner,
            feature: 'chat',
            sourceKey: 'orphan-source:tool:1',
            requestHash: 'a' * 64))
        .request;
    try {
      await chat.recoverPendingRequests(allowToolResume: false);
      expect(pending.forUser(owner).single.requestId, request.requestId);
      expect(callableAttempts, 0);
      expect(
          HiveInitializer
              .instance.conversationBox.values.single.collectedDataMap
              .containsKey('_saraLookupRetirements'),
          false);
      expect(chat.recoveredActions, isEmpty);
    } finally {
      await pending.clearUser(owner);
    }
  });

  test('stale getters and hydration cannot expose or merge prior-owner memory',
      () async {
    const a = 'memory-read-a';
    const b = 'memory-read-b';
    await activate(a);
    final stale = await seed(a);
    expect(stale.guideProfile['pace'], '$a-pace');
    await activate(b);
    expect(stale.snapshot, isEmpty);
    expect(stale.guideProfile, isEmpty);
    expect(await stale.hydrate(), isEmpty);
    expect(await stale.hydrateContext(), isNull);
    expect(await stale.hydrateTranscript(), '[]');
    expect(
        await stale.saveGuidePreferences({'new_owner_preference': 'current'}),
        isFalse);
    expect(await stale.clearGuidePreferences(), isFalse);
    expect(await stale.reset(), isFalse);
    expect(HiveInitializer.instance.conversationBox.values, isEmpty);
    expect(attempts, isEmpty);
    final fresh = ConversationMemoryService();
    expect(await fresh.saveGuidePreferences({'pace': 'fresh-b'}), isTrue);
    expect(fresh.guideProfile, {'pace': 'fresh-b'});
    expect(HiveInitializer.instance.conversationBox.values.single.userId, b);
    expect(attempts.single.data?['userId'], b);
  });

  test('hydration pending during closing cannot republish old context',
      () async {
    const a = 'memory-hydration-a';
    const b = 'memory-hydration-b';
    await activate(a);
    await seed(a);
    final service = ConversationMemoryService();
    final pending = service.hydrate();
    // Closing is synchronous; the actual guard then waits for local leases.
    final closing = guard.beginTransition();
    final readDuringClosing = await pending;
    await closing;
    auth.publish(b);
    await guard.reconcileAfterAuth(b);
    auth.publish(b);
    expect(readDuringClosing, isEmpty);
    expect(service.snapshot, isEmpty);
    expect(await service.hydrateContext(), isNull);
    expect(HiveInitializer.instance.conversationBox.values, isEmpty);
    expect(attempts, isEmpty);
  });

  for (final existing in [false, true]) {
    test('chat journal bypasses held finance queue, existing=$existing', () async {
      final owner = 'memory-finance-queue-$existing';
      await activate(owner);
      if (existing) await seed(owner);
      final entered = Completer<void>();
      final release = Completer<void>();
      final holding = guard.runFinancial(() async {
        entered.complete();
        await release.future;
      });
      await entered.future;
      var financeReadCompleted = false;
      final financeRead = DBHelper.mInstance.getAllAccounts().then((_) {
        financeReadCompleted = true;
      });
      try {
        final memory = ConversationMemoryService();
        final restored = await memory.hydrate().timeout(const Duration(seconds: 2));
        if (existing) expect(restored['private_answer'], '$owner-only');
        final source = {
          'storageId': 'kept-source',
          'text': 'Kept draft',
          'isBot': false,
          'type': 0,
          'timestamp': 1234,
        };
        expect(await memory.persist({'_pendingChatMessages': [source]},
            ConversationState.responding, syncToCloud: false)
            .timeout(const Duration(seconds: 2)), isTrue);
        final reopened = ConversationMemoryService();
        final saved = await reopened.hydrate().timeout(const Duration(seconds: 2));
        expect(saved['_pendingChatMessages'], [source]);
        expect(financeReadCompleted, isFalse,
            reason: 'Financial reads must still respect the financial queue.');
        expect(attempts, isEmpty);
        expect(callableAttempts, 0);
      } finally {
        release.complete();
        await holding;
        await financeRead;
      }
    });
  }

  test('signed-in anonymous UID persists locally without remote enqueue',
      () async {
    const owner = 'memory-anonymous-uid';
    await activate(owner, anonymous: true);
    final service = ConversationMemoryService();
    expect(
        await service.persist({
          'local_only': 'anonymous-answer',
          'transcript': [
            {'role': 'user', 'content': 'anonymous-local-transcript'}
          ],
        }, ConversationState.responding),
        isTrue);
    final stored = HiveInitializer.instance.conversationBox.values.single;
    expect(stored.userId, owner);
    expect(stored.collectedDataMap['local_only'], 'anonymous-answer');
    expect(jsonDecode(stored.transcript), [
      {'role': 'user', 'content': 'anonymous-local-transcript'}
    ]);
    expect((await service.hydrate())['local_only'], 'anonymous-answer');
    expect(attempts, isEmpty);
  });

  test('concurrent preference saves merge inside the local queue', () async {
    const owner = 'memory-concurrent';
    await activate(owner);
    final service = await seed(owner);
    expect(
        await Future.wait([
          service.saveGuidePreferences({'pace': 'weekly'}),
          service.saveGuidePreferences({'tone': 'direct'}),
        ]),
        [true, true]);
    expect(service.guideProfile, {'pace': 'weekly', 'tone': 'direct'});
    final stored = HiveInitializer.instance.conversationBox.values.single;
    expect(stored.collectedDataMap[ConversationMemoryService.guideProfileKey],
        {'pace': 'weekly', 'tone': 'direct'});
    expect(stored.collectedDataMap['private_answer'], '$owner-only');
    expect(attempts, hasLength(2));
    expect(
        attempts.every((request) => request.data?['userId'] == owner), isTrue);
  });

  test('hydrated context is detached from active and later archived models',
      () async {
    const a = 'memory-detached-a';
    const b = 'memory-detached-b';
    await activate(a);
    final service = await seed(a);
    final before = _contextsJson();
    final exposed = (await service.hydrateContext())!;
    exposed.userId = 'untrusted-caller';
    exposed.uuid = 'changed-by-caller';
    exposed.replaceCollectedData({'private_answer': 'changed-by-caller'});
    exposed.transcript = '[]';
    expect(_contextsJson(), before);
    expect(service.snapshot['private_answer'], '$a-only');
    await activate(b);
    final archive = HiveInitializer.instance.financeOwnerArchiveBox;
    final id = archive.get('owner:$a')!['snapshotId'] as String;
    final rows =
        archive.get('$id:${HiveBoxNames.conversations}')!['rows'] as List;
    final archived = (rows.single as Map)['value'] as ConversationContext;
    expect(archived.userId, a);
    expect(archived.collectedDataMap['private_answer'], '$a-only');
    expect(archived.transcript, contains('$a-private-transcript'));
    expect(attempts, isEmpty);
  });

  test('memory persistence preserves pending journal and outbox across owners',
      () async {
    const a = 'memory-pending-a';
    const b = 'memory-pending-b';
    await activate(a);
    final service = await seed(a);
    final hive = HiveInitializer.instance;
    final journal = <String, dynamic>{
      'uuid': 'journal-a',
      'status': 'pending',
      'payload': {'owner': a, 'amount': '0.000001'},
    };
    final outbox = <String, dynamic>{
      'uuid': 'outbox-a',
      'status': 'pending',
      'payload': {'owner': a, 'amount': '123.456789'},
    };
    await hive.ledgerMutationBox.put(73, journal);
    await hive.syncOutboxBox.put(91, outbox);
    await hive.ledgerMutationBox.flush();
    await hive.syncOutboxBox.flush();
    expect(
        await service.persist(
            {'local_change': 'memory-only'}, ConversationState.listening),
        isTrue);
    expect(hive.ledgerMutationBox.toMap(), {73: journal});
    expect(hive.syncOutboxBox.toMap(), {91: outbox});
    await activate(b);
    expect(hive.ledgerMutationBox.values, isEmpty);
    expect(hive.syncOutboxBox.values, isEmpty);
    expect(await service.persist({'stale': 'a'}, ConversationState.listening),
        isFalse);
    await activate(a);
    expect(hive.ledgerMutationBox.toMap(), {73: journal});
    expect(hive.syncOutboxBox.toMap(), {91: outbox});
  });

  test('held SDK acknowledgement cannot block local owner transition',
      () async {
    const a = 'memory-held-a';
    const b = 'memory-held-b';
    await activate(a);
    final service = await seed(a);
    sdkHold = Completer<void>();
    sdkEntered = Completer<void>();
    final pending = service.persist(
        {'locally_durable': 'before-transition'}, ConversationState.responding);
    pendingSdkCleanup = pending.then<void>((_) {});
    await sdkEntered!.future.timeout(const Duration(seconds: 3));
    expect(
        HiveInitializer.instance.conversationBox.values.single
            .collectedDataMap['locally_durable'],
        'before-transition');
    await guard.beginTransition().timeout(const Duration(seconds: 3));
    auth.publish(b);
    await guard.reconcileAfterAuth(b);
    auth.publish(b);
    expect(guard.isActiveFor(b), isTrue);
    expect(HiveInitializer.instance.conversationBox.values, isEmpty);
    sdkHold!.complete();
    expect(await pending, isFalse);
    pendingSdkCleanup = null;
    expect(attempts.single.path, startsWith('users/$a/'));
    expect(attempts.single.data?['userId'], a);
    expect(service.snapshot, isEmpty);
  });

  test('voice serializes pending initialize and cancel before a newer start',
      () async {
    await activate('voice-pending-owner');
    await seedController('voice-pending-owner');
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    speechInitializeHold = Completer<void>();
    final first = chat.startVoiceInput();
    final duplicate = chat.startVoiceInput();
    expect(identical(first, duplicate), isTrue);
    await _until(() => speechCalls.contains('initialize'));
    speechCancelHold = Completer<void>();
    chat.cancelVoiceForManualAnswer();
    chat.textController.text = 'Manual choice';
    final newer = chat.startVoiceInput();
    speechInitializeHold!.complete();
    await first;
    await _until(() => speechCalls.contains('cancel'));
    expect(speechCalls.where((x) => x == 'initialize'), hasLength(1));
    expect(speechCalls.where((x) => x == 'listen'), isEmpty);
    speechCancelHold!.complete();
    await newer;
    expect(speechCalls.where((x) => x == 'listen'), hasLength(1));
    expect(chat.isListening.value, isTrue);
    await speechWords('Fresh voice');
    expect(chat.textController.text, 'Fresh voice');
    expect(callableAttempts, 0);
  });

  test('voice manual answer rejects late speech status error and final result',
      () async {
    await activate('voice-manual-owner');
    await seedController('voice-manual-owner');
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    await chat.startVoiceInput();
    await speechWords('Earlier voice');
    expect(chat.textController.text, 'Earlier voice');
    chat.cancelVoiceForManualAnswer();
    chat.textController.text = 'Latest explicit answer';
    await speechWords('Late final voice', finalResult: true);
    await speechEvent('notifyStatus', 'listening');
    await speechEvent('notifyError',
        jsonEncode({'errorMsg': 'old error', 'permanent': false}));
    expect(chat.textController.text, 'Latest explicit answer');
    expect(chat.isListening.value, isFalse);
    expect(chat.voiceStatus.value, 'stopped');
    expect(chat.voiceErrorMessage.value, isNull);
    expect(callableAttempts, 0);
  });

  test('voice cached initialization refreshes listeners for a new conversation',
      () async {
    await activate('voice-cached-owner');
    await seedController('voice-cached-owner');
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    await chat.startVoiceInput();
    await chat.startNewConversation();
    await speechWords('Old conversation words');
    expect(chat.textController.text, isEmpty);
    await chat.startVoiceInput();
    expect(speechCalls.where((x) => x == 'initialize'), isEmpty);
    await speechWords('New conversation words');
    expect(chat.textController.text, 'New conversation words');
    await speechEvent('notifyStatus', 'notListening');
    expect(chat.isListening.value, isFalse);
    expect(chat.voiceStatus.value, 'notListening');
    await chat.startVoiceInput();
    await speechEvent('notifyStatus', 'listening');
    await speechEvent('notifyError',
        jsonEncode({'errorMsg': 'current error', 'permanent': false}));
    expect(chat.voiceErrorMessage.value, 'current error');
    expect(chat.isListening.value, isFalse);
    expect(callableAttempts, 0);
  });

  test('voice old owner result cannot modify the replacement owner draft',
      () async {
    await activate('voice-old-owner');
    await seedController('voice-old-owner');
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    await chat.startVoiceInput();
    await activate('voice-new-owner');
    await _until(() => !chat.isHydratingConversation.value);
    chat.textController.text = 'New owner draft';
    await speechWords('Old owner voice', finalResult: true);
    await speechEvent('notifyStatus', 'listening');
    expect(chat.textController.text, 'New owner draft');
    expect(chat.isListening.value, isFalse);
    expect(callableAttempts, 0);
  });

  test('voice error cancellation settles before a new microphone retry',
      () async {
    await activate('voice-error-retry');
    await seedController('voice-error-retry');
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    await chat.startVoiceInput();
    speechCancelHold = Completer<void>();
    await speechEvent('notifyStatus', 'listening');
    await speechEvent('notifyError',
        jsonEncode({'errorMsg': 'current error', 'permanent': true}));
    await _until(() => speechCalls.contains('cancel'));
    final retry = chat.startVoiceInput();
    expect(speechCalls.where((x) => x == 'listen'), hasLength(1));
    speechCancelHold!.complete();
    await retry;
    expect(speechCalls.where((x) => x == 'listen'), hasLength(2));
    expect(chat.isListening.value, isTrue);
    expect(chat.voiceErrorMessage.value, isNull);
    await speechWords('Accepted retry words');
    expect(chat.textController.text, 'Accepted retry words');
    expect(callableAttempts, 0);
  });

  test('voice pending permission cannot overwrite an accepted submitted answer',
      () async {
    await activate('voice-submitted-answer', anonymous: true);
    await GoalXKeyValueStore()
        .write('saathi_adult_confirmed_v1_voice-submitted-answer', true);
    addTearDown(() => GoalXKeyValueStore()
        .remove('saathi_adult_confirmed_v1_voice-submitted-answer'));
    await seedController('voice-submitted-answer');
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    speechPermissionHold = Completer<void>();
    final voice = chat.startVoiceInput();
    await _until(() => speechCalls.contains('has_permission'));
    await chat.handleUserInput('Latest accepted answer');
    speechPermissionHold!.complete();
    await voice;
    await speechWords('Late submitted voice', finalResult: true);
    expect(speechCalls.where((x) => x == 'listen'), isEmpty);
    expect(chat.textController.text, isEmpty);
    expect(chat.messages.where((m) => !m.isBot).map((m) => m.text),
        ['Latest accepted answer']);
    expect(callableAttempts, 0);
  });

  test(
      'voice respects readiness and synchronous accepted submission busy state',
      () async {
    await activate('voice-input-readiness', anonymous: true);
    await seedController('voice-input-readiness');
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    chat.isHydratingConversation.value = true;
    await chat.startVoiceInput();
    chat.isHydratingConversation.value = false;
    chat.conversationLoadUnavailable.value = true;
    await chat.startVoiceInput();
    chat.conversationLoadUnavailable.value = false;
    chat.isProcessing.value = true;
    await chat.startVoiceInput();
    chat.isProcessing.value = false;
    expect(speechCalls, isEmpty);
    final submitting = chat.handleUserInput('Accepted before microphone retry');
    // handleUserInput has entered its real first await, before isProcessing.
    expect(chat.isProcessing.value, isFalse);
    await chat.startVoiceInput();
    expect(speechCalls, isEmpty);
    await submitting;
    expect(callableAttempts, 0);
  });

  test('restart restores the owner-bound conversation selection', () async {
    const owner = 'memory-bound-restart';
    await activate(owner);
    await seedController(owner, conversationId: 'original-conversation');
    final list = await selectConversation('stale-selection');
    final chat = Get.put(AIChatbotController());
    await _until(() => chat.messages.isNotEmpty);
    expect(list.currentConversationId.value, 'original-conversation');
    expect(callableAttempts, 0);
  });

  testWidgets(
      'new feedback reaches the end of a lazy variable-height transcript',
      (tester) async {
    const owner = 'memory-scroll-feedback';
    late AIChatbotController chat;
    await tester.runAsync(() async {
      await activate(owner);
      await seedController(owner);
      chat = Get.put(AIChatbotController());
      await _until(() => chat.messages.isNotEmpty);
    });
    chat.messages.assignAll(List.generate(30,
        (index) => ChatMessage(text: 'Earlier message $index', isBot: true)));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Column(children: [
      SizedBox(
        height: 300,
        child: Obx(() => ListView.builder(
              controller: chat.scrollController,
              itemCount: chat.messages.length,
              itemBuilder: (_, index) => SizedBox(
                  height: index == 29 ? 1800 : 150,
                  child: Text(chat.messages[index].text)),
            )),
      ),
      TextField(focusNode: chat.inputFocusNode),
    ]))));
    await tester.pumpAndSettle();
    addTearDown(() async => tester.pumpWidget(const SizedBox()));
    chat.inputFocusNode.requestFocus();
    await tester.pump();
    expect(chat.inputFocusNode.hasFocus, isTrue);
    await chat.handleUserInput('QA detector example: ABCDE1234F');
    await tester.pumpAndSettle();
    expect(chat.inputFocusNode.hasFocus, isFalse);
    expect(chat.scrollController.position.extentAfter, lessThan(1));
    expect(find.textContaining('For your privacy'), findsOneWidget);
    expect(callableAttempts, 0);
    await tester.pumpWidget(const SizedBox());
  });

  test(
      'basic account-list requests navigate without a callable or finance change',
      () async {
    const owner = 'free-account-navigation';
    await activate(owner);
    await seedController(owner, transcript: false);
    final chat = Get.put(AIChatbotController());
    await _until(() =>
        !chat.isHydratingConversation.value && !chat.suggestionsLoading.value);
    final before = jsonEncode(HiveInitializer.instance.accountBox.values
        .map((account) => account.toJson())
        .toList());
    final destinations = <SaraHomeDestination>[];
    final release = SaraHomeNavigation.instance.register((destination) {
      destinations.add(destination);
      return true;
    });
    addTearDown(release);
    for (final input in [
      'Show my accounts',
      'show my account.',
      'Open my accounts'
    ]) {
      await chat.handleUserInput(input);
    }
    expect(destinations, List.filled(3, SaraHomeDestination.accounts));
    expect(chat.messages.where((m) => !m.isBot).map((m) => m.text),
        ['Show my accounts', 'show my account.', 'Open my accounts']);
    expect(chat.messages.where((m) => m.isBot).last.text,
        contains('Opening your accounts on the Accounts page.'));
    expect(chat.suggestionsLoading.value, isFalse);
    expect(
        jsonEncode(HiveInitializer.instance.accountBox.values
            .map((account) => account.toJson())
            .toList()),
        before);
    expect(
        HiveInitializer.instance.conversationBox.values
            .singleWhere((context) => context.userId == owner)
            .transcript,
        contains('Opening your accounts on the Accounts page.'));
    expect(callableAttempts, 0);
  });

  test(
      'basic goal-list requests keep history without a callable or finance change',
      () async {
    const owner = 'free-goal-navigation';
    await activate(owner);
    await seedController(owner, transcript: false);
    final chat = Get.put(AIChatbotController());
    await _until(() =>
        !chat.isHydratingConversation.value && !chat.suggestionsLoading.value);
    final before = jsonEncode(HiveInitializer.instance.goalBox.values
        .map((goal) => goal.toJson())
        .toList());
    const inputs = ['Show my goals', 'list me my goal.', 'Open my goals!'];
    for (final input in inputs) {
      await chat.handleUserInput(input);
    }
    expect(chat.messages.where((m) => !m.isBot).map((m) => m.text), inputs);
    expect(chat.messages.where((m) => m.isBot).last.text,
        contains('Opening your goals on the Goals page.'));
    expect(chat.suggestionsLoading.value, isFalse);
    expect(
        jsonEncode(HiveInitializer.instance.goalBox.values
            .map((goal) => goal.toJson())
            .toList()),
        before);
    expect(
        HiveInitializer.instance.conversationBox.values
            .singleWhere((context) => context.userId == owner)
            .transcript,
        contains('Opening your goals on the Goals page.'));
    expect(callableAttempts, 0);
  });

  for (final scenario in ['named', 'filtered', 'clarification', 'proposal']) {
    test('goal shortcut preserves the $scenario eligibility boundary',
        () async {
      final owner = 'goal-navigation-$scenario';
      await activate(owner);
      await seedController(owner, transcript: false);
      final chat = Get.put(AIChatbotController());
      await _until(() =>
          !chat.isHydratingConversation.value &&
          !chat.suggestionsLoading.value);
      if (scenario == 'clarification') {
        chat.messages.assignAll([
          ChatMessage(isBot: true, text: 'Which goal?', resultData: {
            'clarification': const ClarificationQuestion(
                    prompt: 'Which goal?',
                    inputType: ClarificationInputType.text,
                    field: 'goal')
                .toJson(),
          })
        ]);
      } else if (scenario == 'proposal') {
        chat.messages.assignAll([
          ChatMessage(isBot: true, text: 'Review this goal.', resultData: {
            'actions': [
              const ChatbotAction(
                  type: ChatbotActionType.createGoal,
                  payload: {'title': 'Trip', 'targetAmount': 100}).toJson(),
            ],
          })
        ]);
      }
      final before = chat.messages.map((m) => m.text).toList();
      // This owner has no verified AI eligibility. Requests needing model
      // interpretation must retain that gate, not become free navigation.
      await chat.handleUserInput(switch (scenario) {
        'named' => 'Show my Trip goal',
        'filtered' => 'Show my overdue goals',
        _ => 'Show my goals',
      });
      expect(chat.messages.map((m) => m.text), before);
      expect(chat.messages.any((m) => m.text.contains('Opening your')),
          isFalse);
      expect(callableAttempts, 0);
    });
  }

  test(
      'actual controller refreshes chips from Hive changes without model calls',
      () async {
    const owner = 'suggestions-current-state';
    await activate(owner);
    await seedController(owner, transcript: false);
    final chat = Get.put(AIChatbotController());
    await _until(() =>
        !chat.isHydratingConversation.value && !chat.suggestionsLoading.value);
    expect(chat.smartSuggestions,
        ['Create a goal', 'Add an account', 'How does GoalX work?']);
    final hive = HiveInitializer.instance;
    addTearDown(() async {
      await hive.goalBox.delete(1);
      await hive.accountBox.delete(1);
    });
    final goal = SavingsGoal(
        uuid: 'suggestion-goal',
        title: 'Trip',
        type: 'custom',
        targetAmount: 10000,
        targetDate: null,
        priority: 'medium')
      ..id = 1;
    final account = Account(
        uuid: 'suggestion-account',
        name: 'Savings',
        accountType: 'bankSavings',
        currentBalance: 500)
      ..id = 1;
    await hive.goalBox.put(1, goal);
    await hive.accountBox.put(1, account);
    await _until(() => chat.smartSuggestions.contains('Show my accounts'));
    expect(chat.smartSuggestions, contains('Show my goals'));
    goal.archived = true;
    account.deletedAt = DateTime(2026, 10, 22);
    await hive.goalBox.put(1, goal);
    await hive.accountBox.put(1, account);
    await _until(() => chat.smartSuggestions.contains('Add an account'));
    expect(chat.smartSuggestions,
        ['Create a goal', 'Add an account', 'How does GoalX work?']);
    expect(hive.goalBox.get(1)!.archived, isTrue);
    expect(hive.accountBox.get(1)!.currentBalance, 500);
    expect(callableAttempts, 0);
  });

  test('restart rejects another owner conversation binding', () async {
    const owner = 'memory-bound-current';
    await activate(owner);
    await seedController(owner,
        conversationId: 'foreign-conversation', bindingOwner: 'another-owner');
    final list = await selectConversation('current-selection');
    final chat = Get.put(AIChatbotController());
    await _until(() => chat.messages.isNotEmpty);
    expect(list.currentConversationId.value, 'current-selection');
    expect(callableAttempts, 0);
  });

  test('restored chats do not autofocus before or after history hydration',
      () async {
    const owner = 'memory-no-restored-focus';
    await activate(owner);
    await seedController(owner, includeUser: true);
    final chat = Get.put(AIChatbotController());
    expect(chat.canAutofocusComposer, isFalse);
    await _until(() => !chat.isHydratingConversation.value);
    expect(chat.messages.any((message) => !message.isBot), isTrue);
    expect(chat.canAutofocusComposer, isFalse);
    expect(callableAttempts, 0);
  });

  test('actual controller current session reaches the conversation memory sink',
      () async {
    const owner = 'memory-controller-current';
    await activate(owner);
    await seedController(owner);
    await selectConversation('current-conversation');
    final chat = Get.put(AIChatbotController());
    await _until(() => conversationUpdates.isNotEmpty);
    expect(attempts.single.data?['userId'], owner);
    expect(conversationUpdates.single.path,
        'users/$owner/conversations/current-conversation');
    expect(conversationUpdates.single.data?['memorySnapshot'], isA<Map>());
    expect(conversationUpdates.single.data?['updatedAt'],
        isA<_ServerTimestampTransform>());
    expect(chat.collectedData['owner_marker'], owner);
    expect(chat.messages.single.text, '$owner private statement.');
    expect(callableAttempts, 0);
  });

  test('actual retained controller rebinds B and suppresses stale second sink',
      () async {
    const a = 'memory-controller-a';
    const b = 'memory-controller-b';
    await activate(b);
    await seedController(b, transcript: false);
    await activate(a);
    await seedController(a);
    final list = await selectConversation('a-conversation');
    sdkHoldOwner = a;
    sdkHold = Completer<void>();
    sdkEntered = Completer<void>();
    final chat = Get.put(AIChatbotController());
    await sdkEntered!.future.timeout(const Duration(seconds: 3));
    expect(chat.collectedData['owner_marker'], a);
    await activate(b);
    await _until(() => chat.collectedData['owner_marker'] == b);
    list.currentConversationId.value = 'b-conversation';
    sdkHold!.complete();
    await _until(() => !chat.suggestionsLoading.value);
    await Future<void>.delayed(Duration.zero);
    expect(conversationUpdates, isEmpty,
        reason: 'The A continuation must not use B current selection');
    expect(attempts.single.data?['userId'], a);
    expect(chat.collectedData['owner_marker'], b);
    expect(chat.rememberedGuidePreferences, {'pace': '$b-pace'});
    expect(chat.messages.any((message) => message.text.contains(a)), isFalse);
    expect(HiveInitializer.instance.conversationBox.values.single.userId, b);
    expect(callableAttempts, 0);
  });

  test('same-owner New Chat releases busy flags after held local persistence',
      () async {
    const owner = 'memory-controller-new';
    await activate(owner);
    await seedController(owner);
    await selectConversation('previous-conversation');
    sdkHoldOwner = owner;
    sdkHold = Completer<void>();
    sdkEntered = Completer<void>();
    final chat = Get.put(AIChatbotController());
    await sdkEntered!.future.timeout(const Duration(seconds: 3));
    await _until(() => !chat.suggestionsLoading.value);
    final pendingNew = chat.startNewConversation();
    pendingSdkCleanup = pendingNew;
    await _until(() => attempts.length == 2);
    sdkHold!.complete();
    await pendingNew.timeout(const Duration(seconds: 3));
    pendingSdkCleanup = null;
    await _until(() => !chat.suggestionsLoading.value);
    expect(chat.isProcessing.value, isFalse);
    expect(chat.messages, hasLength(1));
    expect(chat.messages.single.text, contains("I'm Sara"));
    expect(chat.messages.single.text,
        isNot(contains('$owner private statement.')));
    expect(HiveInitializer.instance.conversationBox.values.single.transcript,
        '[]');
    expect(conversationUpdates, isEmpty);
    expect(callableAttempts, 0);
  });

  const question = ClarificationQuestion(
    prompt: 'How often should your contribution increase?',
    field: 'stepUpIntervalMonths',
    inputType: ClarificationInputType.choice,
    recommendedOptionId: 'year',
    options: [
      ClarificationOption(
          id: 'year', label: 'Every year', value: 'Increase it every year.'),
      ClarificationOption(
          id: 'month', label: 'Every month', value: 'Increase it every month.'),
    ],
  );

  ChatMessage card(String id) => ChatMessage(
        storageId: id,
        isBot: true,
        text: question.prompt,
        resultData: {'clarification': question.toJson()},
      );

  Future<_HistoryConversationList> historyList(
      List<ChatMessage> Function(String) messages,
      {Future<Map<String, dynamic>?> Function(String)? memory,
      ReviewedMessageAcknowledgment? verification}) async {
    final list =
        _HistoryConversationList(messages, memory, verification: verification);
    Get.put<ConversationListController>(list);
    await _until(() => !list.isLoading.value);
    return list;
  }

  ChatMessage proposal(String id) => ChatMessage(
        storageId: id,
        isBot: true,
        text: 'Create a savings account.',
        resultData: {
          'reviewReceiptVersion': 1,
          'actionsApplied': false,
          'actions': [
            null,
            {'type': 'unknown', 'payload': {}},
            const ChatbotAction(
              type: ChatbotActionType.createAccount,
              payload: {'name': 'Receipt savings', 'balance': 0},
            ).toJson(),
          ],
        },
      );

  Future<ReviewedActionReceiptStore> acknowledgeProposal(
      String owner, String conversation, ChatMessage message,
      {ReviewedActionState state = ReviewedActionState.committed,
      bool acknowledge = true}) async {
    final store = await ReviewedActionReceiptStore.forActiveSession();
    final origin = ReviewedActionOrigin(
        ownerUid: owner,
        conversationId: conversation,
        messageStorageId: message.storageId);
    final entries = IndexedChatbotAction.parse(message.resultData!['actions']);
    for (final entry in entries) {
      final receipt = await store.prepare(
          origin: origin,
          rawActionIndex: entry.rawActionIndex,
          action: entry.action);
      if (state != ReviewedActionState.prepared) {
        await store.recordOutcome(
            origin: origin,
            rawActionIndex: entry.rawActionIndex,
            payloadHash: receipt.payloadHash,
            state: state);
      }
    }
    if (acknowledge) {
      await store.acknowledgeReview(
          origin: origin, entries: entries, saveMarker: () async {});
    }
    return store;
  }

  for (final scenario in [
    'missing',
    'partial',
    'unacknowledged',
    'prepared',
    'uncertain',
    'notApplied',
    'invalidated',
    'wrongHash',
    'wrongConversation',
    'wrongMessage',
    'wrongVersion',
    'corruptReceipt',
    'emptyActions',
  ]) {
    test('receipt overlay refuses $scenario proof without changing receipts',
        () async {
      final owner = 'receipt-negative-$scenario';
      const conversation = 'negative-conversation';
      await activate(owner, anonymous: true);
      await seedController(owner, transcript: false);
      var message = proposal('negative-message');
      final receiptState = ReviewedActionState.values
          .where((state) => state.name == scenario)
          .firstOrNull;
      if (scenario != 'missing') {
        await acknowledgeProposal(owner, conversation, message,
            state: receiptState ?? ReviewedActionState.committed,
            acknowledge: receiptState == null && scenario != 'unacknowledged');
      }
      if (scenario == 'partial') {
        message = message.copyWith(resultData: {
          ...message.resultData!,
          'actions': [
            ...message.resultData!['actions'],
            const ChatbotAction(
                type: ChatbotActionType.createAccount,
                payload: {'name': 'Second', 'balance': 0}).toJson()
          ],
        });
      }
      if (scenario == 'wrongHash') {
        message = message.copyWith(resultData: {
          ...message.resultData!,
          'actions': [
            null,
            {'type': 'unknown', 'payload': {}},
            const ChatbotAction(
                type: ChatbotActionType.createAccount,
                payload: {'name': 'Changed', 'balance': 0}).toJson()
          ],
        });
      }
      if (scenario == 'wrongVersion' || scenario == 'emptyActions') {
        message = message.copyWith(resultData: {
          ...message.resultData!,
          if (scenario == 'wrongVersion') 'reviewReceiptVersion': 2,
          if (scenario == 'emptyActions') 'actions': [],
        });
      }
      if (scenario == 'corruptReceipt') {
        final box = HiveInitializer.instance.reviewedActionReceiptBox;
        await box.put(box.keys.single, {...box.values.single, 'version': 2});
      }
      if (scenario == 'wrongMessage') {
        message = message.copyWith(storageId: 'different-message');
      }
      await historyList((_) => [message]);
      final chat = Get.put(AIChatbotController());
      await _until(() => !chat.isHydratingConversation.value);
      final receiptsBefore =
          jsonEncode(HiveInitializer.instance.reviewedActionReceiptBox.toMap());
      await chat.loadConversation(scenario == 'wrongConversation'
          ? 'different-conversation'
          : conversation);
      expect(chat.actionsAlreadyApplied(chat.messages.single), isFalse);
      expect(
          jsonEncode(HiveInitializer.instance.reviewedActionReceiptBox.toMap()),
          receiptsBefore);
      expect(callableAttempts, 0);
    });
  }

  for (final bindingCase in ['wrongOwner', 'unbound', 'creationPending']) {
    test('startup receipt overlay refuses $bindingCase binding', () async {
      final owner = 'receipt-binding-$bindingCase';
      const conversation = 'bound-conversation';
      final message = proposal('bound-message');
      await activate(owner, anonymous: true);
      await seedController(owner,
          transcript: false,
          conversationId: bindingCase == 'unbound' ? null : conversation,
          bindingOwner: bindingCase == 'wrongOwner' ? 'another-owner' : owner);
      final context = HiveInitializer.instance.conversationBox.values.single;
      final data = context.collectedDataMap;
      if (bindingCase == 'creationPending') {
        (data['_conversationBinding'] as Map)['creationPending'] = true;
        context.collectedData = jsonEncode(data);
      }
      context.transcript = jsonEncode([
        {...message.toMap(), 'role': 'bot', 'type': message.type.name}
      ]);
      await DBHelper.mInstance.saveConversationContext(context);
      await acknowledgeProposal(owner, conversation, message);
      await historyList((_) => [message]);
      final chat = Get.put(AIChatbotController());
      await _until(() => !chat.isHydratingConversation.value);
      expect(chat.actionsAlreadyApplied(chat.messages.single), isFalse);
      expect(callableAttempts, 0);
    });
  }

  test('review uses acknowledged receipt without verification or another Apply',
      () async {
    const owner = 'receipt-before-review';
    const conversation = 'review-conversation';
    await activate(owner);
    await seedController(owner, transcript: false);
    final message = proposal('review-message');
    await historyList((_) => [message]);
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    await chat.loadConversation(conversation);
    await acknowledgeProposal(owner, conversation, message);
    final updateCount = conversationUpdates.length;
    final writeCount = attempts.length;
    final contextBefore = _contextsJson();
    await chat.reviewAndApplyActionsForMessage(chat.messages.single);
    expect(chat.actionsAlreadyApplied(chat.messages.single), isTrue);
    expect(chat.preparingReview.value, isNull);
    expect(conversationUpdates.length, updateCount);
    expect(attempts.length, writeCount);
    expect(_contextsJson(), contextBefore,
        reason: 'Acknowledgment must not rewrite the owner-global snapshot');
    expect(callableAttempts, 0);
  });

  for (final replacement in [
    'NewChat',
    'selection',
    'payload',
    'messageFields',
    'timestamp',
  ]) {
    test('queued receipt proof cannot overwrite $replacement', () async {
      final owner = 'receipt-queued-$replacement';
      const conversation = 'queued-conversation';
      await activate(owner);
      await seedController(owner, transcript: false);
      final message = proposal('queued-message')
          .copyWith(timestamp: DateTime.fromMillisecondsSinceEpoch(1000));
      await historyList(
          (id) => id == conversation ? [message] : [card('latest-question')]);
      final chat = Get.put(AIChatbotController());
      await _until(() => !chat.isHydratingConversation.value);
      await chat.loadConversation(conversation);
      final store = await acknowledgeProposal(owner, conversation, message);
      final origin = ReviewedActionOrigin(
          ownerUid: owner,
          conversationId: conversation,
          messageStorageId: message.storageId);
      final entered = Completer<void>();
      final release = Completer<void>();
      final held = store.runExclusive(origin, () async {
        entered.complete();
        await release.future;
      });
      await entered.future;
      final review = chat.reviewAndApplyActionsForMessage(chat.messages.single);
      await _until(() => chat.preparingReview.value == message.storageId);
      Future<void>? replacing;
      if (replacement == 'NewChat') {
        replacing = chat.startNewConversation();
      } else if (replacement == 'selection') {
        replacing = chat.loadConversation('latest-conversation');
      } else {
        chat.messages[0] = message.copyWith(
            text: replacement == 'timestamp'
                ? message.text
                : 'A newer message must survive',
            timestamp: replacement == 'timestamp'
                ? message.timestamp.add(const Duration(microseconds: 1))
                : null,
            resultData: {
              ...message.resultData!,
              if (replacement == 'messageFields') 'reviewReceiptVersion': 2,
              if (replacement == 'payload')
                'actions': [
                  const ChatbotAction(
                      type: ChatbotActionType.createAccount,
                      payload: {'name': 'New payload', 'balance': 1}).toJson(),
                ],
            });
      }
      release.complete();
      await held;
      await review;
      if (replacing != null) await replacing;
      expect(chat.messages.any(chat.actionsAlreadyApplied), isFalse);
      if (replacement == 'NewChat') {
        expect(chat.messages.single.text, contains("I'm Sara"));
      } else if (replacement == 'selection') {
        expect(chat.messages.single.storageId, 'latest-question');
      } else if (replacement == 'timestamp') {
        expect(chat.messages.single.timestamp,
            message.timestamp.add(const Duration(microseconds: 1)));
      } else {
        expect(chat.messages.single.text, 'A newer message must survive');
      }
      expect(chat.preparingReview.value, isNull);
      expect(callableAttempts, 0);
    });
  }

  for (final fromHistory in [false, true]) {
    test(
        'acknowledged receipts overlay ${fromHistory ? 'history' : 'startup'} '
        'before proposal publication using original raw indices', () async {
      final owner = 'receipt-overlay-$fromHistory';
      const conversation = 'receipt-conversation';
      await activate(owner, anonymous: true);
      final message = proposal('receipt-message');
      await seedController(owner,
          transcript: false, conversationId: conversation);
      if (!fromHistory) {
        final context = HiveInitializer.instance.conversationBox.values.single;
        context.transcript = jsonEncode([
          {...message.toMap(), 'role': 'bot', 'type': message.type.name}
        ]);
        await DBHelper.mInstance.saveConversationContext(context);
      }
      await historyList((_) => [message]);
      await acknowledgeProposal(owner, conversation, message);
      final receiptsBefore =
          jsonEncode(HiveInitializer.instance.reviewedActionReceiptBox.toMap());
      final chat = Get.put(AIChatbotController());
      final publication = <bool>[];
      final published = chat.messages.listen((rows) {
        for (final row
            in rows.where((row) => row.storageId == message.storageId)) {
          publication.add(chat.actionsAlreadyApplied(row));
        }
      });
      await _until(() => !chat.isHydratingConversation.value);
      if (fromHistory) await chat.loadConversation(conversation);
      await published.cancel();
      expect(chat.messages.single.storageId, message.storageId);
      expect(chat.actionsAlreadyApplied(chat.messages.single), isTrue);
      expect(publication, isNotEmpty);
      expect(publication, everyElement(isTrue),
          reason:
              'No briefly visible Review state before acknowledged Applied');
      expect(
          jsonEncode(HiveInitializer.instance.reviewedActionReceiptBox.toMap()),
          receiptsBefore);
      expect(callableAttempts, 0);
    });
  }

  test('held review verification cannot publish a newer message proposal',
      () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    late AIChatbotController chat;
    late ChatMessage newer;
    const owner = 'review-verify-latest';
    const conversation = 'review-verify-conversation';
    await activate(owner);
    await seedController(owner, transcript: false);
    final message = proposal('verified-message');
    final list = await historyList((_) => [message],
        verification: (origin, received) async {
      expect(origin.conversationId, conversation);
      expect(received.storageId, message.storageId);
      entered.complete();
      await release.future;
    });
    chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    await chat.loadConversation(conversation);
    expect(list.isLoggedIn, isTrue);
    expect(chat.messages.single.storageId, message.storageId);
    expect(chat.preparingReview.value, isNull);
    final reviewing =
        chat.reviewAndApplyActionsForMessage(chat.messages.single);
    await Future.any([entered.future, reviewing])
        .timeout(const Duration(seconds: 3));
    expect(entered.isCompleted, isTrue,
        reason: 'The real preflight must reach its held verification boundary');
    newer = message.copyWith(text: 'Updated proposal', resultData: {
      ...message.resultData!,
      'reviewReceiptVersion': 2,
    });
    chat.messages[0] = newer;
    release.complete();
    await reviewing;
    expect(chat.messages.single.toMap(), newer.toMap());
    expect(chat.preparingReview.value, isNull);
    expect(callableAttempts, 0);
  });

  test('queued receipt proof cannot publish into another owner', () async {
    const owner = 'receipt-owner-before';
    const nextOwner = 'receipt-owner-after';
    const conversation = 'owner-proof-conversation';
    await activate(owner);
    await seedController(owner, transcript: false);
    final message = proposal('owner-proof-message');
    await historyList((_) => [message]);
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    await chat.loadConversation(conversation);
    final store = await acknowledgeProposal(owner, conversation, message);
    final entered = Completer<void>();
    final release = Completer<void>();
    final held = store.runExclusive(
        ReviewedActionOrigin(
            ownerUid: owner,
            conversationId: conversation,
            messageStorageId: message.storageId), () async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final review = chat.reviewAndApplyActionsForMessage(chat.messages.single);
    await _until(() => chat.preparingReview.value == message.storageId);
    final transition = guard.beginTransition();
    release.complete();
    await held;
    await review;
    await transition;
    auth.publish(nextOwner);
    await guard.reconcileAfterAuth(nextOwner);
    auth.publish(nextOwner);
    await _until(() =>
        controller.firebaseUser.value?.uid == nextOwner &&
        !chat.isHydratingConversation.value);
    expect(chat.messages.any(chat.actionsAlreadyApplied), isFalse);
    expect(chat.messages.any((row) => row.storageId == message.storageId),
        isFalse);
    expect(callableAttempts, 0);
  });

  for (final invalidateFirst in [false, true]) {
    test(
        'whole transcript receipt proof and queued dataset invalidation '
        'publish no mixed batch (invalidateFirst=$invalidateFirst)', () async {
      final owner = 'receipt-batch-$invalidateFirst';
      const conversation = 'batch-proof-conversation';
      await activate(owner, anonymous: true);
      await seedController(owner, transcript: false);
      final batch = [proposal('batch-first'), proposal('batch-second')];
      await historyList((_) => batch);
      for (final message in batch) {
        await acknowledgeProposal(owner, conversation, message);
      }
      final chat = Get.put(AIChatbotController());
      await _until(() => !chat.isHydratingConversation.value);
      final box = HiveInitializer.instance.reviewedActionReceiptBox;
      final entered = Completer<void>();
      final release = Completer<void>();
      final held =
          ReviewedActionReceiptStore.runDatasetReplacement(box, () async {
        entered.complete();
        await release.future;
        if (invalidateFirst) {
          await ReviewedActionReceiptStore.invalidateForDatasetReplacement(box);
        }
      });
      await entered.future;
      final loading = chat.loadConversation(conversation);
      await Future<void>.delayed(Duration.zero);
      // Exercise the real receipt invalidation boundary without replacing any
      // financial data or executing a proposed action.
      final invalidating = invalidateFirst
          ? Future<void>.value()
          : ReviewedActionReceiptStore.runDatasetReplacement(
              box,
              () => ReviewedActionReceiptStore.invalidateForDatasetReplacement(
                  box));
      release.complete();
      await held;
      await loading;
      await invalidating;
      final applied = chat.messages.map(chat.actionsAlreadyApplied).toList();
      expect(applied.toSet(), hasLength(1),
          reason: 'Never mix receipt generations');
      if (invalidateFirst) expect(applied, everyElement(isFalse));
      expect(box.values.every((row) => row['state'] == 'invalidated'), isTrue);
      expect(callableAttempts, 0);
    });
  }

  test('cloud Applied marker survives without local receipts', () async {
    const owner = 'receipt-cloud-applied';
    await activate(owner, anonymous: true);
    await seedController(owner, transcript: false);
    final message = proposal('cloud-applied').copyWith(resultData: {
      ...proposal('cloud-applied').resultData!,
      'actionsApplied': true,
    });
    await historyList((_) => [message]);
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    await chat.loadConversation('cloud-applied-conversation');
    expect(chat.actionsAlreadyApplied(chat.messages.single), isTrue);
    expect(HiveInitializer.instance.reviewedActionReceiptBox.isEmpty, isTrue);
    expect(callableAttempts, 0);
  });

  test('selected cloud question is durably saved without suggestion refresh',
      () async {
    const owner = 'history-question-durability';
    await activate(owner, anonymous: true);
    await seedController(owner, transcript: false);
    await historyList((_) => [card('saved-cloud-question')]);
    var chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    chat.isProcessing.value = true;
    chat.suggestionsLoading.value = true;
    final savedTranscripts = <String>[];
    final writes = HiveInitializer.instance.conversationBox.watch().listen(
        (event) => savedTranscripts
            .add((event.value as ConversationContext).transcript));
    await chat.loadConversation('exact-history-id');
    expect(chat.isProcessing.value, isFalse);
    expect(chat.suggestionsLoading.value, isFalse);
    await writes.cancel();
    final stored = HiveInitializer.instance.conversationBox.values.single;
    final transcript = jsonDecode(stored.transcript) as List;
    expect(transcript.single['storageId'], 'saved-cloud-question');
    expect(transcript.single['resultData']['clarification'], question.toJson());
    expect(stored.collectedDataMap['_conversationBinding'], {
      'ownerUid': owner,
      'conversationId': 'exact-history-id',
      'creationPending': false,
    });
    expect(chat.isHydratingConversation.value, isFalse);
    expect(savedTranscripts, hasLength(1));
    expect(savedTranscripts.single, contains('saved-cloud-question'));
    expect(stored.collectedDataMap[ConversationMemoryService.guideProfileKey],
        {'pace': '$owner-pace'});
    await HiveInitializer.instance.conversationBox.flush();
    final reopenedDir =
        await Directory.systemTemp.createTemp('history-reopen-');
    try {
      await File(HiveInitializer.instance.conversationBox.path!)
          .copy('${reopenedDir.path}/history_restart.hive');
      final reopened = await Hive.openBox<ConversationContext>(
          'history_restart',
          path: reopenedDir.path);
      expect(reopened.values.single.transcript, stored.transcript);
      expect(reopened.values.single.collectedDataMap['_conversationBinding'],
          stored.collectedDataMap['_conversationBinding']);
      await reopened.close();
    } finally {
      await reopenedDir.delete(recursive: true);
    }
    await Get.delete<AIChatbotController>(force: true);
    chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    expect(chat.messages.single.storageId, 'saved-cloud-question');
    expect(chat.activeClarification?.field, question.field);
    expect(callableAttempts, 0);
  });

  test(
      'held history memory keeps input blocked and cannot replace latest answer',
      () async {
    const owner = 'history-held-memory';
    await activate(owner, anonymous: true);
    await GoalXKeyValueStore().write('saathi_adult_confirmed_v1_$owner', true);
    addTearDown(
        () => GoalXKeyValueStore().remove('saathi_adult_confirmed_v1_$owner'));
    await seedController(owner, transcript: false);
    final entered = Completer<void>();
    final held = Completer<Map<String, dynamic>?>();
    await historyList((_) => [card('held-question')], memory: (_) {
      entered.complete();
      return held.future;
    });
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    final loading = chat.loadConversation('held-history');
    pendingSdkCleanup = loading;
    await entered.future;
    expect(chat.isHydratingConversation.value, isTrue);
    await chat.submitClarificationAnswer(card('held-question'), question,
        'This must not submit while history is loading');
    expect(chat.messages.where((message) => !message.isBot), isEmpty);
    held.complete({});
    await loading;
    expect(chat.isHydratingConversation.value, isFalse);
    await chat.submitClarificationAnswer(
        chat.messages.single, question, 'My latest explicit answer');
    expect(chat.messages.where((message) => !message.isBot).single.text,
        'My latest explicit answer');
    expect(callableAttempts, 0);
  });

  test('new selection or New Chat invalidates a held history continuation',
      () async {
    const owner = 'history-replaced-load';
    await activate(owner, anonymous: true);
    await seedController(owner, transcript: false);
    final entered = Completer<void>();
    final held = Completer<Map<String, dynamic>?>();
    final list =
        await historyList((id) => [card('$id-question')], memory: (id) {
      if (id == 'old-history') {
        entered.complete();
        return held.future;
      }
      return Future.value({});
    });
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    final loading = chat.loadConversation('old-history');
    pendingSdkCleanup = loading;
    await entered.future;
    await chat.loadConversation('latest-history');
    final latest = _contextsJson();
    held.complete({'stale': 'old-memory'});
    await loading;
    expect(chat.messages.single.storageId, 'latest-history-question');
    expect(list.currentConversationId.value, 'latest-history');
    expect(_contextsJson(), latest);
    expect(chat.isHydratingConversation.value, isFalse);
    await chat.startNewConversation();
    expect(list.currentConversationId.value, isNull);
    expect(chat.messages.single.text, contains("I'm Sara"));
    expect(HiveInitializer.instance.conversationBox.values.single.transcript,
        '[]');
  });

  test(
      'empty transcript with an acknowledged owner binding recovers exact history',
      () async {
    const owner = 'history-empty-binding';
    await activate(owner, anonymous: true);
    await seedController(owner,
        transcript: false, conversationId: 'recover-only-this');
    final list = await historyList((_) => [card('recovered-question')]);
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    expect(list.requestedIds, ['recover-only-this']);
    expect(chat.messages.single.storageId, 'recovered-question');
    expect(chat.activeClarification?.field, question.field);
    expect(HiveInitializer.instance.conversationBox.values.single.transcript,
        contains('recovered-question'));
    expect(callableAttempts, 0);
  });

  test('unavailable bound history retains context and retries the exact ID',
      () async {
    const owner = 'history-unavailable-binding';
    await activate(owner, anonymous: true);
    await seedController(owner,
        transcript: false, conversationId: 'retry-only-this');
    var available = false;
    final list =
        await historyList((_) => available ? [card('retry-question')] : []);
    final original = _contextsJson();
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    expect(chat.conversationLoadUnavailable.value, isTrue);
    expect(chat.messages, isEmpty);
    expect(chat.recoveryNotice.value, 'Could not load this conversation.');
    expect(_contextsJson(), original);
    await chat.handleUserInput('Must not overwrite unavailable history');
    expect(_contextsJson(), original);
    available = true;
    await chat.retryConversationLoad();
    expect(list.requestedIds, ['retry-only-this', 'retry-only-this']);
    expect(chat.conversationLoadUnavailable.value, isFalse);
    expect(chat.messages.single.storageId, 'retry-question');
    expect(callableAttempts, 0);
  });

  test('pending creation and wrong-owner bindings never auto-load history',
      () async {
    const owner = 'history-pending-binding';
    await activate(owner, anonymous: true);
    final list = await historyList((_) => [card('must-not-load')]);
    for (final scenario in [
      (owner: owner, creating: true, pending: false),
      (owner: 'different-owner', creating: false, pending: false),
      (owner: owner, creating: false, pending: true),
    ]) {
      await DBHelper.mInstance.saveConversationContext(ConversationContext(
          userId: owner,
          transcript: '[]',
          collectedData: jsonEncode({
            '_conversationBinding': {
              'ownerUid': scenario.owner,
              'conversationId': 'unacknowledged-origin',
              'creationPending': scenario.creating
            },
            '_pendingChatMessages': [
              if (scenario.pending)
                ChatMessage(
                        storageId: 'unsaved-source',
                        text: 'Keep my request',
                        isBot: false)
                    .toMap()
            ],
          })));
      final original = _contextsJson();
      final chat = Get.put(AIChatbotController());
      await _until(() => !chat.isHydratingConversation.value);
      expect(list.requestedIds, isEmpty);
      expect(_contextsJson(), original);
      await Get.delete<AIChatbotController>(force: true);
    }
    expect(callableAttempts, 0);
  });

  test('New Chat fences held history and retains guide preferences', () async {
    const owner = 'history-new-chat-race';
    await activate(owner, anonymous: true);
    await seedController(owner);
    final entered = Completer<void>();
    final held = Completer<Map<String, dynamic>?>();
    final list =
        await historyList((_) => [card('obsolete-question')], memory: (_) {
      entered.complete();
      return held.future;
    });
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    final load = chat.loadConversation('obsolete-id');
    pendingSdkCleanup = load;
    await entered.future;
    chat.isProcessing.value = true;
    chat.suggestionsLoading.value = true;
    await chat.startNewConversation();
    expect(chat.isProcessing.value, isFalse);
    expect(chat.suggestionsLoading.value, isFalse);
    final fresh = _contextsJson();
    held.complete({'stale': true});
    await load;
    expect(_contextsJson(), fresh);
    expect(list.currentConversationId.value, isNull);
    expect(chat.messages.single.text, contains("I'm Sara"));
    expect(chat.isHydratingConversation.value, isFalse);
    expect(
        HiveInitializer.instance.conversationBox.values.single.collectedDataMap,
        {
          ConversationMemoryService.guideProfileKey: {'pace': '$owner-pace'}
        });
  });

  test('malformed pending history data is not treated as an empty outbox',
      () async {
    const owner = 'history-malformed-pending';
    await activate(owner, anonymous: true);
    await DBHelper.mInstance.saveConversationContext(ConversationContext(
      userId: owner,
      transcript: '[]',
      collectedData: jsonEncode({
        '_conversationBinding': {
          'ownerUid': owner,
          'conversationId': 'preserve-unknown-pending',
          'creationPending': false,
        },
        '_pendingChatMessages': {'unrecognized': 'retain unchanged'},
      }),
    ));
    final list = await historyList((_) => [card('must-not-replace-unknown')]);
    final original = _contextsJson();
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    expect(list.requestedIds, isEmpty);
    expect(_contextsJson(), original);
    expect(callableAttempts, 0);
  });

  test('owner transition fences held history from next owner context',
      () async {
    const owner = 'history-owner-before';
    const nextOwner = 'history-owner-after';
    await activate(owner, anonymous: true);
    await seedController(owner);
    final entered = Completer<void>();
    final held = Completer<Map<String, dynamic>?>();
    await historyList((_) => [card('prior-owner-question')], memory: (_) {
      entered.complete();
      return held.future;
    });
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    final load = chat.loadConversation('prior-owner-id');
    pendingSdkCleanup = load;
    await entered.future;
    await activate(nextOwner, anonymous: true);
    await _until(() => !chat.isHydratingConversation.value);
    final current = _contextsJson();
    final archive = _archiveJson();
    held.complete({'private': 'old-owner'});
    await load;
    expect(_contextsJson(), current);
    expect(_archiveJson(), archive);
    expect(chat.messages.any((m) => m.storageId == 'prior-owner-question'),
        isFalse);
    expect(callableAttempts, 0);
  });

  test('invalid selected memory preserves prior durable transcript', () async {
    const owner = 'history-atomic-failure';
    await activate(owner, anonymous: true);
    await seedController(owner);
    await historyList((_) => [card('new-question')],
        memory: (_) async => {'invalid_value': Object()});
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    final original = _contextsJson();
    await chat.loadConversation('invalid-memory-history');
    expect(chat.conversationLoadUnavailable.value, isTrue);
    expect(_contextsJson(), original);
    expect(chat.isHydratingConversation.value, isFalse);
    expect(callableAttempts, 0);
  });

  test(
      'history saves locally without cloud writes; New Chat keeps background sync',
      () async {
    const owner = 'history-background-cloud';
    await activate(owner);
    await seedController(owner, transcript: false);
    await historyList((_) => [card('offline-ready-question')]);
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    sdkHold = Completer<void>();
    sdkEntered = Completer<void>();
    sdkHoldOwner = owner;
    try {
      await chat
          .loadConversation('cloud-held-history')
          .timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(sdkEntered!.isCompleted, isFalse);
      expect(sdkHold!.isCompleted, isFalse);
      expect(chat.isHydratingConversation.value, isFalse);
      expect(chat.messages.single.storageId, 'offline-ready-question');
      await chat.startNewConversation().timeout(const Duration(seconds: 2));
      await sdkEntered!.future.timeout(const Duration(seconds: 2));
      expect(chat.isHydratingConversation.value, isFalse);
      expect(chat.messages.single.text, contains("I'm Sara"));
      expect(HiveInitializer.instance.conversationBox.values.single.transcript,
          '[]');
    } finally {
      sdkHold!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(callableAttempts, 0);
  });

  test('queued stale local replacement cannot change the current Hive context',
      () async {
    const owner = 'history-queued-stale';
    await activate(owner, anonymous: true);
    final memory = await seed(owner);
    final original = _contextsJson();
    var current = true;
    final replacing = memory.replaceConversation({
      'transcript': jsonEncode([card('stale-question').toMap()]),
      '_conversationBinding': {'ownerUid': owner, 'conversationId': 'stale-id'},
    }, ConversationState.listening, isCurrent: () => current);
    current = false;
    expect(await replacing, isFalse);
    expect(_contextsJson(), original);
    expect(callableAttempts, 0);
  });

  test('a replaced clarification cannot submit into the latest same-field card',
      () async {
    const owner = 'clarification-replaced-source';
    await activate(owner);
    await seedController(owner);
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    final old = card('old-question');
    final current = card('current-question');
    chat.messages.assignAll([old, current]);
    final stored = _contextsJson();
    final archive = _archiveJson();
    final remoteCount = attempts.length;

    await chat.submitClarificationAnswer(old, question, 'Every month');

    expect(chat.messages.map((message) => message.storageId),
        ['old-question', 'current-question']);
    expect(chat.activeClarification?.field, question.field);
    expect(_contextsJson(), stored);
    expect(_archiveJson(), archive);
    expect(attempts.length, remoteCount);
    expect(callableAttempts, 0);
    expect(SaathiCallableClient.instance.pending.forUser(owner), isEmpty);
  });

  test(
      'same-owner New Chat rejects an earlier card with the same question field',
      () async {
    const owner = 'clarification-new-conversation';
    await activate(owner);
    await seedController(owner,
        conversationId: 'previous-question-conversation');
    final list = await selectConversation('previous-question-conversation');
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    final previous = card('previous-conversation-question');
    chat.messages.assignAll([previous]);
    await chat.startNewConversation();
    final current = card('new-conversation-question');
    chat.messages.assignAll([current]);
    final stored = _contextsJson();
    final updates = conversationUpdates.length;

    await chat.submitClarificationAnswer(previous, question, 'Every month');

    expect(list.currentConversationId.value, isNull);
    expect(chat.messages.single.storageId, current.storageId);
    expect(chat.activeClarification?.field, question.field);
    expect(_contextsJson(), stored);
    expect(conversationUpdates.length, updates);
    expect(callableAttempts, 0);
    expect(SaathiCallableClient.instance.pending.forUser(owner), isEmpty);
  });

  test(
      'a prior owner card cannot append or save into the next owner conversation',
      () async {
    const previousOwner = 'clarification-owner-a';
    const currentOwner = 'clarification-owner-b';
    await activate(currentOwner);
    await seedController(currentOwner);
    await activate(previousOwner);
    await seedController(previousOwner);
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    final previous = card('owner-a-question');
    chat.messages.assignAll([previous]);
    await activate(currentOwner);
    await _until(() =>
        !chat.isHydratingConversation.value &&
        chat.collectedData['owner_marker'] == currentOwner);
    final current = card('owner-b-question');
    chat.messages.assignAll([current]);
    final stored = _contextsJson();
    final archive = _archiveJson();
    final remoteCount = attempts.length;

    await chat.submitClarificationAnswer(previous, question, 'Every month');

    expect(chat.messages.single.storageId, current.storageId);
    expect(HiveInitializer.instance.conversationBox.values.single.userId,
        currentOwner);
    expect(_contextsJson(), stored);
    expect(_archiveJson(), archive);
    expect(attempts.length, remoteCount);
    expect(callableAttempts, 0);
    expect(
        SaathiCallableClient.instance.pending.forUser(previousOwner), isEmpty);
    expect(
        SaathiCallableClient.instance.pending.forUser(currentOwner), isEmpty);
  });

  test('blank and busy clarification answers never append or persist',
      () async {
    const owner = 'clarification-no-submission';
    await activate(owner);
    await seedController(owner);
    final chat = Get.put(AIChatbotController());
    await _until(() => !chat.isHydratingConversation.value);
    final current = card('current-empty-question');
    chat.messages.assignAll([current]);
    final stored = _contextsJson();

    await chat.submitClarificationAnswer(current, question, '  ');
    chat.isProcessing.value = true;
    await chat.submitClarificationAnswer(current, question, 'Every month');
    chat.isProcessing.value = false;

    expect(chat.messages.single.storageId, current.storageId);
    expect(_contextsJson(), stored);
    expect(callableAttempts, 0);
    expect(SaathiCallableClient.instance.pending.forUser(owner), isEmpty);
  });

  testWidgets(
      'latest free-text card answer reaches actual local persistence and restart without a provider call',
      (tester) async {
    const owner = 'clarification-local-answer';
    late AIChatbotController chat;
    await tester.runAsync(() async {
      // This fixture deliberately cannot pass the real signed-in access gate.
      // It proves local card/controller persistence, never provider acceptance.
      await activate(owner, anonymous: true);
      await GoalXKeyValueStore()
          .write('saathi_adult_confirmed_v1_$owner', true);
      addTearDown(() =>
          GoalXKeyValueStore().remove('saathi_adult_confirmed_v1_$owner'));
      await seedController(owner);
      chat = Get.put(AIChatbotController());
      await _until(() => !chat.isHydratingConversation.value);
    });
    final source = card('latest-explicit-answer-question');
    chat.messages.assignAll([source]);
    await tester.pumpWidget(GetMaterialApp(
        home: Scaffold(
      body: SingleChildScrollView(
        child: ClarificationQuestionCard(
          question: question,
          answerController: chat.textController,
          answerFocusNode: chat.inputFocusNode,
          onManualInput: chat.cancelVoiceForManualAnswer,
          onAnswer: (answer) =>
              chat.submitClarificationAnswer(source, question, answer),
        ),
      ),
    )));
    await tester.tap(find.byKey(const ValueKey('clarification-option-year')));
    await tester.tap(find.byKey(const ValueKey('clarification-custom-answer')));
    await tester.pump();
    const latest = 'Every month after payday';
    await tester.enterText(
        find.byKey(const ValueKey('clarification-free-input')), latest);
    await tester.pump();
    await tester
        .ensureVisible(find.byKey(const ValueKey('clarification-submit')));
    expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('clarification-submit')))
            .onPressed,
        isNotNull);
    await tester.runAsync(() async {
      // Native I/O starts in runAsync, rather than the widget fake timer zone.
      await tester.tap(find.byKey(const ValueKey('clarification-submit')));
      await _until(() =>
          !chat.isProcessing.value &&
          chat.messages.any((message) =>
              message.isBot && message.storageId != source.storageId));
    });
    await tester.pumpAndSettle();
    expect(chat.messages.where((message) => !message.isBot).map((m) => m.text),
        [latest]);
    final transcript = jsonDecode(
            HiveInitializer.instance.conversationBox.values.single.transcript)
        as List;
    expect(
        transcript
            .where((row) => row['role'] == 'user')
            .map((row) => row['text']),
        [latest]);
    expect(transcript.first['storageId'], source.storageId);
    expect(transcript.first['resultData']['clarification'], question.toJson());
    expect(callableAttempts, 0);
    expect(SaathiCallableClient.instance.pending.forUser(owner), isEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await Get.delete<AIChatbotController>(force: true);
      chat = Get.put(AIChatbotController());
      await _until(() => !chat.isHydratingConversation.value);
    });
    expect(chat.messages.where((message) => !message.isBot).map((m) => m.text),
        [latest]);
    expect(chat.messages.first.storageId, source.storageId);
    expect(chat.activeClarification, isNull,
        reason: 'The submitted historical card cannot become active again');
    expect(callableAttempts, 0);
  });
}

class _HistoryConversationList extends ConversationListController {
  _HistoryConversationList(this.loaded, this.memory,
      {ReviewedMessageAcknowledgment? verification})
      : super(
            conversationStream: (_) => Stream.value(const []),
            reviewedMessageVerification: verification);
  final List<ChatMessage> Function(String) loaded;
  final Future<Map<String, dynamic>?> Function(String)? memory;
  final requestedIds = <String>[];

  @override
  Future<List<ChatMessage>> switchToConversation(String conversationId) async {
    requestedIds.add(conversationId);
    currentConversationId.value = conversationId;
    return loaded(conversationId);
  }

  @override
  Future<Map<String, dynamic>?> getConversationMemory(String conversationId) =>
      memory?.call(conversationId) ?? Future.value({});
}

Future<void> _until(bool Function() condition) async {
  final stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > const Duration(seconds: 3)) {
      throw TimeoutException('Expected component state did not settle.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

String _contextsJson() => jsonEncode([
      for (final row in HiveInitializer.instance.conversationBox.values)
        row.toJson(),
    ]);

String _archiveJson() => jsonEncode(
      HiveInitializer.instance.financeOwnerArchiveBox
          .toMap()
          .map((key, value) => MapEntry(key.toString(), value)),
      toEncodable: (value) => value is ConversationContext
          ? value.toJson()
          : throw StateError(
              'Unexpected archived fixture: ${value.runtimeType}'),
    );

class _ControlledAuth extends FirebaseAuthPlatform {
  _ControlledAuth() {
    _events = StreamController<UserPlatform?>.broadcast(
      sync: true,
      onListen: () => scheduleMicrotask(() => _events.add(_current)),
    );
  }
  late final StreamController<UserPlatform?> _events;
  UserPlatform? _current;
  void publish(String uid, {bool anonymous = false}) {
    _current = _BoundaryUser(this, uid, anonymous: anonymous);
    _events.add(_current);
  }

  Future<void> close() => _events.close();
  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) => this;
  @override
  FirebaseAuthPlatform setInitialValues(
          {InternalUserDetails? currentUser, String? languageCode}) =>
      this;
  @override
  UserPlatform? get currentUser => _current;
  @override
  Stream<UserPlatform?> authStateChanges() => _events.stream;
}

class _BoundaryUser extends UserPlatform {
  _BoundaryUser(FirebaseAuthPlatform auth, String uid, {bool anonymous = false})
      : super(
            auth,
            _BoundaryMultiFactor(auth),
            InternalUserDetails(
                userInfo: InternalUserInfo(
                    uid: uid,
                    isAnonymous: anonymous,
                    isEmailVerified: !anonymous),
                providerData: []));
}

class _BoundaryMultiFactor extends MultiFactorPlatform {
  _BoundaryMultiFactor(super.auth);
}

class _ConfiguredCore extends MockFirebaseApp {
  @override
  Future<List<CoreInitializeResponse>> initializeCore() async {
    const options = DefaultFirebaseOptions.macos;
    return [
      CoreInitializeResponse(
          name: '[DEFAULT]',
          options: CoreFirebaseOptions(
            apiKey: options.apiKey,
            appId: options.appId,
            messagingSenderId: options.messagingSenderId,
            projectId: options.projectId,
          ),
          pluginConstants: {})
    ];
  }
}

// FlutterFire's client decoder intentionally omits native-only FieldPath and
// write-transform tags. Decode only this installed outgoing update shape for
// recording; responses remain errors, never simulated server acceptance.
class _OutgoingUpdateCodec extends PigeonCodec {
  const _OutgoingUpdateCodec();

  @override
  Object? readValueOfType(int type, ReadBuffer buffer) {
    switch (type) {
      case 187:
        return const _ServerTimestampTransform();
      case 192:
        final count = readSize(buffer);
        return List.generate(count, (_) => readValue(buffer)! as String)
            .join('.');
      default:
        return super.readValueOfType(type, buffer);
    }
  }
}

class _ServerTimestampTransform {
  const _ServerTimestampTransform();
}
