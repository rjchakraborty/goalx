import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:universal_io/io.dart';

import 'sara_embedding_runtime.dart';

/// Callback signature used for unit-testing [SaraOnnxNluRuntime] inference
/// without requiring native ONNX Runtime shared libraries.
typedef SaraOnnxInferenceRunner = Future<({
  List<double> embedding,
  List<double> intentLogits,
})?> Function(List<int> inputIds, List<int> attentionMask);

/// ONNX Runtime NLU implementation for GoalX's dual-head `goalx-sara-nlu-v1`
/// model (2-input `input_ids` + `attention_mask` -> `embedding` + `intent_logits`).
class SaraOnnxNluRuntime implements SaraNluRuntime {
  SaraOnnxNluRuntime._({
    required Map<String, int> vocab,
    required List<String> intentLabels,
    required this.encoderVersion,
    required this.dim,
    required this.maxSeqLen,
    OrtSession? session,
    SaraOnnxInferenceRunner? runner,
    Future<void> Function()? onDispose,
    this.modelDir,
  })  : _intentLabels = List<String>.unmodifiable(intentLabels),
        _tokenizer = SaraWordPieceTokenizer(vocab: vocab),
        _ortSession = session,
        _customRunner = runner,
        _disposeCallback = onDispose;

  /// Creates a runtime backed by an injectable inference callback (primarily
  /// for headless Dart tests and controlled simulations).
  factory SaraOnnxNluRuntime.fromRunner({
    required SaraOnnxInferenceRunner runner,
    required Map<String, int> vocab,
    required List<String> intentLabels,
    String encoderVersion = SaraOnDeviceEmbeddingAdapter.defaultEncoderVersion,
    int dim = SaraOnDeviceEmbeddingAdapter.defaultDim,
    int maxSeqLen = defaultMaxSeqLen,
    Future<void> Function()? onDispose,
  }) {
    if (intentLabels.isEmpty) {
      throw ArgumentError.value(
        intentLabels,
        'intentLabels',
        'Intent labels must not be empty.',
      );
    }
    if (dim <= 0) {
      throw ArgumentError.value(dim, 'dim', 'Embedding dim must be positive.');
    }
    return SaraOnnxNluRuntime._(
      vocab: Map<String, int>.unmodifiable(vocab),
      intentLabels: intentLabels,
      encoderVersion: encoderVersion,
      dim: dim,
      maxSeqLen: maxSeqLen,
      runner: runner,
      onDispose: onDispose,
    );
  }

  static const int defaultMaxSeqLen = 128;

  /// Required files inside a valid `goalx-sara-nlu-v1` model directory.
  static const List<String> requiredBundleFiles = <String>[
    'model_int8.onnx',
    'vocab.txt',
    'intent_labels.json',
    'model_manifest.json',
  ];

  final List<String> _intentLabels;
  final SaraWordPieceTokenizer _tokenizer;
  final OrtSession? _ortSession;
  final SaraOnnxInferenceRunner? _customRunner;
  final Future<void> Function()? _disposeCallback;

  /// Directory from which this model bundle was loaded, if any.
  final String? modelDir;

  @override
  final String encoderVersion;

  @override
  final int dim;

  /// Maximum sequence length accepted by the exported ONNX graph.
  final int maxSeqLen;

  bool _disposed = false;
  Future<void> _inferenceChain = Future<void>.value();

  @override
  bool get isReady => !_disposed && (_ortSession != null || _customRunner != null);

  /// Ordered canonical intent labels matching `intent_logits` indices.
  List<String> get intentLabels => _intentLabels;

  /// Pure-Dart WordPiece tokenizer initialized with the model's `vocab.txt`.
  SaraWordPieceTokenizer get tokenizer => _tokenizer;

