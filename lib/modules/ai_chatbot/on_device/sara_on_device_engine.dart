import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/services.dart' show MissingPluginException, rootBundle;
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/models/clarification_question.dart';
import 'package:goal_x/modules/ai_chatbot/models/gemini_response.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_turn.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_tool_session.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:goal_x/services/reviewed_record_update.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:universal_io/io.dart';

import 'advisor/sara_interactive_advisor.dart';
import 'calculators/sara_finance_calculators.dart';
import 'composer/sara_deterministic_plan_builder.dart';
import 'composer/sara_graph_composer.dart';
import 'composer/sara_local_conversation_summarizer.dart';
import 'composer/sara_safety_gate.dart';
import 'kb/sara_kb_database.dart';
import 'kb/sara_kb_models.dart';
import 'kb/sara_kb_sqlite_opener.dart';
import 'runtime/sara_embedding_runtime.dart';
import 'runtime/sara_onnx_runtime.dart';
import 'sync/sara_kb_sync_manager.dart';
import 'tools/sara_local_slot_turn.dart';
import 'tools/sara_programmatic_tool_router.dart';
import 'tools/sara_slot_parsers.dart';

/// Unified on-device orchestrator replacing cloud `generateSaathi` calls across
/// chat, read/write tools, calculators, visual plans, and summaries.
class SaraOnDeviceEngine {
  SaraOnDeviceEngine({
    SaraKbDatabase? database,
    SaraEmbeddingRuntime? embeddingRuntime,
    SaraSafetyGate? safetyGate,
    SaraProgrammaticToolRouter? toolRouter,
    SaraGraphComposer? composer,
    SaraInteractiveAdvisor? advisor,
    SaraLocalConversationSummarizer? summarizer,
    SaraKbSyncManager? syncManager,
    String? manifestUrl,
    String? modelsRootDir,
    String? supportDirectoryPath,
    Future<SaraNluRuntime> Function(String modelDir)? nluRuntimeLoader,
  })  : _injectedDatabase = database,
        _embeddingRuntime = embeddingRuntime ?? SaraOnDeviceEmbeddingAdapter(),
        _safetyGate = safetyGate ?? const SaraSafetyGate(),
        _toolRouter = toolRouter ?? const SaraProgrammaticToolRouter(),
        _composer = composer ?? const SaraGraphComposer(),
        _advisor = advisor ?? const SaraInteractiveAdvisor(),
        _summarizer = summarizer ?? const SaraLocalConversationSummarizer(),
        _injectedSyncManager = syncManager,
        _constructorManifestUrl = manifestUrl?.trim(),
        _modelsRootDir =
            (modelsRootDir?.trim().isEmpty ?? true) ? null : modelsRootDir!.trim(),
        _supportDirectoryPath =
            (supportDirectoryPath?.trim().isEmpty ?? true)
                ? null
                : supportDirectoryPath!.trim(),
        _customNluLoader = nluRuntimeLoader;

  static final SaraOnDeviceEngine instance = SaraOnDeviceEngine();

  static const String modelName = 'on-device-sara-v1';
  static const String productionManifestUrl =
      'https://goalx.web.app/sara-kb/manifest.json';
  static const String _defaultManifestUrl = String.fromEnvironment(
    'SARA_KB_MANIFEST_URL',
    defaultValue: productionManifestUrl,
  );

  static final RegExp _neuralCrisisCuePattern = RegExp(
    r'\b(?:loan\s*app|instant\s+(?:loan|credit)\s+app|recovery\b|collectors?\b|'
    r'harass\w*|threat\w*|blackmail\w*|extort\w*|coerc\w*|pressur\w*|shaming|'
    r'suicide|self[- ]?harm|scam\w*|fraud\w*|cyber\w*|dhamki|vasooli|'
    r'relatives|whatsapp|family.{0,20}(?:threat\w*|harass\w*|coerc\w*|pressur\w*|sham\w*)|'
    r'(?:afford|pay)\s+(?:food|rent|medicine|medicines|essentials)|'
    r'buy\s+medicine|can(?:not|\x27t)\s+pay)\b',
    caseSensitive: false,
  );

  final SaraKbDatabase? _injectedDatabase;
  final SaraEmbeddingRuntime _embeddingRuntime;
  final SaraSafetyGate _safetyGate;
  final SaraProgrammaticToolRouter _toolRouter;
  final SaraGraphComposer _composer;
  final SaraInteractiveAdvisor _advisor;
  final SaraLocalConversationSummarizer _summarizer;
  final SaraKbSyncManager? _injectedSyncManager;
  final String? _constructorManifestUrl;
  final String? _supportDirectoryPath;
  final Future<SaraNluRuntime> Function(String modelDir)? _customNluLoader;

  SaraKbDatabase? _database;
  SaraKbDatabase? _preInitSyncDb;
  SaraKbSyncManager? _syncManager;
  SaraNluRuntime? _activeNluRuntime;
  String? _manifestUrlOverride;
  String? _modelsRootDir;
  Future<void>? _initFuture;
  Future<void>? _backgroundSyncFuture;
  final Map<String, SaraLocalSlotTurn> _slotTurns =
      <String, SaraLocalSlotTurn>{};
  final Map<String, SaraAdvisorSessionState> _advisorStates =
      <String, SaraAdvisorSessionState>{};
  final Map<String, List<String>> _latestSuggestions = <String, List<String>>{};

