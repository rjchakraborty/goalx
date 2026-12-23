import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:universal_io/io.dart';

import '../kb/sara_kb_database.dart';
import '../runtime/sara_embedding_runtime.dart';
import '../runtime/sara_onnx_runtime.dart';

/// Immutable snapshot of Sara's on-device engine, knowledge pack, and sync state.
class SaraKbSyncStatus {
  const SaraKbSyncStatus({
    required this.engineMode,
    required this.installedPackVersion,
    required this.effectiveFyCoverage,
    required this.storageBytes,
    required this.wifiOnlyModelDownload,
    this.lastCheckedAt,
    this.lastError,
    this.isSyncing = false,
    this.progress,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.syncStage = 'idle',
    this.installedModelId,
  });

  static const String modeCoreInstantSearch = 'Core Instant Search';
  static const String modeNeuralActive = 'Neural NLU Active';

  final String engineMode;
  final int installedPackVersion;
  final String effectiveFyCoverage;
  final int storageBytes;
  final bool wifiOnlyModelDownload;
  final DateTime? lastCheckedAt;
  final String? lastError;
  final bool isSyncing;
  final double? progress;
  final int downloadedBytes;
  final int totalBytes;
  final String syncStage;
  final String? installedModelId;

  bool get isNeuralActive => engineMode == modeNeuralActive;

  SaraKbSyncStatus copyWith({
    String? engineMode,
    int? installedPackVersion,
    String? effectiveFyCoverage,
    int? storageBytes,
    bool? wifiOnlyModelDownload,
    DateTime? lastCheckedAt,
    String? lastError,
    bool clearLastError = false,
    bool? isSyncing,
    double? progress,
    bool clearProgress = false,
    int? downloadedBytes,
    int? totalBytes,
    String? syncStage,
    String? installedModelId,
    bool clearInstalledModelId = false,
  }) {
    return SaraKbSyncStatus(
      engineMode: engineMode ?? this.engineMode,
      installedPackVersion: installedPackVersion ?? this.installedPackVersion,
      effectiveFyCoverage: effectiveFyCoverage ?? this.effectiveFyCoverage,
      storageBytes: storageBytes ?? this.storageBytes,
      wifiOnlyModelDownload:
          wifiOnlyModelDownload ?? this.wifiOnlyModelDownload,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      isSyncing: isSyncing ?? this.isSyncing,
      progress: clearProgress ? null : (progress ?? this.progress),
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      syncStage: syncStage ?? this.syncStage,
      installedModelId: clearInstalledModelId
          ? null
          : (installedModelId ?? this.installedModelId),
    );
  }
}

/// Remote descriptor for a downloadable knowledge pack and optional neural model.
class SaraKbRemoteManifest {
  const SaraKbRemoteManifest({
    required this.packId,
    required this.version,
    required this.sha256,
    required this.packSizeBytes,
    required this.packUrl,
    this.effectiveFyCoverage = 'FY 2026-27',
    this.modelId,
    this.modelVersion,
    this.modelSizeBytes = 0,
    this.modelUrl,
    this.modelSha256,
    this.signatureBase64,
    this.modelSignatureBase64,
  });

  final String packId;
  final int version;
  final String sha256;
  final int packSizeBytes;
  final String packUrl;
  final String effectiveFyCoverage;
  final String? modelId;
  final int? modelVersion;
  final int modelSizeBytes;
  final String? modelUrl;
  final String? modelSha256;
  final String? signatureBase64;
  final String? modelSignatureBase64;

  bool get hasModelDownload =>
      modelUrl != null && modelUrl!.trim().isNotEmpty && modelSizeBytes > 0;
}

/// Response returned by [SaraKbManifestFetcher], supporting HTTP 304 ETag caching.
class SaraKbManifestFetchResult {
  const SaraKbManifestFetchResult.notModified({this.etag})
      : notModified = true,
        manifest = null;

  const SaraKbManifestFetchResult.updated({
    required SaraKbRemoteManifest this.manifest,
    this.etag,
  }) : notModified = false;

  final bool notModified;
  final String? etag;
  final SaraKbRemoteManifest? manifest;
}

/// High-level outcome of a [SaraKbSyncManager.checkForUpdates] run.
enum SaraKbSyncAction {
  notModified,
  upToDate,
  updated,
  blockedWifiGate,
  blockedStorageCap,
  failed,
}

/// Detailed result returned after a sync check completes.
class SaraKbSyncOutcome {
  const SaraKbSyncOutcome({
    required this.action,
    required this.status,
    this.packUpdated = false,
    this.modelUpdated = false,
    this.modelDeferredForWifi = false,
    this.errorMessage,
  });

