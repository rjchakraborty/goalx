import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/data/local/hive/adapters/account_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/account_transaction_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/goal_occurrence_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/savings_goal_adapter.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/models/gemini_response.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_turn.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/kb/sara_kb_database.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/runtime/sara_embedding_runtime.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/runtime/sara_onnx_runtime.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sara_on_device_engine.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sync/sara_kb_sync_manager.dart';
import 'package:goal_x/modules/ai_chatbot/services/answer_suggestion_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_insights_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_memory_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/gemini_chat_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/html_response_validator.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_tool_session.dart';
import 'package:goal_x/modules/ai_chatbot/utils/chatbot_access_policy.dart';
import 'package:goal_x/modules/billing/screens/billing_screen.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/reviewed_preference_update.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/credit_indicator.dart';
import 'package:hive/hive.dart';

SaraKbDatabase _loadSeedDb(SaraKbDatabase db) {
  final manifest = jsonDecode(
    File('assets/sara_kb/manifest.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final bytes = File('assets/sara_kb/seed_pack.json.gz').readAsBytesSync();
  db.applyPackBytes(bytes, expectedSha256: manifest['sha256'] as String);
  return db;
}

SaraOnDeviceEngine _createTestEngine({
  SaraKbDatabase? db,
  SaraEmbeddingRuntime? embeddingRuntime,
}) =>
    SaraOnDeviceEngine(
      database: db ?? _loadSeedDb(SaraKbDatabase.inMemory()),
      embeddingRuntime: embeddingRuntime,
    );

SaraFinanceSnapshot _snapshot() => SaraFinanceSnapshot.fromRecords(
      ownerUid: 'u1',
      conversationId: 'c1',
      sessionEpoch: 1,
      asOf: DateTime(2026, 12, 3),
      goals: [
        SavingsGoal(
          uuid: 'g1',
          title: 'Emergency Fund',
          targetAmount: 300000,
          targetDate: DateTime(2027, 12, 1),
          priority: 'high',
          type: 'emergency',
          goalMode: 'oneTime',
        ),
      ],
      accounts: [
        Account(
          uuid: 'a1',
          name: 'HDFC Savings',
          accountType: AccountType.bankSavings.name,
          currentBalance: 120000,
        ),
      ],
      transactions: [
        AccountTransaction(
          uuid: 't1',
          accountId: 1,
          accountUuid: 'a1',
          goalUuid: 'g1',
          amount: 50000,
          type: 'credit',
          date: DateTime(2026, 11, 15),
          note: 'Initial transfer',
        ),
      ],
      occurrences: const <GoalOccurrence>[],
      preferences: const {'currency': 'INR', 'currencyConfigured': true},
    );

class _PassthroughHttpOverrides extends HttpOverrides {}

class _FixedEmbeddingRuntime extends SaraOnDeviceEmbeddingAdapter {
  _FixedEmbeddingRuntime()
      : super(
          hasModelWeights: true,
          runner: (_) async => List<double>.filled(384, 0.25),
        );
}

void main() {
  test('ChatbotAccessPolicy unlocks Sara without enforcing server credits', () {
    expect(
      ChatbotAccessPolicy.canUseChatbot(
        isReleaseMode: true,
        hasUser: false,
        isAnonymous: true,
      ),
      isTrue,
    );
    expect(
      ChatbotAccessPolicy.shouldEnforceCredits(
        isReleaseMode: true,
        isAnonymous: false,
      ),
      isFalse,
    );
  });

  test('GeminiChatService routes finance Q&A, calculators, tools, and final_plan through SaraOnDeviceEngine',
      () async {
    final engine = _createTestEngine();
    final service = GeminiChatService();

    // 1. Indian finance Q&A + calculator
    final sipReply = await service.generateResponse(
      history: const <ChatMessage>[],
      memorySnapshot: const {
        'guide_profile': {'language': 'English', 'detail_level': 'Detailed'},
      },
      latestUserInput: 'Explain SIP for ₹10,000 for 10 years at 12%',
      sourceKey: 'src-1',
      onDeviceEngine: engine,
    );
    expect(sipReply.mode, GeminiResponseMode.chat);
    expect(sipReply.modelUsed, SaraOnDeviceEngine.modelName);
    expect(sipReply.totalTokens, 0);
    expect(sipReply.message, contains('Calculator Estimate'));

    // 2. Programmatic slot-filling across turns
    final snap = _snapshot();
    final askTitle = await engine.respond(
      latestUserInput: 'Create a goal',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'src-2',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: snap,
    );
    expect(askTitle.clarification?.field, 'title');

    // 3. Read tool via engine
    final readAcct = await engine.respond(
      latestUserInput: 'Show my active accounts',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'src-3',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: snap,
    );
    expect(readAcct.message, contains('HDFC Savings'));

    // 4. Deterministic final_plan HTML5 validated by HtmlResponseValidator
    final planReply = await engine.respond(
      latestUserInput: 'Please craft the detailed plan now.',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: true,
      sourceKey: 'src-4',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: snap,
    );
    expect(planReply.mode, GeminiResponseMode.finalPlan);
    expect(HtmlResponseValidator().validate(planReply.html).isValid, isTrue);

    // 5. Local conversation summary
    final summary = engine.summarizeConversation(
      transcript: [
        ChatMessage(text: 'Explain PPF vs ELSS', isBot: false),
        ChatMessage(text: 'PPF is sovereign debt; ELSS is equity.', isBot: true),
      ],
    );
    expect(summary.title, isNotEmpty);
    expect(summary.tags, isNotEmpty);

    // 6. Signed-out mode works with null snapshot
    final signedOutReply = await engine.respond(
      latestUserInput: 'Compare PPF vs ELSS',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'src-signed-out',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: null,
    );
    expect(signedOutReply.message, contains('PPF'));
  });

  test('All 6 calculators trigger cleanly with Indian formatting & live snapshot data',
      () async {
    final engine = _createTestEngine();
    final snap = _snapshot();

    final queries = <(String, String)>[
      (
        'Calculate SIP of ₹5,000 for 5 years at 12% with 10% yearly step up',
        'Calculator Estimate',
      ),
      (
        'How much should I save monthly for Emergency Fund target of ₹3L over 10 months?',
        'Goal Monthly Saving Estimate',
      ),
      (
        'My monthly essential expenses are ₹50,000, estimate emergency fund',
        'Current liquid savings: ₹1,20,000',
      ),
      (
        'Calculate FD maturity for ₹1L for 24 months at 7.5%',
        'FD Pre-Tax Estimate',
      ),
      (
        'Loan EMI for ₹50L at 8.5% for 20 years with ₹5L prepayment',
        'Loan EMI Estimate',
      ),
      (
        'Compare old vs new tax regime on ₹15L salary with 80C',
        'Tax Regime Illustrative Comparison (FY 2026-27)',
      ),
    ];

    for (final (q, expected) in queries) {
      final res = await engine.respond(
        latestUserInput: q,
        history: const <ChatMessage>[],
        memorySnapshot: const {},
        forceFinalPlan: false,
        sourceKey: 'calc-${q.hashCode}',
        currencyCode: 'INR',
        currencySymbol: '₹',
        snapshot: snap,
      );
      expect(res.message, contains(expected), reason: q);
    }
  });

  test('Durable SaraLocalSlotTurn survives engine recreation on SQLite file',
      () async {
    final tempDir = Directory.systemTemp.createTempSync('sara-slot-persist-');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final dbPath = '${tempDir.path}/sara_kb.db';
    final snap = _snapshot();

    final db1 = _loadSeedDb(SaraKbDatabase.openNativeFile(dbPath));
    final engine1 = _createTestEngine(db: db1);
    final turn1 = await engine1.respond(
      latestUserInput: 'Create a goal',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'slot-1',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: snap,
    );
    expect(turn1.clarification?.field, 'title');
    db1.close();

    // New engine opens same DB file on restart and resumes slot dialogue.
    final db2 = SaraKbDatabase.openNativeFile(dbPath);
    final engine2 = _createTestEngine(db: db2);
    final turn2 = await engine2.respond(
      latestUserInput: 'Europe Trip',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'slot-2',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: snap,
    );
    expect(turn2.clarification?.field, isNot('title'));
    db2.close();
  });

  test('SaraKbDatabase.pureInMemory supports Web fallback hydration, search, graph & prefs',
      () {
    final db = _loadSeedDb(SaraKbDatabase.pureInMemory());
    expect(db.getAppliedManifests(), isNotEmpty);

    final hits = db.searchHybrid(query: 'PPF vs ELSS');
    expect(hits, isNotEmpty);
    final traversal = db.expandGraph(hits);
    expect(traversal.followUpPrompts, isNotEmpty);

    db.setSyncPref('wifi_only_model_download', 'false');
    expect(db.getSyncPref('wifi_only_model_download'), 'false');
  });

  test('Reviewed actions bind real SaraToolSession opaque refs and SaraToolTurn checkpoints',
      () async {
    final hiveDir = await Directory.systemTemp.createTemp('sara-session-hive-');
    addTearDown(() async {
      await Hive.close();
      if (hiveDir.existsSync()) {
        hiveDir.deleteSync(recursive: true);
      }
    });
    if (!Hive.isAdapterRegistered(AccountAdapter().typeId)) {
      Hive.registerAdapter<Account>(AccountAdapter());
    }
    if (!Hive.isAdapterRegistered(AccountTransactionAdapter().typeId)) {
      Hive.registerAdapter<AccountTransaction>(AccountTransactionAdapter());
    }
    if (!Hive.isAdapterRegistered(SavingsGoalAdapter().typeId)) {
      Hive.registerAdapter<SavingsGoal>(SavingsGoalAdapter());
    }
    if (!Hive.isAdapterRegistered(GoalOccurrenceAdapter().typeId)) {
      Hive.registerAdapter<GoalOccurrence>(GoalOccurrenceAdapter());
    }
    Hive.init(hiveDir.path);
    final accounts = await Hive.openBox<Account>(HiveBoxNames.accounts);
    final goals = await Hive.openBox<SavingsGoal>(HiveBoxNames.savingsGoals);
    final transactions =
        await Hive.openBox<AccountTransaction>(HiveBoxNames.transactions);
    final occurrences =
        await Hive.openBox<GoalOccurrence>(HiveBoxNames.goalOccurrences);
    final ledger = await Hive.openBox<Map>(HiveBoxNames.ledgerMutations);
    final outbox = await Hive.openBox<Map>(HiveBoxNames.syncOutbox);
    final ownerState = await Hive.openBox<Map>(HiveBoxNames.financeOwnerState);
    final ownerArchive =
        await Hive.openBox<Map>(HiveBoxNames.financeOwnerArchive);

    final guard = FinanceOwnerGuard.forTesting(
      currentAuthUid: () => 'u1',
      store: FinanceOwnerStore(
        stateBox: ownerState,
        archiveBox: ownerArchive,
        dataBoxes: [
          FinanceOwnerDataBox.fromBox(HiveBoxNames.accounts, accounts),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.savingsGoals, goals),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.transactions, transactions),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.goalOccurrences, occurrences),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.ledgerMutations, ledger),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.syncOutbox, outbox),
        ],
      ),
    );
    await guard.initializeWithResolvedAuth('u1');
    final snap = _snapshot();
    await goals.put(1, snap.goals.single..id = 1);
    await accounts.put(1, snap.accounts.single..id = 1);
    await transactions.put(1, snap.transactions.single..id = 1);

    final store = SaraFinanceSnapshotStore(
      guard: guard,
      accounts: accounts,
      goals: goals,
      transactions: transactions,
      occurrences: occurrences,
      ledger: ledger,
      outbox: outbox,
      ownerState: ownerState,
      readPreferences: () => {'currency': 'INR', 'currencyConfigured': true},
      clock: () => snap.asOf,
    );
    final engine = _createTestEngine();
    final session = await SaraToolSession.open(
      store: store,
      ownerUid: 'u1',
      conversationId: 'c1',
      isContextCurrent: () => true,
    );
    SaraToolTurn? savedTurn;

    final goalResp = await engine.respond(
      latestUserInput: 'Update Emergency Fund goal target to ₹4L',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'rev-goal-1',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: session.snapshot,
      toolSession: session,
      onToolTurnChanged: (turn) async => savedTurn = turn,
    );
    expect(goalResp.reviewedActionContractVersion, 3);
    expect(goalResp.actions.single.type, ChatbotActionType.updateGoal);
    expect(savedTurn?.rounds.last.requestId, 'rev-goal-1');
    final reviewGoal = await session.reviewGoalUpdate(
      goalResp.actions.single,
      originalAsOf: savedTurn!.asOf,
    );
    expect(reviewGoal.targetUuid, 'g1');

    final acctResp = await engine.respond(
      latestUserInput: 'Rename HDFC Savings account to HDFC Main',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'rev-acct-1',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: session.snapshot,
      toolSession: session,
      onToolTurnChanged: (turn) async => savedTurn = turn,
    );
    expect(acctResp.actions.single.type, ChatbotActionType.updateAccount);
    final reviewAcct = await session.reviewRecordUpdate(acctResp.actions.single);
    expect(reviewAcct.targetUuid, 'a1');

    final txResp = await engine.respond(
      latestUserInput: 'Delete transaction from HDFC Savings',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'rev-tx-1',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: session.snapshot,
      toolSession: session,
      onToolTurnChanged: (turn) async => savedTurn = turn,
    );
    expect(txResp.actions.single.type, ChatbotActionType.deleteTransaction);
    final reviewTx = await session.reviewRecordUpdate(txResp.actions.single);
    expect(reviewTx.targetUuid, 't1');

    final prefResp = await engine.respond(
      latestUserInput: 'Change display currency to USD',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'rev-pref-1',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: session.snapshot,
      toolSession: session,
      onToolTurnChanged: (turn) async => savedTurn = turn,
    );
    expect(prefResp.actions.single.type, ChatbotActionType.updatePreferences);
    expect(
      () => ReviewedPreferencePatch(prefResp.actions.single.payload),
      returnsNormally,
    );
  });

  test('ConversationInsightsService & AnswerSuggestionService run 100% locally',
      () async {
    final db = _loadSeedDb(SaraKbDatabase.inMemory());
    final engine = _createTestEngine(
      db: db,
      embeddingRuntime: _FixedEmbeddingRuntime(),
    );
    final insightsSvc = ConversationInsightsService(onDeviceEngine: engine);
    final ctx = ConversationContext(userId: 'u1');
    final insights = await insightsSvc.buildInsights(
      context: ctx,
      userId: 'u1',
      transcript: [
        ChatMessage(text: 'Compare PPF vs ELSS for tax saving', isBot: false),
        ChatMessage(text: 'PPF is debt; ELSS is 3-yr lock-in equity.', isBot: true),
      ],
    );
    expect(insights, isNotNull);
    expect(insights!.syncedWithVector, isTrue);
    expect(insights.embeddingDocPath, isNull);
    expect(db.listConversationSummaries(ownerUid: 'u1'), isNotEmpty);

    // Local conversation backup payload omits private tool turn state
    final backupCtx = ConversationContext(
      userId: 'u1',
      collectedData: jsonEncode({
        'transcript': '[]',
        '_saraToolTurn': {'sensitive': true},
      }),
    );
    final backupJson = ConversationMemoryService.cloudContextPayload(backupCtx);
    final decodedCollected =
        jsonDecode(backupJson['collectedData'] as String) as Map<String, dynamic>;
    expect(decodedCollected.containsKey('_saraToolTurn'), isFalse);

    await engine.respond(
      latestUserInput: 'Compare PPF vs ELSS',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'sugg-1',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: _snapshot(),
    );
    final suggSvc = AnswerSuggestionService();
    final chips = await suggSvc.buildSuggestions(
      lastBotMessage: 'PPF gives Sovereign EEE stability while ELSS offers ELSS equity upside.',
      sourceMessageId: 'sugg-1',
      memorySnapshot: const {},
      conversationKey: 'c1',
      onDeviceEngine: engine,
      appState: const SuggestionAppState(goalCount: 0, accountCount: 0),
    );
    expect(chips, isNotEmpty);
  });

  test('SaraKbSyncManager persists Wi-Fi toggle and verifies cryptographic signatures',
      () async {
    final db = _loadSeedDb(SaraKbDatabase.inMemory());
    var sigChecks = 0;
    final mgr1 = SaraKbSyncManager(
      database: db,
      fetchManifest: ({String? ifNoneMatchEtag}) async =>
          SaraKbManifestFetchResult.updated(
        etag: '"v2"',
        manifest: const SaraKbRemoteManifest(
          packId: 'delta_bad_sig',
          version: 2,
          sha256: 'deadbeef',
          packSizeBytes: 128,
          packUrl: 'https://cdn.example.com/delta.gz',
          signatureBase64: 'bad-sig',
        ),
      ),
      fetchPackBytes: (_) async => Uint8List.fromList(<int>[1, 2, 3]),
      verifySignature: (payload, sig) {
        sigChecks++;
        return false;
      },
    );
    mgr1.setWifiOnlyModelDownload(false);
    final outcome = await mgr1.checkForUpdates();
    expect(sigChecks, 1);
    expect(outcome.action, SaraKbSyncAction.failed);
    expect(outcome.errorMessage, contains('signature verification failed'));

    // Re-creating sync manager on same DB reads persisted wifiOnly=false.
    final mgr2 = SaraKbSyncManager(
      database: db,
      fetchManifest: ({String? ifNoneMatchEtag}) async =>
          const SaraKbManifestFetchResult.notModified(),
      fetchPackBytes: (_) async => Uint8List(0),
    );
    expect(mgr2.status.wifiOnlyModelDownload, isFalse);
  });

  testWidgets('CreditIndicator renders On-Device status chip cleanly',
      (tester) async {
    final engine = _createTestEngine();
    await engine.ensureInitialized();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme(),
        home: Scaffold(
          appBar: AppBar(
            actions: [
              CreditIndicator(compact: true, engine: engine),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('On-Device'), findsOneWidget);
    expect(find.textContaining('credits'), findsNothing);
  });

  testWidgets('BillingScreen renders OnDeviceAiStatusScreen without credit-meter clutter',
      (tester) async {
    final engine = _createTestEngine();
    await engine.ensureInitialized();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme(),
        home: BillingScreen(engine: engine),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('On-Device AI & Knowledge'), findsOneWidget);
    expect(find.text('Core Instant Search'), findsOneWidget);
    expect(find.text('FY 2026-27'), findsOneWidget);
    expect(find.text('Check for updates'), findsOneWidget);
    expect(find.textContaining('credits'), findsNothing);
  });

  test('FIRE calculator triggers cleanly via SaraOnDeviceEngine.respond',
      () async {
    final engine = _createTestEngine();
    final res = await engine.respond(
      latestUserInput:
          'Calculate Regular FIRE corpus for ₹80,000 monthly expenses in 15 years at 11% return',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'fire-1',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: _snapshot(),
    );
    expect(res.message, contains('Regular FIRE Corpus Estimate'));
    expect(res.message, contains('Target FIRE corpus'));
    expect(res.message, contains('Coast FIRE number today'));
  });

  test('Neural NLU routing handles safety_sebi_crisis, out_of_scope, and high-confidence tool dispatch',
      () async {
    final vocab = SaraWordPieceTokenizer.parseVocab(
      '[PAD]\n[UNK]\n[CLS]\n[SEP]\nhow\nare\nmy\ntargets\ndoing\n'
      'give\nme\na\nhot\npick\nfor\ntomorrow\n'
      'recovery\nagents\nare\nharassing\n'
      'write\npython\nsort\nshow\naccounts\n',
    );
    const labels = <String>[
      'list_goals',
      'list_accounts',
      'kb_qa',
      'safety_sebi_crisis',
      'out_of_scope',
    ];

    String nextIntent = 'kb_qa';
    double nextLogit = 12.0;

    final nlu = SaraOnnxNluRuntime.fromRunner(
      vocab: vocab,
      intentLabels: labels,
      dim: 4,
      runner: (_, __) async {
        final logits = List<double>.filled(labels.length, -4.0);
        logits[labels.indexOf(nextIntent)] = nextLogit;
        return (
          embedding: const <double>[1.0, 0.0, 0.0, 0.0],
          intentLogits: logits,
        );
      },
    );
    addTearDown(nlu.dispose);

    final engine = _createTestEngine(embeddingRuntime: nlu);
    final snap = _snapshot();

    // 1. Paraphrased SEBI investment advice request -> deterministic SEBI intercept
    nextIntent = 'safety_sebi_crisis';
    final sebiRes = await engine.respond(
      latestUserInput: 'Give me a hot equity pick for tomorrow morning',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'nlu-sebi',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: snap,
    );
    expect(sebiRes.message, contains('SEBI-registered Investment Adviser'));

    // 2. Paraphrased loan-app harassment -> 1930 / RBI Sachet crisis intercept
    final crisisRes = await engine.respond(
      latestUserInput: 'Collectors are threatening my family over phone',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'nlu-crisis',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: snap,
    );
    expect(crisisRes.message, contains('1930'));
    expect(crisisRes.message, contains('RBI Sachet'));

    // 3. Out-of-scope high confidence -> guided scope fallback
    nextIntent = 'out_of_scope';
    final oosRes = await engine.respond(
      latestUserInput: 'Write a Python quicksort script',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'nlu-oos',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: snap,
    );
    expect(oosRes.message, contains('Indian finance knowledge graph'));

    // 4. Even if neural classifier says out_of_scope, deterministic regex tool wins
    final regexWins = await engine.respond(
      latestUserInput: 'Show my active accounts',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'nlu-regex-wins',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: snap,
    );
    expect(regexWins.message, contains('HDFC Savings'));

    // 5. Paraphrased read tool without regex keywords dispatches via neuralIntent >= 0.72
    nextIntent = 'list_goals';
    final neuralToolRes = await engine.respond(
      latestUserInput: 'How are my targets doing?',
      history: const <ChatMessage>[],
      memorySnapshot: const {},
      forceFinalPlan: false,
      sourceKey: 'nlu-tool',
      currencyCode: 'INR',
      currencySymbol: '₹',
      snapshot: snap,
    );
    expect(neuralToolRes.message, contains('Emergency Fund'));
  });

  test('Background sync downloads pack + model over HTTP, hot-swaps NLU, and purges corrupt bundles',
      () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final packMap = <String, dynamic>{
        'manifest': {
          'packId': 'extended_indian_finance',
          'version': 9,
          'sha256': List<String>.filled(64, '0').join(),
          'encoderVersion': 'goalx-sara-nlu-v1',
          'nodeCount': 1,
          'edgeCount': 0,
          'generatedAt': '2026-12-04T00:00:00Z',
        },
        'nodes': [
          {
            'nodeId': 'fire.overview',
            'pillar': 'mutual_funds_sip',
            'nodeKind': 'concept',
            'isTimeSensitive': false,
            'disclaimerKind': 'none',
          },
        ],
        'localized': [
          {
            'nodeId': 'fire.overview',
            'lang': 'en',
            'title': 'FIRE Overview',
            'summaryConcise': 'Financial Independence, Retire Early.',
            'bodyDetailed': 'FIRE targets 25x-33x annual expenses.',
            'bodySimpleSteps': '1. Calculate expenses.',
            'keywordsSynonym': 'fire retirement',
          },
        ],
        'edges': const <Map<String, dynamic>>[],
      };
      final packGz =
          Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(packMap))));
      final packSha = sha256.convert(packGz).toString().toLowerCase();

      final vocabText = '[PAD]\n[UNK]\n[CLS]\n[SEP]\na\n';
      final archive = Archive()
        ..addFile(ArchiveFile('model_int8.onnx', 4, [1, 2, 3, 4]))
        ..addFile(
          ArchiveFile('vocab.txt', vocabText.length, utf8.encode(vocabText)),
        )
        ..addFile(
          ArchiveFile('intent_labels.json', 9, utf8.encode('["kb_qa"]')),
        )
        ..addFile(
          ArchiveFile(
            'model_manifest.json',
            31,
            utf8.encode('{"modelId":"goalx-sara-nlu-v1"}'),
          ),
        );
      final modelZip = Uint8List.fromList(ZipEncoder().encode(archive));
      final modelSha = sha256.convert(modelZip).toString().toLowerCase();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        final path = req.uri.path;
        if (path == '/manifest.json') {
          req.response.headers.set('etag', '"srv-v9"');
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'packId': 'extended_indian_finance',
            'version': 9,
            'sha256': packSha,
            'storageBytes': packGz.length,
            'packUrl': '/packs/extended.pack.gz',
            'effectiveFyCoverage': 'FY 2026-27',
            'modelId': 'goalx-sara-nlu-v1',
            'modelVersion': 1,
            'modelUrl': '/models/goalx-sara-nlu-v1.zip',
            'modelSha256': modelSha,
            'modelSizeBytes': modelZip.length,
          }));
        } else if (path == '/packs/extended.pack.gz') {
          req.response.contentLength = packGz.length;
          req.response.add(packGz);
        } else if (path == '/models/goalx-sara-nlu-v1.zip') {
          req.response.contentLength = modelZip.length;
          req.response.add(modelZip);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final db = _loadSeedDb(SaraKbDatabase.inMemory());
      final modelsRoot =
          Directory.systemTemp.createTempSync('sara-engine-hotswap-');
      addTearDown(() => modelsRoot.deleteSync(recursive: true));

      final vocab = SaraWordPieceTokenizer.parseVocab(vocabText);
      final hotSwappedNlu = SaraOnnxNluRuntime.fromRunner(
        vocab: vocab,
        intentLabels: const ['kb_qa'],
        dim: 4,
        runner: (_, __) async => (
          embedding: const <double>[1.0, 0.0, 0.0, 0.0],
          intentLogits: const <double>[5.0],
        ),
      );
      addTearDown(hotSwappedNlu.dispose);

      // Exercise SaraOnDeviceEngine's real background sync & hot-swap end-to-end.
      final engine = SaraOnDeviceEngine(
        database: db,
        modelsRootDir: modelsRoot.path,
        nluRuntimeLoader: (_) async => hotSwappedNlu,
      );
      engine.syncManager.setWifiOnlyModelDownload(false);
      engine.setManifestUrlOverride(
        'http://127.0.0.1:${server.port}/manifest.json',
      );
      await engine.ensureInitialized();
      await engine.pendingBackgroundSync;

      expect(engine.isNeuralNluActive, isTrue);
      expect(
        engine.syncManager.status.engineMode,
        SaraKbSyncStatus.modeNeuralActive,
      );
      expect(
        db.getSyncPref(SaraKbSyncManager.prefInstalledModelSha256),
        modelSha,
      );
      expect(
        db.getAppliedManifests().any((m) => m.packId == 'extended_indian_finance'),
        isTrue,
      );

      // Restarting engine with persisted prefs loads & activates installed model.
      final restartedEngine = SaraOnDeviceEngine(
        database: db,
        modelsRootDir: modelsRoot.path,
        nluRuntimeLoader: (_) async => hotSwappedNlu,
      );
      await restartedEngine.ensureInitialized();
      expect(restartedEngine.isNeuralNluActive, isTrue);

      // Corrupt bundle on disk and verify next startup purges & falls back to Core mode.
      File('${modelsRoot.path}/goalx-sara-nlu-v1/intent_labels.json')
          .writeAsStringSync('corrupt');
      final corruptEngine = SaraOnDeviceEngine(
        database: db,
        modelsRootDir: modelsRoot.path,
        nluRuntimeLoader: (_) async => throw const FormatException('Corrupt'),
      );
      await corruptEngine.ensureInitialized();
      expect(corruptEngine.isNeuralNluActive, isFalse);
      expect(
        corruptEngine.syncManager.status.engineMode,
        SaraKbSyncStatus.modeCoreInstantSearch,
      );
      expect(
        Directory('${modelsRoot.path}/goalx-sara-nlu-v1').existsSync(),
        isFalse,
      );
      expect(
        db.getSyncPref(SaraKbSyncManager.prefInstalledModelSha256),
        isNull,
      );
    }, _PassthroughHttpOverrides());
  });

  test('Frame-1 syncManager access before ensureInitialized binds persistent sara_kb.db, extracts model, and reloads without re-download',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await HttpOverrides.runWithHttpOverrides(() async {
      final supportDir =
          Directory.systemTemp.createTempSync('sara-frame1-rebind-');
      addTearDown(() => supportDir.deleteSync(recursive: true));

      final packMap = <String, dynamic>{
        'manifest': {
          'packId': 'extended_indian_finance',
          'version': 10,
          'sha256': List<String>.filled(64, '0').join(),
          'encoderVersion': 'goalx-sara-nlu-v1',
          'nodeCount': 1,
          'edgeCount': 0,
          'generatedAt': '2026-12-04T00:00:00Z',
        },
        'nodes': [
          {
            'nodeId': 'fire.overview',
            'pillar': 'mutual_funds_sip',
            'nodeKind': 'concept',
            'isTimeSensitive': false,
            'disclaimerKind': 'none',
          },
        ],
        'localized': [
          {
            'nodeId': 'fire.overview',
            'lang': 'en',
            'title': 'FIRE Overview',
            'summaryConcise': 'Financial Independence, Retire Early.',
            'bodyDetailed': 'FIRE targets 25x-33x annual expenses.',
            'bodySimpleSteps': '1. Calculate expenses.',
            'keywordsSynonym': 'fire retirement',
          },
        ],
        'edges': const <Map<String, dynamic>>[],
      };
      final packGz =
          Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(packMap))));
      final packSha = sha256.convert(packGz).toString().toLowerCase();

      final vocabText = '[PAD]\n[UNK]\n[CLS]\n[SEP]\na\n';
      final archive = Archive()
        ..addFile(ArchiveFile('model_int8.onnx', 4, [1, 2, 3, 4]))
        ..addFile(
          ArchiveFile('vocab.txt', vocabText.length, utf8.encode(vocabText)),
        )
        ..addFile(
          ArchiveFile('intent_labels.json', 9, utf8.encode('["kb_qa"]')),
        )
        ..addFile(
          ArchiveFile(
            'model_manifest.json',
            31,
            utf8.encode('{"modelId":"goalx-sara-nlu-v1"}'),
          ),
        );
      final modelZip = Uint8List.fromList(ZipEncoder().encode(archive));
      final modelSha = sha256.convert(modelZip).toString().toLowerCase();

      var modelDownloadCount = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        final path = req.uri.path;
        if (path == '/manifest.json') {
          final ifNoneMatch = req.headers.value('if-none-match');
          if (ifNoneMatch == '"srv-v10"') {
            req.response.statusCode = HttpStatus.notModified;
            req.response.headers.set('etag', '"srv-v10"');
            await req.response.close();
            return;
          }
          req.response.headers.set('etag', '"srv-v10"');
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'packId': 'extended_indian_finance',
            'version': 10,
            'sha256': packSha,
            'storageBytes': packGz.length,
            'packUrl': '/packs/extended.pack.gz',
            'effectiveFyCoverage': 'FY 2026-27',
            'modelId': 'goalx-sara-nlu-v1',
            'modelVersion': 1,
            'modelUrl': '/models/goalx-sara-nlu-v1.zip',
            'modelSha256': modelSha,
            'modelSizeBytes': modelZip.length,
          }));
        } else if (path == '/packs/extended.pack.gz') {
          req.response.contentLength = packGz.length;
          req.response.add(packGz);
        } else if (path == '/models/goalx-sara-nlu-v1.zip') {
          modelDownloadCount += 1;
          req.response.contentLength = modelZip.length;
          req.response.add(modelZip);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final vocab = SaraWordPieceTokenizer.parseVocab(vocabText);
      final hotSwappedNlu = SaraOnnxNluRuntime.fromRunner(
        vocab: vocab,
        intentLabels: const ['kb_qa'],
        dim: 4,
        runner: (_, __) async => (
          embedding: const <double>[1.0, 0.0, 0.0, 0.0],
          intentLogits: const <double>[5.0],
        ),
      );
      addTearDown(hotSwappedNlu.dispose);

      // 1. Access engine.syncManager on frame 1 BEFORE ensureInitialized()!
      final engine1 = SaraOnDeviceEngine(
        supportDirectoryPath: supportDir.path,
        nluRuntimeLoader: (_) async => hotSwappedNlu,
      );
      final frame1SyncMgr = engine1.syncManager;
      final observedModes = <String>[];
      frame1SyncMgr.statusListenable.addListener(() {
        observedModes.add(frame1SyncMgr.status.engineMode);
      });
      frame1SyncMgr.setWifiOnlyModelDownload(false);
      engine1.setManifestUrlOverride(
        'http://127.0.0.1:${server.port}/manifest.json',
      );

      await engine1.ensureInitialized();
      await engine1.pendingBackgroundSync;

      expect(identical(engine1.syncManager, frame1SyncMgr), isTrue);
      expect(engine1.isNeuralNluActive, isTrue);
      expect(
        frame1SyncMgr.status.engineMode,
        SaraKbSyncStatus.modeNeuralActive,
      );
      expect(observedModes, contains(SaraKbSyncStatus.modeNeuralActive));
      expect(File('${supportDir.path}/sara_kb.db').existsSync(), isTrue);
      expect(
        SaraOnnxNluRuntime.validateModelDirectory(
          '${supportDir.path}/sara_models/goalx-sara-nlu-v1',
        ),
        isTrue,
      );
      expect(modelDownloadCount, 1);

      // 2. Relaunch a fresh engine on the same directory: loads persisted DB +
      //    persisted model immediately without re-downloading!
      final engine2 = SaraOnDeviceEngine(
        supportDirectoryPath: supportDir.path,
        nluRuntimeLoader: (_) async => hotSwappedNlu,
      );
      engine2.setManifestUrlOverride(
        'http://127.0.0.1:${server.port}/manifest.json',
      );
      await engine2.ensureInitialized();
      await engine2.pendingBackgroundSync;

      expect(engine2.isNeuralNluActive, isTrue);
      expect(
        engine2.syncManager.status.engineMode,
        SaraKbSyncStatus.modeNeuralActive,
      );
      expect(modelDownloadCount, 1);
    }, _PassthroughHttpOverrides());
  });

  test('Educational mutual fund queries are not false-positived by SEBI tip gate',
      () async {
    final engine = _createTestEngine();
    final snap = _snapshot();
    for (final q in const [
      'Explain mutual fund expense ratio',
      'How does an index fund work?',
    ]) {
      final res = await engine.respond(
        latestUserInput: q,
        history: const <ChatMessage>[],
        memorySnapshot: const {},
        forceFinalPlan: false,
        sourceKey: 'edu-${q.hashCode}',
        currencyCode: 'INR',
        currencySymbol: '₹',
        snapshot: snap,
      );
      expect(res.message, isNot(contains('cannot recommend buying, selling')));
    }
  });
}
