import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const String _defaultEncoderVersion = 'goalx-sara-nlu-v1';
const String _defaultSourcePath = 'tool/sara_kb/sources/seed_indian_finance.json';
const String _defaultOutPackPath = 'assets/sara_kb/seed_pack.json.gz';
const String _defaultOutManifestPath = 'assets/sara_kb/manifest.json';
const String _defaultExtendedSourcePath =
    'tool/sara_kb/sources/extended_indian_finance.json';
const String _defaultExtendedOutPackPath =
    'tool/sara_kb/dist/packs/extended_indian_finance.pack.gz';
const String _defaultExtendedOutManifestPath = 'tool/sara_kb/dist/manifest.json';
const String _defaultEffectiveFy = 'FY 2026-27';

const int _seedMaxUncompressedBytes = 1536 * 1024; // 1.5 MB
const int _seedMaxGzippedBytes = 300 * 1024; // 300 KB

const Set<String> _validPillars = <String>{
  'savings_fd',
  'govt_schemes',
  'mutual_funds_sip',
  'taxation',
  'debt_credit_safety',
  'goalx_help',
};

const Set<String> _validNodeKinds = <String>{
  'concept',
  'instrument',
  'tax_rule',
  'comparison',
  'safety_playbook',
  'calculator_spec',
  'app_help',
};

const Set<String> _validDisclaimers = <String>{
  'none',
  'market_risk',
  'tax_verify',
  'rbi_safety',
};

const Set<String> _validRelTypes = <String>{
  'qualifies_for',
  'compared_with',
  'alternative_to',
  'prerequisite',
  'governed_by',
  'calculated_by',
  'follow_up',
  'app_action_hint',
};

final List<RegExp> _bannedAdvisoryPatterns = <RegExp>[
  RegExp(
    r'guaranteed\s+(?:market|equity|stock|mutual\s+fund)\s+return',
    caseSensitive: false,
  ),
  RegExp(
    r'(?:buy|sell|invest\s+in)\s+(?:this|these)\s+(?:stock|shares|fund|crypto)',
    caseSensitive: false,
  ),
  RegExp(r'\bsure\s+shot\b', caseSensitive: false),
  RegExp(
    r'\brisk[- ]free\s+(?:equity|stocks?|mutual\s+funds?|market)\b',
    caseSensitive: false,
  ),
  RegExp(
    r'\bguaranteed\s+\d+(?:\.\d+)?%\s+(?:return|returns|profit)\s+(?:in|from)\s+(?:stocks?|equity|mutual\s+funds?)\b',
    caseSensitive: false,
  ),
];

String? _readFlagValue(List<String> args, String name) {
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == name && i + 1 < args.length) {
      return args[i + 1];
    }
    if (arg.startsWith('$name=')) {
      return arg.substring(name.length + 1);
    }
  }
  return null;
}