  final SaraKbSyncAction action;
  final SaraKbSyncStatus status;
  final bool packUpdated;
  final bool modelUpdated;
  final bool modelDeferredForWifi;
  final String? errorMessage;
}

/// Exception thrown when an extracted model archive exceeds the 120 MB cap.
class SaraStorageCapExceededException implements Exception {
  const SaraStorageCapExceededException(this.message);
  final String message;

  @override
  String toString() => message;
}

typedef SaraKbManifestFetcher = Future<SaraKbManifestFetchResult> Function({
  String? ifNoneMatchEtag,
});
typedef SaraKbBytesFetcher = Future<Uint8List> Function(String url);
typedef SaraKbStreamingBytesFetcher = Future<Uint8List> Function(
  String url, {
  void Function(int downloadedBytes, int totalBytes)? onProgress,
});
typedef SaraKbModelInstaller = Future<void> Function(
  Uint8List modelBytes, {
  required String? expectedSha256,
});
typedef SaraKbWifiChecker = Future<bool> Function();
typedef SaraKbSignatureVerifier = bool Function(
  Uint8List payload,
  String? signatureBase64,
);

/// Coordinates ETag-aware delta KB syncs, SHA-256 + optional Ed25519 signature
/// verification, Wi-Fi gating for large neural model downloads, atomic zip
/// staging, and the 120 MB on-device storage cap.
class SaraKbSyncManager {
  SaraKbSyncManager({
    required this._database,
    this._embeddingRuntime,
    required this._fetchManifest,
    required this._fetchPackBytes,
    this._fetchModelBytes,
    this._fetchModelBytesStream,
    this._installModel,
    this._verifySignature,
    SaraKbWifiChecker? isUnmeteredWifi,
    bool wifiOnlyModelDownload = true,
    String initialFyCoverage = 'FY 2026-27',
    int initialModelBytes = 0,
    String? initialEtag,
    DateTime Function()? clock,
    String? modelInstallRootDir,
    bool Function(String dirPath)? validateInstalledModelDir,
    FutureOr<void> Function(String modelDir, String modelId)? onModelInstalled,
    bool Function()? isNeuralReady,
  })  : _isUnmeteredWifi = isUnmeteredWifi ?? _defaultUnmeteredWifi,
        _modelsRootDir = modelInstallRootDir,
        _validateInstalledModelDir = validateInstalledModelDir ??
            SaraOnnxNluRuntime.validateModelDirectory,
        _modelInstalledCallback = onModelInstalled,
        _neuralReadyChecker = isNeuralReady,
        _modelStorageBytes = initialModelBytes,
        _lastEtag = initialEtag ?? _database.getSyncPref(_prefLastEtag),
        _clock = clock ?? DateTime.now {
    if (_modelStorageBytes <= 0) {
      final persistedBytes =
          int.tryParse(_database.getSyncPref(prefInstalledModelBytes) ?? '');
      if (persistedBytes != null &&
          persistedBytes > 0 &&
          _hasLocalInstalledModel()) {
        _modelStorageBytes = persistedBytes;
      }
    }
    final persistedWifi = _database.getSyncPref(_prefWifiOnly);
    final effectiveWifi = persistedWifi == null
        ? wifiOnlyModelDownload
        : persistedWifi == 'true';
    final persistedCheckedRaw = _database.getSyncPref(_prefLastCheckedAt);
    final persistedChecked = persistedCheckedRaw == null
        ? null
        : DateTime.tryParse(persistedCheckedRaw);
    final initial = _readInitialDatabaseState(
      wifiOnlyModelDownload: effectiveWifi,
      defaultFyCoverage: initialFyCoverage,
      lastCheckedAt: persistedChecked,
    );
    _statusNotifier = ValueNotifier<SaraKbSyncStatus>(initial);
  }

  static const String _prefWifiOnly = 'wifi_only_model_download';
  static const String _prefLastEtag = 'last_etag';
  static const String _prefLastCheckedAt = 'last_checked_at';

  static const String prefInstalledModelId = 'installed_model_id';
  static const String prefInstalledModelVersion = 'installed_model_version';
  static const String prefInstalledModelSha256 = 'installed_model_sha256';
  static const String prefInstalledModelBytes = 'installed_model_bytes';
  static const String prefInstalledModelDir = 'installed_model_dir';

  /// Maximum combined local storage allowed for KB packs and optional model weights.
  static const int maxStorageBytes = 120 * 1024 * 1024;

