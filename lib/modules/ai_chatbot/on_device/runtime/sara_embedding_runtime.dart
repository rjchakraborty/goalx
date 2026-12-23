import 'dart:math' as math;
import 'dart:typed_data';

/// Structured output from an on-device dual-head NLU encoder (embedding + intent logits).
class SaraNluResult {
  const SaraNluResult({
    required this.embedding,
    required this.topIntent,
    required this.topConfidence,
    required this.intentScores,
  });

  final List<double> embedding;
  final String topIntent;
  final double topConfidence;
  final Map<String, double> intentScores;
}

/// Abstract interface for on-device text embedding generation.
abstract interface class SaraEmbeddingRuntime {
  /// Whether the underlying model weights and runner are initialized.
  bool get isReady;

  /// Identifier of the active embedding encoder (e.g. `goalx-sara-nlu-v1`).
  String get encoderVersion;

  /// Output vector dimensionality expected by the KB vector index.
  int get dim;

  /// Generates a dense embedding vector for [text], or returns `null` when
  /// running in Day-0 lexical/graph-only mode.
  Future<List<double>?> embedQuery(String text);
}

/// Extended on-device NLU runtime providing both embeddings and intent classification.
abstract interface class SaraNluRuntime implements SaraEmbeddingRuntime {
  /// Runs a single forward pass returning both the L2-normalized embedding and
  /// softmax-normalized intent probabilities, or `null` when unavailable.
  Future<SaraNluResult?> analyzeQuery(String text);
}

/// Tokenized IDs, attention mask, and subword pieces for dual-head ONNX inference.
class SaraEncodedModelInput {
  const SaraEncodedModelInput({
    required this.inputIds,
    required this.attentionMask,
    required this.tokens,
  });

  final List<int> inputIds;
  final List<int> attentionMask;
  final List<String> tokens;
}

/// Callback signature for delegating normalized text to a native/ONNX embedding runner.
typedef SaraEmbeddingRunner = Future<List<double>?> Function(
  String normalizedText,
);

/// Pure-Dart multilingual normalizer and WordPiece tokenizer for English,
/// Hinglish, and Hindi (Devanagari) queries.
class SaraWordPieceTokenizer {
  const SaraWordPieceTokenizer({
    this.vocab,
    this.maxWordChars = 100,
    this.unkToken = '[UNK]',
    this.maxTokens,
  });

  /// Optional subword vocabulary mapping token -> ID.
  /// When omitted, [tokenize] returns normalized whole-word tokens.
  final Map<String, int>? vocab;

  /// Maximum character length for a single word before mapping to [unkToken].
  final int maxWordChars;

  /// Replacement token for unknown or oversized words during WordPiece splitting.
  final String unkToken;

  /// Optional upper bound on emitted tokens.
  final int? maxTokens;