  /// Overrides the remote KB/model manifest URL at runtime (for local or
  /// staging pack-server testing). Passing `null` or blank restores default.
  void setManifestUrlOverride(String? url) {
    final trimmed = url?.trim();
    _manifestUrlOverride =
        (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  String get _effectiveManifestUrl =>
      _manifestUrlOverride ??
      _constructorManifestUrl ??
      _defaultManifestUrl.trim();

  SaraEmbeddingRuntime get _effectiveEmbeddingRuntime =>
      _activeNluRuntime ?? _embeddingRuntime;

  SaraNluRuntime? get _effectiveNluRuntime {
    final active = _effectiveEmbeddingRuntime;
    return active is SaraNluRuntime && active.isReady ? active : null;
  }

  /// Whether an active neural NLU/embedding runtime is loaded and ready.
  bool get isNeuralNluActive => _effectiveEmbeddingRuntime.isReady;

  /// Exposes the active background first-launch sync future, if started.
  @visibleForTesting
  Future<void>? get pendingBackgroundSync => _backgroundSyncFuture;

  /// Exposes the sync manager without locking in a temporary in-memory DB
  /// when accessed on frame 1 prior to [ensureInitialized].
  SaraKbSyncManager get syncManager {
    final existing = _syncManager ?? _injectedSyncManager;
    if (existing != null) return existing;
    final db =
        _database ?? _injectedDatabase ?? (_preInitSyncDb ??= SaraKbDatabase.pureInMemory());
    final created = _createDefaultSyncManager(db);
    _syncManager = created;
    return created;
  }

  /// Ensures the SQLite knowledge graph is open, hydrates Day-0 core seed,
  /// loads any installed neural bundle on disk, and kicks off non-blocking
  /// background sync when a manifest URL is configured.
  Future<void> ensureInitialized() => _initFuture ??= _initialize();

  Future<void> _initialize() async {
    final db = _database ??= await _openDatabase();
    if (db.getAppliedManifests().isEmpty) {
      await _hydrateBundledSeedPack(db);
    }

    if (!kIsWeb) {
      if (_injectedDatabase == null && _modelsRootDir == null) {
        _modelsRootDir = await _resolveModelsRootDir();
      }
      await _loadPersistedModelIfValid(db);
    }

    if (_injectedSyncManager != null) {
      _syncManager = _injectedSyncManager;
    } else if (_syncManager != null) {
      _syncManager!.rebindStorage(
        database: db,
        modelInstallRootDir: _modelsRootDir,
      );
      _preInitSyncDb?.close();
      _preInitSyncDb = null;
    } else {
      _syncManager = _createDefaultSyncManager(db);
    }
    _syncManager!.refreshStatus();

    if (_effectiveManifestUrl.isNotEmpty) {
      _backgroundSyncFuture = _runBackgroundSyncAndHotSwap();
      unawaited(_backgroundSyncFuture);
    }
  }

  Future<String?> _resolveModelsRootDir() async {
    if (kIsWeb) return null;
    if (_supportDirectoryPath != null) {
      return '$_supportDirectoryPath${Platform.pathSeparator}sara_models';
    }
    try {
      final dir = await getApplicationSupportDirectory();
      return '${dir.path}${Platform.pathSeparator}sara_models';
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadPersistedModelIfValid(SaraKbDatabase db) async {
    if (kIsWeb) return;
    final persistedDir =
        db.getSyncPref(SaraKbSyncManager.prefInstalledModelDir)?.trim();
    final rootDir = _modelsRootDir;
    final candidateDir = (persistedDir != null && persistedDir.isNotEmpty)
        ? persistedDir
        : (rootDir != null
            ? '$rootDir${Platform.pathSeparator}${SaraOnDeviceEmbeddingAdapter.defaultEncoderVersion}'
            : null);

    if (candidateDir == null) return;
    final dirExists = Directory(candidateDir).existsSync();
    if (!dirExists) {
      if (persistedDir != null && persistedDir.isNotEmpty) {
        _clearInstalledModelPrefs(db);
      }
      return;
    }

    if (!SaraOnnxNluRuntime.validateModelDirectory(candidateDir)) {
      SaraOnnxNluRuntime.purgeDirectory(candidateDir);
      _clearInstalledModelPrefs(db);
      return;
    }

    try {
      final loaded = await _loadModelFromDir(candidateDir);
      await _swapActiveNluRuntime(loaded);
    } on MissingPluginException {
      // Headless Dart VM test environment without native ORT plugin.
    } catch (_) {
      SaraOnnxNluRuntime.purgeDirectory(candidateDir);
      _clearInstalledModelPrefs(db);
    }
  }

  Future<SaraNluRuntime> _loadModelFromDir(String modelDir) {
    final customLoader = _customNluLoader;
    if (customLoader != null) {
      return customLoader(modelDir);
    }
    return SaraOnnxNluRuntime.loadFromDirectory(
      modelDir,
      expectedModelId: SaraOnDeviceEmbeddingAdapter.defaultEncoderVersion,
    );
  }

  Future<void> _swapActiveNluRuntime(SaraNluRuntime next) async {
    final previous = _activeNluRuntime;
    _activeNluRuntime = next;
    if (previous is SaraOnnxNluRuntime && !identical(previous, next)) {
      await previous.dispose();
    }
  }

  static void _clearInstalledModelPrefs(SaraKbDatabase db) {
    db.deleteSyncPref(SaraKbSyncManager.prefInstalledModelId);
    db.deleteSyncPref(SaraKbSyncManager.prefInstalledModelVersion);
    db.deleteSyncPref(SaraKbSyncManager.prefInstalledModelSha256);
    db.deleteSyncPref(SaraKbSyncManager.prefInstalledModelBytes);
    db.deleteSyncPref(SaraKbSyncManager.prefInstalledModelDir);
  }

  Future<void> _runBackgroundSyncAndHotSwap() async {
    try {
      final outcome =
          await syncManager.checkForUpdates(includeModelDownload: true);
      if (outcome.modelUpdated && !kIsWeb) {
        final db = _database;
        final installedDir =
            db?.getSyncPref(SaraKbSyncManager.prefInstalledModelDir);
        if (installedDir != null &&
            installedDir.isNotEmpty &&
            _activeNluRuntime == null) {
          await _hotSwapFromInstalledDir(installedDir);
        }
        syncManager.refreshStatus();
      }
    } catch (_) {
      // Background sync never crashes startup; statusNotifier holds lastError.
    }
  }

  Future<void> _hotSwapFromInstalledDir(String modelDir) async {
    if (kIsWeb) return;
    try {
      final next = await _loadModelFromDir(modelDir);
      await _swapActiveNluRuntime(next);
    } on MissingPluginException {
      // Headless test environment without native ONNX runtime binary.
    } catch (_) {
      SaraOnnxNluRuntime.purgeDirectory(modelDir);
      if (_database != null) {
        _clearInstalledModelPrefs(_database!);
      }
      rethrow;
    }
  }

  Future<SaraKbDatabase> _openDatabase() async {
    if (_injectedDatabase != null) return _injectedDatabase;
    if (kIsWeb) {
      return SaraKbDatabase.pureInMemory();
    }
    try {
      final basePath =
          _supportDirectoryPath ?? (await getApplicationSupportDirectory()).path;
      _modelsRootDir ??= '$basePath${Platform.pathSeparator}sara_models';
      return SaraKbDatabase.openNativeFile(
        '$basePath${Platform.pathSeparator}sara_kb.db',
      );
    } catch (_) {
      return SaraKbDatabase.inMemory();
    }
  }

  Future<void> _hydrateBundledSeedPack(SaraKbDatabase db) async {
    final manifestRaw =
        await rootBundle.loadString('assets/sara_kb/manifest.json');
    final manifestJson = jsonDecode(manifestRaw) as Map<String, dynamic>;
    final expectedSha = (manifestJson['sha256'] ?? '').toString().toLowerCase();
    final packData =
        await rootBundle.load('assets/sara_kb/seed_pack.json.gz');
    final bytes = Uint8List.fromList(
      packData.buffer.asUint8List(
        packData.offsetInBytes,
        packData.lengthInBytes,
      ),
    );
    final decoded = kIsWeb
        ? _verifyAndDecodePack(bytes, expectedSha)
        : await Isolate.run(() => _verifyAndDecodePack(bytes, expectedSha));
    db.applyPackMap(
      decoded,
      storageBytes: bytes.length,
      verifiedSha256: expectedSha,
    );
  }

  static Map<String, dynamic> _verifyAndDecodePack(
    Uint8List gzippedBytes,
    String expectedSha256,
  ) {
    final actualSha = sha256.convert(gzippedBytes).toString().toLowerCase();
    if (actualSha != expectedSha256) {
      throw FormatException(
        'Bundled seed pack SHA-256 mismatch: expected $expectedSha256, got $actualSha.',
      );
    }
    final decompressed = decodeGzipBytes(gzippedBytes);
    final decoded = jsonDecode(utf8.decode(decompressed));
    if (decoded is! Map) {
      throw const FormatException('Knowledge pack root must be a JSON object.');
    }
    return Map<String, dynamic>.from(decoded);
  }

  SaraKbSyncManager _createDefaultSyncManager(SaraKbDatabase db) =>
      SaraKbSyncManager(
        database: db,
        embeddingRuntime: _embeddingRuntime,
        isNeuralReady: () => isNeuralNluActive,
        modelInstallRootDir: _modelsRootDir,
        isUnmeteredWifi: _checkUnmeteredWifi,
        onModelInstalled: (modelDir, _) async {
          await _hotSwapFromInstalledDir(modelDir);
        },
        fetchManifest: ({String? ifNoneMatchEtag}) async {
          final manifestUrl = _effectiveManifestUrl;
          if (manifestUrl.isEmpty) {
            return SaraKbManifestFetchResult.notModified(etag: ifNoneMatchEtag);
          }
          final client = http.Client();
          try {
            final baseUri = Uri.parse(manifestUrl);
            final response = await client.get(
              baseUri,
              headers: {
                if (ifNoneMatchEtag != null && ifNoneMatchEtag.isNotEmpty)
                  'If-None-Match': ifNoneMatchEtag,
              },
            ).timeout(const Duration(seconds: 15));
            if (response.statusCode == 304) {
              return SaraKbManifestFetchResult.notModified(
                etag: response.headers['etag'] ?? ifNoneMatchEtag,
              );
            }
            if (response.statusCode != 200) {
              throw StateError('Manifest HTTP ${response.statusCode}');
            }
            final body = jsonDecode(response.body) as Map<String, dynamic>;
            final rawPackUrl = (body['packUrl'] ?? '').toString().trim();
            if (rawPackUrl.isEmpty) {
              throw const FormatException('Manifest missing packUrl.');
            }
            final resolvedPackUrl = baseUri.resolve(rawPackUrl).toString();
            final rawModelUrl = body['modelUrl']?.toString().trim();
            final resolvedModelUrl =
                (rawModelUrl != null && rawModelUrl.isNotEmpty)
                    ? baseUri.resolve(rawModelUrl).toString()
                    : null;
            return SaraKbManifestFetchResult.updated(
              etag: response.headers['etag'],
              manifest: SaraKbRemoteManifest(
                packId: (body['packId'] ?? 'seed_indian_finance').toString(),
                version: (body['version'] as num?)?.toInt() ?? 1,
                sha256: (body['sha256'] ?? '').toString(),
                packSizeBytes: (body['storageBytes'] as num?)?.toInt() ??
                    (body['packSizeBytes'] as num?)?.toInt() ??
                    0,
                packUrl: resolvedPackUrl,
                effectiveFyCoverage:
                    (body['effectiveFyCoverage'] ?? 'FY 2026-27').toString(),
                modelId: body['modelId']?.toString(),
                modelVersion: (body['modelVersion'] as num?)?.toInt(),
                modelSizeBytes: (body['modelSizeBytes'] as num?)?.toInt() ?? 0,
                modelUrl: resolvedModelUrl,
                modelSha256: body['modelSha256']?.toString(),
                signatureBase64: body['signatureBase64']?.toString(),
                modelSignatureBase64: body['modelSignatureBase64']?.toString(),
              ),
            );
          } finally {
            client.close();
          }
        },
        fetchPackBytes: (url) => SaraKbSyncManager.streamHttpBytes(
          url,
          timeout: const Duration(seconds: 30),
        ),
        fetchModelBytesStream: (url, {onProgress}) =>
            SaraKbSyncManager.streamHttpBytes(
          url,
          onProgress: onProgress,
          timeout: const Duration(minutes: 5),
        ),
      );

  static Future<bool> _checkUnmeteredWifi() async {
    try {
      final results = await Connectivity().checkConnectivity();
      if (results.contains(ConnectivityResult.wifi) ||
          results.contains(ConnectivityResult.ethernet)) {
        return true;
      }
      if (results.contains(ConnectivityResult.mobile)) {
        return false;
      }
      if (results.length == 1 && results.contains(ConnectivityResult.none)) {
        return false;
      }
      return true;
    } catch (_) {
      return true;
    }
  }

  /// Returns the latest follow-up suggestions derived for [conversationKey].
  List<String> suggestionsFor(String conversationKey) =>
      _latestSuggestions[conversationKey] ?? const <String>[];

  /// Synchronously summarizes [transcript] locally without cloud tokens or Firestore.
  LocalConversationSummary summarizeConversation({
    required List<ChatMessage> transcript,
    List<SaraKbNode> matchedNodes = const <SaraKbNode>[],
    String? conversationUuid,
    String? ownerUid,
    Int8List? vecInt8,
  }) {
    final summary = _summarizer.summarize(
      transcript: transcript,
      matchedNodes: matchedNodes,
    );
    if (conversationUuid != null && _database != null) {
      _database!.upsertConversationSummary(
        conversationUuid: conversationUuid,
        ownerUid: ownerUid,
        summaryHash: summary.summaryHash,
        title: summary.title,
        description: summary.description,
        tags: summary.tags,
        vecInt8: vecInt8,
      );
    }
    return summary;
  }

  /// Summarizes [transcript] locally, quantizing the topic vector when the
  /// neural encoder is active, and stores it in `local_conversation_index`.
  Future<LocalConversationSummary> summarizeAndIndexConversation({
    required List<ChatMessage> transcript,
    List<SaraKbNode> matchedNodes = const <SaraKbNode>[],
    String? conversationUuid,
    String? ownerUid,
  }) async {
    await ensureInitialized();
    final summary = _summarizer.summarize(
      transcript: transcript,
      matchedNodes: matchedNodes,
    );
    Int8List? vecInt8;
    final activeEmbedder = _effectiveEmbeddingRuntime;
    if (activeEmbedder.isReady) {
      final raw = await activeEmbedder
          .embedQuery('${summary.title}. ${summary.description}');
      if (raw != null && raw.isNotEmpty) {
        vecInt8 = SaraInt8Quantizer.quantize(raw).vec;
      }
    }
    if (conversationUuid != null && _database != null) {
      _database!.upsertConversationSummary(
        conversationUuid: conversationUuid,
        ownerUid: ownerUid,
        summaryHash: summary.summaryHash,
        title: summary.title,
        description: summary.description,
        tags: summary.tags,
        vecInt8: vecInt8,
      );
    }
    return summary;
  }

  /// Processes a Sara user turn 100% on-device and returns a [GeminiResponse].
  Future<GeminiResponse> respond({
    required String latestUserInput,
    required List<ChatMessage> history,
    required Map<String, dynamic> memorySnapshot,
    required bool forceFinalPlan,
    required String sourceKey,
    required String currencyCode,
    required String currencySymbol,
    SaraFinanceSnapshot? snapshot,
    SaraToolSession? toolSession,
    Future<void> Function(SaraToolTurn)? onToolTurnChanged,
    bool Function()? isCurrent,
    void Function(SaraAppDestination destination, Map<String, dynamic>? args)?
        onNavigate,
  }) async {
    await ensureInitialized();
    final db = _database!;

    final guideProfile = memorySnapshot['guide_profile'];
    final language = guideProfile is Map && guideProfile['language'] is String
        ? guideProfile['language'] as String
        : 'English';
    final detailLevel =
        guideProfile is Map && guideProfile['detail_level'] is String
            ? guideProfile['detail_level'] as String
            : 'Detailed';
    final preferredName =
        guideProfile is Map && guideProfile['preferred_name'] is String
            ? guideProfile['preferred_name'] as String
            : null;
    final kbLang = language.trim().toLowerCase() == 'hinglish'
        ? 'hinglish'
        : 'en';
    final conversationKey =
        toolSession?.snapshot.conversationId ?? snapshot?.conversationId ?? 'default';

    // 1. Pre-retrieval safety gate (PII, 1930 loan-app harassment, SEBI guard).
    final safetyHit = _safetyGate.evaluate(latestUserInput, language: language);
    if (safetyHit != null) {
      _latestSuggestions[conversationKey] = safetyHit.suggestedTopics;
      return _chatResponse(
        message: safetyHit.replyMessage,
        sourceKey: sourceKey,
      );
    }

    // 2. Deterministic HTML5 final plan report.
    if (forceFinalPlan) {
      return _buildFinalPlanResponse(
        currencyCode: currencyCode,
        currencySymbol: currencySymbol,
        language: language,
        snapshot: toolSession?.snapshot ?? snapshot,
        sourceKey: sourceKey,
      );
    }

    // 3. Optional dual-head ONNX NLU inference (embedding + 20-class intent).
    final nluRuntime = _effectiveNluRuntime;
    SaraNluResult? nluResult;
    if (nluRuntime != null) {
      nluResult = await nluRuntime.analyzeQuery(latestUserInput);
      if (nluResult != null &&
          nluResult.topIntent == 'safety_sebi_crisis' &&
          nluResult.topConfidence >= 0.58) {
        final isCrisisCue = _neuralCrisisCuePattern.hasMatch(latestUserInput);
        final intercept = _safetyGate.evaluate(
          isCrisisCue
              ? 'loan app harassment threat'
              : 'which stock should i buy',
          language: language,
        );
        if (intercept != null) {
          _latestSuggestions[conversationKey] = intercept.suggestedTopics;
          return _chatResponse(
            message: intercept.replyMessage,
            sourceKey: sourceKey,
          );
        }
      }
    }

    // 4. Interactive Personal Advisor (6 multi-turn diagnostic flows + scenario carryover)
    //    unless a reviewed tool slot-filling turn is currently in progress.
    final effectiveSnapshot =
        toolSession?.snapshot ?? snapshot ?? _emptySnapshot(currencyCode);
    final persistedTurn =
        _slotTurns[conversationKey] ?? db.loadSlotTurn(conversationKey);
    var effectiveToolQuery = latestUserInput;
    if (persistedTurn == null) {
      final advisorResult = _advisor.tryHandle(
        userQuery: latestUserInput,
        snapshot: effectiveSnapshot,
        db: db,
        currencySymbol: currencySymbol,
        ownerUid: effectiveSnapshot.ownerUid,
        preferredName: preferredName,
        activeState: _advisorStates[conversationKey],
      );
      if (advisorResult.handled) {
        if (advisorResult.clearState) {
          _advisorStates.remove(conversationKey);
        } else if (advisorResult.nextState != null) {
          _advisorStates[conversationKey] = advisorResult.nextState!;
        }
        if (advisorResult.suggestions.isNotEmpty) {
          _latestSuggestions[conversationKey] = advisorResult.suggestions;
        }
        if (advisorResult.triggerFinalPlan) {
          return _buildFinalPlanResponse(
            currencyCode: currencyCode,
            currencySymbol: currencySymbol,
            language: language,
            snapshot: effectiveSnapshot,
            sourceKey: sourceKey,
          );
        }
        if (advisorResult.delegateToToolQuery != null) {
          effectiveToolQuery = advisorResult.delegateToToolQuery!;
        } else if (advisorResult.message != null) {
          return _chatResponse(
            message: advisorResult.message!,
            clarification: advisorResult.clarificationQuestion,
            sourceKey: sourceKey,
          );
        }
      }
    }

    // 4b. Programmatic tool router & durable local slot-filling state machine.
    final routeResult = _toolRouter.route(
      userQuery: effectiveToolQuery,
      snapshot: effectiveSnapshot,
      isCurrent: isCurrent ?? () => true,
      activeTurn: persistedTurn,
      language: language,
      sourceKey: sourceKey,
      neuralIntent: effectiveToolQuery == latestUserInput
          ? nluResult?.topIntent
          : null,
      neuralConfidence: effectiveToolQuery == latestUserInput
          ? nluResult?.topConfidence
          : null,
    );
    if (routeResult.handled) {
      if (routeResult.nextSlotTurn == null) {
        _slotTurns.remove(conversationKey);
        db.clearSlotTurn(conversationKey);
      } else {
        _slotTurns[conversationKey] = routeResult.nextSlotTurn!;
        db.saveSlotTurn(conversationKey, routeResult.nextSlotTurn!);
      }
      if (routeResult.suggestions.isNotEmpty) {
        _latestSuggestions[conversationKey] = routeResult.suggestions;
      }
      if (routeResult.navigationDestination != null && onNavigate != null) {
        onNavigate(
          routeResult.navigationDestination!,
          routeResult.navigationArgs,
        );
      }

      if (toolSession != null && _needsReviewedToolSession(routeResult.actions)) {
        final bound = await _bindReviewedActionsToToolSession(
          routeResult: routeResult,
          latestUserInput: latestUserInput,
          sourceKey: sourceKey,
          toolSession: toolSession,
          onToolTurnChanged: onToolTurnChanged,
        );
        return bound;
      }

      return _chatResponse(
        message: routeResult.replyMessage,
        actions: routeResult.actions,
        clarification: routeResult.clarification,
        sourceKey: sourceKey,
      );
    }

    // 5. Optional deterministic Dart calculator block across all 7 calculators.
    final calcBlock = _tryComputeCalculatorBlock(
      latestUserInput,
      snapshot: effectiveSnapshot,
      currencySymbol: currencySymbol,
      isHinglish: kbLang == 'hinglish',
    );

    // 6. Hybrid SQLite search (FTS5 + INT8 vector when encoder is active) + graph CTE.
    final activeEmbedder = _effectiveEmbeddingRuntime;
    final queryEmbedding = nluResult?.embedding ??
        await activeEmbedder.embedQuery(latestUserInput);
    final hits = db.searchHybrid(
      query: latestUserInput,
      queryEmbedding: queryEmbedding,
      encoderVersion: activeEmbedder.encoderVersion,
      preferredLang: kbLang,
      limit: 4,
    );

    // 7. Neural out-of-scope guard (only when no calculator matched and KB lacks a strong hit).
    if (persistedTurn == null &&
        calcBlock == null &&
        nluResult != null &&
        nluResult.topIntent == 'out_of_scope' &&
        nluResult.topConfidence >= 0.75 &&
        !_hasStrongKbHit(
          query: latestUserInput,
          hits: hits,
          db: db,
          queryEmbedding: queryEmbedding,
          encoderVersion: activeEmbedder.encoderVersion,
        )) {
      final guidedFallback = _composer.compose(
        userQuery: latestUserInput,
        traversal: const SaraKbTraversalResult(
          anchors: <SaraKbSearchHit>[],
          relatedNodes:
              <String, ({SaraKbNode node, SaraKbLocalizedContent content})>{},
          edges: <SaraKbEdge>[],
          followUpPrompts: <String>[],
          calculatorIds: <String>[],
          topScore: 0.0,
        ),
        currencySymbol: currencySymbol,
        language: language,
        detailLevel: detailLevel,
        preferredName: preferredName,
      );
      _latestSuggestions[conversationKey] = guidedFallback.suggestions;
      return _chatResponse(
        message: guidedFallback.message,
        sourceKey: sourceKey,
      );
    }
    final traversal = db.expandGraph(hits, preferredLang: kbLang, maxDepth: 2);

    final composed = _composer.compose(
      userQuery: latestUserInput,
      traversal: traversal,
      currencySymbol: currencySymbol,
      language: language,
      detailLevel: detailLevel,
      preferredName: preferredName,
      calculatorMarkdownBlock: calcBlock,
      personalContextLine: _buildPersonalLedgerTieIn(
        snapshot: effectiveSnapshot,
        traversal: traversal,
        currencySymbol: currencySymbol,
      ),
    );
    if (composed.suggestions.isNotEmpty) {
      _latestSuggestions[conversationKey] = composed.suggestions;
    }

    return _chatResponse(
      message: composed.message,
      sourceKey: sourceKey,
    );
  }

  String? _buildPersonalLedgerTieIn({
    required SaraFinanceSnapshot snapshot,
    required SaraKbTraversalResult traversal,
    required String currencySymbol,
  }) {
    if (traversal.isEmpty) return null;
    final pillar = traversal.anchors.first.node.pillar;
    if (pillar == SaraKbPillar.goalxHelp ||
        pillar == SaraKbPillar.debtCreditSafety) {
      return null;
    }
    final activeAccounts = snapshot.accounts
        .where((a) => a.deletedAt == null && !a.archived)
        .toList(growable: false);
    final activeGoals = snapshot.goals
        .where((g) => g.deletedAt == null && !g.archived && !g.completed)
        .toList(growable: false);
    if (activeAccounts.isEmpty && activeGoals.isEmpty) return null;

    var totalBal = 0.0;
    for (final acct in activeAccounts) {
      totalBal += math.max(0.0, acct.currentBalance);
    }
    if (totalBal <= 0 && activeGoals.isEmpty) return null;
    final balStr = '$currencySymbol${totalBal.round().toString().replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+(?!\d))'), (m) => '${m[1]},')}';
    return 'From your on-device GoalX ledger, you currently have **$balStr** tracked across ${activeAccounts.length} active ${activeAccounts.length == 1 ? 'account' : 'accounts'} and ${activeGoals.length} active ${activeGoals.length == 1 ? 'goal' : 'goals'}.';
  }

  GeminiResponse _buildFinalPlanResponse({
    required String currencyCode,
    required String currencySymbol,
    required String language,
    required SaraFinanceSnapshot? snapshot,
    required String sourceKey,
  }) {
    final activeGoals = (snapshot?.goals ?? const [])
        .where((g) => g.deletedAt == null && !g.archived && !g.completed)
        .toList(growable: false);

    final goalRows = <PlanGoalSnapshot>[];
    var totalSaved = 0.0;
    var totalTarget = 0.0;

    for (final goal in activeGoals.take(8)) {
      var saved = LedgerDecimal.zero;
      for (final tx in snapshot?.transactions ?? const []) {
        if (tx.goalUuid == goal.uuid && tx.deletedAt == null) {
          saved = saved.addAmount(LedgerMath.effectOnGoalProgress(
            transactionType: tx.type,
            amount: tx.amount,
          ));
        }
      }
      final savedNum = double.tryParse(saved.decimal) ?? 0.0;
      final targetNum = goal.isRecurring
          ? (goal.overallTargetAmount ?? goal.effectiveCycleTarget)
          : goal.targetAmount;
      totalSaved += math.max(0.0, savedNum);
      totalTarget += math.max(0.0, targetNum);
      goalRows.add(PlanGoalSnapshot(
        title: goal.title ?? 'Goal',
        savedAmount: savedNum,
        targetAmount: targetNum,
      ));
    }

    final sipSample = SaraFinanceCalculators.calculateSipStepUp(
      monthlySip: 5000,
      annualReturnPercent: 10,
      years: 5,
      annualStepUpPercent: 10,
    );
    final maxBar = math.max(
      1.0,
      math.max(
        totalTarget > 0 ? totalTarget : sipSample.estimatedCorpus,
        totalSaved > 0 ? totalSaved : sipSample.totalInvested,
      ),
    );
    final bars = totalTarget > 0
        ? <PlanBarItem>[
            PlanBarItem(
              label: 'Saved',
              amount: totalSaved,
              percentHeight: (totalSaved / maxBar) * 100.0,
            ),
            PlanBarItem(
              label: 'Target',
              amount: totalTarget,
              percentHeight: (totalTarget / maxBar) * 100.0,
            ),
          ]
        : <PlanBarItem>[
            PlanBarItem(
              label: 'Invested',
              amount: sipSample.totalInvested,
              percentHeight: (sipSample.totalInvested / maxBar) * 100.0,
            ),
            PlanBarItem(
              label: 'Projected',
              amount: sipSample.estimatedCorpus,
              percentHeight: (sipSample.estimatedCorpus / maxBar) * 100.0,
            ),
          ];

    final steps = goalRows.isNotEmpty
        ? goalRows
            .take(5)
            .map((g) => PlanStepRow(
                  step: 'Fund ${g.title}',
                  amountLabel:
                      '$currencySymbol${math.max(0.0, g.targetAmount - g.savedAmount).toStringAsFixed(2)} gap',
                  cadence: 'Manual GoalX entry',
                ))
            .toList(growable: false)
        : <PlanStepRow>[
            PlanStepRow(
              step: 'Build emergency reserve',
              amountLabel: '3–6 months essentials',
              cadence: 'Priority 1',
            ),
            PlanStepRow(
              step: 'Illustrative 10% step-up habit',
              amountLabel: '$currencySymbol 5,000.00 / mo',
              cadence: '5 years @ 10% p.a. illustrative',
            ),
          ];

    final summaryText = goalRows.isNotEmpty
        ? 'Your on-device GoalX savings snapshot across ${goalRows.length} active goal(s).'
        : 'Illustrative 5-year starter savings framework in $currencyCode.';

    final html = SaraDeterministicPlanBuilder.buildFinalPlanHtml(
      title: 'GoalX Personal Savings Plan',
      currencyCode: currencyCode,
      currencySymbol: currencySymbol,
      language: language,
      goals: goalRows,
      assumptions: [
        PlanAssumption(label: 'Display currency', value: currencyCode),
        const PlanAssumption(
            label: 'Record mode', value: 'Manual GoalX tracking (no auto-debit)'),
        const PlanAssumption(
            label: 'Illustrative return',
            value: '10% p.a. (not guaranteed)'),
      ],
      chartBars: bars,
      actionSteps: steps,
      summaryText: summaryText,
    );

    return GeminiResponse(
      mode: GeminiResponseMode.finalPlan,
      message: summaryText,
      html: html,
      rawText: jsonEncode(<String, dynamic>{
        'mode': 'final_plan',
        'message': summaryText,
        'html': html,
      }),
      modelUsed: modelName,
      promptTokens: 0,
      completionTokens: 0,
      totalTokens: 0,
      requestId: sourceKey,
    );
  }

  static bool _needsReviewedToolSession(List<ChatbotAction> actions) {
    if (actions.isEmpty) return false;
    return actions.any(
      (a) =>
          a.type == ChatbotActionType.updateGoal ||
          a.type == ChatbotActionType.updatePreferences ||
          isReviewedRecordAction(a),
    );
  }

  Future<GeminiResponse> _bindReviewedActionsToToolSession({
    required SaraToolRouteResult routeResult,
    required String latestUserInput,
    required String sourceKey,
    required SaraToolSession toolSession,
    Future<void> Function(SaraToolTurn)? onToolTurnChanged,
  }) async {
    final snapshot = toolSession.snapshot;
    final initialRegistry = toolSession.exportRegistry();
    final toolResults = <SaraToolResult>[];
    final updatedActions = <ChatbotAction>[];
    var needsGoalRead = false;

    for (final action in routeResult.actions) {
      if (action.type == ChatbotActionType.updateGoal) {
        needsGoalRead = true;
        final goalUuid = routeResult.resolvedTargetUuid;
        final targetGoal = goalUuid == null
            ? null
            : snapshot.goals.firstWhereOrNull((g) => g.uuid == goalUuid);
        final res = await toolSession.execute(SaraToolRequest(
          requestId: 'local_goal_read_${toolResults.length + 1}',
          tool: SaraToolName.listGoals,
          arguments: {
            'scope': 'all',
            'pageSize': 50,
            if (targetGoal?.title != null && targetGoal!.title!.trim().isNotEmpty)
              'query': targetGoal.title!.trim(),
          },
        ));
        toolResults.add(res);
        final realRef = _pickGoalRefFromResult(res, targetGoal: targetGoal);
        if (realRef != null) {
          updatedActions.add(ChatbotAction(
            type: action.type,
            title: action.title,
            payload: <String, dynamic>{...action.payload, 'goalRef': realRef},
          ));
        } else {
          updatedActions.add(action);
        }
      } else if (action.type == ChatbotActionType.updateAccount) {
        final acctUuid = routeResult.resolvedTargetUuid;
        final targetAcct = acctUuid == null
            ? null
            : snapshot.accounts.firstWhereOrNull((a) => a.uuid == acctUuid);
        final res = await toolSession.execute(SaraToolRequest(
          requestId: 'local_acct_read_${toolResults.length + 1}',
          tool: SaraToolName.listAccounts,
          arguments: {
            'scope': 'all',
            'pageSize': 50,
            if (targetAcct != null && targetAcct.name.trim().isNotEmpty)
              'query': targetAcct.name.trim(),
          },
        ));
        toolResults.add(res);
        final realRef =
            _pickAccountRefFromResult(res, targetAccount: targetAcct);
        if (realRef != null) {
          updatedActions.add(ChatbotAction(
            type: action.type,
            title: action.title,
            payload: <String, dynamic>{
              ...action.payload,
              'accountRef': realRef,
            },
          ));
        } else {
          updatedActions.add(action);
        }
      } else if (isReviewedRecordAction(action)) {
        final parentUuid = routeResult.resolvedParentUuid;
        final parentKind = routeResult.resolvedParentKind;
        final txUuid = routeResult.resolvedTargetUuid;
        String? realActivityRef;
        if (parentKind == 'account' && parentUuid != null) {
          final acct = snapshot.accounts
              .firstWhereOrNull((a) => a.uuid == parentUuid);
          final parentRes = await toolSession.execute(SaraToolRequest(
            requestId: 'local_parent_acct_${toolResults.length + 1}',
            tool: SaraToolName.listAccounts,
            arguments: {
              'scope': 'all',
              'pageSize': 50,
              if (acct != null) 'query': acct.name,
            },
          ));
          toolResults.add(parentRes);
          final realAcctRef =
              _pickAccountRefFromResult(parentRes, targetAccount: acct);
          if (realAcctRef != null) {
            final actRes = await toolSession.execute(SaraToolRequest(
              requestId: 'local_acct_act_${toolResults.length + 1}',
              tool: SaraToolName.listAccountActivity,
              arguments: {'accountRef': realAcctRef, 'pageSize': 50},
            ));
            toolResults.add(actRes);
            realActivityRef = _pickActivityRefFromResult(
              actRes,
              snapshot: snapshot,
              targetTxUuid: txUuid,
              matchesParent: (t) => t.accountUuid == parentUuid,
            );
          }
        } else if (parentKind == 'goal' && parentUuid != null) {
          final goal =
              snapshot.goals.firstWhereOrNull((g) => g.uuid == parentUuid);
          final parentRes = await toolSession.execute(SaraToolRequest(
            requestId: 'local_parent_goal_${toolResults.length + 1}',
            tool: SaraToolName.listGoals,
            arguments: {
              'scope': 'all',
              'pageSize': 50,
              if (goal?.title != null) 'query': goal!.title!,
            },
          ));
          toolResults.add(parentRes);
          final realGoalRef =
              _pickGoalRefFromResult(parentRes, targetGoal: goal);
          if (realGoalRef != null) {
            final actRes = await toolSession.execute(SaraToolRequest(
              requestId: 'local_goal_act_${toolResults.length + 1}',
              tool: SaraToolName.listGoalActivity,
              arguments: {'goalRef': realGoalRef, 'pageSize': 50},
            ));
            toolResults.add(actRes);
            realActivityRef = _pickActivityRefFromResult(
              actRes,
              snapshot: snapshot,
              targetTxUuid: txUuid,
              matchesParent: (t) => t.goalUuid == parentUuid,
            );
          }
        }
        updatedActions.add(ChatbotAction(
          type: action.type,
          title: action.title,
          payload: <String, dynamic>{
            ...action.payload,
            if (realActivityRef != null) 'activityRef': realActivityRef,
          },
        ));
      } else if (action.type == ChatbotActionType.updatePreferences) {
        final prefRes = await toolSession.execute(SaraToolRequest(
          requestId: 'local_pref_read_${toolResults.length + 1}',
          tool: SaraToolName.getGoalPreferences,
          arguments: const {'category': 'all'},
        ));
        toolResults.add(prefRes);
        updatedActions.add(action);
      } else {
        updatedActions.add(action);
      }
    }

    var turn = SaraToolTurn.start(
      ownerUid: snapshot.ownerUid,
      conversationId: snapshot.conversationId,
      sourceKey: sourceKey,
      snapshotRevision: snapshot.revision,
      asOf: snapshot.asOf,
      initialPrompt: latestUserInput.isEmpty ? 'update' : latestUserInput,
      reviewedActionContractVersion: 3,
      requiresGoalRecordRead: needsGoalRead,
      initialRegistry: needsGoalRead ? initialRegistry : null,
    );
    turn = turn.appendRound(latestUserInput.isEmpty ? 'update' : latestUserInput);
    turn = turn.captureResponse(
      0,
      requestId: sourceKey,
      rawResponse: jsonEncode(<String, dynamic>{
        'mode': 'chat',
        'message': routeResult.replyMessage,
      }),
      model: modelName,
    );
    turn = turn.captureToolResults(
      0,
      results: toolResults
          .take(SaraToolTurn.maxToolsPerRound)
          .map((r) => r.toJson())
          .toList(growable: false),
      readerRegistry: toolSession.exportRegistry(),
    );
    if (onToolTurnChanged != null) {
      await onToolTurnChanged(turn);
    }

    return _chatResponse(
      message: routeResult.replyMessage,
      actions: updatedActions,
      clarification: routeResult.clarification,
      sourceKey: sourceKey,
      reviewedActionContractVersion: 3,
      handledRequestIds: <String>[sourceKey],
      toolResults: toolResults,
    );
  }

  static String? _pickGoalRefFromResult(
    SaraToolResult result, {
    dynamic targetGoal,
  }) {
    final items = result.data?['items'];
    if (items is! List || items.isEmpty) return null;
    if (items.length == 1) {
      return (items.single as Map)['goalRef'] as String?;
    }
    if (targetGoal != null) {
      for (final raw in items.cast<Map>()) {
        if (raw['title'] == targetGoal.title &&
            raw['archived'] == targetGoal.archived &&
            raw['completed'] == targetGoal.completed) {
          return raw['goalRef'] as String?;
        }
      }
    }
    return (items.first as Map)['goalRef'] as String?;
  }

  static String? _pickAccountRefFromResult(
    SaraToolResult result, {
    Account? targetAccount,
  }) {
    final items = result.data?['items'];
    if (items is! List || items.isEmpty) return null;
    if (items.length == 1) {
      return (items.single as Map)['accountRef'] as String?;
    }
    if (targetAccount != null) {
      for (final raw in items.cast<Map>()) {
        if (raw['name'] == targetAccount.name &&
            raw['archived'] == targetAccount.archived &&
            raw['type'] == targetAccount.accountType) {
          return raw['accountRef'] as String?;
        }
      }
    }
    return (items.first as Map)['accountRef'] as String?;
  }

  static String? _pickActivityRefFromResult(
    SaraToolResult result, {
    required SaraFinanceSnapshot snapshot,
    required String? targetTxUuid,
    required bool Function(dynamic t) matchesParent,
  }) {
    final items = result.data?['items'];
    if (items is! List || items.isEmpty) return null;
    if (items.length == 1) {
      return (items.single as Map)['activityRef'] as String?;
    }
    if (targetTxUuid != null) {
      // Exact sort order matching SaraReadTools._activity:
      final sorted = snapshot.transactions
          .where((t) => t.deletedAt == null && matchesParent(t))
          .toList()
        ..sort((a, b) {
          final dateCmp = b.date.compareTo(a.date);
          return dateCmp == 0 ? a.uuid.compareTo(b.uuid) : dateCmp;
        });
      final idx = sorted.indexWhere((t) => t.uuid == targetTxUuid);
      if (idx >= 0 && idx < items.length) {
        return (items[idx] as Map)['activityRef'] as String?;
      }
    }
    return (items.first as Map)['activityRef'] as String?;
  }

  String? _tryComputeCalculatorBlock(
    String query, {
    required SaraFinanceSnapshot snapshot,
    required String currencySymbol,
    required bool isHinglish,
  }) {
    final lower = query.toLowerCase();
    final amount = SaraSlotParsers.extractIndianAmount(query);
    if (amount == null) return null;

    // 0. FIRE (Financial Independence, Retire Early) Corpus Estimator
    if (RegExp(
      r'\b(?:fire|financial\s+independence|retire\s+early|early\s+retirement|coast\s+fire|lean\s+fire|fat\s+fire|barista\s+fire|safe\s+withdrawal|swr)\b',
    ).hasMatch(lower)) {
      final expenseMatch = RegExp(
        r'(?:monthly|annual|yearly)?\s*(?:expenses?|spending|kharch(?:a)?)\s*(?:of|are|is|=|:)?\s*(?:₹|rs\.?|inr\s*)?([0-9]+(?:,[0-9]+)*(?:\.[0-9]+)?\s*(?:k|thousand|l|lac|lakh|lakhs|cr|crore)?)|'
        r'([0-9]+(?:,[0-9]+)*(?:\.[0-9]+)?\s*(?:k|thousand|l|lac|lakh|lakhs|cr|crore)?)\s*(?:monthly|annual|yearly)?\s*(?:expenses?|spending|kharch(?:a)?)',
        caseSensitive: false,
      ).firstMatch(query);
      final rawExpenseText =
          expenseMatch?.group(1) ?? expenseMatch?.group(2);
      final rawExpense = (rawExpenseText != null
              ? SaraSlotParsers.extractIndianAmount(rawExpenseText)
              : null) ??
          amount;

      final corpusMatch = RegExp(
        r'(?:(?:current(?:ly)?|existing|already)\s+(?:invested|corpus|saved|portfolio)|(?:invested|saved|portfolio))\s*(?:of|is|=|:)?\s*(?:₹|rs\.?|inr\s*)?([0-9]+(?:,[0-9]+)*(?:\.[0-9]+)?\s*(?:k|thousand|l|lac|lakh|lakhs|cr|crore)?)|'
        r'([0-9]+(?:,[0-9]+)*(?:\.[0-9]+)?\s*(?:k|thousand|l|lac|lakh|lakhs|cr|crore)?)\s*(?:already\s+)?(?:invested|saved|portfolio)',
        caseSensitive: false,
      ).firstMatch(query);
      final rawCorpusText = corpusMatch?.group(1) ?? corpusMatch?.group(2);
      final currentCorpus = rawCorpusText != null
          ? (SaraSlotParsers.extractIndianAmount(rawCorpusText) ?? 0.0)
          : 0.0;

      final isExplicitAnnual = RegExp(
        r'\b(?:annual|annually|yearly|per\s+year|p\.a\.|saalana)\b',
      ).hasMatch(lower);
      final isExplicitMonthly = RegExp(
        r'\b(?:monthly|per\s+month|/mo|mahin[ae])\b',
      ).hasMatch(lower);
      final isMonthly =
          isExplicitMonthly || (!isExplicitAnnual && rawExpense < 250000);
      final annualExpenses = isMonthly ? rawExpense * 12.0 : rawExpense;

      final mode = lower.contains('coast')
          ? FireMode.coast
          : lower.contains('lean')
              ? FireMode.lean
              : lower.contains('fat')
                  ? FireMode.fat
                  : FireMode.regular;

      final dur = SaraSlotParsers.extractDurationOrCount(query);
      final years =
          dur.months != null ? math.max(1, dur.months! ~/ 12).clamp(1, 60) : 15;

      double? swr;
      final swrPctMatch = RegExp(
        r'(\d+(?:\.\d+)?)\s*%\s*(?:swr|withdrawal)',
      ).firstMatch(lower);
      final multMatch = RegExp(r'\b(2[0-9]|3[0-9]|4[0-9])x\b').firstMatch(lower);
      if (swrPctMatch != null) {
        swr = double.tryParse(swrPctMatch.group(1)!);
      } else if (multMatch != null) {
        final mult = double.tryParse(multMatch.group(1)!);
        if (mult != null && mult > 0) {
          swr = 100.0 / mult;
        }
      }
      if (swr != null) {
        swr = swr.clamp(0.5, 12.0);
      }

      final retMatch = RegExp(
        r'(\d+(?:\.\d+)?)\s*%\s*(?:return|cagr|growth|p\.a\.)',
      ).firstMatch(lower);
      final annualReturn =
          retMatch != null ? double.parse(retMatch.group(1)!).clamp(0.0, 30.0) : 11.0;

      final infMatch =
          RegExp(r'(\d+(?:\.\d+)?)\s*%\s*inflation').firstMatch(lower);
      final inflation =
          infMatch != null ? double.parse(infMatch.group(1)!).clamp(0.0, 20.0) : 6.0;

      final res = SaraFinanceCalculators.calculateFireCorpus(
        currentAnnualExpenses: annualExpenses,
        currentInvestedCorpus: currentCorpus,
        yearsToRetirement: years,
        annualInflationPercent: inflation,
        expectedAnnualReturnPercent: annualReturn,
        safeWithdrawalRatePercent: swr,
        mode: mode,
      );

      final modeLabel = switch (mode) {
        FireMode.lean => 'Lean FIRE',
        FireMode.regular => 'Regular FIRE',
        FireMode.fat => 'Fat FIRE',
        FireMode.coast => 'Coast FIRE',
      };

      if (isHinglish) {
        final coastLine = res.isCoastFireReached
            ? '- Coast FIRE status: Poora ho chuka hai (aaj ka threshold: $currencySymbol${CompactAmountParser.format(res.coastFireNumberToday)})'
            : '- Aaj ka Coast FIRE number: $currencySymbol${CompactAmountParser.format(res.coastFireNumberToday)}\n'
                '- Zaroori monthly SIP ($years saal @ ${annualReturn.toStringAsFixed(1)}%): $currencySymbol${CompactAmountParser.format(res.requiredMonthlySip)}/mahina';
        return '**$modeLabel Corpus Estimate ($years saal, ${res.safeWithdrawalRatePercent.toStringAsFixed(1)}% SWR / ${res.corpusMultiplier.toStringAsFixed(1)}x):**\n'
            '- Retirement par annual kharch (${inflation.toStringAsFixed(1)}% inflation): $currencySymbol${CompactAmountParser.format(res.annualExpensesAtRetirement)}\n'
            '- Target FIRE corpus: $currencySymbol${CompactAmountParser.format(res.targetFireCorpus)}\n'
            '$coastLine';
      }

      final coastLine = res.isCoastFireReached
          ? '- Coast FIRE status: Reached! Current corpus covers target at ${annualReturn.toStringAsFixed(1)}% p.a. (Coast number today: $currencySymbol${CompactAmountParser.format(res.coastFireNumberToday)})'
          : '- Coast FIRE number today: $currencySymbol${CompactAmountParser.format(res.coastFireNumberToday)}\n'
              '- Required monthly SIP ($years yrs @ ${annualReturn.toStringAsFixed(1)}% illustrative): $currencySymbol${CompactAmountParser.format(res.requiredMonthlySip)}/mo';
      return '**$modeLabel Corpus Estimate ($years yrs, ${res.safeWithdrawalRatePercent.toStringAsFixed(1)}% SWR / ${res.corpusMultiplier.toStringAsFixed(1)}x):**\n'
          '- Inflation-adjusted annual expenses (${inflation.toStringAsFixed(1)}% p.a.): $currencySymbol${CompactAmountParser.format(res.annualExpensesAtRetirement)}\n'
          '- Target FIRE corpus: $currencySymbol${CompactAmountParser.format(res.targetFireCorpus)}\n'
          '$coastLine';
    }

    // 1. SIP & Step-Up SIP Calculator
    if (RegExp(r'\b(?:sip|step[- ]?up)\b').hasMatch(lower)) {
      final dur = SaraSlotParsers.extractDurationOrCount(query);
      final years = dur.months != null ? math.max(1, dur.months! ~/ 12) : 10;
      final pctMatches = RegExp(r'(\d+(?:\.\d+)?)\s*%').allMatches(lower).toList();
      final annualReturn =
          pctMatches.isNotEmpty ? double.parse(pctMatches.first.group(1)!) : 12.0;
      final stepUp = SaraSlotParsers.extractStepUp(query);
      final stepPct = stepUp.percent ?? 0.0;
      final res = SaraFinanceCalculators.calculateSipStepUp(
        monthlySip: amount,
        annualReturnPercent: annualReturn.clamp(0.0, 50.0),
        years: years.clamp(1, 50),
        annualStepUpPercent: stepPct,
      );
      return isHinglish
          ? '**Calculator Estimate ($years saal, ${annualReturn.toStringAsFixed(1)}% illustrative, ${stepPct.toStringAsFixed(0)}% step-up):**\n'
              '- Kul jama: $currencySymbol${CompactAmountParser.format(res.totalInvested)}\n'
              '- Andaazit corpus: $currencySymbol${CompactAmountParser.format(res.estimatedCorpus)}\n'
              '- Andaazit gain: $currencySymbol${CompactAmountParser.format(res.estimatedGain)}'
          : '**Calculator Estimate ($years yrs, ${annualReturn.toStringAsFixed(1)}% illustrative return, ${stepPct.toStringAsFixed(0)}% annual step-up):**\n'
              '- Total invested: $currencySymbol${CompactAmountParser.format(res.totalInvested)}\n'
              '- Estimated corpus: $currencySymbol${CompactAmountParser.format(res.estimatedCorpus)}\n'
              '- Estimated gain: $currencySymbol${CompactAmountParser.format(res.estimatedGain)}';
    }

    // 2. Emergency Fund Target Estimator (reading live liquid accounts when present)
    if (RegExp(r'\bemergency\b').hasMatch(lower) &&
        RegExp(r'\b(?:expense|expenses|kharch|buffer)\b').hasMatch(lower)) {
      final dur = SaraSlotParsers.extractDurationOrCount(query);
      final targetMonths = (dur.months ?? 6).clamp(1, 60);
      final liquidTotal = snapshot.accounts
          .where((a) =>
              a.deletedAt == null &&
              !a.archived &&
              const {'bankSavings', 'fixedDeposit', 'piggyBank'}
                  .contains(a.accountType))
          .fold<double>(0.0, (sum, a) => sum + math.max(0.0, a.currentBalance));
      final res = SaraFinanceCalculators.calculateEmergencyFund(
        monthlyEssentialExpenses: amount,
        targetMonths: targetMonths,
        currentLiquidSavings: liquidTotal,
      );
      if (liquidTotal > 0) {
        return isHinglish
            ? '**$targetMonths-Mahine ka Emergency Target:** $currencySymbol${CompactAmountParser.format(res.targetCorpus)}\n'
                '- Abhi ki liquid bachat: $currencySymbol${CompactAmountParser.format(res.currentLiquidSavings)} (${res.monthsCovered.toStringAsFixed(1)} mahine cover)\n'
                '- Baaki gap: $currencySymbol${CompactAmountParser.format(res.gap)}'
            : '**$targetMonths-Month Emergency Target:** $currencySymbol${CompactAmountParser.format(res.targetCorpus)}\n'
                '- Current liquid savings: $currencySymbol${CompactAmountParser.format(res.currentLiquidSavings)} (${res.monthsCovered.toStringAsFixed(1)} mo covered)\n'
                '- Remaining gap: $currencySymbol${CompactAmountParser.format(res.gap)}';
      }
      return isHinglish
          ? '**$targetMonths-Mahine ka Emergency Target:** $currencySymbol${CompactAmountParser.format(res.targetCorpus)}'
          : '**$targetMonths-Month Emergency Target:** $currencySymbol${CompactAmountParser.format(res.targetCorpus)}';
    }

    // 3. FD / RD Pre-Tax Calculator
    if (RegExp(r'\b(?:fd|fixed\s+deposit|rd|recurring\s+deposit)\b')
        .hasMatch(lower)) {
      final dur = SaraSlotParsers.extractDurationOrCount(query);
      final months = dur.months ?? 12;
      final pctMatch = RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(lower);
      final rate = pctMatch != null ? double.parse(pctMatch.group(1)!) : 7.0;
      final isRd = RegExp(r'\b(?:rd|recurring\s+deposit)\b').hasMatch(lower);
      final res = SaraFinanceCalculators.calculateFdRd(
        principalOrMonthly: amount,
        annualRatePercent: rate.clamp(0.0, 25.0),
        months: months.clamp(1, 240),
        isRecurringDeposit: isRd,
      );
      return '**${isRd ? 'RD' : 'FD'} Pre-Tax Estimate ($months mo @ ${rate.toStringAsFixed(2)}%):** '
          'Maturity $currencySymbol${CompactAmountParser.format(res.maturityAmount)} '
          '(Interest $currencySymbol${CompactAmountParser.format(res.interestEarned)})';
    }

    // 4. Loan EMI & Prepayment Savings Calculator
    if (RegExp(r'\b(?:emi|loan|prepay|prepayment|home\s+loan|car\s+loan|personal\s+loan)\b')
        .hasMatch(lower)) {
      final dur = SaraSlotParsers.extractDurationOrCount(query);
      final tenureMonths = (dur.months ?? 240).clamp(1, 600);
      final pctMatch = RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(lower);
      final rate = pctMatch != null ? double.parse(pctMatch.group(1)!) : 8.5;
      var prepay = 0.0;
      final prepayMatch = RegExp(
        r'(?:prepay(?:ment)?|extra)\s*(?:of\s*)?(?:₹|rs\.?|inr\s*)?([0-9]+(?:,[0-9]+)*(?:\.[0-9]+)?\s*(?:k|l|lac|lakh|cr|crore)?)',
        caseSensitive: false,
      ).firstMatch(query);
      if (prepayMatch != null) {
        prepay =
            SaraSlotParsers.extractIndianAmount(prepayMatch.group(1)!) ?? 0.0;
      }
      final res = SaraFinanceCalculators.calculateEmiPrepayment(
        principal: amount,
        annualRatePercent: rate.clamp(0.0, 40.0),
        tenureMonths: tenureMonths,
        lumpSumPrepayment: prepay.clamp(0.0, amount),
      );
      final baseLine = isHinglish
          ? '**Loan EMI Estimate ($tenureMonths mahine @ ${rate.toStringAsFixed(2)}%):** $currencySymbol${CompactAmountParser.format(res.monthlyEmi)}/mahina (Kul interest: $currencySymbol${CompactAmountParser.format(res.baseTotalInterest)})'
          : '**Loan EMI Estimate ($tenureMonths mo @ ${rate.toStringAsFixed(2)}%):** $currencySymbol${CompactAmountParser.format(res.monthlyEmi)}/mo (Total interest: $currencySymbol${CompactAmountParser.format(res.baseTotalInterest)})';
      if (prepay > 0) {
        return isHinglish
            ? '$baseLine\n- $currencySymbol${CompactAmountParser.format(prepay)} prepayment se bachat: $currencySymbol${CompactAmountParser.format(res.interestSaved)} interest aur ${res.monthsSaved} mahine kam'
            : '$baseLine\n- Prepaying $currencySymbol${CompactAmountParser.format(prepay)} saves ~$currencySymbol${CompactAmountParser.format(res.interestSaved)} interest and ${res.monthsSaved} mo';
      }
      return baseLine;
    }

    // 5. Old vs New Tax Regime Illustrative Estimator
    if (RegExp(r'\b(?:old\s+vs\.?\s+new|tax\s+regime|income\s+tax|salary\s+tax|new\s+regime|old\s+regime)\b')
        .hasMatch(lower)) {
      final has80c = RegExp(r'\b80c\b').hasMatch(lower);
      final res = SaraFinanceCalculators.calculateTaxRegimeIllustrative(
        grossAnnualIncome: amount,
        deductions80C: has80c ? 150000.0 : 0.0,
      );
      final winnerLabel = switch (res.lowerTaxRegime) {
        'new' => 'New Tax Regime',
        'old' => 'Old Tax Regime',
        _ => 'Either regime (same estimated tax)',
      };
      return isHinglish
          ? '**Tax Regime Illustrative Comparison (${res.financialYear}):**\n'
              '- New Regime tax: $currencySymbol${CompactAmountParser.format(res.newRegimeTax)}\n'
              '- Old Regime tax: $currencySymbol${CompactAmountParser.format(res.oldRegimeTax)}\n'
              '- Kam tax: $winnerLabel (~$currencySymbol${CompactAmountParser.format(res.estimatedDifference)} farq)\n'
              '- _${res.disclaimer}_'
          : '**Tax Regime Illustrative Comparison (${res.financialYear}):**\n'
              '- New Regime estimated tax: $currencySymbol${CompactAmountParser.format(res.newRegimeTax)}\n'
              '- Old Regime estimated tax: $currencySymbol${CompactAmountParser.format(res.oldRegimeTax)}\n'
              '- Lower estimated tax: $winnerLabel (diff $currencySymbol${CompactAmountParser.format(res.estimatedDifference)})\n'
              '- _${res.disclaimer}_';
    }

    // 6. Goal Gap / Monthly Saving Calculator
    if (RegExp(r'\b(?:goal\s*gap|monthly\s+saving|need\s+to\s+save|save\s+for|target\s+corpus|how\s+much\s+(?:should\s+i|to)\s+save)\b')
        .hasMatch(lower)) {
      final dur = SaraSlotParsers.extractDurationOrCount(query);
      final months = (dur.months ?? 24).clamp(1, 600);
      var currentSaved = 0.0;
      final goalMatch = SaraSlotParsers.resolveGoalFromSnapshot(snapshot, query);
      if (goalMatch is UniqueMatch<SavingsGoal>) {
        var net = LedgerDecimal.zero;
        for (final tx in snapshot.transactions) {
          if (tx.goalUuid == goalMatch.record.uuid && tx.deletedAt == null) {
            net = net.addAmount(LedgerMath.effectOnGoalProgress(
              transactionType: tx.type,
              amount: tx.amount,
            ));
          }
        }
        currentSaved = math.max(0.0, double.tryParse(net.decimal) ?? 0.0);
      }
      final res = SaraFinanceCalculators.calculateGoalGap(
        targetAmount: amount,
        currentSaved: currentSaved,
        monthsRemaining: months,
      );
      return isHinglish
          ? '**Goal Monthly Saving Estimate ($months mahine):**\n'
              '- Target: $currencySymbol${CompactAmountParser.format(res.inflationAdjustedTarget)}\n'
              '- Baaki gap: $currencySymbol${CompactAmountParser.format(res.remainingGap)}\n'
              '- Zaroori monthly bachat: $currencySymbol${CompactAmountParser.format(res.requiredMonthlySaving)}/mahina'
          : '**Goal Monthly Saving Estimate ($months mo):**\n'
              '- Target: $currencySymbol${CompactAmountParser.format(res.inflationAdjustedTarget)}\n'
              '- Remaining gap: $currencySymbol${CompactAmountParser.format(res.remainingGap)}\n'
              '- Required monthly saving: $currencySymbol${CompactAmountParser.format(res.requiredMonthlySaving)}/mo';
    }

    return null;
  }

  static bool _hasStrongKbHit({
    required String query,
    required List<SaraKbSearchHit> hits,
    required SaraKbDatabase db,
    required List<double>? queryEmbedding,
    required String encoderVersion,
  }) {
    if (hits.isEmpty) return false;
    final top = hits.first;
    if (top.matchedByLexical && top.matchedByVector) {
      return true;
    }
    if (top.matchedByLexical) {
      final tokens = SaraKbDatabase.extractMeaningfulTokens(query)
          .where((t) => t.length >= 3)
          .toList(growable: false);
      if (tokens.isNotEmpty) {
        final headerText =
            '${top.content.title} ${top.content.keywordsSynonym}'.toLowerCase();
        if (tokens.any(headerText.contains)) {
          return true;
        }
      }
    }
    if (queryEmbedding != null &&
        queryEmbedding.isNotEmpty &&
        db.bestVectorCosine(queryEmbedding, encoderVersion: encoderVersion) >=
            0.55) {
      return true;
    }
    return false;
  }

  SaraFinanceSnapshot _emptySnapshot(String currencyCode) =>
      SaraFinanceSnapshot.fromRecords(
        ownerUid: 'local_device',
        conversationId: 'local_session',
        sessionEpoch: 0,
        asOf: DateTime.now(),
        goals: const [],
        accounts: const [],
        transactions: const [],
        occurrences: const [],
        preferences: {'currency': currencyCode, 'currencyConfigured': true},
      );

  GeminiResponse _chatResponse({
    required String message,
    required String sourceKey,
    List<dynamic> actions = const [],
    ClarificationQuestion? clarification,
    int? reviewedActionContractVersion,
    List<String> handledRequestIds = const <String>[],
    List<SaraToolResult> toolResults = const <SaraToolResult>[],
  }) =>
      GeminiResponse(
        mode: GeminiResponseMode.chat,
        message: message,
        rawText: jsonEncode(<String, dynamic>{
          'mode': 'chat',
          'message': message,
          if (clarification != null) 'clarification': clarification.toJson(),
        }),
        modelUsed: modelName,
        promptTokens: 0,
        completionTokens: 0,
        totalTokens: 0,
        requestId: sourceKey,
        actions: actions.cast(),
        clarification: clarification,
        reviewedActionContractVersion: reviewedActionContractVersion,
        handledRequestIds: handledRequestIds,
        toolResults: toolResults,
      );
}
