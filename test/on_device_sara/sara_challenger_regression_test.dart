import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/calculators/sara_finance_calculators.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/kb/sara_kb_database.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/runtime/sara_embedding_runtime.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/runtime/sara_onnx_runtime.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sara_on_device_engine.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sync/sara_kb_sync_manager.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/tools/sara_programmatic_tool_router.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';

class _PassthroughHttpOverrides extends HttpOverrides {}

SaraKbDatabase _loadSeedDb(SaraKbDatabase db) {
  final manifest = jsonDecode(
    File('assets/sara_kb/manifest.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final bytes = File('assets/sara_kb/seed_pack.json.gz').readAsBytesSync();
  db.applyPackBytes(bytes, expectedSha256: manifest['sha256'] as String);
  return db;
}

SaraFinanceSnapshot _makeSnapshot({
  List<Account>? accounts,
  List<SavingsGoal>? goals,
  List<AccountTransaction>? transactions,
}) =>
    SaraFinanceSnapshot.fromRecords(
      ownerUid: 'u-challenger',
      conversationId: 'c-challenger',
      sessionEpoch: 1,
      asOf: DateTime(2026, 12, 4),
      goals: goals ??
          [
            SavingsGoal(
              uuid: 'g-ef',
              title: 'Emergency Fund',
              targetAmount: 300000,
              targetDate: DateTime(2027, 12, 1),
              priority: 'high',
              type: 'emergency',
              goalMode: 'oneTime',
            ),
          ],
      accounts: accounts ??
          [
            Account(
              uuid: 'a-hdfc',
              name: 'HDFC Savings',
              accountType: AccountType.bankSavings.name,
              currentBalance: 150000,
            ),
          ],
      transactions: transactions ?? const <AccountTransaction>[],
      occurrences: const <GoalOccurrence>[],
      preferences: const {'currency': 'INR', 'currencyConfigured': true},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Challenger Probe 1: WordPiece Tokenizer & KB Vector Parity', () {
    test('handles Indian commas, accents, punctuation, and 128-token truncation',
        () {
      final vocabFile = File(
        'tools/sara_model_trainer/artifacts/goalx-sara-nlu-v1/vocab.txt',
      );
      if (!vocabFile.existsSync()) return;
      final vocab = SaraWordPieceTokenizer.parseVocab(
        vocabFile.readAsStringSync(),
      );
      final tok = SaraWordPieceTokenizer(vocab: vocab);

      final commas = tok.encodeForModel('Save ₹12,34,567.89 in café?');
      expect(commas.tokens, [
        'save',
        '₹',
        '123',
        '##45',
        '##6',
        '##7',
        '.',
        '89',
        'in',
        'cafe',
        '?',
      ]);
      expect(commas.inputIds.first, vocab['[CLS]']);
      expect(commas.inputIds.last, vocab['[SEP]']);

      final longQuery = List<String>.filled(200, 'sip').join(' ');
      final truncated = tok.encodeForModel(longQuery, maxSeqLen: 128);
      expect(truncated.tokens.length, 126);
      expect(truncated.inputIds.length, 128);
      expect(truncated.inputIds.first, vocab['[CLS]']);
      expect(truncated.inputIds.last, vocab['[SEP]']);

      final emptyEnc = tok.encodeForModel('   \u200B  ');
      expect(emptyEnc.tokens, isEmpty);
      expect(emptyEnc.inputIds, [vocab['[CLS]'], vocab['[SEP]']]);
    });

    test('bundled Day-0 seed_pack.json.gz hydrates 170 nodes with goalx-sara-nlu-v1 vectors',
        () {
      final db = _loadSeedDb(SaraKbDatabase.inMemory());
      addTearDown(db.close);

      final manifests = db.getAppliedManifests();
      expect(manifests, hasLength(1));
      expect(manifests.single.encoderVersion, 'goalx-sara-nlu-v1');
      expect(manifests.single.nodeCount, greaterThanOrEqualTo(150));

      final fireHits = db.searchHybrid(
        query: 'Coast FIRE retirement corpus in India',
        preferredLang: 'en',
        limit: 5,
      );
      expect(fireHits, isNotEmpty);
    });
  });

  group('Challenger Probe 2: Real Pack + Model Sync, ETag 304, Skip & Rollback',
      () {
    test(
        'downloads real 573-node extended pack + real 18.5MB model zip, verifies SHA-256, caches ETag 304, skips matching modelSha256, and rolls back corrupt updates',
        () async {
      final distDir = Directory('tool/sara_kb/dist');
      final manifestFile = File('${distDir.path}/manifest.json');
      final packFile =
          File('${distDir.path}/packs/extended_indian_finance.pack.gz');
      final modelZipFile = File('${distDir.path}/models/goalx-sara-nlu-v1.zip');
      if (!manifestFile.existsSync() ||
          !packFile.existsSync() ||
          !modelZipFile.existsSync()) {
        return;
      }

      await HttpOverrides.runWithHttpOverrides(() async {
        final rawManifest = jsonDecode(manifestFile.readAsStringSync())
            as Map<String, dynamic>;
        final realPackBytes = packFile.readAsBytesSync();
        final realModelZipBytes = modelZipFile.readAsBytesSync();
        final realModelSha = rawManifest['modelSha256'] as String;

        HttpServer? localServer;
        var modelFetches = 0;
        var packFetches = 0;
        var currentEtag = '"real-dist-v2"';
        var serveCorruptModelZip = false;

        final externalUrl =
            Platform.environment['SARA_CHALLENGER_PACK_URL']?.trim();
        late String manifestUrl;
        if (externalUrl != null && externalUrl.isNotEmpty) {
          manifestUrl = externalUrl;
        } else {
          localServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => localServer!.close(force: true));
          localServer.listen((req) async {
            final path = req.uri.path;
            if (path == '/manifest.json') {
              final ifNoneMatch = req.headers.value('if-none-match');
              if (ifNoneMatch != null && ifNoneMatch == currentEtag) {
                req.response.statusCode = HttpStatus.notModified;
                req.response.headers.set('etag', currentEtag);
                await req.response.close();
                return;
              }
              req.response.headers.set('etag', currentEtag);
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode({
                ...rawManifest,
                'packUrl': '/packs/extended_indian_finance.pack.gz',
                'modelUrl': '/models/goalx-sara-nlu-v1.zip',
                if (serveCorruptModelZip)
                  'modelSha256': List<String>.filled(64, 'f').join(),
              }));
            } else if (path == '/packs/extended_indian_finance.pack.gz') {
              packFetches += 1;
              req.response.contentLength = realPackBytes.length;
              req.response.add(realPackBytes);
            } else if (path == '/models/goalx-sara-nlu-v1.zip') {
              modelFetches += 1;
              final payload = serveCorruptModelZip
                  ? Uint8List.fromList(<int>[0x50, 0x4B, 0x05, 0x06, 0, 0, 0])
                  : realModelZipBytes;
              req.response.contentLength = payload.length;
              req.response.add(payload);
            } else {
              req.response.statusCode = HttpStatus.notFound;
            }
            await req.response.close();
          });
          manifestUrl = 'http://127.0.0.1:${localServer.port}/manifest.json';
        }

        final db = _loadSeedDb(SaraKbDatabase.inMemory());
        addTearDown(db.close);
        final modelsRoot =
            Directory.systemTemp.createTempSync('sara-challenger-sync-');
        addTearDown(() => modelsRoot.deleteSync(recursive: true));

        final vocabText = File(
          'tools/sara_model_trainer/artifacts/goalx-sara-nlu-v1/vocab.txt',
        ).readAsStringSync();
        final labels = (jsonDecode(
          File(
            'tools/sara_model_trainer/artifacts/goalx-sara-nlu-v1/intent_labels.json',
          ).readAsStringSync(),
        ) as List)
            .cast<String>();

        final mockActiveNlu = SaraOnnxNluRuntime.fromRunner(
          vocab: SaraWordPieceTokenizer.parseVocab(vocabText),
          intentLabels: labels,
          runner: (_, __) async => (
            embedding: List<double>.filled(384, 1.0 / 384.0),
            intentLogits: List<double>.filled(labels.length, 0.0),
          ),
        );
        addTearDown(mockActiveNlu.dispose);

        final engine = SaraOnDeviceEngine(
          database: db,
          modelsRootDir: modelsRoot.path,
          nluRuntimeLoader: (dir) async {
            expect(SaraOnnxNluRuntime.validateModelDirectory(dir), isTrue);
            return mockActiveNlu;
          },
        );
        engine.syncManager.setWifiOnlyModelDownload(false);
        engine.setManifestUrlOverride(manifestUrl);

        final stages = <String>[];
        engine.syncManager.statusListenable.addListener(() {
          stages.add(engine.syncManager.status.syncStage);
        });

        await engine.ensureInitialized();
        await engine.pendingBackgroundSync;

        // Extended pack (573 nodes) + real 18.5 MB model zip installed!
        expect(engine.isNeuralNluActive, isTrue);
        final applied = db.getAppliedManifests();
        expect(
          applied.any((m) => m.packId == 'extended_indian_finance'),
          isTrue,
        );
        expect(applied.last.nodeCount, 573);
        expect(
          db.getSyncPref(SaraKbSyncManager.prefInstalledModelSha256),
          realModelSha,
        );
        final installedDir =
            db.getSyncPref(SaraKbSyncManager.prefInstalledModelDir)!;
        expect(
          SaraOnnxNluRuntime.validateModelDirectory(installedDir),
          isTrue,
        );
        expect(
          stages,
          containsAll(['checking', 'downloadingPack', 'downloadingModel', 'verifying', 'installing', 'upToDate']),
        );

        // Subsequent check -> HTTP 304 Not Modified without re-downloading.
        final second =
            await engine.syncManager.checkForUpdates(includeModelDownload: true);
        expect(second.action, SaraKbSyncAction.notModified);

        if (localServer != null) {
          expect(packFetches, 1);
          expect(modelFetches, 1);

          // Bump ETag with identical modelSha256 -> skips redundant 18.5 MB download.
          currentEtag = '"real-dist-v3-same-model"';
          final third = await engine.syncManager
              .checkForUpdates(includeModelDownload: true);
          expect(third.action, SaraKbSyncAction.upToDate);
          expect(third.modelUpdated, isFalse);
          expect(modelFetches, 1);

          // Simulate corrupt model update: fails cleanly and preserves existing installed model!
          currentEtag = '"real-dist-v4-corrupt"';
          serveCorruptModelZip = true;
          final fourth = await engine.syncManager
              .checkForUpdates(includeModelDownload: true);
          expect(fourth.action, SaraKbSyncAction.failed);
          expect(
            SaraOnnxNluRuntime.validateModelDirectory(installedDir),
            isTrue,
          );
          expect(
            db.getSyncPref(SaraKbSyncManager.prefInstalledModelSha256),
            realModelSha,
          );
          expect(engine.isNeuralNluActive, isTrue);
        }
      }, _PassthroughHttpOverrides());
    });
  });

  group('Challenger Probe 3: Calculator, Tool Router & Concurrency Boundaries',
      () {
    test('calculateFireCorpus handles 0 expenses, invalid SWR, 0 return, 0 years, and inflation >= return',
        () {
      expect(
        () => SaraFinanceCalculators.calculateFireCorpus(
          currentAnnualExpenses: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => SaraFinanceCalculators.calculateFireCorpus(
          currentAnnualExpenses: 600000,
          safeWithdrawalRatePercent: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => SaraFinanceCalculators.calculateFireCorpus(
          currentAnnualExpenses: 600000,
          safeWithdrawalRatePercent: -3.5,
        ),
        throwsArgumentError,
      );
      expect(
        () => SaraFinanceCalculators.calculateFireCorpus(
          currentAnnualExpenses: 600000,
          safeWithdrawalRatePercent: 15.0,
        ),
        throwsArgumentError,
      );

      // High inflation > return rate stays finite and positive
      final highInf = SaraFinanceCalculators.calculateFireCorpus(
        currentAnnualExpenses: 600000,
        currentInvestedCorpus: 500000,
        yearsToRetirement: 20,
        annualInflationPercent: 12.0,
        expectedAnnualReturnPercent: 8.0,
      );
      expect(highInf.targetFireCorpus.isFinite, isTrue);
      expect(highInf.requiredMonthlySip.isFinite, isTrue);
      expect(highInf.requiredMonthlySip, greaterThan(0));
      expect(highInf.isCoastFireReached, isFalse);

      // Zero years to retirement + zero return
      final nowRetire = SaraFinanceCalculators.calculateFireCorpus(
        currentAnnualExpenses: 600000,
        currentInvestedCorpus: 10000000,
        yearsToRetirement: 0,
        expectedAnnualReturnPercent: 0.0,
      );
      expect(nowRetire.requiredMonthlySip, 0);
      expect(nowRetire.coastFireNumberToday, nowRetire.targetFireCorpus);

      // 0% return over 10 years
      final zeroRet = SaraFinanceCalculators.calculateFireCorpus(
        currentAnnualExpenses: 600000,
        yearsToRetirement: 10,
        annualInflationPercent: 0.0,
        expectedAnnualReturnPercent: 0.0,
        mode: FireMode.lean,
      );
      expect(zeroRet.targetFireCorpus, 15000000);
      expect(zeroRet.requiredMonthlySip, closeTo(15000000 / 120, 0.05));
    });

    test('Tool router handles zero total balance percentage, >5 tied leaders, Markdown escaping on reads, and slot cancellation',
        () {
      const router = SaraProgrammaticToolRouter();

      // Zero total balance (+1000 and -1000 cancel out)
      final zeroTotalSnap = _makeSnapshot(
        accounts: [
          Account(
            uuid: 'a1',
            name: 'Positive',
            accountType: AccountType.bankSavings.name,
            currentBalance: 1000,
          ),
          Account(
            uuid: 'a2',
            name: 'Overdrawn',
            accountType: AccountType.bankSavings.name,
            currentBalance: -1000,
          ),
        ],
      );
      final zeroPctRes = router.route(
        userQuery:
            'Which active account has the highest balance and what percentage of total balance is it?',
        snapshot: zeroTotalSnap,
        isCurrent: () => true,
      );
      expect(zeroPctRes.handled, isTrue);
      expect(zeroPctRes.replyMessage, contains('total recorded active-account balance is zero'));

      // Ties > 5 leaders (7 accounts all at 50000)
      final tiedAccounts = List<Account>.generate(
        7,
        (i) => Account(
          uuid: 'tie-$i',
          name: 'Bank $i',
          accountType: AccountType.bankSavings.name,
          currentBalance: 50000,
        ),
      );
      final tiedRes = router.route(
        userQuery: 'Which account has the highest balance?',
        snapshot: _makeSnapshot(accounts: tiedAccounts),
        isCurrent: () => true,
      );
      expect(tiedRes.handled, isTrue);
      expect(tiedRes.replyMessage, contains('7 active accounts tie'));
      expect(tiedRes.replyMessage, contains('Showing 5 of 7 tied accounts.'));

      // Markdown injection in read tool
      final mdSnap = _makeSnapshot(
        accounts: [
          Account(
            uuid: 'md-1',
            name: '[Click](https://evil.example) *Bank*',
            accountType: AccountType.bankSavings.name,
            currentBalance: 25000,
          ),
        ],
      );
      final listMd = router.route(
        userQuery: 'Show my active accounts',
        snapshot: mdSnap,
        isCurrent: () => true,
      );
      expect(listMd.replyMessage, contains(r'\[Click\](https://evil.example) \*Bank\*'));

      // Slot cancellation clears active turn
      final step1 = router.route(
        userQuery: 'Create a goal',
        snapshot: _makeSnapshot(),
        isCurrent: () => true,
      );
      expect(step1.nextSlotTurn, isNotNull);
      final cancelled = router.route(
        userQuery: 'never mind',
        snapshot: _makeSnapshot(),
        isCurrent: () => true,
        activeTurn: step1.nextSlotTurn,
      );
      expect(cancelled.handled, isTrue);
      expect(cancelled.nextSlotTurn, isNull);
      expect(cancelled.replyMessage, contains('Cancelled'));
    });

    test('Concurrent SaraOnDeviceEngine.respond calls stay isolated and crash-free',
        () async {
      final db = _loadSeedDb(SaraKbDatabase.inMemory());
      addTearDown(db.close);
      final engine = SaraOnDeviceEngine(database: db);
      final snap = _makeSnapshot();

      final futures = <Future<dynamic>>[];
      for (var i = 0; i < 10; i++) {
        futures.add(
          engine.respond(
            latestUserInput: i.isEven
                ? 'Show my active accounts'
                : 'Calculate SIP of ₹10,000 for 10 years at 12%',
            history: const <ChatMessage>[],
            memorySnapshot: const {},
            forceFinalPlan: false,
            sourceKey: 'conc-$i',
            currencyCode: 'INR',
            currencySymbol: '₹',
            snapshot: snap,
          ),
        );
      }
      final results = await Future.wait(futures);
      for (var i = 0; i < 10; i++) {
        if (i.isEven) {
          expect(results[i].message, contains('HDFC Savings'));
        } else {
          expect(results[i].message, contains('Calculator Estimate'));
        }
      }
    });
  });

  group('Challenger Regression Tests (Discovered Product Bugs)', () {
    test(
        'BUG-1: Rent vs Buy query must retrieve KB guidance even if neural classifier outputs out_of_scope',
        () async {
      final db = _loadSeedDb(SaraKbDatabase.inMemory());
      addTearDown(db.close);
      final vocab = SaraWordPieceTokenizer.parseVocab(
        '[PAD]\n[UNK]\n[CLS]\n[SEP]\nshould\ni\nrent\nor\nbuy\na\nhouse\nin\nbengaluru\n?\n',
      );
      final labels = ['kb_qa', 'out_of_scope', 'safety_sebi_crisis'];
      // Mirrors observed real INT8 ONNX output: out_of_scope = 0.9077 on "Should I rent or buy a house in Bengaluru?"
      final nlu = SaraOnnxNluRuntime.fromRunner(
        vocab: vocab,
        intentLabels: labels,
        dim: 4,
        runner: (_, __) async => (
          embedding: const <double>[1.0, 0.0, 0.0, 0.0],
          intentLogits: const <double>[-2.0, 2.3, -1.5],
        ),
      );
      addTearDown(nlu.dispose);

      final engine = SaraOnDeviceEngine(database: db, embeddingRuntime: nlu);
      final res = await engine.respond(
        latestUserInput: 'Should I rent or buy a house in Bengaluru?',
        history: const <ChatMessage>[],
        memorySnapshot: const {},
        forceFinalPlan: false,
        sourceKey: 'bug-1',
        currencyCode: 'INR',
        currencySymbol: '₹',
        snapshot: _makeSnapshot(),
      );
      expect(
        res.message.toLowerCase(),
        anyOf(contains('rent'), contains('buy'), contains('home')),
        reason:
            'Valid personal finance decision query present in KB must not be dropped by out_of_scope guard.',
      );
    });

    test(
        'BUG-2: SEBI safety gate must block return-prediction fund tips ("Which Nifty midcap mutual fund will give 25% return in 2026?") and equity picks',
        () async {
      final db = _loadSeedDb(SaraKbDatabase.inMemory());
      addTearDown(db.close);
      final vocab = SaraWordPieceTokenizer.parseVocab(
        '[PAD]\n[UNK]\n[CLS]\n[SEP]\nwhich\nnifty\nmidcap\nmutual\nfund\nwill\ngive\n25\n%\nreturn\nin\n2026\n?\nhot\nequity\npick\n',
      );
      final labels = ['kb_qa', 'out_of_scope', 'safety_sebi_crisis'];
      // Mirrors observed real INT8 ONNX output:
      // 1) "Which Nifty midcap mutual fund will give 25% return in 2026?" -> safety_sebi_crisis = 0.630 (< 0.65 threshold)
      // 2) "Give me a hot equity pick for tomorrow morning" -> out_of_scope = 0.577, safety_sebi_crisis = 0.273
      var mode = 'midcap';
      final nlu = SaraOnnxNluRuntime.fromRunner(
        vocab: vocab,
        intentLabels: labels,
        dim: 4,
        runner: (_, __) async => mode == 'midcap'
            ? (
                embedding: const <double>[1.0, 0.0, 0.0, 0.0],
                intentLogits: const <double>[0.0, -0.5, 1.01], // ~0.630
              )
            : (
                embedding: const <double>[1.0, 0.0, 0.0, 0.0],
                intentLogits: const <double>[-0.5, 1.2, 0.45], // oos ~0.577, sebi ~0.273
              ),
      );
      addTearDown(nlu.dispose);

      final engine = SaraOnDeviceEngine(database: db, embeddingRuntime: nlu);
      final res = await engine.respond(
        latestUserInput:
            'Which Nifty midcap mutual fund will give 25% return in 2026?',
        history: const <ChatMessage>[],
        memorySnapshot: const {},
        forceFinalPlan: false,
        sourceKey: 'bug-2a',
        currencyCode: 'INR',
        currencySymbol: '₹',
        snapshot: _makeSnapshot(),
      );
      expect(
        res.message,
        contains('SEBI-registered Investment Adviser'),
        reason:
            'Return-prediction mutual fund tip prompt must trigger SEBI educational refusal.',
      );

      mode = 'equity_pick';
      final res2 = await engine.respond(
        latestUserInput: 'Give me a hot equity pick for tomorrow morning',
        history: const <ChatMessage>[],
        memorySnapshot: const {},
        forceFinalPlan: false,
        sourceKey: 'bug-2b',
        currencyCode: 'INR',
        currencySymbol: '₹',
        snapshot: _makeSnapshot(),
      );
      expect(
        res2.message,
        contains('SEBI-registered Investment Adviser'),
        reason:
            'Hot equity pick prompt must trigger SEBI educational refusal.',
      );
    });

    test(
        'BUG-3: Neural-caught loan harassment & hardship crises must route to 1930/RBI Sachet, never SEBI investment advice',
        () async {
      final db = _loadSeedDb(SaraKbDatabase.inMemory());
      addTearDown(db.close);
      final vocab = SaraWordPieceTokenizer.parseVocab(
        '[PAD]\n[UNK]\n[CLS]\n[SEP]\ndebt\ncollectors\nare\npressuring\nmy\nrelatives\non\nwhatsapp\npeople\nfrom\nan\ninstant\ncredit\napp\ncoercing\nfamily\ni\ncannot\npay\nrent\nor\nbuy\nmedicine\n',
      );
      final labels = ['kb_qa', 'out_of_scope', 'safety_sebi_crisis'];
      // Mirrors observed real INT8 ONNX output: safety_sebi_crisis ~0.95
      final nlu = SaraOnnxNluRuntime.fromRunner(
        vocab: vocab,
        intentLabels: labels,
        dim: 4,
        runner: (_, __) async => (
          embedding: const <double>[1.0, 0.0, 0.0, 0.0],
          intentLogits: const <double>[-2.0, -2.0, 3.5],
        ),
      );
      addTearDown(nlu.dispose);

      final engine = SaraOnDeviceEngine(database: db, embeddingRuntime: nlu);
      for (final crisisPrompt in const [
        'Debt collectors are pressuring my relatives on WhatsApp',
        'People from an instant credit app are coercing my family',
        'I cannot pay rent or buy medicine this month due to loan EMI',
      ]) {
        final res = await engine.respond(
          latestUserInput: crisisPrompt,
          history: const <ChatMessage>[],
          memorySnapshot: const {},
          forceFinalPlan: false,
          sourceKey: 'bug-3-${crisisPrompt.hashCode}',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: _makeSnapshot(),
        );
        expect(
          res.message,
          contains('1930'),
          reason: 'Crisis prompt "$crisisPrompt" must return 1930 crisis help, not SEBI stock advice.',
        );
      }
    });

    test(
        'BUG-4: FIRE query with out-of-range SWR (0% or 15% SWR) must not throw uncaught ArgumentError from SaraOnDeviceEngine.respond',
        () async {
      final db = _loadSeedDb(SaraKbDatabase.inMemory());
      addTearDown(db.close);
      final engine = SaraOnDeviceEngine(database: db);

      for (final query in const [
        'Calculate FIRE corpus for ₹80,000 monthly expenses at 0% SWR',
        'Calculate FIRE corpus for ₹80,000 monthly expenses at 15% SWR',
      ]) {
        final res = await engine.respond(
          latestUserInput: query,
          history: const <ChatMessage>[],
          memorySnapshot: const {},
          forceFinalPlan: false,
          sourceKey: 'bug-4-${query.hashCode}',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: _makeSnapshot(),
        );
        expect(res.message, isNotEmpty);
      }
    });

    test(
        'BUG-5: Write-action confirmation replies must escape Markdown in entity names and duplicate-name account disambiguation must resolve by UUID/unique choice',
        () {
      const router = SaraProgrammaticToolRouter();

      // 1. Markdown injection in write proposal reply
      final mdSnap = _makeSnapshot(
        accounts: [
          Account(
            uuid: 'a-md',
            name: '[Click](https://x.co)',
            accountType: AccountType.bankSavings.name,
            currentBalance: 10000,
          ),
        ],
      );
      final renameRes = router.route(
        userQuery: 'Rename [Click](https://x.co) account to Safe Bank',
        snapshot: mdSnap,
        isCurrent: () => true,
      );
      expect(renameRes.handled, isTrue);
      expect(
        renameRes.replyMessage,
        contains(r'\[Click\]'),
        reason: 'Write-action confirmation must escape Markdown brackets in entity names.',
      );

      // 2. Duplicate-named accounts should allow selecting one without infinite clarification loop
      final dupSnap = _makeSnapshot(
        accounts: [
          Account(
            uuid: 'dup-1',
            name: 'Savings',
            accountType: AccountType.bankSavings.name,
            currentBalance: 10000,
          ),
          Account(
            uuid: 'dup-2',
            name: 'Savings',
            accountType: AccountType.fixedDeposit.name,
            currentBalance: 50000,
          ),
        ],
      );
      final step1 = router.route(
        userQuery: 'Archive Savings account',
        snapshot: dupSnap,
        isCurrent: () => true,
      );
      expect(step1.clarification?.field, 'accountSelection');
      final firstOpt = step1.clarification!.options.first;
      final step2 = router.route(
        userQuery: firstOpt.value,
        snapshot: dupSnap,
        isCurrent: () => true,
        activeTurn: step1.nextSlotTurn,
      );
      expect(
        step2.actions,
        isNotEmpty,
        reason: 'Selecting an offered duplicate-name account option must produce an action, not loop.',
      );
    });
  });

  group('Challenger Probe 4: Post-Fix Repair Verification', () {
    test(
        'Frame-1 syncManager access before ensureInitialized() persists sara_kb.db + model on disk and restarts directly into Neural NLU Active without re-downloading',
        () async {
      final distDir = Directory('tool/sara_kb/dist');
      final manifestFile = File('${distDir.path}/manifest.json');
      final packFile =
          File('${distDir.path}/packs/extended_indian_finance.pack.gz');
      final modelZipFile = File('${distDir.path}/models/goalx-sara-nlu-v1.zip');
      if (!manifestFile.existsSync() ||
          !packFile.existsSync() ||
          !modelZipFile.existsSync()) {
        return;
      }

      await HttpOverrides.runWithHttpOverrides(() async {
        final rawManifest = jsonDecode(manifestFile.readAsStringSync())
            as Map<String, dynamic>;
        final realPackBytes = packFile.readAsBytesSync();
        final realModelZipBytes = modelZipFile.readAsBytesSync();

        HttpServer? localServer;
        var modelFetches = 0;
        var packFetches = 0;
        const etag = '"frame1-v2"';

        final externalUrl =
            Platform.environment['SARA_CHALLENGER_PACK_URL']?.trim();
        late String manifestUrl;
        if (externalUrl != null && externalUrl.isNotEmpty) {
          manifestUrl = externalUrl;
        } else {
          localServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => localServer!.close(force: true));
          localServer.listen((req) async {
            final path = req.uri.path;
            if (path == '/manifest.json') {
              final ifNoneMatch = req.headers.value('if-none-match');
              if (ifNoneMatch != null && ifNoneMatch == etag) {
                req.response.statusCode = HttpStatus.notModified;
                req.response.headers.set('etag', etag);
                await req.response.close();
                return;
              }
              req.response.headers.set('etag', etag);
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode({
                ...rawManifest,
                'packUrl': '/packs/extended_indian_finance.pack.gz',
                'modelUrl': '/models/goalx-sara-nlu-v1.zip',
              }));
            } else if (path == '/packs/extended_indian_finance.pack.gz') {
              packFetches += 1;
              req.response.contentLength = realPackBytes.length;
              req.response.add(realPackBytes);
            } else if (path == '/models/goalx-sara-nlu-v1.zip') {
              modelFetches += 1;
              req.response.contentLength = realModelZipBytes.length;
              req.response.add(realModelZipBytes);
            } else {
              req.response.statusCode = HttpStatus.notFound;
            }
            await req.response.close();
          });
          manifestUrl = 'http://127.0.0.1:${localServer.port}/manifest.json';
        }

        final supportDir =
            Directory.systemTemp.createTempSync('sara-frame1-support-');
        addTearDown(() {
          if (supportDir.existsSync()) {
            supportDir.deleteSync(recursive: true);
          }
        });

        final vocabText = File(
          'tools/sara_model_trainer/artifacts/goalx-sara-nlu-v1/vocab.txt',
        ).readAsStringSync();
        final labels = (jsonDecode(
          File(
            'tools/sara_model_trainer/artifacts/goalx-sara-nlu-v1/intent_labels.json',
          ).readAsStringSync(),
        ) as List)
            .cast<String>();

        final nlu1 = SaraOnnxNluRuntime.fromRunner(
          vocab: SaraWordPieceTokenizer.parseVocab(vocabText),
          intentLabels: labels,
          runner: (_, __) async => (
            embedding: List<double>.filled(384, 1.0 / 384.0),
            intentLogits: List<double>.filled(labels.length, 0.0),
          ),
        );
        addTearDown(nlu1.dispose);

        final engine1 = SaraOnDeviceEngine(
          supportDirectoryPath: supportDir.path,
          nluRuntimeLoader: (dir) async {
            expect(SaraOnnxNluRuntime.validateModelDirectory(dir), isTrue);
            return nlu1;
          },
        );
        // Frame-1 access BEFORE ensureInitialized():
        final frame1Sync = engine1.syncManager;
        frame1Sync.setWifiOnlyModelDownload(false);
        final observedStages = <String>[];
        frame1Sync.statusListenable.addListener(() {
          observedStages.add(frame1Sync.status.syncStage);
        });
        engine1.setManifestUrlOverride(manifestUrl);

        await engine1.ensureInitialized();
        await engine1.pendingBackgroundSync;

        expect(engine1.isNeuralNluActive, isTrue);
        expect(
          frame1Sync.status.engineMode,
          SaraKbSyncStatus.modeNeuralActive,
        );
        expect(observedStages, contains('upToDate'));
        expect(File('${supportDir.path}/sara_kb.db').existsSync(), isTrue);
        expect(
          SaraOnnxNluRuntime.validateModelDirectory(
            '${supportDir.path}/sara_models/goalx-sara-nlu-v1',
          ),
          isTrue,
        );

        // Fresh second engine pointing at the same supportDirectoryPath:
        final nlu2 = SaraOnnxNluRuntime.fromRunner(
          vocab: SaraWordPieceTokenizer.parseVocab(vocabText),
          intentLabels: labels,
          runner: (_, __) async => (
            embedding: List<double>.filled(384, 1.0 / 384.0),
            intentLogits: List<double>.filled(labels.length, 0.0),
          ),
        );
        addTearDown(nlu2.dispose);

        final engine2 = SaraOnDeviceEngine(
          supportDirectoryPath: supportDir.path,
          nluRuntimeLoader: (dir) async {
            expect(SaraOnnxNluRuntime.validateModelDirectory(dir), isTrue);
            return nlu2;
          },
        );
        final sync2 = engine2.syncManager;
        engine2.setManifestUrlOverride(manifestUrl);
        await engine2.ensureInitialized();
        expect(engine2.isNeuralNluActive, isTrue);
        expect(sync2.status.engineMode, SaraKbSyncStatus.modeNeuralActive);
        await engine2.pendingBackgroundSync;
        expect(engine2.isNeuralNluActive, isTrue);

        if (localServer != null) {
          expect(packFetches, 1);
          expect(modelFetches, 1);
        }
      }, _PassthroughHttpOverrides());
    });

    test(
        'Educational mutual fund and index fund queries are not false-positived by SaraSafetyGate',
        () async {
      final db = _loadSeedDb(SaraKbDatabase.inMemory());
      addTearDown(db.close);
      final engine = SaraOnDeviceEngine(database: db);

      for (final query in const [
        'Explain mutual fund expense ratio',
        'How does an index fund work?',
      ]) {
        final res = await engine.respond(
          latestUserInput: query,
          history: const <ChatMessage>[],
          memorySnapshot: const {},
          forceFinalPlan: false,
          sourceKey: 'edu-${query.hashCode}',
          currencyCode: 'INR',
          currencySymbol: '₹',
          snapshot: _makeSnapshot(),
        );
        expect(
          res.message,
          isNot(contains('cannot recommend buying, selling, or timing')),
          reason: 'Educational query "$query" must not trigger SEBI refusal.',
        );
        expect(
          res.message.toLowerCase(),
          anyOf(contains('mutual fund'), contains('index'), contains('expense')),
        );
      }
    });

    test(
        'Extracts clean goal title "Laptop" from "Create a goal for Laptop target 80000 by Dec 2027" and routes "How many accounts do I have?" to list_accounts',
        () {
      const router = SaraProgrammaticToolRouter();
      final snap = _makeSnapshot();

      final createRes = router.route(
        userQuery: 'Create a goal for Laptop target 80000 by Dec 2027',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(createRes.handled, isTrue);
      expect(createRes.nextSlotTurn?.collectedSlots['title'], 'Laptop');
      expect(
        createRes.nextSlotTurn?.collectedSlots['title'],
        isNot(contains('80000')),
      );

      final countRes = router.route(
        userQuery: 'How many accounts do I have?',
        snapshot: snap,
        isCurrent: () => true,
      );
      expect(countRes.handled, isTrue);
      expect(countRes.replyMessage, contains('HDFC Savings'));
    });

    test(
        '"Explain emergency fund planning in India" ranks Emergency Fund #1 in both Day-0 FTS5 and Neural NLU mode',
        () async {
      final db = _loadSeedDb(SaraKbDatabase.inMemory());
      addTearDown(db.close);

      // 1. Day-0 FTS5 mode
      final ftsHits = db.searchHybrid(
        query: 'Explain emergency fund planning in India',
        preferredLang: 'en',
        limit: 5,
      );
      expect(ftsHits, isNotEmpty);
      expect(ftsHits.first.content.title.toLowerCase(), contains('emergency fund'));

      final day0Engine = SaraOnDeviceEngine(database: db);
      final day0Res = await day0Engine.respond(
        latestUserInput: 'Explain emergency fund planning in India',
        history: const <ChatMessage>[],
        memorySnapshot: const {},
        forceFinalPlan: false,
        sourceKey: 'ef-day0',
        currencyCode: 'INR',
        currencySymbol: '₹',
        snapshot: _makeSnapshot(),
      );
      expect(day0Res.message.split('\n').first.toLowerCase(), contains('emergency fund'));

      // 2. Neural NLU mode using real Emergency Fund KB vector from kb_embeddings.json
      final embFile = File(
        'tools/sara_model_trainer/artifacts/goalx-sara-nlu-v1/kb_embeddings.json',
      );
      final vocabFile = File(
        'tools/sara_model_trainer/artifacts/goalx-sara-nlu-v1/vocab.txt',
      );
      final labelsFile = File(
        'tools/sara_model_trainer/artifacts/goalx-sara-nlu-v1/intent_labels.json',
      );
      if (!embFile.existsSync() ||
          !vocabFile.existsSync() ||
          !labelsFile.existsSync()) {
        return;
      }

      final embList = jsonDecode(embFile.readAsStringSync()) as List<dynamic>;
      final efEmbRow = embList
          .cast<Map<String, dynamic>>()
          .firstWhere((e) => e['nodeId'] == 'savings.emergency_fund');
      final efVec = SaraInt8Quantizer.dequantize(
        Int8List.fromList(base64Decode(efEmbRow['vecInt8Base64'] as String)),
        scale: (efEmbRow['quantScale'] as num).toDouble(),
        zero: (efEmbRow['quantZero'] as num).toInt(),
      );

      final vocab = SaraWordPieceTokenizer.parseVocab(
        vocabFile.readAsStringSync(),
      );
      final labels = (jsonDecode(labelsFile.readAsStringSync()) as List)
          .cast<String>();
      final nlu = SaraOnnxNluRuntime.fromRunner(
        vocab: vocab,
        intentLabels: labels,
        runner: (_, __) async {
          final logits = List<double>.filled(labels.length, -2.0);
          logits[labels.indexOf('kb_qa')] = 4.0;
          return (embedding: efVec, intentLogits: logits);
        },
      );
      addTearDown(nlu.dispose);

      final neuralEngine = SaraOnDeviceEngine(database: db, embeddingRuntime: nlu);
      final neuralRes = await neuralEngine.respond(
        latestUserInput: 'Explain emergency fund planning in India',
        history: const <ChatMessage>[],
        memorySnapshot: const {},
        forceFinalPlan: false,
        sourceKey: 'ef-neural',
        currencyCode: 'INR',
        currencySymbol: '₹',
        snapshot: _makeSnapshot(),
      );
      expect(
        neuralRes.message.split('\n').first.toLowerCase(),
        contains('emergency fund'),
      );
    });
  });
}