  static final RegExp _zeroWidthChars = RegExp(r'[\u200B\uFEFF]');
  static final RegExp _indianNumericCommas = RegExp(r'(?<=\d),(?=\d)');
  static final RegExp _whitespaceRuns = RegExp(r'\s+');
  static final RegExp _wordTokenPattern =
      RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);
  static final RegExp _modelBasicTokenPattern =
      RegExp(r'[\p{L}\p{M}\p{N}]+|[^\s\p{L}\p{M}\p{N}]', unicode: true);

  /// Parses a HuggingFace `vocab.txt` file (one token per line, 0-indexed).
  static Map<String, int> parseVocab(String vocabText) {
    final map = <String, int>{};
    final lines = vocabText.split('\n');
    for (var i = 0; i < lines.length; i++) {
      var token = lines[i];
      if (token.endsWith('\r')) {
        token = token.substring(0, token.length - 1);
      }
      if (token.isNotEmpty && !map.containsKey(token)) {
        map[token] = i;
      }
    }
    return map;
  }

  static const Map<String, String> _latinFoldMap = <String, String>{
    'á': 'a',
    'à': 'a',
    'â': 'a',
    'ä': 'a',
    'ã': 'a',
    'å': 'a',
    'é': 'e',
    'è': 'e',
    'ê': 'e',
    'ë': 'e',
    'í': 'i',
    'ì': 'i',
    'î': 'i',
    'ï': 'i',
    'ñ': 'n',
    'ó': 'o',
    'ò': 'o',
    'ô': 'o',
    'ö': 'o',
    'õ': 'o',
    'ú': 'u',
    'ù': 'u',
    'û': 'u',
    'ü': 'u',
    'ý': 'y',
    'ÿ': 'y',
  };

  /// Normalizes English, Hinglish, and Hindi text while preserving Devanagari
  /// characters and combining vowel/nasal marks.
  String normalize(String text) {
    if (text.isEmpty) return '';
    var cleaned = text
        .replaceAll(_zeroWidthChars, '')
        .replaceAll('\u00A0', ' ')
        .replaceAll(_indianNumericCommas, '')
        .toLowerCase();

    cleaned = _foldLatinAccents(cleaned);
    return cleaned.replaceAll(_whitespaceRuns, ' ').trim();
  }

  /// Normalizes [text] and splits it into tokens (and WordPiece subwords when
  /// [vocab] is provided).
  List<String> tokenize(String text) {
    final normalized = normalize(text);
    if (normalized.isEmpty) return const <String>[];

    final basicTokens = _wordTokenPattern
        .allMatches(normalized)
        .map((m) => m.group(0)!)
        .toList(growable: false);

    if (basicTokens.isEmpty) return const <String>[];

    final activeVocab = vocab;
    final output = <String>[];

    if (activeVocab == null || activeVocab.isEmpty) {
      output.addAll(basicTokens);
    } else {
      for (final word in basicTokens) {
        output.addAll(_wordPieceSplit(word, activeVocab));
        if (maxTokens != null && output.length >= maxTokens!) {
          break;
        }
      }
    }

    if (maxTokens != null && output.length > maxTokens!) {
      return List<String>.unmodifiable(output.take(maxTokens!));
    }
    return List<String>.unmodifiable(output);
  }

  /// Encodes [text] identically to HuggingFace/Python `SaraWordPieceTokenizer`:
  /// splits punctuation into standalone tokens, applies greedy WordPiece,
  /// wraps with `[CLS]` and `[SEP]` IDs looked up dynamically from [vocab],
  /// truncates content to `maxSeqLen - 2`, and optionally pads to [maxSeqLen].
  SaraEncodedModelInput encodeForModel(
    String text, {
    int maxSeqLen = 128,
    bool padToMax = false,
  }) {
    final activeVocab = vocab;
    if (activeVocab == null || activeVocab.isEmpty) {
      throw StateError('WordPiece vocab is required for encodeForModel.');
    }
    final padId = activeVocab['[PAD]'];
    final unkId = activeVocab[unkToken];
    final clsId = activeVocab['[CLS]'];
    final sepId = activeVocab['[SEP]'];
    if (padId == null || unkId == null || clsId == null || sepId == null) {
      throw StateError(
        'WordPiece vocab missing required special tokens ([PAD], $unkToken, [CLS], [SEP]).',
      );
    }

    final effectiveMaxSeq = maxSeqLen < 2 ? 2 : maxSeqLen;
    final maxContent = effectiveMaxSeq - 2;
    final normalized = normalize(text);
    final subwords = <String>[];

    if (normalized.isNotEmpty) {
      for (final match in _modelBasicTokenPattern.allMatches(normalized)) {
        final token = match.group(0)!;
        subwords.addAll(_wordPieceSplit(token, activeVocab));
        if (subwords.length >= maxContent) {
          break;
        }
      }
    }

    final clipped = subwords.length > maxContent
        ? subwords.sublist(0, maxContent)
        : subwords;

    final inputIds = <int>[
      clsId,
      for (final tok in clipped) activeVocab[tok] ?? unkId,
      sepId,
    ];
    final attentionMask = List<int>.filled(inputIds.length, 1, growable: true);

    if (padToMax && inputIds.length < effectiveMaxSeq) {
      final padCount = effectiveMaxSeq - inputIds.length;
      inputIds.addAll(List<int>.filled(padCount, padId));
      attentionMask.addAll(List<int>.filled(padCount, 0));
    }

    return SaraEncodedModelInput(
      inputIds: List<int>.unmodifiable(inputIds),
      attentionMask: List<int>.unmodifiable(attentionMask),
      tokens: List<String>.unmodifiable(clipped),
    );
  }

  List<String> _wordPieceSplit(String word, Map<String, int> activeVocab) {
    if (word.length > maxWordChars) {
      return <String>[unkToken];
    }

    final subTokens = <String>[];
    var start = 0;
    while (start < word.length) {
      var end = word.length;
      String? matched;
      while (start < end) {
        final slice = word.substring(start, end);
        final candidate = start == 0 ? slice : '##$slice';
        if (activeVocab.containsKey(candidate)) {
          matched = candidate;
          break;
        }
        end -= 1;
      }

      if (matched == null) {
        return <String>[unkToken];
      }
      subTokens.add(matched);
      start = end;
    }

    return subTokens;
  }

  static String _foldLatinAccents(String input) {
    final buffer = StringBuffer();
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      buffer.write(_latinFoldMap[ch] ?? ch);
    }
    return buffer.toString();
  }
}