void main(List<String> args) {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln('''
Usage: dart tool/sara_kb/build_kb_pack.dart [options]
  --source <path>                  Source KB JSON (default: $_defaultSourcePath)
  --out-pack <path>                Output .gz pack path (default: $_defaultOutPackPath)
  --out-manifest <path>            Output manifest JSON path (default: $_defaultOutManifestPath)
  --embeddings <path>              Pre-computed INT8 kb_embeddings.json path
  --pack-type <seed|extended>      Pack type for size & coverage checks (default: inferred)
  --encoder-version <id>           Encoder version tag (default: $_defaultEncoderVersion)
  --model-manifest <path>          Optional model_manifest.json for remote manifest fields
  --model-zip <path>               Optional model .zip path to compute modelSha256 & modelSizeBytes
  --pack-url <url>                 Optional packUrl for remote manifest.json
  --model-url <url>                Optional modelUrl for remote manifest.json
  --effective-fy <fy>              Effective FY coverage label (default: $_defaultEffectiveFy)
  --with-lexical-hash-embeddings   Build deterministic lexical hash INT8 vectors when --embeddings omitted
  --check                          Validate source & verify compiled pack + manifest without writing
''');
    return;
  }

  final checkOnly = args.contains('--check');
  final withLexicalHashEmbeddings =
      args.contains('--with-lexical-hash-embeddings');

  final explicitPackType = _readFlagValue(args, '--pack-type')?.trim().toLowerCase();
  final isExtendedDefault = explicitPackType == 'extended';
  final sourcePath = _readFlagValue(args, '--source') ??
      (isExtendedDefault ? _defaultExtendedSourcePath : _defaultSourcePath);
  final outPackPath = _readFlagValue(args, '--out-pack') ??
      (isExtendedDefault ? _defaultExtendedOutPackPath : _defaultOutPackPath);
  final outManifestPath = _readFlagValue(args, '--out-manifest') ??
      (isExtendedDefault
          ? _defaultExtendedOutManifestPath
          : _defaultOutManifestPath);
  final embeddingsPath = _readFlagValue(args, '--embeddings');
  final encoderVersion =
      _readFlagValue(args, '--encoder-version') ?? _defaultEncoderVersion;
  final modelManifestPath = _readFlagValue(args, '--model-manifest');
  final modelZipPath = _readFlagValue(args, '--model-zip');
  final packUrl = _readFlagValue(args, '--pack-url');
  final modelUrl = _readFlagValue(args, '--model-url');
  final effectiveFyCoverage =
      _readFlagValue(args, '--effective-fy') ?? _defaultEffectiveFy;

  final sourceFile = File(sourcePath);
  if (!sourceFile.existsSync()) {
    stderr.writeln('Missing source corpus: $sourcePath');
    exit(2);
  }

  final rawSource = jsonDecode(sourceFile.readAsStringSync());
  if (rawSource is! Map<String, dynamic>) {
    stderr.writeln('Source corpus root must be a JSON object.');
    exit(2);
  }

  final packId = (rawSource['packId'] ?? 'seed_indian_finance').toString().trim();
  final packType = (explicitPackType ??
          (packId.contains('extended') ? 'extended' : 'seed'))
      .trim()
      .toLowerCase();
  if (packType != 'seed' && packType != 'extended') {
    stderr.writeln('Invalid --pack-type "$packType". Expected seed or extended.');
    exit(2);
  }
  final version = (rawSource['version'] as num?)?.toInt() ?? 1;
  final rawNodes = rawSource['nodes'];
  final rawEdges = rawSource['edges'];
  if (rawNodes is! List || rawEdges is! List) {
    stderr.writeln('Source corpus must contain nodes and edges lists.');
    exit(2);
  }

  final errors = <String>[];
  final nodes = <Map<String, dynamic>>[];
  final localized = <Map<String, dynamic>>[];
  final nodeIds = <String>{};

  for (var i = 0; i < rawNodes.length; i++) {
    final entry = rawNodes[i];
    if (entry is! Map) {
      errors.add('nodes[$i] is not an object.');
      continue;
    }
    final map = Map<String, dynamic>.from(entry);
    final nodeId = (map['nodeId'] ?? '').toString().trim();
    if (nodeId.isEmpty) {
      errors.add('nodes[$i] missing nodeId.');
      continue;
    }
    if (!nodeIds.add(nodeId)) {
      errors.add('Duplicate nodeId "$nodeId".');
      continue;
    }

    final pillar = (map['pillar'] ?? '').toString().trim();
    final nodeKind = (map['nodeKind'] ?? '').toString().trim();
    final disclaimer = (map['disclaimerKind'] ?? 'none').toString().trim();
    final isTimeSensitive = map['isTimeSensitive'] == true;
    final effectiveFy = (map['effectiveFy'] ?? '').toString().trim();
    final effectiveFrom = (map['effectiveFrom'] ?? '').toString().trim();
    final lastVerifiedAt = (map['lastVerifiedAt'] ?? '').toString().trim();
    final calculatorId = (map['calculatorId'] ?? '').toString().trim();

    if (!_validPillars.contains(pillar)) {
      errors.add('$nodeId: invalid pillar "$pillar".');
    }
    if (!_validNodeKinds.contains(nodeKind)) {
      errors.add('$nodeId: invalid nodeKind "$nodeKind".');
    }
    if (!_validDisclaimers.contains(disclaimer)) {
      errors.add('$nodeId: invalid disclaimerKind "$disclaimer".');
    }
    if (isTimeSensitive) {
      if (effectiveFy.isEmpty) {
        errors.add('$nodeId: isTimeSensitive=true requires effectiveFy.');
      }
      if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(lastVerifiedAt)) {
        errors.add(
          '$nodeId: isTimeSensitive=true requires yyyy-MM-dd lastVerifiedAt.',
        );
      }
    }

    final rawLoc = map['localized'];
    if (rawLoc is! Map) {
      errors.add('$nodeId: missing localized map.');
      continue;
    }
    for (final requiredLang in const <String>['en', 'hinglish']) {
      final block = rawLoc[requiredLang];
      if (block is! Map) {
        errors.add('$nodeId: missing "$requiredLang" localized block.');
        continue;
      }
      final locMap = Map<String, dynamic>.from(block);
      final title = (locMap['title'] ?? '').toString().trim();
      final concise = (locMap['summaryConcise'] ?? '').toString().trim();
      final detailed = (locMap['bodyDetailed'] ?? '').toString().trim();
      final steps = (locMap['bodySimpleSteps'] ?? '').toString().trim();
      final example = (locMap['exampleIndia'] ?? '').toString().trim();
      final keywords = (locMap['keywordsSynonym'] ?? '').toString().trim();

      if (title.isEmpty ||
          concise.isEmpty ||
          detailed.isEmpty ||
          steps.isEmpty) {
        errors.add('$nodeId[$requiredLang]: empty required text field.');
      }
      final combinedText =
          '$title\n$concise\n$detailed\n$steps\n$example\n$keywords';
      for (final pattern in _bannedAdvisoryPatterns) {
        if (pattern.hasMatch(combinedText)) {
          errors.add(
            '$nodeId[$requiredLang]: violates SEBI guardrail (${pattern.pattern}).',
          );
        }
      }

      localized.add(<String, dynamic>{
        'nodeId': nodeId,
        'lang': requiredLang,
        'title': title,
        'summaryConcise': concise,
        'bodyDetailed': detailed,
        'bodySimpleSteps': steps,
        if (example.isNotEmpty) 'exampleIndia': example,
        'keywordsSynonym': keywords,
      });
    }

    nodes.add(<String, dynamic>{
      'nodeId': nodeId,
      'pillar': pillar,
      'nodeKind': nodeKind,
      'isTimeSensitive': isTimeSensitive,
      if (effectiveFy.isNotEmpty) 'effectiveFy': effectiveFy,
      if (effectiveFrom.isNotEmpty) 'effectiveFrom': effectiveFrom,
      if (lastVerifiedAt.isNotEmpty) 'lastVerifiedAt': lastVerifiedAt,
      if (calculatorId.isNotEmpty) 'calculatorId': calculatorId,
      'disclaimerKind': disclaimer,
    });
  }

  final edges = <Map<String, dynamic>>[];
  final seenEdges = <String>{};
  for (var i = 0; i < rawEdges.length; i++) {
    final entry = rawEdges[i];
    if (entry is! Map) {
      errors.add('edges[$i] is not an object.');
      continue;
    }
    final map = Map<String, dynamic>.from(entry);
    final src = (map['srcNodeId'] ?? '').toString().trim();
    final dst = (map['dstNodeId'] ?? '').toString().trim();
    final rel = (map['relType'] ?? '').toString().trim();
    if (!nodeIds.contains(src)) {
      errors.add('edges[$i]: unknown srcNodeId "$src".');
    }
    if (!nodeIds.contains(dst)) {
      errors.add('edges[$i]: unknown dstNodeId "$dst".');
    }
    if (!_validRelTypes.contains(rel)) {
      errors.add('edges[$i]: invalid relType "$rel".');
    }
    final edgeKey = '$src|$rel|$dst';
    if (!seenEdges.add(edgeKey)) {
      errors.add('edges[$i]: duplicate edge $edgeKey.');
      continue;
    }
    edges.add(<String, dynamic>{
      'srcNodeId': src,
      'relType': rel,
      'dstNodeId': dst,
      'weight': (map['weight'] as num?)?.toDouble() ?? 1.0,
      if (map['conditionJson'] != null) 'conditionJson': map['conditionJson'],
    });
  }

  final embeddings = <Map<String, dynamic>>[];
  final embeddedNodeIds = <String>{};
  if (embeddingsPath != null) {
    final embFile = File(embeddingsPath);
    if (!embFile.existsSync()) {
      errors.add('Missing embeddings file: $embeddingsPath');
    } else {
      final decodedEmb = jsonDecode(embFile.readAsStringSync());
      if (decodedEmb is! List) {
        errors.add('Embeddings file must be a JSON array.');
      } else {
        for (var i = 0; i < decodedEmb.length; i++) {
          final item = decodedEmb[i];
          if (item is! Map) {
            errors.add('embeddings[$i] is not a JSON object.');
            continue;
          }
          final row = Map<String, dynamic>.from(item);
          final nodeId = (row['nodeId'] ?? '').toString().trim();
          if (!nodeIds.contains(nodeId)) {
            // Allow superset kb_embeddings.json generated from extended corpus
            // to embed a subset pack (like seed_indian_finance.json) cleanly.
            continue;
          }
          final dim = (row['dim'] as num?)?.toInt() ?? 0;
          final quantScale = (row['quantScale'] as num?)?.toDouble() ?? 0.0;
          final quantZero = (row['quantZero'] as num?)?.toInt() ?? 0;
          final rawVec = row['vecInt8'] ?? row['vecInt8Base64'];
          if (dim <= 0 || !quantScale.isFinite || quantScale <= 0 || rawVec == null) {
            errors.add('Invalid embedding record for "$nodeId".');
            continue;
          }
          if (rawVec is String) {
            final bytes = base64Decode(rawVec);
            if (bytes.length != dim) {
              errors.add(
                'Embedding length mismatch for "$nodeId": expected $dim, got ${bytes.length}.',
              );
              continue;
            }
          } else if (rawVec is List && rawVec.length != dim) {
            errors.add(
              'Embedding list length mismatch for "$nodeId": expected $dim, got ${rawVec.length}.',
            );
            continue;
          }
          if (!embeddedNodeIds.add(nodeId)) {
            errors.add('Duplicate embedding for "$nodeId".');
            continue;
          }
          embeddings.add(<String, dynamic>{
            'nodeId': nodeId,
            'dim': dim,
            'quantScale': quantScale,
            'quantZero': quantZero,
            'vecInt8': rawVec,
          });
        }
        for (final nodeId in nodeIds) {
          if (!embeddedNodeIds.contains(nodeId)) {
            errors.add('Missing embedding in $embeddingsPath for nodeId "$nodeId".');
          }
        }
      }
    }
  } else if (withLexicalHashEmbeddings) {
    final textByNode = <String, StringBuffer>{};
    for (final row in localized) {
      if (row['lang'] != 'en') continue;
      final nodeId = row['nodeId'] as String;
      final buf = textByNode.putIfAbsent(nodeId, StringBuffer.new);
      buf
        ..write(' ')
        ..write(row['title'])
        ..write(' ')
        ..write(row['keywordsSynonym'])
        ..write(' ')
        ..write(row['summaryConcise']);
    }
    for (final nodeId in nodeIds) {
      final text = textByNode[nodeId]?.toString() ?? nodeId;
      embeddings.add(_buildDeterministicInt8Embedding(nodeId, text));
    }
  }

  Map<String, dynamic>? modelMeta;
  if (modelManifestPath != null) {
    final mmFile = File(modelManifestPath);
    if (!mmFile.existsSync()) {
      errors.add('Missing model manifest file: $modelManifestPath');
    } else {
      final decodedMm = jsonDecode(mmFile.readAsStringSync());
      if (decodedMm is! Map) {
        errors.add('Model manifest must be a JSON object.');
      } else {
        modelMeta = Map<String, dynamic>.from(decodedMm);
      }
    }
  }

  String? computedModelSha;
  int? computedModelBytes;
  if (modelZipPath != null) {
    final mzFile = File(modelZipPath);
    if (!mzFile.existsSync()) {
      errors.add('Missing model zip file: $modelZipPath');
    } else {
      final mzBytes = mzFile.readAsBytesSync();
      computedModelBytes = mzBytes.length;
      computedModelSha = sha256.convert(mzBytes).toString().toLowerCase();
    }
  }

  if (errors.isNotEmpty) {
    for (final err in errors) {
      stderr.writeln('ERROR: $err');
    }
    exit(1);
  }

  if (checkOnly) {
    final packFile = File(outPackPath);
    final manifestFile = File(outManifestPath);
    if (!packFile.existsSync() || !manifestFile.existsSync()) {
      stderr.writeln('Missing compiled artifacts ($outPackPath or $outManifestPath).');
      exit(1);
    }
    final gzBytes = packFile.readAsBytesSync();
    final actualSha = sha256.convert(gzBytes).toString().toLowerCase();
    final manifestJson =
        jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
    final expectedSha = (manifestJson['sha256'] ?? '').toString().toLowerCase();
    if (actualSha != expectedSha) {
      stderr.writeln(
        'Manifest SHA-256 mismatch: expected $expectedSha, got $actualSha.',
      );
      exit(1);
    }
    final decompressedBytes = gzip.decode(gzBytes);
    final packDecoded =
        jsonDecode(utf8.decode(decompressedBytes)) as Map<String, dynamic>;
    final packNodes = (packDecoded['nodes'] as List).length;
    final packEdges = (packDecoded['edges'] as List).length;
    if (packNodes != nodes.length || packEdges != edges.length) {
      stderr.writeln(
        'Compiled pack stale compared to source: pack=($packNodes,$packEdges) vs source=(${nodes.length},${edges.length}).',
      );
      exit(1);
    }
    final expectedSize = (manifestJson['storageBytes'] as num?)?.toInt();
    if (expectedSize != null && expectedSize != gzBytes.length) {
      stderr.writeln(
        'Manifest storageBytes mismatch: expected $expectedSize, got ${gzBytes.length}.',
      );
      exit(1);
    }
    if (packType == 'seed') {
      if (decompressedBytes.length > _seedMaxUncompressedBytes) {
        stderr.writeln(
          'Seed pack exceeds 1.5 MB uncompressed limit: ${decompressedBytes.length} bytes.',
        );
        exit(1);
      }
      if (gzBytes.length > _seedMaxGzippedBytes) {
        stderr.writeln(
          'Seed pack exceeds 300 KB gzipped limit: ${gzBytes.length} bytes.',
        );
        exit(1);
      }
    }
    final packEmbeddings = (packDecoded['embeddings'] as List?)?.length ?? 0;
    if (packEmbeddings != packNodes) {
      stderr.writeln(
        'Embedding count mismatch in $outPackPath: $packEmbeddings embeddings for $packNodes nodes.',
      );
      exit(1);
    }
    final packEncoder =
        (packDecoded['encoderVersion'] ?? manifestJson['encoderVersion'] ?? '')
            .toString();
    stdout.writeln(
      'OK: verified $packId ($packType) — $packNodes nodes, $packEdges edges, '
      '$packEmbeddings embeddings, uncompressed=${decompressedBytes.length} B, '
      'gzip=${gzBytes.length} B, encoder=$packEncoder, sha256=$actualSha.',
    );
    return;
  }

  final generatedAt =
      (rawSource['generatedAt'] ?? DateTime.now().toUtc().toIso8601String())
          .toString();

  final bodyPayload = <String, dynamic>{
    'packId': packId,
    'version': version,
    'encoderVersion': encoderVersion,
    'nodes': nodes,
    'localized': localized,
    'edges': edges,
    'embeddings': embeddings,
  };
  final innerHash = sha256.convert(utf8.encode(jsonEncode(bodyPayload))).toString();

  final preManifest = <String, dynamic>{
    'packId': packId,
    'version': version,
    'sha256': innerHash,
    'encoderVersion': encoderVersion,
    'nodeCount': nodes.length,
    'edgeCount': edges.length,
    'generatedAt': generatedAt,
  };

  final fullPayload = <String, dynamic>{
    'manifest': preManifest,
    'nodes': nodes,
    'localized': localized,
    'edges': edges,
    if (embeddings.isNotEmpty) 'embeddings': embeddings,
  };

  final rawJsonBytes = utf8.encode(jsonEncode(fullPayload));
  final gzBytes = Uint8List.fromList(gzip.encode(rawJsonBytes));
  final packSha256 = sha256.convert(gzBytes).toString().toLowerCase();

  if (packType == 'seed') {
    if (rawJsonBytes.length > _seedMaxUncompressedBytes) {
      stderr.writeln(
        'WARNING: seed pack uncompressed bytes (${rawJsonBytes.length}) exceed $_seedMaxUncompressedBytes.',
      );
    }
    if (gzBytes.length > _seedMaxGzippedBytes) {
      stderr.writeln(
        'WARNING: seed pack gzipped bytes (${gzBytes.length}) exceed $_seedMaxGzippedBytes.',
      );
    }
  }

  final finalManifest = <String, dynamic>{
    ...preManifest,
    'sha256': packSha256,
    'storageBytes': gzBytes.length,
    'effectiveFyCoverage': effectiveFyCoverage,
    if (packUrl != null && packUrl.trim().isNotEmpty) 'packUrl': packUrl.trim(),
    if (modelMeta != null) ...<String, dynamic>{
      'modelId': (modelMeta['modelId'] ?? encoderVersion).toString(),
      'modelVersion': (modelMeta['version'] as num?)?.toInt() ?? 1,
      if (modelUrl != null && modelUrl.trim().isNotEmpty)
        'modelUrl': modelUrl.trim(),
      'modelSha256': computedModelSha ??
          (modelMeta['bundleSha256'] ?? modelMeta['modelSha256']),
      'modelSizeBytes':
          computedModelBytes ?? (modelMeta['modelSizeBytes'] as num?)?.toInt() ?? 0,
      'signatureBase64': null,
      'modelSignatureBase64': null,
    } else if (modelUrl != null && modelUrl.trim().isNotEmpty) ...<String, dynamic>{
      'modelId': encoderVersion,
      'modelVersion': 1,
      'modelUrl': modelUrl.trim(),
      if (computedModelSha != null) 'modelSha256': computedModelSha,
      if (computedModelBytes != null) 'modelSizeBytes': computedModelBytes,
      'signatureBase64': null,
      'modelSignatureBase64': null,
    },
  };

  File(outPackPath).parent.createSync(recursive: true);
  File(outManifestPath).parent.createSync(recursive: true);
  File(outPackPath).writeAsBytesSync(gzBytes, flush: true);
  File(outManifestPath).writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(finalManifest)}\n',
    flush: true,
  );

  stdout.writeln(
    'Built $outPackPath (${gzBytes.length} B gz / ${rawJsonBytes.length} B raw, '
    '${nodes.length} nodes, ${edges.length} edges, ${embeddings.length} embeddings, '
    'encoder=$encoderVersion, sha256=$packSha256).',
  );
}

