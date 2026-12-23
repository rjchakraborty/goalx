import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/kb/sara_kb_database.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/runtime/sara_embedding_runtime.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/runtime/sara_onnx_runtime.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sync/sara_kb_sync_manager.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/ui/on_device_ai_status_screen.dart';
import 'package:goal_x/utils/app_theme.dart';

Uint8List _buildTestModelZip({
  int onnxPayloadBytes = 256,
  bool includeManifest = true,
  bool compressibleZeroes = false,
}) {
  final archive = Archive();
  final onnxData = compressibleZeroes
      ? Uint8List(onnxPayloadBytes)
      : Uint8List.fromList(
          List<int>.generate(onnxPayloadBytes, (i) => (i * 31 + 7) & 0xFF),
        );
  final vocabBytes = utf8.encode('[PAD]\n[UNK]\n[CLS]\n[SEP]\nsip\n');
  final labelsBytes = utf8.encode('["list_goals","kb_qa"]');
  final manifestBytes = utf8.encode(jsonEncode({
    'modelId': 'goalx-sara-nlu-v1',
    'version': 1,
    'dim': 384,
    'maxSeqLen': 128,
  }));

  archive.addFile(ArchiveFile('model_int8.onnx', onnxData.length, onnxData));
  archive.addFile(ArchiveFile('vocab.txt', vocabBytes.length, vocabBytes));
  archive.addFile(
    ArchiveFile('intent_labels.json', labelsBytes.length, labelsBytes),
  );
  if (includeManifest) {
    archive.addFile(
      ArchiveFile('model_manifest.json', manifestBytes.length, manifestBytes),
    );
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

({Uint8List bytes, String sha256Hex}) _buildGzippedPack({
  required String packId,
  required int version,
  String nodeId = 'tax.sec_80c',
  String title = 'Section 80C',
  String effectiveFy = 'FY 2026-27',
}) {
  final placeholderSha = List<String>.filled(64, '0').join();
  final map = <String, dynamic>{
    'manifest': {
      'packId': packId,
      'version': version,
      'sha256': placeholderSha,
      'encoderVersion': SaraOnDeviceEmbeddingAdapter.defaultEncoderVersion,
      'nodeCount': 1,
      'edgeCount': 0,
      'generatedAt': '2026-12-03T00:00:00Z',
    },
    'nodes': [
      {
        'nodeId': nodeId,
        'pillar': 'taxation',
        'nodeKind': 'tax_rule',
        'isTimeSensitive': true,
        'effectiveFy': effectiveFy,
        'disclaimerKind': 'tax_verify',
      },
    ],
    'localized': [
      {
        'nodeId': nodeId,
        'lang': 'en',
        'title': title,
        'summaryConcise': 'Deduction up to ₹1.5 lakh under Old Regime.',
        'bodyDetailed': 'Section 80C covers PPF, ELSS, and EPF up to ₹1.5 lakh.',
        'bodySimpleSteps': '1. Check Old vs New regime.',
        'keywordsSynonym': '80c ppf elss tax',
      },
    ],
    'edges': const <Map<String, dynamic>>[],
  };
  final gz = Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(map))));
  final digest = sha256.convert(gz).toString().toLowerCase();
  return (bytes: gz, sha256Hex: digest);
}

double _cosine(List<double> a, List<double> b) {
  var dot = 0.0;
  var normA = 0.0;
  var normB = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    normA += a[i] * a[i];
    normB += b[i] * b[i];
  }
  return dot / (math.sqrt(normA) * math.sqrt(normB));
}