/// Asymmetric INT8 vector quantizer compatible with `SaraKbDatabase` vector search.
class SaraInt8Quantizer {
  const SaraInt8Quantizer._();

  /// Quantizes a finite floating-point embedding [vec] into signed 8-bit
  /// integers with linear scale and zero-point offset.
  static ({Int8List vec, double scale, int zero}) quantize(List<double> vec) {
    if (vec.isEmpty) {
      throw ArgumentError.value(vec, 'vec', 'Embedding vector cannot be empty.');
    }

    var minVal = 0.0;
    var maxVal = 0.0;
    for (var i = 0; i < vec.length; i++) {
      final v = vec[i];
      if (!v.isFinite) {
        throw ArgumentError.value(
          v,
          'vec[$i]',
          'Embedding vector values must be finite.',
        );
      }
      if (v < minVal) minVal = v;
      if (v > maxVal) maxVal = v;
    }

    if (minVal == 0.0 && maxVal == 0.0) {
      return (vec: Int8List(vec.length), scale: 1.0, zero: 0);
    }

    final scale = (maxVal - minVal) / 255.0;
    final zero = (-128 - (minVal / scale)).round().clamp(-128, 127);
    final quantized = Int8List(vec.length);

    for (var i = 0; i < vec.length; i++) {
      quantized[i] = (zero + (vec[i] / scale)).round().clamp(-128, 127);
    }

    return (vec: quantized, scale: scale, zero: zero);
  }

  /// Reconstructs an approximate floating-point vector from an INT8 payload.
  static List<double> dequantize(
    Int8List vec, {
    required double scale,
    required int zero,
  }) {
    if (!scale.isFinite || scale <= 0) {
      throw ArgumentError.value(
        scale,
        'scale',
        'Quantization scale must be finite and positive.',
      );
    }
    if (zero < -128 || zero > 127) {
      throw ArgumentError.value(
        zero,
        'zero',
        'Quantization zero point must be within [-128, 127].',
      );
    }

    return List<double>.generate(
      vec.length,
      (i) => (vec[i] - zero) * scale,
      growable: false,
    );
  }
}

/// On-device embedding runtime adapter that gracefully degrades to `null`
/// (Day-0 lexical + graph mode) until model weights and a native runner are active.
class SaraOnDeviceEmbeddingAdapter implements SaraEmbeddingRuntime {
  SaraOnDeviceEmbeddingAdapter({
    this.encoderVersion = defaultEncoderVersion,
    this.dim = defaultDim,
    bool? hasModelWeights,
    SaraEmbeddingRunner? runner,
    SaraWordPieceTokenizer? tokenizer,
  })  : _runner = runner,
        _hasModelWeights = hasModelWeights ?? (runner != null),
        _tokenizer = tokenizer ?? const SaraWordPieceTokenizer();

  static const String defaultEncoderVersion = 'goalx-sara-nlu-v1';
  static const int defaultDim = 384;

  final SaraEmbeddingRunner? _runner;
  final bool _hasModelWeights;
  final SaraWordPieceTokenizer _tokenizer;

  @override
  final String encoderVersion;

  @override
  final int dim;

  /// Tokenizer used to normalize queries before passing to the embedding runner.
  SaraWordPieceTokenizer get tokenizer => _tokenizer;

  @override
  bool get isReady => _hasModelWeights && _runner != null;

  @override
  Future<List<double>?> embedQuery(String text) async {
    final runner = _runner;
    if (!_hasModelWeights || runner == null) return null;

    final normalized = _tokenizer.normalize(text);
    if (normalized.isEmpty) return null;

    final vector = await runner(normalized);
    if (vector == null || vector.length != dim) return null;

    var normSq = 0.0;
    for (final value in vector) {
      if (!value.isFinite) return null;
      normSq += value * value;
    }
    if (normSq <= 0.0 || math.sqrt(normSq).isNaN) return null;

    return List<double>.unmodifiable(vector);
  }
}