  /// KB delta packs strictly below 2 MB may sync over normal cellular connectivity.
  static const int maxCellularDeltaPackBytes = 2 * 1024 * 1024;

  SaraKbDatabase _database;
  final SaraEmbeddingRuntime? _embeddingRuntime;
  final SaraKbManifestFetcher _fetchManifest;
  final SaraKbBytesFetcher _fetchPackBytes;
  final SaraKbBytesFetcher? _fetchModelBytes;
  final SaraKbStreamingBytesFetcher? _fetchModelBytesStream;
  final SaraKbModelInstaller? _installModel;
  final SaraKbSignatureVerifier? _verifySignature;
  final SaraKbWifiChecker _isUnmeteredWifi;
  final DateTime Function() _clock;
  String? _modelsRootDir;
  final bool Function(String dirPath) _validateInstalledModelDir;
  final FutureOr<void> Function(String modelDir, String modelId)?
      _modelInstalledCallback;
  final bool Function()? _neuralReadyChecker;

  late final ValueNotifier<SaraKbSyncStatus> _statusNotifier;
  int _modelStorageBytes;
  String? _lastEtag;
  bool? _pendingWifiOnlyOverride;

  static Future<bool> _defaultUnmeteredWifi() async => false;

  ValueListenable<SaraKbSyncStatus> get statusListenable => _statusNotifier;

  SaraKbSyncStatus get status => _statusNotifier.value;

  String? get lastEtag => _lastEtag;

  /// Rebinds storage from a pre-init temporary store to the opened persistent
  /// [database] and [modelInstallRootDir] without replacing [statusListenable].
  void rebindStorage({
    required SaraKbDatabase database,
    String? modelInstallRootDir,
  }) {
    _database = database;
    if (modelInstallRootDir != null && modelInstallRootDir.trim().isNotEmpty) {
      _modelsRootDir = modelInstallRootDir.trim();
    }
    if (_pendingWifiOnlyOverride != null) {
      _database.setSyncPref(
        _prefWifiOnly,
        _pendingWifiOnlyOverride! ? 'true' : 'false',
      );
      _pendingWifiOnlyOverride = null;
    }
    _lastEtag = _database.getSyncPref(_prefLastEtag);
    final persistedWifi = _database.getSyncPref(_prefWifiOnly);
    final persistedCheckedRaw = _database.getSyncPref(_prefLastCheckedAt);
    final persistedChecked = persistedCheckedRaw == null
        ? null
        : DateTime.tryParse(persistedCheckedRaw);
    final persistedBytes =
        int.tryParse(_database.getSyncPref(prefInstalledModelBytes) ?? '');
    if (persistedBytes != null &&
        persistedBytes > 0 &&
        _hasLocalInstalledModel()) {
      _modelStorageBytes = persistedBytes;
    } else if (!_hasLocalInstalledModel()) {
      _modelStorageBytes = 0;
    }
    final manifests = _database.getAppliedManifests();
    _statusNotifier.value = _statusNotifier.value.copyWith(
      engineMode: _resolveEngineMode(),
      installedPackVersion: _highestVersion(manifests),
      storageBytes: _sumManifestBytes(manifests) + _modelStorageBytes,
      wifiOnlyModelDownload: persistedWifi == null
          ? _statusNotifier.value.wifiOnlyModelDownload
          : persistedWifi == 'true',
      lastCheckedAt: persistedChecked ?? _statusNotifier.value.lastCheckedAt,
      installedModelId: _database.getSyncPref(prefInstalledModelId),
      clearInstalledModelId:
          _database.getSyncPref(prefInstalledModelId) == null,
    );
  }

  /// Updates and persists the Wi-Fi-only preference for large neural model downloads.
  void setWifiOnlyModelDownload(bool value) {
    _pendingWifiOnlyOverride = value;
    _database.setSyncPref(_prefWifiOnly, value ? 'true' : 'false');
    _statusNotifier.value = _statusNotifier.value.copyWith(
      wifiOnlyModelDownload: value,
    );
  }

  /// Recomputes engine readiness and installed pack metadata from local state.
  void refreshStatus() {
    final manifests = _database.getAppliedManifests();
    final version = _highestVersion(manifests);
    final dbBytes = _sumManifestBytes(manifests);
    if (!_hasLocalInstalledModel() && _installModel == null) {
      final persistedBytes =
          int.tryParse(_database.getSyncPref(prefInstalledModelBytes) ?? '');
      if (persistedBytes == null) {
        _modelStorageBytes = 0;
      }
    }
    _statusNotifier.value = _statusNotifier.value.copyWith(
      engineMode: _resolveEngineMode(),
      installedPackVersion: version,
      storageBytes: dbBytes + _modelStorageBytes,
      installedModelId: _database.getSyncPref(prefInstalledModelId),
      clearInstalledModelId: _database.getSyncPref(prefInstalledModelId) == null,
    );
  }

