import 'dart:convert';
import 'dart:typed_data';

/// Knowledge pillars for GoalX's on-device Indian finance graph.
enum SaraKbPillar {
  savingsFd('savings_fd'),
  govtSchemes('govt_schemes'),
  mutualFundsSip('mutual_funds_sip'),
  taxation('taxation'),
  debtCreditSafety('debt_credit_safety'),
  goalxHelp('goalx_help');

  const SaraKbPillar(this.wireName);

  final String wireName;

  static SaraKbPillar parse(Object? raw) {
    for (final value in values) {
      if (value.wireName == raw) return value;
    }
    throw FormatException('Unsupported KB pillar: $raw');
  }
}

/// Classification of a node in the financial knowledge graph.
enum SaraKbNodeKind {
  concept('concept'),
  instrument('instrument'),
  taxRule('tax_rule'),
  comparison('comparison'),
  safetyPlaybook('safety_playbook'),
  calculatorSpec('calculator_spec'),
  appHelp('app_help');

  const SaraKbNodeKind(this.wireName);

  final String wireName;

  static SaraKbNodeKind parse(Object? raw) {
    for (final value in values) {
      if (value.wireName == raw) return value;
    }
    throw FormatException('Unsupported KB node kind: $raw');
  }
}

/// Directed relationship types connecting graph nodes.
enum SaraKbEdgeType {
  qualifiesFor('qualifies_for'),
  comparedWith('compared_with'),
  alternativeTo('alternative_to'),
  prerequisite('prerequisite'),
  governedBy('governed_by'),
  calculatedBy('calculated_by'),
  followUp('follow_up'),
  appActionHint('app_action_hint');

  const SaraKbEdgeType(this.wireName);

  final String wireName;

  static SaraKbEdgeType parse(Object? raw) {
    for (final value in values) {
      if (value.wireName == raw) return value;
    }
    throw FormatException('Unsupported KB edge type: $raw');
  }
}

/// Required compliance/educational disclaimer category for a node.
enum SaraKbDisclaimerKind {
  none('none'),
  marketRisk('market_risk'),
  taxVerify('tax_verify'),
  rbiSafety('rbi_safety');

  const SaraKbDisclaimerKind(this.wireName);

  final String wireName;

  static SaraKbDisclaimerKind parse(Object? raw) {
    for (final value in values) {
      if (value.wireName == raw) return value;
    }
    throw FormatException('Unsupported KB disclaimer kind: $raw');
  }
}

/// Canonical metadata for a single knowledge graph node.
class SaraKbNode {
  const SaraKbNode({
    required this.nodeId,
    required this.pillar,
    required this.nodeKind,
    required this.isTimeSensitive,
    this.effectiveFy,
    this.effectiveFrom,
    this.lastVerifiedAt,
    this.calculatorId,
    this.disclaimerKind = SaraKbDisclaimerKind.none,
  });

  final String nodeId;
  final SaraKbPillar pillar;
  final SaraKbNodeKind nodeKind;
  final bool isTimeSensitive;
  final String? effectiveFy;
  final String? effectiveFrom;
  final String? lastVerifiedAt;
  final String? calculatorId;
  final SaraKbDisclaimerKind disclaimerKind;