void main() {
  group('SaraWordPieceTokenizer', () {
    const tokenizer = SaraWordPieceTokenizer();

    test('normalizes and tokenizes English, Hinglish, and Hindi Devanagari', () {
      expect(
        tokenizer.tokenize('What is 80CCD(1B) / NPS? ₹50,000!'),
        equals(['what', 'is', '80ccd', '1b', 'nps', '50000']),
      );

      expect(
        tokenizer.tokenize('80C tax kaise bachaye? PPF vs ELSS'),
        equals(['80c', 'tax', 'kaise', 'bachaye', 'ppf', 'vs', 'elss']),
      );

      expect(
        tokenizer.tokenize('म्यूचुअल फंड और पीपीएफ में कितना टैक्स बचता है?'),
        equals(['म्यूचुअल', 'फंड', 'और', 'पीपीएफ', 'में', 'कितना', 'टैक्स', 'बचता', 'है']),
      );
    });

    test('performs greedy WordPiece subword splitting when vocab is provided', () {
      const wp = SaraWordPieceTokenizer(
        vocab: {
          'saving': 1,
          '##s': 2,
          'tax': 3,
          'plan': 4,
          '##ning': 5,
        },
        maxWordChars: 24,
      );

      expect(
        wp.tokenize('Savings tax planning unknownword'),
        equals(['saving', '##s', 'tax', 'plan', '##ning', '[UNK]']),
      );
    });
  });

  group('SaraInt8Quantizer', () {
    test('round-trips mixed-sign embeddings with high cosine accuracy', () {
      const original = <double>[-0.82, -0.31, 0.0, 0.24, 0.58, 0.94];
      final quantized = SaraInt8Quantizer.quantize(original);
      final restored = SaraInt8Quantizer.dequantize(
        quantized.vec,
        scale: quantized.scale,
        zero: quantized.zero,
      );

      expect(quantized.scale, greaterThan(0));
      expect(quantized.zero, inInclusiveRange(-128, 127));
      expect(restored.length, original.length);
      for (var i = 0; i < original.length; i++) {
        expect((restored[i] - original[i]).abs(), lessThan(0.01));
      }
      expect(_cosine(original, restored), greaterThan(0.999));
    });

    test('handles all-zero vectors and rejects empty or non-finite inputs', () {
      final zeros = SaraInt8Quantizer.quantize(const [0.0, 0.0, 0.0]);
      expect(zeros.vec, equals([0, 0, 0]));
      expect(zeros.scale, 1.0);
      expect(zeros.zero, 0);
      expect(
        SaraInt8Quantizer.dequantize(
          zeros.vec,
          scale: zeros.scale,
          zero: zeros.zero,
        ),
        equals([0.0, 0.0, 0.0]),
      );

      expect(() => SaraInt8Quantizer.quantize(const []), throwsArgumentError);
      expect(
        () => SaraInt8Quantizer.quantize(const [0.1, double.nan]),
        throwsArgumentError,
      );
    });
  });

  group('SaraOnDeviceEmbeddingAdapter', () {
    test('returns null cleanly in Day-0 lexical mode without model weights',
        () async {
      final adapter = SaraOnDeviceEmbeddingAdapter();
      expect(adapter.isReady, isFalse);
      expect(await adapter.embedQuery('PPF vs ELSS'), isNull);

      final unreadyWithRunner = SaraOnDeviceEmbeddingAdapter(
        dim: 4,
        hasModelWeights: false,
        runner: (_) async => const [1.0, 0.0, 0.0, 0.0],
      );
      expect(unreadyWithRunner.isReady, isFalse);
      expect(await unreadyWithRunner.embedQuery('PPF vs ELSS'), isNull);
    });

    test('delegates normalized text to active runner and validates dimension',
        () async {
      String? received;
      final adapter = SaraOnDeviceEmbeddingAdapter(
        dim: 4,
        runner: (normalizedText) async {
          received = normalizedText;
          return const [0.5, 0.5, 0.5, 0.5];
        },
      );

      expect(adapter.isReady, isTrue);
      final vec = await adapter.embedQuery('  What is ₹50,000   NPS?  ');
      expect(received, 'what is ₹50000 nps?');
      expect(vec, equals([0.5, 0.5, 0.5, 0.5]));

      final wrongDimAdapter = SaraOnDeviceEmbeddingAdapter(
        dim: 4,
        runner: (_) async => const [0.5, 0.5],
      );
      expect(await wrongDimAdapter.embedQuery('NPS'), isNull);
    });
  });

  group('SaraKbSyncManager', () {
    late SaraKbDatabase db;

    setUp(() {
      db = SaraKbDatabase.inMemory();
    });

    tearDown(() {
      db.close();
    });

    test('handles ETag 304 Not Modified as a clean no-op without rewriting DB',
        () async {
      final pack = _buildGzippedPack(packId: 'seed_indian_finance', version: 1);
      var manifestCalls = 0;
      var packDownloadCalls = 0;
      final seenEtags = <String?>[];

      final manager = SaraKbSyncManager(
        database: db,
        fetchManifest: ({String? ifNoneMatchEtag}) async {
          manifestCalls += 1;
          seenEtags.add(ifNoneMatchEtag);
          if (manifestCalls == 1) {
            return SaraKbManifestFetchResult.updated(
              etag: '"etag-v1"',
              manifest: SaraKbRemoteManifest(
                packId: 'seed_indian_finance',
                version: 1,
                sha256: pack.sha256Hex,
                packSizeBytes: pack.bytes.length,
                packUrl: 'https://example.invalid/pack-v1.json.gz',
              ),
            );
          }
          return const SaraKbManifestFetchResult.notModified(etag: '"etag-v1"');
        },
        fetchPackBytes: (_) async {
          packDownloadCalls += 1;
          return pack.bytes;
        },
      );
      addTearDown(manager.dispose);

      final first = await manager.checkForUpdates();
      expect(first.action, SaraKbSyncAction.updated);
      expect(first.packUpdated, isTrue);
      expect(first.status.installedPackVersion, 1);
      expect(manager.lastEtag, '"etag-v1"');

      final second = await manager.checkForUpdates();
      expect(second.action, SaraKbSyncAction.notModified);
      expect(second.packUpdated, isFalse);
      expect(second.status.installedPackVersion, 1);
      expect(second.status.lastError, isNull);
      expect(seenEtags, equals([null, '"etag-v1"']));
      expect(packDownloadCalls, 1);
      expect(db.getAppliedManifests(), hasLength(1));
    });

    test('rejects tampered SHA-256 pack bytes before committing to SQLite',
        () async {
      final pack = _buildGzippedPack(packId: 'seed_indian_finance', version: 1);
      final tampered = Uint8List.fromList(pack.bytes);
      tampered[tampered.length - 1] ^= 0xFF;

      final manager = SaraKbSyncManager(
        database: db,
        fetchManifest: ({String? ifNoneMatchEtag}) async {
          return SaraKbManifestFetchResult.updated(
            etag: '"etag-tampered"',
            manifest: SaraKbRemoteManifest(
              packId: 'seed_indian_finance',
              version: 1,
              sha256: pack.sha256Hex,
              packSizeBytes: tampered.length,
              packUrl: 'https://example.invalid/tampered.json.gz',
            ),
          );
        },
        fetchPackBytes: (_) async => tampered,
      );
      addTearDown(manager.dispose);

      final outcome = await manager.checkForUpdates();
      expect(outcome.action, SaraKbSyncAction.failed);
      expect(outcome.status.installedPackVersion, 0);
      expect(outcome.status.lastError, contains('SHA-256 mismatch'));
      expect(manager.lastEtag, isNull);
      expect(db.getAppliedManifests(), isEmpty);
    });

    test('blocks large neural model on cellular while allowing <2 MB KB pack',
        () async {
      final pack = _buildGzippedPack(packId: 'seed_indian_finance', version: 2);
      expect(
        pack.bytes.length,
        lessThan(SaraKbSyncManager.maxCellularDeltaPackBytes),
      );

      var onWifi = false;
      var modelDownloadCalls = 0;

      final manager = SaraKbSyncManager(
        database: db,
        wifiOnlyModelDownload: true,
        isUnmeteredWifi: () async => onWifi,
        fetchManifest: ({String? ifNoneMatchEtag}) async {
          return SaraKbManifestFetchResult.updated(
            manifest: SaraKbRemoteManifest(
              packId: 'seed_indian_finance',
              version: 2,
              sha256: pack.sha256Hex,
              packSizeBytes: pack.bytes.length,
              packUrl: 'https://example.invalid/pack-v2.json.gz',
              modelSizeBytes: 25 * 1024 * 1024,
              modelUrl: 'https://example.invalid/e5-small-int8.onnx',
              modelSha256: List<String>.filled(64, 'a').join(),
            ),
          );
        },
        fetchPackBytes: (_) async => pack.bytes,
        fetchModelBytes: (_) async {
          modelDownloadCalls += 1;
          return Uint8List(1024);
        },
      );
      addTearDown(manager.dispose);

      // Cellular: <2 MB KB delta pack succeeds, large model is blocked/deferred.
      final cellularOutcome = await manager.checkForUpdates(
        includeModelDownload: true,
      );
      expect(cellularOutcome.packUpdated, isTrue);
      expect(cellularOutcome.modelUpdated, isFalse);
      expect(cellularOutcome.modelDeferredForWifi, isTrue);
      expect(cellularOutcome.status.installedPackVersion, 2);
      expect(modelDownloadCalls, 0);

      // Wi-Fi: large model download proceeds.
      onWifi = true;
      final wifiOutcome = await manager.checkForUpdates(
        includeModelDownload: true,
      );
      expect(wifiOutcome.modelUpdated, isTrue);
      expect(wifiOutcome.modelDeferredForWifi, isFalse);
      expect(modelDownloadCalls, 1);
    });

    test('enforces 120 MB on-device storage cap before downloading', () async {
      var packDownloadCalls = 0;
      final manager = SaraKbSyncManager(
        database: db,
        wifiOnlyModelDownload: false,
        fetchManifest: ({String? ifNoneMatchEtag}) async {
          return SaraKbManifestFetchResult.updated(
            manifest: SaraKbRemoteManifest(
              packId: 'oversized_pack',
              version: 3,
              sha256: List<String>.filled(64, 'b').join(),
              packSizeBytes: SaraKbSyncManager.maxStorageBytes + 1,
              packUrl: 'https://example.invalid/oversized.json.gz',
            ),
          );
        },
        fetchPackBytes: (_) async {
          packDownloadCalls += 1;
          return Uint8List(0);
        },
      );
      addTearDown(manager.dispose);

      final outcome = await manager.checkForUpdates();
      expect(outcome.action, SaraKbSyncAction.blockedStorageCap);
      expect(outcome.status.installedPackVersion, 0);
      expect(outcome.status.lastError, contains('120 MB'));
      expect(packDownloadCalls, 0);
    });

    test('bypasses ETag 304 when model is not yet installed and skips redundant download on matching modelSha256',
        () async {
      final pack = _buildGzippedPack(packId: 'seed_indian_finance', version: 2);
      final zipBytes = _buildTestModelZip(onnxPayloadBytes: 512);
      final zipSha = sha256.convert(zipBytes).toString().toLowerCase();
      final tempDir = Directory.systemTemp.createTempSync('sara-sync-model-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final seenEtags = <String?>[];
      var modelDownloadCalls = 0;

      final manager = SaraKbSyncManager(
        database: db,
        wifiOnlyModelDownload: false,
        modelInstallRootDir: tempDir.path,
        fetchManifest: ({String? ifNoneMatchEtag}) async {
          seenEtags.add(ifNoneMatchEtag);
          if (ifNoneMatchEtag == '"etag-v2"') {
            return const SaraKbManifestFetchResult.notModified(etag: '"etag-v2"');
          }
          return SaraKbManifestFetchResult.updated(
            etag: '"etag-v2"',
            manifest: SaraKbRemoteManifest(
              packId: 'seed_indian_finance',
              version: 2,
              sha256: pack.sha256Hex,
              packSizeBytes: pack.bytes.length,
              packUrl: 'https://example.invalid/pack.gz',
              modelId: 'goalx-sara-nlu-v1',
              modelVersion: 1,
              modelSizeBytes: zipBytes.length,
              modelUrl: 'https://example.invalid/model.zip',
              modelSha256: zipSha,
            ),
          );
        },
        fetchPackBytes: (_) async => pack.bytes,
        fetchModelBytesStream: (_, {onProgress}) async {
          modelDownloadCalls += 1;
          onProgress?.call(zipBytes.length ~/ 2, zipBytes.length);
          onProgress?.call(zipBytes.length, zipBytes.length);
          return zipBytes;
        },
      );
      addTearDown(manager.dispose);

      final stages = <String>[];
      final progresses = <double?>[];
      manager.statusListenable.addListener(() {
        stages.add(manager.status.syncStage);
        progresses.add(manager.status.progress);
      });

      // 1. KB-only sync caches ETag '"etag-v2"' without installing model.
      final packOnly = await manager.checkForUpdates(includeModelDownload: false);
      expect(packOnly.packUpdated, isTrue);
      expect(packOnly.modelUpdated, isFalse);
      expect(manager.lastEtag, '"etag-v2"');

      // 2. Subsequent sync with includeModelDownload: true MUST bypass If-None-Match
      //    because local model is not yet installed!
      final withModel = await manager.checkForUpdates(includeModelDownload: true);
      expect(withModel.modelUpdated, isTrue);
      expect(modelDownloadCalls, 1);
      expect(seenEtags, equals([null, null]));
      expect(stages, containsAll(['checking', 'downloadingModel', 'verifying', 'installing', 'upToDate']));
      expect(progresses.whereType<double>(), contains(closeTo(0.5, 0.01)));
      expect(
        SaraOnnxNluRuntime.validateModelDirectory(
          '${tempDir.path}/goalx-sara-nlu-v1',
        ),
        isTrue,
      );

      // 3. Now model IS installed on disk: next check sends ETag & gets 304 without re-downloading.
      final cached304 = await manager.checkForUpdates(includeModelDownload: true);
      expect(cached304.action, SaraKbSyncAction.notModified);
      expect(modelDownloadCalls, 1);
      expect(seenEtags.last, '"etag-v2"');

      // 4. Even if manifest ETag changes (e.g. pack bump) with identical modelSha256,
      //    model download is skipped!
      final packV3 = _buildGzippedPack(packId: 'seed_indian_finance', version: 3);
      final mgrV3 = SaraKbSyncManager(
        database: db,
        wifiOnlyModelDownload: false,
        modelInstallRootDir: tempDir.path,
        fetchManifest: ({String? ifNoneMatchEtag}) async =>
            SaraKbManifestFetchResult.updated(
          etag: '"etag-v3"',
          manifest: SaraKbRemoteManifest(
            packId: 'seed_indian_finance',
            version: 3,
            sha256: packV3.sha256Hex,
            packSizeBytes: packV3.bytes.length,
            packUrl: 'https://example.invalid/pack-v3.gz',
            modelId: 'goalx-sara-nlu-v1',
            modelVersion: 1,
            modelSizeBytes: zipBytes.length,
            modelUrl: 'https://example.invalid/model.zip',
            modelSha256: zipSha,
          ),
        ),
        fetchPackBytes: (_) async => packV3.bytes,
        fetchModelBytesStream: (_, {onProgress}) async {
          modelDownloadCalls += 1;
          return zipBytes;
        },
      );
      addTearDown(mgrV3.dispose);
      final v3Outcome = await mgrV3.checkForUpdates(includeModelDownload: true);
      expect(v3Outcome.packUpdated, isTrue);
      expect(v3Outcome.modelUpdated, isFalse);
      expect(modelDownloadCalls, 1);
    });

    test('enforces extracted-size 120 MB cap and validates 4 required files atomically',
        () async {
      final tempDir = Directory.systemTemp.createTempSync('sara-sync-cap-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      // Highly compressible 121 MB zero-filled ONNX payload -> tiny zip, >120 MB extracted!
      final zipBombLite = _buildTestModelZip(
        onnxPayloadBytes: SaraKbSyncManager.maxStorageBytes + 1024,
        compressibleZeroes: true,
      );
      expect(zipBombLite.length, lessThan(1024 * 1024));
      final zipSha = sha256.convert(zipBombLite).toString().toLowerCase();

      // Seed existing pack check bypassed by pre-applying pack first
      final pack = _buildGzippedPack(packId: 'empty_pack', version: 1);
      db.applyPackBytes(pack.bytes, expectedSha256: pack.sha256Hex);

      final mgrCap = SaraKbSyncManager(
        database: db,
        wifiOnlyModelDownload: false,
        modelInstallRootDir: tempDir.path,
        fetchManifest: ({String? ifNoneMatchEtag}) async =>
            SaraKbManifestFetchResult.updated(
          manifest: SaraKbRemoteManifest(
            packId: 'empty_pack',
            version: 1,
            sha256: pack.sha256Hex,
            packSizeBytes: pack.bytes.length,
            packUrl: 'https://example.invalid/empty.gz',
            modelId: 'goalx-sara-nlu-v1',
            modelSizeBytes: zipBombLite.length,
            modelUrl: 'https://example.invalid/model.zip',
            modelSha256: zipSha,
          ),
        ),
        fetchPackBytes: (_) async => throw StateError('No pack needed'),
        fetchModelBytes: (_) async => zipBombLite,
      );
      addTearDown(mgrCap.dispose);

      final capOutcome = await mgrCap.checkForUpdates(includeModelDownload: true);
      expect(capOutcome.action, SaraKbSyncAction.blockedStorageCap);
      expect(capOutcome.errorMessage, contains('120 MB'));
      expect(
        Directory('${tempDir.path}/goalx-sara-nlu-v1').existsSync(),
        isFalse,
      );

      // Incomplete zip (missing model_manifest.json) fails cleanly with zero staging residue.
      final incompleteZip = _buildTestModelZip(
        onnxPayloadBytes: 128,
        includeManifest: false,
      );
      final incompleteSha =
          sha256.convert(incompleteZip).toString().toLowerCase();
      final mgrIncomplete = SaraKbSyncManager(
        database: db,
        wifiOnlyModelDownload: false,
        modelInstallRootDir: tempDir.path,
        fetchManifest: ({String? ifNoneMatchEtag}) async =>
            SaraKbManifestFetchResult.updated(
          manifest: SaraKbRemoteManifest(
            packId: 'empty_pack',
            version: 1,
            sha256: pack.sha256Hex,
            packSizeBytes: pack.bytes.length,
            packUrl: 'https://example.invalid/pack.gz',
            modelId: 'goalx-sara-nlu-v1',
            modelSizeBytes: incompleteZip.length,
            modelUrl: 'https://example.invalid/bad.zip',
            modelSha256: incompleteSha,
          ),
        ),
        fetchPackBytes: (_) async => pack.bytes,
        fetchModelBytes: (_) async => incompleteZip,
      );
      addTearDown(mgrIncomplete.dispose);

      final badOutcome =
          await mgrIncomplete.checkForUpdates(includeModelDownload: true);
      expect(badOutcome.action, SaraKbSyncAction.failed);
      expect(badOutcome.errorMessage, contains('model_manifest.json'));
      expect(tempDir.listSync(), isEmpty);
    });

    test('rebindStorage preserves statusListenable identity and pre-init Wi-Fi preference',
        () {
      final preInitDb = SaraKbDatabase.pureInMemory();
      addTearDown(preInitDb.close);

      final manager = SaraKbSyncManager(
        database: preInitDb,
        fetchManifest: ({String? ifNoneMatchEtag}) async =>
            const SaraKbManifestFetchResult.notModified(),
        fetchPackBytes: (_) async => Uint8List(0),
      );
      addTearDown(manager.dispose);

      final listenableBefore = manager.statusListenable;
      manager.setWifiOnlyModelDownload(false);

      final persistentDb = SaraKbDatabase.inMemory();
      addTearDown(persistentDb.close);
      manager.rebindStorage(
        database: persistentDb,
        modelInstallRootDir: '/tmp/sara_models',
      );

      expect(identical(manager.statusListenable, listenableBefore), isTrue);
      expect(manager.status.wifiOnlyModelDownload, isFalse);
      expect(persistentDb.getSyncPref('wifi_only_model_download'), 'false');
    });
  });

  group('OnDeviceAiStatusScreen', () {
    Future<void> pumpStatusScreen(
      WidgetTester tester, {
      required ThemeData theme,
      required Size size,
      required SaraKbSyncStatus status,
      ValueChanged<bool>? onWifiOnlyChanged,
      VoidCallback? onCheckUpdates,
      bool settle = true,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: OnDeviceAiStatusScreen(
            status: status,
            onWifiOnlyChanged: onWifiOnlyChanged ?? (_) {},
            onCheckUpdates: onCheckUpdates ?? () {},
          ),
        ),
      );
      if (settle) {
        await tester.pumpAndSettle();
      } else {
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
    }

    testWidgets('renders Light theme at 390px mobile width without overflow',
        (tester) async {
      var wifiUpdates = <bool>[];
      var checkTapped = 0;

      const status = SaraKbSyncStatus(
        engineMode: SaraKbSyncStatus.modeCoreInstantSearch,
        installedPackVersion: 2,
        effectiveFyCoverage: 'FY 2026-27',
        storageBytes: 50411,
        wifiOnlyModelDownload: true,
      );

      await pumpStatusScreen(
        tester,
        theme: AppTheme.lightTheme(),
        size: const Size(390, 844),
        status: status,
        onWifiOnlyChanged: wifiUpdates.add,
        onCheckUpdates: () => checkTapped += 1,
      );

      expect(find.text('Core Instant Search'), findsOneWidget);
      expect(find.text('v2'), findsOneWidget);
      expect(find.text('FY 2026-27'), findsOneWidget);
      expect(find.textContaining('49.2 KB'), findsOneWidget);
      expect(find.text('Wi-Fi-only model downloads'), findsOneWidget);
      expect(find.text('Check for updates'), findsOneWidget);
      expect(find.textContaining('credit'), findsNothing);

      final switchFinder = find.byType(SwitchListTile);
      await tester.ensureVisible(switchFinder);
      await tester.pumpAndSettle();
      await tester.tap(switchFinder);
      await tester.pumpAndSettle();
      expect(wifiUpdates, equals([false]));

      final buttonFinder = find.text('Check for updates');
      await tester.ensureVisible(buttonFinder);
      await tester.pumpAndSettle();
      await tester.tap(buttonFinder);
      await tester.pumpAndSettle();
      expect(checkTapped, 1);
    });

    testWidgets('renders Dark theme at desktop width with neural active state',
        (tester) async {
      final status = SaraKbSyncStatus(
        engineMode: SaraKbSyncStatus.modeNeuralActive,
        installedPackVersion: 5,
        effectiveFyCoverage: 'FY 2026-27',
        storageBytes: 12 * 1024 * 1024 + 512 * 1024,
        wifiOnlyModelDownload: false,
        lastCheckedAt: DateTime(2026, 12, 3, 10, 30),
        lastError: 'Sample non-blocking sync notice.',
      );

      await pumpStatusScreen(
        tester,
        theme: AppTheme.darkTheme(),
        size: const Size(1280, 800),
        status: status,
      );

      expect(find.text('Neural NLU Active'), findsOneWidget);
      expect(find.text('v5'), findsOneWidget);
      expect(find.text('FY 2026-27'), findsOneWidget);
      expect(find.textContaining('12.5 MB'), findsOneWidget);
      expect(find.text('Sample non-blocking sync notice.'), findsOneWidget);
    });

    testWidgets('disables controls and shows loading indicator while syncing',
        (tester) async {
      var tapped = 0;
      const status = SaraKbSyncStatus(
        engineMode: SaraKbSyncStatus.modeCoreInstantSearch,
        installedPackVersion: 1,
        effectiveFyCoverage: 'FY 2026-27',
        storageBytes: 50411,
        wifiOnlyModelDownload: true,
        isSyncing: true,
      );

      await pumpStatusScreen(
        tester,
        theme: AppTheme.lightTheme(),
        size: const Size(390, 844),
        status: status,
        onCheckUpdates: () => tapped += 1,
        settle: false,
      );

      final switchFinder = find.byType(SwitchListTile);
      await tester.ensureVisible(switchFinder);
      await tester.pump();
      final switchTile = tester.widget<SwitchListTile>(switchFinder);
      expect(switchTile.onChanged, isNull);

      final buttonFinder = find.byType(ElevatedButton);
      await tester.ensureVisible(buttonFinder);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final elevatedButton = tester.widget<ElevatedButton>(buttonFinder);
      expect(elevatedButton.onPressed, isNull);

      await tester.tap(buttonFinder);
      await tester.pump();
      expect(tapped, 0);
    });
  });
}