  /// Clears persisted installed-model metadata (for example after detecting a
  /// corrupt on-disk bundle during startup).
  void clearInstalledModelMetadata() {
    _database.deleteSyncPref(prefInstalledModelId);
    _database.deleteSyncPref(prefInstalledModelVersion);
    _database.deleteSyncPref(prefInstalledModelSha256);
    _database.deleteSyncPref(prefInstalledModelBytes);
    _database.deleteSyncPref(prefInstalledModelDir);
    _modelStorageBytes = 0;
    refreshStatus();
  }

  /// Downloads [url] with live byte-chunk progress notifications.
  static Future<Uint8List> streamHttpBytes(
    String url, {
    void Function(int downloadedBytes, int totalBytes)? onProgress,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(url));
      final streamed = await client.send(request).timeout(timeout);
      if (streamed.statusCode != 200) {
        throw StateError('Download HTTP ${streamed.statusCode} for $url');
      }
      final total = streamed.contentLength ?? 0;
      final builder = BytesBuilder(copy: false);
      var downloaded = 0;
      onProgress?.call(0, total);
      await for (final chunk in streamed.stream.timeout(timeout)) {
        builder.add(chunk);
        downloaded += chunk.length;
        onProgress?.call(downloaded, total);
      }
      return builder.takeBytes();
    } finally {
      client.close();
    }
  }

  /// Verifies [zipBytes] SHA-256, checks the extracted-size 120 MB cap against
  /// [currentDbBytes], validates all 4 required bundle files, stages into a
  /// temporary directory, and atomically swaps into `[modelsRootDir]/[modelId]`.
  static ({String modelDir, int extractedBytes, String sha256Hex})
      installModelZipAtomically({
    required Uint8List zipBytes,
    required String modelsRootDir,
    required String modelId,
    required int currentDbBytes,
    String? expectedSha256,
  }) {
    if (kIsWeb) {
      throw UnsupportedError('Atomic directory install is unavailable on Web.');
    }

    final actualSha = sha256.convert(zipBytes).toString().toLowerCase();
    final cleanExpected = expectedSha256?.trim().toLowerCase();
    if (cleanExpected != null &&
        cleanExpected.isNotEmpty &&
        actualSha != cleanExpected) {
      throw FormatException(
        'Neural model SHA-256 mismatch: expected $cleanExpected, got $actualSha.',
      );
    }

    final archive = ZipDecoder().decodeBytes(zipBytes);
    final extractedFiles = <String, Uint8List>{};
    var totalExtractedBytes = 0;

    for (final entry in archive) {
      if (!entry.isFile) continue;
      final rawName = entry.name.replaceAll('\\', '/');
      if (rawName.contains('..')) {
        throw FormatException('Unsafe path traversal in model archive: $rawName');
      }
      final baseName = rawName.split('/').where((s) => s.isNotEmpty).lastOrNull;
      if (baseName == null ||
          !SaraOnnxNluRuntime.requiredBundleFiles.contains(baseName)) {
        continue;
      }
      final data = Uint8List.fromList(entry.content as List<int>);
      if (data.isEmpty) {
        throw FormatException('Empty file in model archive: $baseName');
      }
      extractedFiles[baseName] = data;
      totalExtractedBytes += data.length;
    }

    for (final requiredName in SaraOnnxNluRuntime.requiredBundleFiles) {
      if (!extractedFiles.containsKey(requiredName)) {
        throw FormatException(
          'Model archive missing required file: $requiredName',
        );
      }
    }

    if (currentDbBytes + totalExtractedBytes > maxStorageBytes) {
      throw SaraStorageCapExceededException(
        'Extracted neural model (${_formatMb(totalExtractedBytes)}) exceeds '
        'the 120 MB on-device storage limit.',
      );
    }

    // Validate vocab, labels, and manifest JSON before writing to disk.
    final vocabMap = SaraWordPieceTokenizer.parseVocab(
      utf8.decode(extractedFiles['vocab.txt']!),
    );
    if (!vocabMap.containsKey('[PAD]') ||
        !vocabMap.containsKey('[UNK]') ||
        !vocabMap.containsKey('[CLS]') ||
        !vocabMap.containsKey('[SEP]')) {
      throw const FormatException(
        'Model vocab.txt is missing required special tokens.',
      );
    }
    final labelsDecoded =
        jsonDecode(utf8.decode(extractedFiles['intent_labels.json']!));
    if (labelsDecoded is! List || labelsDecoded.isEmpty) {
      throw const FormatException('Model intent_labels.json is invalid.');
    }
    final manifestDecoded =
        jsonDecode(utf8.decode(extractedFiles['model_manifest.json']!));
    if (manifestDecoded is! Map) {
      throw const FormatException('Model model_manifest.json is invalid.');
    }

    final sep = Platform.pathSeparator;
    final rootDir = Directory(modelsRootDir);
    if (!rootDir.existsSync()) {
      rootDir.createSync(recursive: true);
    }

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final stagingDir = Directory('$modelsRootDir$sep.staging_$stamp');
    final targetPath = '$modelsRootDir$sep$modelId';
    final targetDir = Directory(targetPath);
    final backupDir = Directory('$modelsRootDir$sep.backup_$stamp');

    stagingDir.createSync(recursive: true);
    try {
      for (final entry in extractedFiles.entries) {
        File('${stagingDir.path}$sep${entry.key}')
            .writeAsBytesSync(entry.value, flush: true);
      }

      if (targetDir.existsSync()) {
        targetDir.renameSync(backupDir.path);
      }
      try {
        stagingDir.renameSync(targetPath);
      } catch (_) {
        if (backupDir.existsSync() && !targetDir.existsSync()) {
          backupDir.renameSync(targetPath);
        }
        rethrow;
      }

      if (backupDir.existsSync()) {
        backupDir.deleteSync(recursive: true);
      }
    } catch (_) {
      if (stagingDir.existsSync()) {
        stagingDir.deleteSync(recursive: true);
      }
      rethrow;
    }

    return (
      modelDir: targetPath,
      extractedBytes: totalExtractedBytes,
      sha256Hex: actualSha,
    );
  }

  /// Checks for manifest updates with `If-None-Match` (bypassing ETag 304 when
  /// [includeModelDownload] is true and no local model is installed yet),
  /// downloads eligible packs/models within the 120 MB cap and Wi-Fi gate,
  /// verifies SHA-256, and atomically commits KB packs and neural bundles.
  Future<SaraKbSyncOutcome> checkForUpdates({
    bool includeModelDownload = false,
  }) async {
    if (_statusNotifier.value.isSyncing) {
      return SaraKbSyncOutcome(
        action: SaraKbSyncAction.upToDate,
        status: _statusNotifier.value,
      );
    }

    _statusNotifier.value = _statusNotifier.value.copyWith(
      isSyncing: true,
      syncStage: 'checking',
      clearProgress: true,
      downloadedBytes: 0,
      totalBytes: 0,
      clearLastError: true,
    );

    final checkedAt = _clock();
    try {
      final hasLocalModel = _hasLocalInstalledModel();
      final effectiveIfNoneMatch =
          (includeModelDownload && !hasLocalModel) ? null : _lastEtag;

      final fetchResult =
          await _fetchManifest(ifNoneMatchEtag: effectiveIfNoneMatch);
      _database.setSyncPref(
        _prefLastCheckedAt,
        checkedAt.toUtc().toIso8601String(),
      );
      if (fetchResult.notModified) {
        _statusNotifier.value = _statusNotifier.value.copyWith(
          engineMode: _resolveEngineMode(),
          lastCheckedAt: checkedAt,
          clearLastError: true,
          isSyncing: false,
          syncStage: 'upToDate',
          clearProgress: true,
          downloadedBytes: 0,
          totalBytes: 0,
        );
        return SaraKbSyncOutcome(
          action: SaraKbSyncAction.notModified,
          status: _statusNotifier.value,
        );
      }

      final manifest = fetchResult.manifest;
      if (manifest == null) {
        return _fail(
          checkedAt,
          'Manifest response was missing payload metadata.',
        );
      }

      final manifests = _database.getAppliedManifests();
      final currentPackBytes = _bytesExcludingPack(manifests, manifest.packId);
      final existingSamePack = manifests
          .where((m) => m.packId == manifest.packId)
          .firstOrNull;
      final needsPackUpdate = existingSamePack == null ||
          manifest.version > existingSamePack.version ||
          manifest.sha256.toLowerCase() != existingSamePack.sha256.toLowerCase();

      final wantsModelDownload =
          includeModelDownload &&
          manifest.hasModelDownload &&
          (!kIsWeb || _installModel != null);
      final installedSha =
          _database.getSyncPref(prefInstalledModelSha256)?.trim().toLowerCase();
      final targetSha = manifest.modelSha256?.trim().toLowerCase();
      final modelAlreadyInstalled = hasLocalModel &&
          targetSha != null &&
          targetSha.isNotEmpty &&
          installedSha == targetSha;
      final needsModelDownload = wantsModelDownload && !modelAlreadyInstalled;

      var modelDeferredForWifi = false;
      var onWifi = false;
      if (_statusNotifier.value.wifiOnlyModelDownload &&
          (needsModelDownload ||
              (needsPackUpdate &&
                  manifest.packSizeBytes >= maxCellularDeltaPackBytes))) {
        onWifi = await _isUnmeteredWifi();
      }

      if (needsPackUpdate &&
          manifest.packSizeBytes >= maxCellularDeltaPackBytes &&
          _statusNotifier.value.wifiOnlyModelDownload &&
          !onWifi) {
        return _blockedWifiGate(
          checkedAt,
          'Large update (${_formatMb(manifest.packSizeBytes)}) requires Wi-Fi.',
        );
      }

      // Check 120 MB cap before fetching pack bytes.
      final projectedPackTotal =
          currentPackBytes + _modelStorageBytes + manifest.packSizeBytes;
      if (needsPackUpdate && projectedPackTotal > maxStorageBytes) {
        return _blockedStorageCap(
          checkedAt,
          'Knowledge pack exceeds the 120 MB on-device storage limit.',
        );
      }

      var packUpdated = false;
      if (needsPackUpdate) {
        _statusNotifier.value = _statusNotifier.value.copyWith(
          syncStage: 'downloadingPack',
          downloadedBytes: 0,
          totalBytes: manifest.packSizeBytes,
          progress: manifest.packSizeBytes > 0 ? 0.0 : null,
        );
        final packBytes = await _fetchPackBytes(manifest.packUrl);
        final actualTotal =
            currentPackBytes + _modelStorageBytes + packBytes.length;
        if (actualTotal > maxStorageBytes) {
          return _blockedStorageCap(
            checkedAt,
            'Downloaded knowledge pack exceeds the 120 MB storage limit.',
          );
        }
        _statusNotifier.value = _statusNotifier.value.copyWith(
          syncStage: 'verifying',
          downloadedBytes: packBytes.length,
          totalBytes: packBytes.length,
          progress: 1.0,
        );
        if (_verifySignature != null &&
            !_verifySignature(packBytes, manifest.signatureBase64)) {
          return _fail(
            checkedAt,
            'Knowledge pack cryptographic signature verification failed.',
          );
        }

        _statusNotifier.value = _statusNotifier.value.copyWith(
          syncStage: 'installing',
        );
        _database.applyPackBytes(
          packBytes,
          expectedSha256: manifest.sha256,
        );
        packUpdated = true;
      }

      var modelUpdated = false;
      if (needsModelDownload) {
        final modelBlockedByWifi =
            _statusNotifier.value.wifiOnlyModelDownload && !onWifi;
        if (modelBlockedByWifi) {
          modelDeferredForWifi = true;
        } else {
          final currentDbBytes =
              _sumManifestBytes(_database.getAppliedManifests());
          if (currentDbBytes + manifest.modelSizeBytes > maxStorageBytes) {
            return _blockedStorageCap(
              checkedAt,
              'Neural model exceeds the 120 MB on-device storage limit.',
            );
          }
          if (_fetchModelBytesStream != null || _fetchModelBytes != null) {
            _statusNotifier.value = _statusNotifier.value.copyWith(
              syncStage: 'downloadingModel',
              downloadedBytes: 0,
              totalBytes: manifest.modelSizeBytes,
              progress: manifest.modelSizeBytes > 0 ? 0.0 : null,
            );

            final Uint8List modelBytes;
            if (_fetchModelBytesStream != null) {
              modelBytes = await _fetchModelBytesStream(
                manifest.modelUrl!,
                onProgress: (downloaded, total) {
                  final effectiveTotal =
                      total > 0 ? total : manifest.modelSizeBytes;
                  final ratio = effectiveTotal > 0
                      ? (downloaded / effectiveTotal).clamp(0.0, 1.0)
                      : null;
                  _statusNotifier.value = _statusNotifier.value.copyWith(
                    syncStage: 'downloadingModel',
                    downloadedBytes: downloaded,
                    totalBytes: effectiveTotal,
                    progress: ratio,
                  );
                },
              );
            } else {
              modelBytes = await _fetchModelBytes!(manifest.modelUrl!);
            }

            if (currentDbBytes + modelBytes.length > maxStorageBytes) {
              return _blockedStorageCap(
                checkedAt,
                'Downloaded neural model exceeds the 120 MB storage limit.',
              );
            }

            _statusNotifier.value = _statusNotifier.value.copyWith(
              syncStage: 'verifying',
              downloadedBytes: modelBytes.length,
              totalBytes: modelBytes.length,
              progress: 1.0,
            );

            if (_verifySignature != null &&
                manifest.modelSignatureBase64 != null &&
                !_verifySignature(modelBytes, manifest.modelSignatureBase64)) {
              return _fail(
                checkedAt,
                'Neural model cryptographic signature verification failed.',
              );
            }

            _statusNotifier.value = _statusNotifier.value.copyWith(
              syncStage: 'installing',
            );

            final resolvedModelId = (manifest.modelId ??
                    SaraOnDeviceEmbeddingAdapter.defaultEncoderVersion)
                .trim();
            final resolvedModelVersion = manifest.modelVersion ?? 1;

            final modelsRootDir = _modelsRootDir;
            if (_installModel != null) {
              await _installModel(
                modelBytes,
                expectedSha256: manifest.modelSha256,
              );
              _modelStorageBytes = modelBytes.length;
              _persistInstalledModelPrefs(
                modelId: resolvedModelId,
                modelVersion: resolvedModelVersion,
                sha256Hex: manifest.modelSha256 ??
                    sha256.convert(modelBytes).toString().toLowerCase(),
                storageBytes: _modelStorageBytes,
              );
            } else if (modelsRootDir != null && !kIsWeb) {
              final installed = installModelZipAtomically(
                zipBytes: modelBytes,
                modelsRootDir: modelsRootDir,
                modelId: resolvedModelId,
                currentDbBytes: currentDbBytes,
                expectedSha256: manifest.modelSha256,
              );
              _modelStorageBytes = installed.extractedBytes;
              _persistInstalledModelPrefs(
                modelId: resolvedModelId,
                modelVersion: resolvedModelVersion,
                sha256Hex: installed.sha256Hex,
                storageBytes: installed.extractedBytes,
                modelDir: installed.modelDir,
              );
              if (_modelInstalledCallback != null) {
                await _modelInstalledCallback(installed.modelDir, resolvedModelId);
              }
            } else {
              _modelStorageBytes = modelBytes.length;
              _persistInstalledModelPrefs(
                modelId: resolvedModelId,
                modelVersion: resolvedModelVersion,
                sha256Hex: manifest.modelSha256 ??
                    sha256.convert(modelBytes).toString().toLowerCase(),
                storageBytes: _modelStorageBytes,
              );
            }
            modelUpdated = true;
          }
        }
      }

      if (fetchResult.etag != null) {
        _lastEtag = fetchResult.etag;
        _database.setSyncPref(_prefLastEtag, fetchResult.etag!);
      }

      final updatedManifests = _database.getAppliedManifests();
      final nextStorage =
          _sumManifestBytes(updatedManifests) + _modelStorageBytes;
      final nextVersion = _highestVersion(updatedManifests);

      final action = (packUpdated || modelUpdated)
          ? SaraKbSyncAction.updated
          : (modelDeferredForWifi
              ? SaraKbSyncAction.blockedWifiGate
              : SaraKbSyncAction.upToDate);

      final deferralNote = modelDeferredForWifi
          ? 'Large neural model download is paused until connected to Wi-Fi.'
          : null;

      _statusNotifier.value = _statusNotifier.value.copyWith(
        engineMode: _resolveEngineMode(),
        installedPackVersion: nextVersion,
        effectiveFyCoverage: manifest.effectiveFyCoverage,
        storageBytes: nextStorage,
        lastCheckedAt: checkedAt,
        lastError: deferralNote,
        clearLastError: deferralNote == null,
        isSyncing: false,
        syncStage: modelDeferredForWifi ? 'deferredWifi' : 'upToDate',
        clearProgress: true,
        downloadedBytes: 0,
        totalBytes: 0,
        installedModelId: _database.getSyncPref(prefInstalledModelId),
      );

      return SaraKbSyncOutcome(
        action: action,
        status: _statusNotifier.value,
        packUpdated: packUpdated,
        modelUpdated: modelUpdated,
        modelDeferredForWifi: modelDeferredForWifi,
        errorMessage: deferralNote,
      );
    } on SaraStorageCapExceededException catch (error) {
      return _blockedStorageCap(checkedAt, error.message);
    } catch (error) {
      return _fail(checkedAt, error.toString());
    }
  }

  void dispose() {
    _statusNotifier.dispose();
  }

  bool _hasLocalInstalledModel() {
    final installedSha =
        _database.getSyncPref(prefInstalledModelSha256)?.trim() ?? '';
    if (installedSha.isEmpty) return false;
    final installedDir =
        _database.getSyncPref(prefInstalledModelDir)?.trim() ?? '';
    if (installedDir.isNotEmpty && !kIsWeb) {
      return _validateInstalledModelDir(installedDir);
    }
    return true;
  }

  void _persistInstalledModelPrefs({
    required String modelId,
    required int modelVersion,
    required String sha256Hex,
    required int storageBytes,
    String? modelDir,
  }) {
    _database.setSyncPref(prefInstalledModelId, modelId);
    _database.setSyncPref(prefInstalledModelVersion, '$modelVersion');
    _database.setSyncPref(prefInstalledModelSha256, sha256Hex.toLowerCase());
    _database.setSyncPref(prefInstalledModelBytes, '$storageBytes');
    if (modelDir != null) {
      _database.setSyncPref(prefInstalledModelDir, modelDir);
    }
  }

  SaraKbSyncStatus _readInitialDatabaseState({
    required bool wifiOnlyModelDownload,
    required String defaultFyCoverage,
    DateTime? lastCheckedAt,
  }) {
    final manifests = _database.getAppliedManifests();
    return SaraKbSyncStatus(
      engineMode: _resolveEngineMode(),
      installedPackVersion: _highestVersion(manifests),
      effectiveFyCoverage: defaultFyCoverage,
      storageBytes: _sumManifestBytes(manifests) + _modelStorageBytes,
      wifiOnlyModelDownload: wifiOnlyModelDownload,
      lastCheckedAt: lastCheckedAt,
      installedModelId: _database.getSyncPref(prefInstalledModelId),
    );
  }

  String _resolveEngineMode() {
    final ready =
        _neuralReadyChecker?.call() ?? _embeddingRuntime?.isReady ?? false;
    return ready
        ? SaraKbSyncStatus.modeNeuralActive
        : SaraKbSyncStatus.modeCoreInstantSearch;
  }

  SaraKbSyncOutcome _blockedWifiGate(DateTime checkedAt, String message) {
    _statusNotifier.value = _statusNotifier.value.copyWith(
      engineMode: _resolveEngineMode(),
      lastCheckedAt: checkedAt,
      lastError: message,
      isSyncing: false,
      syncStage: 'deferredWifi',
      clearProgress: true,
      downloadedBytes: 0,
      totalBytes: 0,
    );
    return SaraKbSyncOutcome(
      action: SaraKbSyncAction.blockedWifiGate,
      status: _statusNotifier.value,
      modelDeferredForWifi: true,
      errorMessage: message,
    );
  }

  SaraKbSyncOutcome _blockedStorageCap(DateTime checkedAt, String message) {
    _statusNotifier.value = _statusNotifier.value.copyWith(
      engineMode: _resolveEngineMode(),
      lastCheckedAt: checkedAt,
      lastError: message,
      isSyncing: false,
      syncStage: 'failed',
      clearProgress: true,
      downloadedBytes: 0,
      totalBytes: 0,
    );
    return SaraKbSyncOutcome(
      action: SaraKbSyncAction.blockedStorageCap,
      status: _statusNotifier.value,
      errorMessage: message,
    );
  }

  SaraKbSyncOutcome _fail(DateTime checkedAt, String message) {
    _statusNotifier.value = _statusNotifier.value.copyWith(
      engineMode: _resolveEngineMode(),
      lastCheckedAt: checkedAt,
      lastError: message,
      isSyncing: false,
      syncStage: 'failed',
      clearProgress: true,
      downloadedBytes: 0,
      totalBytes: 0,
    );
    return SaraKbSyncOutcome(
      action: SaraKbSyncAction.failed,
      status: _statusNotifier.value,
      errorMessage: message,
    );
  }

  static int _highestVersion(List<dynamic> manifests) {
    var highest = 0;
    for (final item in manifests) {
      final version = item.version as int;
      if (version > highest) highest = version;
    }
    return highest;
  }

  static int _sumManifestBytes(List<dynamic> manifests) {
    var total = 0;
    for (final item in manifests) {
      total += (item.storageBytes as int?) ?? 0;
    }
    return total;
  }

  static int _bytesExcludingPack(List<dynamic> manifests, String packId) {
    var total = 0;
    for (final item in manifests) {
      if (item.packId == packId) continue;
      total += (item.storageBytes as int?) ?? 0;
    }
    return total;
  }

  static String _formatMb(int bytes) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