  factory SaraKbNode.fromJson(Map<String, dynamic> json) {
    final nodeId = (json['nodeId'] ?? '').toString().trim();
    if (nodeId.isEmpty) {
      throw const FormatException('KB node is missing nodeId');
    }
    final isTimeSensitive = json['isTimeSensitive'] == true ||
        json['isTimeSensitive'] == 1;
    return SaraKbNode(
      nodeId: nodeId,
      pillar: SaraKbPillar.parse(json['pillar']),
      nodeKind: SaraKbNodeKind.parse(json['nodeKind']),
      isTimeSensitive: isTimeSensitive,
      effectiveFy: _nullableText(json['effectiveFy']),
      effectiveFrom: _nullableText(json['effectiveFrom']),
      lastVerifiedAt: _nullableText(json['lastVerifiedAt']),
      calculatorId: _nullableText(json['calculatorId']),
      disclaimerKind: json['disclaimerKind'] == null
          ? SaraKbDisclaimerKind.none
          : SaraKbDisclaimerKind.parse(json['disclaimerKind']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'nodeId': nodeId,
        'pillar': pillar.wireName,
        'nodeKind': nodeKind.wireName,
        'isTimeSensitive': isTimeSensitive,
        if (effectiveFy != null) 'effectiveFy': effectiveFy,
        if (effectiveFrom != null) 'effectiveFrom': effectiveFrom,
        if (lastVerifiedAt != null) 'lastVerifiedAt': lastVerifiedAt,
        if (calculatorId != null) 'calculatorId': calculatorId,
        'disclaimerKind': disclaimerKind.wireName,
      };
}

/// Language-specific content block attached to a [SaraKbNode].
class SaraKbLocalizedContent {
  const SaraKbLocalizedContent({
    required this.nodeId,
    required this.lang,
    required this.title,
    required this.summaryConcise,
    required this.bodyDetailed,
    required this.bodySimpleSteps,
    this.exampleIndia,
    this.keywordsSynonym = '',
  });

  final String nodeId;
  final String lang;
  final String title;
  final String summaryConcise;
  final String bodyDetailed;
  final String bodySimpleSteps;
  final String? exampleIndia;
  final String keywordsSynonym;

  factory SaraKbLocalizedContent.fromJson(
    Map<String, dynamic> json, {
    String? fallbackNodeId,
  }) {
    final nodeId = (json['nodeId'] ?? fallbackNodeId ?? '').toString().trim();
    final lang = (json['lang'] ?? '').toString().trim().toLowerCase();
    final title = (json['title'] ?? '').toString().trim();
    final summaryConcise = (json['summaryConcise'] ?? '').toString().trim();
    final bodyDetailed = (json['bodyDetailed'] ?? '').toString().trim();
    final bodySimpleSteps = (json['bodySimpleSteps'] ?? '').toString().trim();
    if (nodeId.isEmpty ||
        lang.isEmpty ||
        title.isEmpty ||
        summaryConcise.isEmpty ||
        bodyDetailed.isEmpty ||
        bodySimpleSteps.isEmpty) {
      throw FormatException(
        'Incomplete localized KB block for nodeId="$nodeId", lang="$lang"',
      );
    }
    return SaraKbLocalizedContent(
      nodeId: nodeId,
      lang: lang,
      title: title,
      summaryConcise: summaryConcise,
      bodyDetailed: bodyDetailed,
      bodySimpleSteps: bodySimpleSteps,
      exampleIndia: _nullableText(json['exampleIndia']),
      keywordsSynonym: (json['keywordsSynonym'] ?? '').toString().trim(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'nodeId': nodeId,
        'lang': lang,
        'title': title,
        'summaryConcise': summaryConcise,
        'bodyDetailed': bodyDetailed,
        'bodySimpleSteps': bodySimpleSteps,
        if (exampleIndia != null) 'exampleIndia': exampleIndia,
        'keywordsSynonym': keywordsSynonym,
      };
}

/// Pre-computed INT8 quantized embedding record for a [SaraKbNode].
class SaraKbEmbeddingRecord {
  const SaraKbEmbeddingRecord({
    required this.nodeId,
    required this.dim,
    required this.quantScale,
    required this.quantZero,
    required this.vecInt8,
  });

  final String nodeId;
  final int dim;
  final double quantScale;
  final int quantZero;
  final Int8List vecInt8;

  factory SaraKbEmbeddingRecord.fromJson(Map<String, dynamic> json) {
    final nodeId = (json['nodeId'] ?? '').toString().trim();
    final dim = (json['dim'] as num?)?.toInt() ?? 0;
    final quantScale = (json['quantScale'] as num?)?.toDouble() ?? 0.0;
    final quantZero = (json['quantZero'] as num?)?.toInt() ?? 0;
    final rawVec = json['vecInt8'];
    late final Int8List vecInt8;
    if (rawVec is String) {
      final bytes = base64Decode(rawVec);
      vecInt8 = Int8List.view(bytes.buffer, bytes.offsetInBytes, bytes.length);
    } else if (rawVec is List) {
      vecInt8 = Int8List.fromList(
        rawVec.map((e) => (e as num).toInt().clamp(-128, 127)).toList(),
      );
    } else {
      throw FormatException('Missing vecInt8 for nodeId="$nodeId"');
    }
    if (nodeId.isEmpty || dim <= 0 || vecInt8.length != dim || !quantScale.isFinite || quantScale <= 0) {
      throw FormatException('Invalid embedding record for nodeId="$nodeId"');
    }
    return SaraKbEmbeddingRecord(
      nodeId: nodeId,
      dim: dim,
      quantScale: quantScale,
      quantZero: quantZero,
      vecInt8: vecInt8,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'nodeId': nodeId,
        'dim': dim,
        'quantScale': quantScale,
        'quantZero': quantZero,
        'vecInt8': base64Encode(Uint8List.view(
          vecInt8.buffer,
          vecInt8.offsetInBytes,
          vecInt8.lengthInBytes,
        )),
      };
}

/// Directed edge between two [SaraKbNode] entities.
class SaraKbEdge {
  const SaraKbEdge({
    required this.srcNodeId,
    required this.relType,
    required this.dstNodeId,
    this.weight = 1.0,
    this.conditionJson,
  });

  final String srcNodeId;
  final SaraKbEdgeType relType;
  final String dstNodeId;
  final double weight;
  final Map<String, dynamic>? conditionJson;

  factory SaraKbEdge.fromJson(Map<String, dynamic> json) {
    final srcNodeId = (json['srcNodeId'] ?? '').toString().trim();
    final dstNodeId = (json['dstNodeId'] ?? '').toString().trim();
    if (srcNodeId.isEmpty || dstNodeId.isEmpty) {
      throw const FormatException('KB edge requires srcNodeId and dstNodeId');
    }
    final rawCond = json['conditionJson'];
    Map<String, dynamic>? conditionJson;
    if (rawCond is Map) {
      conditionJson = Map<String, dynamic>.from(rawCond);
    } else if (rawCond is String && rawCond.trim().isNotEmpty) {
      final decoded = jsonDecode(rawCond);
      if (decoded is Map) {
        conditionJson = Map<String, dynamic>.from(decoded);
      }
    }
    final weight = (json['weight'] as num?)?.toDouble() ?? 1.0;
    return SaraKbEdge(
      srcNodeId: srcNodeId,
      relType: SaraKbEdgeType.parse(json['relType']),
      dstNodeId: dstNodeId,
      weight: weight.isFinite ? weight : 1.0,
      conditionJson: conditionJson,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'srcNodeId': srcNodeId,
        'relType': relType.wireName,
        'dstNodeId': dstNodeId,
        'weight': weight,
        if (conditionJson != null) 'conditionJson': conditionJson,
      };
}

/// Signed/hashed metadata describing a downloadable or bundled KB pack.
class SaraKbManifest {
  const SaraKbManifest({
    required this.packId,
    required this.version,
    required this.sha256,
    required this.encoderVersion,
    required this.nodeCount,
    required this.edgeCount,
    required this.generatedAt,
    this.appliedAt,
    this.storageBytes,
  });

  final String packId;
  final int version;
  final String sha256;
  final String encoderVersion;
  final int nodeCount;
  final int edgeCount;
  final String generatedAt;
  final String? appliedAt;
  final int? storageBytes;

  factory SaraKbManifest.fromJson(Map<String, dynamic> json) {
    final packId = (json['packId'] ?? '').toString().trim();
    final sha256 = (json['sha256'] ?? '').toString().trim().toLowerCase();
    final encoderVersion = (json['encoderVersion'] ?? '').toString().trim();
    final generatedAt = (json['generatedAt'] ?? '').toString().trim();
    final version = (json['version'] as num?)?.toInt() ?? 0;
    final nodeCount = (json['nodeCount'] as num?)?.toInt() ?? 0;
    final edgeCount = (json['edgeCount'] as num?)?.toInt() ?? 0;
    if (packId.isEmpty ||
        version <= 0 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256) ||
        encoderVersion.isEmpty) {
      throw const FormatException('Invalid SaraKbManifest');
    }
    return SaraKbManifest(
      packId: packId,
      version: version,
      sha256: sha256,
      encoderVersion: encoderVersion,
      nodeCount: nodeCount,
      edgeCount: edgeCount,
      generatedAt: generatedAt,
      appliedAt: _nullableText(json['appliedAt']),
      storageBytes: (json['storageBytes'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'packId': packId,
        'version': version,
        'sha256': sha256,
        'encoderVersion': encoderVersion,
        'nodeCount': nodeCount,
        'edgeCount': edgeCount,
        'generatedAt': generatedAt,
        if (appliedAt != null) 'appliedAt': appliedAt,
        if (storageBytes != null) 'storageBytes': storageBytes,
      };
}

/// Ranked hybrid search match returned by `SaraKbDatabase.searchHybrid`.
class SaraKbSearchHit {
  const SaraKbSearchHit({
    required this.node,
    required this.content,
    required this.score,
    required this.matchedByLexical,
    required this.matchedByVector,
  });

  final SaraKbNode node;
  final SaraKbLocalizedContent content;
  final double score;
  final bool matchedByLexical;
  final bool matchedByVector;
}

/// 1-2 hop graph neighborhood surrounding the top search anchors.
class SaraKbTraversalResult {
  const SaraKbTraversalResult({
    required this.anchors,
    required this.relatedNodes,
    required this.edges,
    required this.followUpPrompts,
    required this.calculatorIds,
    required this.topScore,
  });

  final List<SaraKbSearchHit> anchors;
  final Map<String, ({SaraKbNode node, SaraKbLocalizedContent content})>
      relatedNodes;
  final List<SaraKbEdge> edges;
  final List<String> followUpPrompts;
  final List<String> calculatorIds;
  final double topScore;

  bool get isEmpty => anchors.isEmpty;
}

/// Local SQLite summary & semantic index row for a Sara conversation.
class LocalConversationIndexEntry {
  const LocalConversationIndexEntry({
    required this.conversationUuid,
    this.ownerUid,
    required this.summaryHash,
    required this.title,
    required this.description,
    required this.tags,
    required this.updatedAtMs,
  });

  final String conversationUuid;
  final String? ownerUid;
  final String summaryHash;
  final String title;
  final String description;
  final List<String> tags;
  final int updatedAtMs;
}

String? _nullableText(Object? raw) {
  if (raw == null) return null;
  final trimmed = raw.toString().trim();
  return trimmed.isEmpty ? null : trimmed;
}