Map<String, dynamic> _buildDeterministicInt8Embedding(
  String nodeId,
  String text, {
  int dim = 384,
}) {
  final raw = List<double>.filled(dim, 0.0);
  final tokens = RegExp(r'[\p{L}\p{N}]+', unicode: true)
      .allMatches(text.toLowerCase())
      .map((m) => m.group(0)!)
      .where((t) => t.length >= 2);
  for (final token in tokens) {
    final digest = sha256.convert(utf8.encode(token)).bytes;
    final idx = ((digest[0] << 8) | digest[1]) % dim;
    final sign = (digest[2] & 1) == 0 ? 1.0 : -1.0;
    raw[idx] += sign;
  }
  var normSq = 0.0;
  for (final v in raw) {
    normSq += v * v;
  }
  final norm = normSq > 0 ? math.sqrt(normSq) : 1.0;
  var minV = 0.0;
  var maxV = 0.0;
  for (var i = 0; i < dim; i++) {
    raw[i] /= norm;
    if (raw[i] < minV) minV = raw[i];
    if (raw[i] > maxV) maxV = raw[i];
  }
  final scale = (maxV - minV) > 0 ? (maxV - minV) / 255.0 : 1.0;
  final zero = scale == 1.0 && minV == 0.0
      ? 0
      : (-128 - (minV / scale).round()).clamp(-128, 127);
  final q = Int8List(dim);
  for (var i = 0; i < dim; i++) {
    q[i] = ((raw[i] / scale).round() + zero).clamp(-128, 127);
  }
  return <String, dynamic>{
    'nodeId': nodeId,
    'dim': dim,
    'quantScale': scale,
    'quantZero': zero,
    'vecInt8': base64Encode(Uint8List.view(q.buffer)),
  };
}