  /// Checks synchronously whether [dirPath] contains all non-empty, parseable
  /// required bundle files for `goalx-sara-nlu-v1`.
  static bool validateModelDirectory(String dirPath) {
    if (kIsWeb) return false;
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return false;
    try {
      for (final fileName in requiredBundleFiles) {
        final f = File('${dir.path}${Platform.pathSeparator}$fileName');
        if (!f.existsSync() || f.lengthSync() <= 0) {
          return false;
        }
      }
      final vocabText =
          File('${dir.path}${Platform.pathSeparator}vocab.txt').readAsStringSync();
      final vocab = SaraWordPieceTokenizer.parseVocab(vocabText);
      if (!vocab.containsKey('[PAD]') ||
          !vocab.containsKey('[UNK]') ||
          !vocab.containsKey('[CLS]') ||
          !vocab.containsKey('[SEP]')) {
        return false;
      }
      final labelsRaw = jsonDecode(
        File('${dir.path}${Platform.pathSeparator}intent_labels.json')
            .readAsStringSync(),
      );
      if (labelsRaw is! List || labelsRaw.isEmpty) {
        return false;
      }
      final manifestRaw = jsonDecode(
        File('${dir.path}${Platform.pathSeparator}model_manifest.json')
            .readAsStringSync(),
      );
      if (manifestRaw is! Map) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Deletes [dirPath] safely if it exists (no-op on Web).
  static void purgeDirectory(String dirPath) {
    if (kIsWeb) return;
    try {
      final dir = Directory(dirPath);
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    } catch (_) {
      // Best-effort cleanup of corrupt model directories.
    }
  }

  /// Loads `model_int8.onnx`, `vocab.txt`, `intent_labels.json`, and
  /// `model_manifest.json` from [modelDir] and creates an ONNX Runtime session.
  static Future<SaraOnnxNluRuntime> loadFromDirectory(
    String modelDir, {
    OnnxRuntime? onnxRuntime,
    String? expectedModelId,
  }) async {
    if (kIsWeb) {
      throw UnsupportedError(
        'Directory-backed ONNX model loading is unavailable on Web.',
      );
    }

    final dir = Directory(modelDir);
    if (!dir.existsSync()) {
      throw FileSystemException('Model directory does not exist', modelDir);
    }

    final sep = Platform.pathSeparator;
    final modelFile = File('$modelDir${sep}model_int8.onnx');
    final vocabFile = File('$modelDir${sep}vocab.txt');
    final labelsFile = File('$modelDir${sep}intent_labels.json');
    final manifestFile = File('$modelDir${sep}model_manifest.json');

    for (final file in [modelFile, vocabFile, labelsFile, manifestFile]) {
      if (!file.existsSync() || file.lengthSync() <= 0) {
        throw FormatException(
          'Missing or empty model bundle file: ${file.path}',
        );
      }
    }

    final manifestDecoded = jsonDecode(await manifestFile.readAsString());
    if (manifestDecoded is! Map) {
      throw const FormatException('model_manifest.json must be a JSON object.');
    }
    final manifest = Map<String, dynamic>.from(manifestDecoded);
    final modelId = (manifest['modelId'] ??
            SaraOnDeviceEmbeddingAdapter.defaultEncoderVersion)
        .toString()
        .trim();
    if (expectedModelId != null &&
        expectedModelId.isNotEmpty &&
        modelId != expectedModelId) {
      throw FormatException(
        'Model ID mismatch: expected $expectedModelId, got $modelId.',
      );
    }

    final dim = (manifest['dim'] as num?)?.toInt() ??
        SaraOnDeviceEmbeddingAdapter.defaultDim;
    final maxSeqLen =
        (manifest['maxSeqLen'] as num?)?.toInt() ?? defaultMaxSeqLen;
    if (dim <= 0 || maxSeqLen < 2) {
      throw FormatException(
        'Invalid model_manifest dimensions: dim=$dim, maxSeqLen=$maxSeqLen.',
      );
    }

    final vocab = SaraWordPieceTokenizer.parseVocab(
      await vocabFile.readAsString(),
    );
    if (!vocab.containsKey('[PAD]') ||
        !vocab.containsKey('[UNK]') ||
        !vocab.containsKey('[CLS]') ||
        !vocab.containsKey('[SEP]')) {
      throw const FormatException(
        'vocab.txt is missing required special tokens.',
      );
    }

    final labelsDecoded = jsonDecode(await labelsFile.readAsString());
    if (labelsDecoded is! List || labelsDecoded.isEmpty) {
      throw const FormatException(
        'intent_labels.json must be a non-empty JSON array.',
      );
    }
    final intentLabels =
        labelsDecoded.map((e) => e.toString()).toList(growable: false);

    final runtime = onnxRuntime ?? OnnxRuntime();
    final session = await runtime.createSession(modelFile.path);
    try {
      if (session.inputNames.isNotEmpty &&
          (!session.inputNames.contains('input_ids') ||
              !session.inputNames.contains('attention_mask'))) {
        throw FormatException(
          'Unexpected ONNX input names: ${session.inputNames}',
        );
      }
      if (session.outputNames.isNotEmpty &&
          (!session.outputNames.contains('embedding') ||
              !session.outputNames.contains('intent_logits'))) {
        throw FormatException(
          'Unexpected ONNX output names: ${session.outputNames}',
        );
      }
    } catch (_) {
      await session.close();
      rethrow;
    }

    return SaraOnnxNluRuntime._(
      vocab: Map<String, int>.unmodifiable(vocab),
      intentLabels: intentLabels,
      encoderVersion: modelId,
      dim: dim,
      maxSeqLen: maxSeqLen,
      session: session,
      modelDir: modelDir,
    );
  }

  @override
  Future<SaraNluResult?> analyzeQuery(String text) {
    if (!isReady) return Future<SaraNluResult?>.value(null);
    final next = _inferenceChain.then((_) => _runAnalyze(text));
    _inferenceChain = next.then((_) {}, onError: (_) {});
    return next;
  }

  @override
  Future<List<double>?> embedQuery(String text) async {
    final result = await analyzeQuery(text);
    return result?.embedding;
  }

  Future<SaraNluResult?> _runAnalyze(String text) async {
    if (!isReady) return null;
    final encoded = _tokenizer.encodeForModel(
      text,
      maxSeqLen: maxSeqLen,
      padToMax: false,
    );
    if (encoded.tokens.isEmpty) return null;

    List<double>? rawEmbedding;
    List<double>? rawLogits;

    final customRunner = _customRunner;
    if (customRunner != null) {
      final out = await customRunner(encoded.inputIds, encoded.attentionMask);
      if (out == null) return null;
      rawEmbedding = out.embedding;
      rawLogits = out.intentLogits;
    } else {
      final session = _ortSession;
      if (session == null || _disposed || kIsWeb) return null;
      OrtValue? idsTensor;
      OrtValue? maskTensor;
      Map<String, OrtValue>? outputs;
      try {
        final seqLen = encoded.inputIds.length;
        idsTensor = await OrtValue.fromList(
          Int64List.fromList(encoded.inputIds),
          <int>[1, seqLen],
        );
        maskTensor = await OrtValue.fromList(
          Int64List.fromList(encoded.attentionMask),
          <int>[1, seqLen],
        );
        outputs = await session.run(<String, OrtValue>{
          'input_ids': idsTensor,
          'attention_mask': maskTensor,
        });
        final embVal = outputs['embedding'];
        final logitsVal = outputs['intent_logits'];
        if (embVal == null || logitsVal == null) {
          return null;
        }
        final embFlat = await embVal.asFlattenedList();
        final logitsFlat = await logitsVal.asFlattenedList();
        rawEmbedding = embFlat
            .map((e) => (e as num).toDouble())
            .toList(growable: false);
        rawLogits = logitsFlat
            .map((e) => (e as num).toDouble())
            .toList(growable: false);
      } finally {
        if (outputs != null) {
          for (final v in outputs.values) {
            await v.dispose();
          }
        }
        if (idsTensor != null) {
          await idsTensor.dispose();
        }
        if (maskTensor != null) {
          await maskTensor.dispose();
        }
      }
    }

    final normalizedEmb = _validateAndNormalizeEmbedding(rawEmbedding);
    if (normalizedEmb == null) return null;
    if (rawLogits.length != _intentLabels.length) return null;
    for (final v in rawLogits) {
      if (!v.isFinite) return null;
    }

    final probs = _softmax(rawLogits);
    final scores = <String, double>{};
    var bestIdx = 0;
    var bestScore = probs[0];
    for (var i = 0; i < _intentLabels.length; i++) {
      scores[_intentLabels[i]] = probs[i];
      if (probs[i] > bestScore) {
        bestScore = probs[i];
        bestIdx = i;
      }
    }

    return SaraNluResult(
      embedding: normalizedEmb,
      topIntent: _intentLabels[bestIdx],
      topConfidence: bestScore,
      intentScores: Map<String, double>.unmodifiable(scores),
    );
  }

  List<double>? _validateAndNormalizeEmbedding(List<double> raw) {
    if (raw.length != dim) return null;
    var normSq = 0.0;
    for (final v in raw) {
      if (!v.isFinite) return null;
      normSq += v * v;
    }
    if (normSq <= 0.0) return null;
    final norm = math.sqrt(normSq);
    if (!norm.isFinite || norm <= 0.0) return null;
    if ((norm - 1.0).abs() <= 1e-4) {
      return List<double>.unmodifiable(raw);
    }
    return List<double>.unmodifiable(
      raw.map((v) => v / norm).toList(growable: false),
    );
  }

  /// Numerically stable softmax over classification logits.
  static List<double> _softmax(List<double> logits) {
    var maxLogit = logits[0];
    for (var i = 1; i < logits.length; i++) {
      if (logits[i] > maxLogit) maxLogit = logits[i];
    }
    final exps = List<double>.filled(logits.length, 0.0);
    var sum = 0.0;
    for (var i = 0; i < logits.length; i++) {
      final e = math.exp(logits[i] - maxLogit);
      exps[i] = e;
      sum += e;
    }
    if (sum <= 0.0 || !sum.isFinite) {
      final uniform = 1.0 / logits.length;
      return List<double>.filled(logits.length, uniform);
    }
    for (var i = 0; i < exps.length; i++) {
      exps[i] = exps[i] / sum;
    }
    return exps;
  }

  /// Releases the underlying ONNX Runtime session and prevents further inference.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _inferenceChain;
    if (_ortSession != null) {
      await _ortSession.close();
    }
    if (_disposeCallback != null) {
      await _disposeCallback();
    }
  }
}
