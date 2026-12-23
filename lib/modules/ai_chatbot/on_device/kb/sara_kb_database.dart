import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/common.dart';

import '../tools/sara_local_slot_turn.dart';
import 'sara_kb_models.dart';
import 'sara_kb_schema.dart';
import 'sara_kb_sqlite_opener.dart';

/// Unified SQLite knowledge graph, FTS5 lexical search, and INT8 vector engine,
/// with a pure-Dart in-memory fallback when native SQLite FFI is unavailable.
class SaraKbDatabase {
  SaraKbDatabase._(this._db)
      : _fallback = _db == null ? _SaraKbMemoryFallback() : null {
    if (_db != null) {
      _ensureSchema();
    }
  }

  /// Opens over an already-initialized [CommonDatabase] (native FFI or Web WASM).
  factory SaraKbDatabase.fromDatabase(CommonDatabase db) =>
      SaraKbDatabase._(db);

  /// Opens an in-memory database (native FFI SQLite, or pure-Dart on Web).
  factory SaraKbDatabase.inMemory() =>
      SaraKbDatabase._(openSqliteInMemory());

  /// Opens an explicit pure-Dart in-memory knowledge store (used on Web when
  /// WASM SQLite is not mounted yet or for cross-platform fallback testing).
  factory SaraKbDatabase.pureInMemory() => SaraKbDatabase._(null);

  /// Opens or creates a persistent SQLite database at [path], or falls back
  /// to pure-Dart in-memory storage on non-FFI targets.
  factory SaraKbDatabase.openNativeFile(String path) =>
      SaraKbDatabase._(openSqliteFile(path));

  final CommonDatabase? _db;
  final _SaraKbMemoryFallback? _fallback;

  static const Set<String> _stopWords = <String>{
    'a',
    'an',
    'and',
    'are',
    'as',
    'at',
    'batao',
    'be',
    'by',
    'can',
    'do',
    'does',
    'explain',
    'for',
    'from',
    'hai',
    'hain',
    'how',
    'i',
    'in',
    'is',
    'it',
    'ka',
    'kaise',
    'ke',
    'ki',
    'ko',
    'kya',
    'me',
    'mein',
    'my',
    'of',
    'on',
    'or',
    'please',
    'samjhao',
    'se',
    'should',
    'tell',
    'the',
    'to',
    'what',
    'when',
    'where',
    'which',
    'who',
    'why',
    'with',
    'you',
    'your',
  };

  void _ensureSchema() {
    final db = _db;
    if (db == null) return;
    for (final sql in SaraKbSchema.createStatements) {
      db.execute(sql);
    }
    _migrateKbEmbeddingsEncoderVersion(db);
  }

  static void _migrateKbEmbeddingsEncoderVersion(CommonDatabase db) {
    final cols = db.select('PRAGMA table_info(kb_embeddings);');
    final hasEncoderVersion = cols.any(
      (row) => (row['name'] as String?) == 'encoder_version',
    );
    if (!hasEncoderVersion) {
      db.execute(
        "ALTER TABLE kb_embeddings ADD COLUMN encoder_version TEXT NOT NULL DEFAULT '';",
      );
    }
  }

  /// Closes the underlying SQLite connection or clears pure-Dart memory store.
  void close() {
    _db?.close();
    _fallback?.clear();
  }

  /// Verifies [expectedSha256], decompresses [gzippedBytes], and atomically
  /// upserts the pack's manifest, nodes, localized content, FTS5 rows,
  /// INT8 embeddings, and relationship edges.
  SaraKbManifest applyPackBytes(
    Uint8List gzippedBytes, {
    required String expectedSha256,
  }) {
    final normalizedExpected = expectedSha256.trim().toLowerCase();
    final actualSha256 = sha256.convert(gzippedBytes).toString().toLowerCase();
    if (actualSha256 != normalizedExpected) {
      throw FormatException(
        'Knowledge pack SHA-256 mismatch: expected $normalizedExpected, '
        'got $actualSha256.',
      );
    }
    final decompressed = decodeGzipBytes(gzippedBytes);
    final decoded = jsonDecode(utf8.decode(decompressed));
    if (decoded is! Map) {
      throw const FormatException('Knowledge pack root must be a JSON object.');
    }
    return applyPackMap(
      Map<String, dynamic>.from(decoded),
      storageBytes: gzippedBytes.length,
      verifiedSha256: actualSha256,
    );
  }

  /// Atomically upserts an already-decoded knowledge pack payload.
  SaraKbManifest applyPackMap(
    Map<String, dynamic> pack, {
    int? storageBytes,
    String? verifiedSha256,
  }) {
    final manifestJson = pack['manifest'];
    if (manifestJson is! Map) {
      throw const FormatException('Knowledge pack missing manifest object.');
    }
    final manifest =
        SaraKbManifest.fromJson(Map<String, dynamic>.from(manifestJson));

    final rawNodes = pack['nodes'];
    final rawLocalized = pack['localized'];
    final rawEdges = pack['edges'];
    final rawEmbeddings = pack['embeddings'];
    if (rawNodes is! List || rawLocalized is! List || rawEdges is! List) {
      throw const FormatException(
        'Knowledge pack must include nodes, localized, and edges lists.',
      );
    }

    final nodes = rawNodes
        .map((e) => SaraKbNode.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(growable: false);
    final localized = rawLocalized
        .map((e) =>
            SaraKbLocalizedContent.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(growable: false);
    final edges = rawEdges
        .map((e) => SaraKbEdge.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(growable: false);
    final embeddings = rawEmbeddings is List
        ? rawEmbeddings
            .map((e) => SaraKbEmbeddingRecord.fromJson(
                Map<String, dynamic>.from(e as Map)))
            .toList(growable: false)
        : const <SaraKbEmbeddingRecord>[];

    final appliedAt = DateTime.now().toUtc().toIso8601String();
    final bytes = storageBytes ?? manifest.storageBytes ?? 0;
    final recordedSha256 = verifiedSha256 ?? manifest.sha256;

    final db = _db;
    if (db == null) {
      return _fallback!.applyPack(
        manifest: manifest,
        recordedSha256: recordedSha256,
        appliedAt: appliedAt,
        storageBytes: bytes,
        nodes: nodes,
        localized: localized,
        edges: edges,
        embeddings: embeddings,
      );
    }

    db.execute('BEGIN IMMEDIATE;');
    try {
      final manifestStmt = db.prepare('''
        INSERT INTO kb_manifest
          (pack_id, version, sha256, encoder_version, applied_at, storage_bytes)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(pack_id) DO UPDATE SET
          version = excluded.version,
          sha256 = excluded.sha256,
          encoder_version = excluded.encoder_version,
          applied_at = excluded.applied_at,
          storage_bytes = excluded.storage_bytes;
      ''');
      try {
        manifestStmt.execute([
          manifest.packId,
          manifest.version,
          recordedSha256,
          manifest.encoderVersion,
          appliedAt,
          bytes,
        ]);
      } finally {
        manifestStmt.close();
      }

      final nodeStmt = db.prepare('''
        INSERT INTO kb_nodes
          (node_id, pillar, node_kind, is_time_sensitive, effective_fy,
           effective_from, last_verified_at, calculator_id, disclaimer_kind)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(node_id) DO UPDATE SET
          pillar = excluded.pillar,
          node_kind = excluded.node_kind,
          is_time_sensitive = excluded.is_time_sensitive,
          effective_fy = excluded.effective_fy,
          effective_from = excluded.effective_from,
          last_verified_at = excluded.last_verified_at,
          calculator_id = excluded.calculator_id,
          disclaimer_kind = excluded.disclaimer_kind;
      ''');
      try {
        for (final node in nodes) {
          nodeStmt.execute([
            node.nodeId,
            node.pillar.wireName,
            node.nodeKind.wireName,
            node.isTimeSensitive ? 1 : 0,
            node.effectiveFy,
            node.effectiveFrom,
            node.lastVerifiedAt,
            node.calculatorId,
            node.disclaimerKind.wireName,
          ]);
        }
      } finally {
        nodeStmt.close();
      }

      final locStmt = db.prepare('''
        INSERT INTO kb_node_localized
          (node_id, lang, title, summary_concise, body_detailed,
           body_simple_steps, example_india, keywords_synonym)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(node_id, lang) DO UPDATE SET
          title = excluded.title,
          summary_concise = excluded.summary_concise,
          body_detailed = excluded.body_detailed,
          body_simple_steps = excluded.body_simple_steps,
          example_india = excluded.example_india,
          keywords_synonym = excluded.keywords_synonym;
      ''');
      final ftsDeleteStmt = db.prepare(
        'DELETE FROM kb_fts WHERE node_id = ? AND lang = ?;',
      );
      final ftsInsertStmt = db.prepare('''
        INSERT INTO kb_fts
          (node_id, lang, title, keywords_synonym, summary_concise, body_detailed)
        VALUES (?, ?, ?, ?, ?, ?);
      ''');
      try {
        for (final item in localized) {
          locStmt.execute([
            item.nodeId,
            item.lang,
            item.title,
            item.summaryConcise,
            item.bodyDetailed,
            item.bodySimpleSteps,
            item.exampleIndia,
            item.keywordsSynonym,
          ]);
          ftsDeleteStmt.execute([item.nodeId, item.lang]);
          ftsInsertStmt.execute([
            item.nodeId,
            item.lang,
            item.title,
            item.keywordsSynonym,
            item.summaryConcise,
            item.bodyDetailed,
          ]);
        }
      } finally {
        locStmt.close();
        ftsDeleteStmt.close();
        ftsInsertStmt.close();
      }

      if (embeddings.isNotEmpty) {
        final embStmt = db.prepare('''
          INSERT INTO kb_embeddings
            (node_id, dim, quant_scale, quant_zero, vec_int8, encoder_version)
          VALUES (?, ?, ?, ?, ?, ?)
          ON CONFLICT(node_id) DO UPDATE SET
            dim = excluded.dim,
            quant_scale = excluded.quant_scale,
            quant_zero = excluded.quant_zero,
            vec_int8 = excluded.vec_int8,
            encoder_version = excluded.encoder_version;
        ''');
        try {
          for (final emb in embeddings) {
            final blob = Uint8List.view(
              emb.vecInt8.buffer,
              emb.vecInt8.offsetInBytes,
              emb.vecInt8.lengthInBytes,
            );
            embStmt.execute([
              emb.nodeId,
              emb.dim,
              emb.quantScale,
              emb.quantZero,
              blob,
              manifest.encoderVersion,
            ]);
          }
        } finally {
          embStmt.close();
        }
      }

      final edgeStmt = db.prepare('''
        INSERT INTO kb_edges
          (src_node_id, rel_type, dst_node_id, weight, condition_json)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(src_node_id, rel_type, dst_node_id) DO UPDATE SET
          weight = excluded.weight,
          condition_json = excluded.condition_json;
      ''');
      try {
        for (final edge in edges) {
          edgeStmt.execute([
            edge.srcNodeId,
            edge.relType.wireName,
            edge.dstNodeId,
            edge.weight,
            edge.conditionJson == null ? null : jsonEncode(edge.conditionJson),
          ]);
        }
      } finally {
        edgeStmt.close();
      }

      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }

    return SaraKbManifest(
      packId: manifest.packId,
      version: manifest.version,
      sha256: recordedSha256,
      encoderVersion: manifest.encoderVersion,
      nodeCount: manifest.nodeCount,
      edgeCount: manifest.edgeCount,
      generatedAt: manifest.generatedAt,
      appliedAt: appliedAt,
      storageBytes: bytes,
    );
  }

  /// Lists all applied knowledge packs ordered by `pack_id`.
  List<SaraKbManifest> getAppliedManifests() {
    final db = _db;
    if (db == null) return _fallback!.getAppliedManifests();
    final rows = db.select('''
      SELECT m.pack_id, m.version, m.sha256, m.encoder_version,
             m.applied_at, m.storage_bytes,
             (SELECT COUNT(*) FROM kb_nodes) AS node_count,
             (SELECT COUNT(*) FROM kb_edges) AS edge_count
      FROM kb_manifest m
      ORDER BY m.pack_id ASC;
    ''');
    return rows
        .map(
          (row) => SaraKbManifest(
            packId: row['pack_id'] as String,
            version: (row['version'] as num).toInt(),
            sha256: row['sha256'] as String,
            encoderVersion: row['encoder_version'] as String,
            nodeCount: (row['node_count'] as num).toInt(),
            edgeCount: (row['edge_count'] as num).toInt(),
            generatedAt: row['applied_at'] as String,
            appliedAt: row['applied_at'] as String,
            storageBytes: (row['storage_bytes'] as num).toInt(),
          ),
        )
        .toList(growable: false);
  }

  /// Performs hybrid FTS5 BM25 + INT8 cosine vector retrieval fused via RRF.
  List<SaraKbSearchHit> searchHybrid({
    required String query,
    List<double>? queryEmbedding,
    String? encoderVersion,
    String preferredLang = 'en',
    int limit = 5,
  }) {
    if (limit <= 0) return const <SaraKbSearchHit>[];
    final lang = _normalizeLang(preferredLang);
    final lexicalRanked = _searchLexical(query, limit: 20);
    final vectorRanked = queryEmbedding == null || queryEmbedding.isEmpty
        ? const <String, int>{}
        : _searchVector(
            queryEmbedding,
            limit: 20,
            encoderVersion: encoderVersion,
          );

    if (lexicalRanked.isEmpty && vectorRanked.isEmpty) {
      return const <SaraKbSearchHit>[];
    }

    final candidateIds = <String>{
      ...lexicalRanked.keys,
      ...vectorRanked.keys,
    };

    const rrfK = 60.0;
    final loadedCandidates = _loadNodesWithLocalized(
      candidateIds.toList(growable: false),
      preferredLang: lang,
    );
    final queryTokens = _meaningfulQueryTokens(query);
    final lowerQuery = query.toLowerCase();
    final isAssessmentQuery = RegExp(
      r'\b(check|eligib\w*|ready|enough|how\s+much|calculate|estimate|basics?|what\s+is|explain|guide|achieve|plan)\b',
    ).hasMatch(lowerQuery);

    final scored = <({
      String nodeId,
      double score,
      bool matchedLexical,
      bool matchedVector,
    })>[];

    for (final nodeId in candidateIds) {
      final lexRank = lexicalRanked[nodeId];
      final vecRank = vectorRanked[nodeId];
      var rrf = 0.0;
      if (lexRank != null) rrf += 1.0 / (rrfK + lexRank);
      if (vecRank != null) rrf += 1.0 / (rrfK + vecRank);

      final pair = loadedCandidates[nodeId];
      if (pair != null && queryTokens.isNotEmpty) {
        final titleTokens = _meaningfulQueryTokens(pair.content.title);
        final matchedTitleCount = queryTokens
            .where(
              (t) => titleTokens.any(
                (tt) =>
                    tt == t ||
                    (t.length >= 4 && tt.startsWith(t)) ||
                    (tt.length >= 4 && t.startsWith(tt)),
              ),
            )
            .length;
        if (matchedTitleCount > 0 && titleTokens.isNotEmpty) {
          final titlePrecision = matchedTitleCount / titleTokens.length;
          final titleCoverage = matchedTitleCount / queryTokens.length;
          // Reward concise canonical titles where most title words match the query;
          // penalize niche leaf titles packed with unrelated extra topics.
          rrf += (0.008 * titleCoverage) + (0.006 * titlePrecision);
          if (isAssessmentQuery) {
            if (pair.node.calculatorId != null &&
                pair.node.calculatorId!.isNotEmpty) {
              rrf += 0.004;
            }
            if (pair.node.nodeKind == SaraKbNodeKind.concept ||
                pair.node.nodeKind == SaraKbNodeKind.instrument ||
                pair.node.nodeKind == SaraKbNodeKind.comparison ||
                pair.node.nodeKind == SaraKbNodeKind.taxRule) {
              rrf += 0.0025;
            }
          }
        }
      }

      scored.add((
        nodeId: nodeId,
        score: rrf,
        matchedLexical: lexRank != null,
        matchedVector: vecRank != null,
      ));
    }

    scored.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      if (cmp != 0) return cmp;
      return a.nodeId.compareTo(b.nodeId);
    });

    final top = scored.take(limit).toList(growable: false);

    final hits = <SaraKbSearchHit>[];
    for (final item in top) {
      final pair = loadedCandidates[item.nodeId];
      if (pair == null) continue;
      hits.add(SaraKbSearchHit(
        node: pair.node,
        content: pair.content,
        score: item.score,
        matchedByLexical: item.matchedLexical,
        matchedByVector: item.matchedVector,
      ));
    }
    return hits;
  }

  static const Set<String> _rankStopWords = <String>{
    'a', 'an', 'the', 'is', 'are', 'am', 'was', 'were', 'be', 'been', 'being',
    'can', 'could', 'should', 'would', 'will', 'do', 'does', 'did', 'have',
    'has', 'had', 'i', 'me', 'my', 'we', 'our', 'you', 'your', 'it', 'its',
    'this', 'that', 'these', 'those', 'of', 'in', 'on', 'at', 'to', 'for',
    'with', 'by', 'from', 'about', 'as', 'into', 'and', 'or', 'but', 'if',
    'what', 'how', 'when', 'where', 'why', 'which', 'who', 'tell', 'explain',
    'please', 'help', 'check', 'vs', 'versus',
  };

  static Set<String> _meaningfulQueryTokens(String text) {
    final matches = RegExp(r'[a-z0-9]+').allMatches(text.toLowerCase());
    final tokens = <String>{};
    for (final m in matches) {
      final tok = m.group(0)!;
      if (tok.length <= 1 || _rankStopWords.contains(tok)) continue;
      tokens.add(tok);
    }
    return tokens;
  }

  /// Expands up to [maxDepth] hops around [anchors] using a SQLite recursive CTE.
  SaraKbTraversalResult expandGraph(
    List<SaraKbSearchHit> anchors, {
    String preferredLang = 'en',
    int maxDepth = 2,
  }) {
    if (anchors.isEmpty) {
      return const SaraKbTraversalResult(
        anchors: <SaraKbSearchHit>[],
        relatedNodes: <String, ({SaraKbNode node, SaraKbLocalizedContent content})>{},
        edges: <SaraKbEdge>[],
        followUpPrompts: <String>[],
        calculatorIds: <String>[],
        topScore: 0.0,
      );
    }

    final lang = _normalizeLang(preferredLang);
    final clampedDepth = maxDepth.clamp(1, 3);
    final db = _db;
    if (db == null) {
      return _fallback!.expandGraph(
        anchors,
        preferredLang: lang,
        maxDepth: clampedDepth,
      );
    }
    final anchorIds = anchors.map((a) => a.node.nodeId).toList(growable: false);
    final placeholders = List<String>.filled(anchorIds.length, '?').join(', ');

    final sql = '''
      WITH RECURSIVE graph_walk(src_node_id, rel_type, dst_node_id, weight, condition_json, depth, visited_path) AS (
        SELECT e.src_node_id, e.rel_type, e.dst_node_id, e.weight, e.condition_json, 1,
               ',' || e.src_node_id || ',' || e.dst_node_id || ','
        FROM kb_edges e
        WHERE e.src_node_id IN ($placeholders)
        UNION ALL
        SELECT e.dst_node_id AS src_node_id, e.rel_type, e.src_node_id AS dst_node_id,
               e.weight, e.condition_json, 1,
               ',' || e.dst_node_id || ',' || e.src_node_id || ','
        FROM kb_edges e
        WHERE e.dst_node_id IN ($placeholders)
          AND e.rel_type IN ('compared_with', 'alternative_to')
        UNION ALL
        SELECT e.src_node_id, e.rel_type, e.dst_node_id, e.weight, e.condition_json,
               w.depth + 1,
               w.visited_path || e.dst_node_id || ','
        FROM kb_edges e
        JOIN graph_walk w ON e.src_node_id = w.dst_node_id
        WHERE w.depth < ?
          AND INSTR(w.visited_path, ',' || e.dst_node_id || ',') = 0
      )
      SELECT DISTINCT src_node_id, rel_type, dst_node_id, weight, condition_json
      FROM graph_walk
      ORDER BY weight DESC, rel_type ASC, dst_node_id ASC;
    ''';

    final rows = db.select(sql, [...anchorIds, ...anchorIds, clampedDepth]);
    final edges = <SaraKbEdge>[];
    final seenEdgeKeys = <String>{};
    final relatedIds = <String>{};
    final anchorIdSet = anchorIds.toSet();

    for (final row in rows) {
      final src = row['src_node_id'] as String;
      final rel = row['rel_type'] as String;
      final dst = row['dst_node_id'] as String;
      final key = '$src|$rel|$dst';
      if (!seenEdgeKeys.add(key)) continue;

      Map<String, dynamic>? cond;
      final rawCond = row['condition_json'] as String?;
      if (rawCond != null && rawCond.trim().isNotEmpty) {
        final decoded = jsonDecode(rawCond);
        if (decoded is Map) {
          cond = Map<String, dynamic>.from(decoded);
        }
      }

      edges.add(SaraKbEdge(
        srcNodeId: src,
        relType: SaraKbEdgeType.parse(rel),
        dstNodeId: dst,
        weight: (row['weight'] as num).toDouble(),
        conditionJson: cond,
      ));
      if (!anchorIdSet.contains(dst)) relatedIds.add(dst);
      if (!anchorIdSet.contains(src)) relatedIds.add(src);
    }

    final relatedNodes = _loadNodesWithLocalized(
      relatedIds.toList(growable: false),
      preferredLang: lang,
    );

    return _buildTraversalResult(
      anchors: anchors,
      relatedNodes: relatedNodes,
      edges: edges,
      anchorIdSet: anchorIdSet,
      preferredLang: lang,
    );
  }

  static SaraKbTraversalResult _buildTraversalResult({
    required List<SaraKbSearchHit> anchors,
    required Map<String, ({SaraKbNode node, SaraKbLocalizedContent content})>
        relatedNodes,
    required List<SaraKbEdge> edges,
    required Set<String> anchorIdSet,
    required String preferredLang,
  }) {
    final followUps = <String>[];
    final seenFollowUps = <String>{};
    final calculatorIds = <String>[];
    final seenCalcIds = <String>{};

    for (final anchor in anchors) {
      final calcId = anchor.node.calculatorId;
      if (calcId != null && seenCalcIds.add(calcId)) {
        calculatorIds.add(calcId);
      }
    }
    for (final related in relatedNodes.values) {
      final calcId = related.node.calculatorId;
      if (calcId != null && seenCalcIds.add(calcId)) {
        calculatorIds.add(calcId);
      }
    }

    for (final edge in edges) {
      if (edge.relType == SaraKbEdgeType.calculatedBy &&
          seenCalcIds.add(edge.dstNodeId)) {
        calculatorIds.add(edge.dstNodeId);
      }
      if (edge.relType == SaraKbEdgeType.followUp &&
          anchorIdSet.contains(edge.srcNodeId)) {
        final promptKey =
            preferredLang == 'hinglish' ? 'prompt_hinglish' : 'prompt_en';
        final condPrompt =
            (edge.conditionJson?[promptKey] ?? edge.conditionJson?['prompt_en'])
                ?.toString()
                .trim();
        final targetTitle = relatedNodes[edge.dstNodeId]?.content.title ??
            anchors
                .where((a) => a.node.nodeId == edge.dstNodeId)
                .map((a) => a.content.title)
                .firstOrNull;
        final label = (condPrompt != null && condPrompt.isNotEmpty)
            ? condPrompt
            : targetTitle;
        if (label != null &&
            label.isNotEmpty &&
            seenFollowUps.add(label.toLowerCase())) {
          followUps.add(label);
        }
      }
    }

    return SaraKbTraversalResult(
      anchors: anchors,
      relatedNodes: relatedNodes,
      edges: edges,
      followUpPrompts: followUps,
      calculatorIds: calculatorIds,
      topScore: anchors.first.score,
    );
  }

  /// Stores or updates a local conversation summary & optional embedding vector.
  void upsertConversationSummary({
    required String conversationUuid,
    String? ownerUid,
    required String summaryHash,
    required String title,
    required String description,
    required List<String> tags,
    Int8List? vecInt8,
    int? updatedAtMs,
  }) {
    final ts = updatedAtMs ?? DateTime.now().millisecondsSinceEpoch;
    final db = _db;
    if (db == null) {
      _fallback!.upsertConversationSummary(
        conversationUuid: conversationUuid,
        ownerUid: ownerUid,
        summaryHash: summaryHash,
        title: title,
        description: description,
        tags: tags,
        updatedAtMs: ts,
      );
      return;
    }
    final blob = vecInt8 == null
        ? null
        : Uint8List.view(
            vecInt8.buffer,
            vecInt8.offsetInBytes,
            vecInt8.lengthInBytes,
          );
    final stmt = db.prepare('''
      INSERT INTO local_conversation_index
        (conversation_uuid, owner_uid, summary_hash, title, description, tags_json, vec_int8, updated_at_ms)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(conversation_uuid) DO UPDATE SET
        owner_uid = excluded.owner_uid,
        summary_hash = excluded.summary_hash,
        title = excluded.title,
        description = excluded.description,
        tags_json = excluded.tags_json,
        vec_int8 = excluded.vec_int8,
        updated_at_ms = excluded.updated_at_ms;
    ''');
    try {
      stmt.execute([
        conversationUuid,
        ownerUid,
        summaryHash,
        title,
        description,
        jsonEncode(tags),
        blob,
        ts,
      ]);
    } finally {
      stmt.close();
    }
  }

  /// Lists local conversation summaries filtered by [ownerUid] (or local-only if null).
  List<LocalConversationIndexEntry> listConversationSummaries({
    String? ownerUid,
    int limit = 50,
  }) {
    final db = _db;
    if (db == null) {
      return _fallback!.listConversationSummaries(
        ownerUid: ownerUid,
        limit: limit,
      );
    }
    final rows = ownerUid == null
        ? db.select(
            'SELECT conversation_uuid, owner_uid, summary_hash, title, description, tags_json, updated_at_ms '
            'FROM local_conversation_index WHERE owner_uid IS NULL '
            'ORDER BY updated_at_ms DESC LIMIT ?;',
            [limit],
          )
        : db.select(
            'SELECT conversation_uuid, owner_uid, summary_hash, title, description, tags_json, updated_at_ms '
            'FROM local_conversation_index WHERE owner_uid = ? '
            'ORDER BY updated_at_ms DESC LIMIT ?;',
            [ownerUid, limit],
          );

    return rows.map((row) {
      final decodedTags = jsonDecode(row['tags_json'] as String);
      final tags = decodedTags is List
          ? decodedTags.map((e) => e.toString()).toList(growable: false)
          : const <String>[];
      return LocalConversationIndexEntry(
        conversationUuid: row['conversation_uuid'] as String,
        ownerUid: row['owner_uid'] as String?,
        summaryHash: row['summary_hash'] as String,
        title: row['title'] as String,
        description: row['description'] as String,
        tags: tags,
        updatedAtMs: (row['updated_at_ms'] as num).toInt(),
      );
    }).toList(growable: false);
  }

  /// Loads an in-progress durable slot-filling turn for [conversationKey].
  SaraLocalSlotTurn? loadSlotTurn(String conversationKey) {
    final db = _db;
    if (db == null) return _fallback!.loadSlotTurn(conversationKey);
    final rows = db.select(
      'SELECT turn_json FROM local_slot_turns WHERE conversation_key = ? LIMIT 1;',
      [conversationKey],
    );
    if (rows.isEmpty) return null;
    try {
      final decoded = jsonDecode(rows.single['turn_json'] as String);
      if (decoded is Map) {
        return SaraLocalSlotTurn.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Persists an in-progress durable slot-filling turn for [conversationKey].
  void saveSlotTurn(String conversationKey, SaraLocalSlotTurn turn) {
    final encoded = jsonEncode(turn.toJson());
    final db = _db;
    if (db == null) {
      _fallback!.saveSlotTurn(conversationKey, turn);
      return;
    }
    final stmt = db.prepare('''
      INSERT INTO local_slot_turns (conversation_key, turn_json, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(conversation_key) DO UPDATE SET
        turn_json = excluded.turn_json,
        updated_at = excluded.updated_at;
    ''');
    try {
      stmt.execute([conversationKey, encoded, turn.updatedAtIso]);
    } finally {
      stmt.close();
    }
  }

  /// Clears any saved slot-filling turn for [conversationKey].
  void clearSlotTurn(String conversationKey) {
    final db = _db;
    if (db == null) {
      _fallback!.clearSlotTurn(conversationKey);
      return;
    }
    final stmt = db.prepare(
      'DELETE FROM local_slot_turns WHERE conversation_key = ?;',
    );
    try {
      stmt.execute([conversationKey]);
    } finally {
      stmt.close();
    }
  }

  /// Reads a persisted KB sync preference value for [key].
  String? getSyncPref(String key) {
    final db = _db;
    if (db == null) return _fallback!.getSyncPref(key);
    final rows = db.select(
      'SELECT pref_value FROM kb_sync_prefs WHERE pref_key = ? LIMIT 1;',
      [key],
    );
    return rows.isEmpty ? null : rows.single['pref_value'] as String?;
  }

  /// Persists a KB sync preference [value] for [key].
  void setSyncPref(String key, String value) {
    final db = _db;
    if (db == null) {
      _fallback!.setSyncPref(key, value);
      return;
    }
    final stmt = db.prepare('''
      INSERT INTO kb_sync_prefs (pref_key, pref_value)
      VALUES (?, ?)
      ON CONFLICT(pref_key) DO UPDATE SET
        pref_value = excluded.pref_value;
    ''');
    try {
      stmt.execute([key, value]);
    } finally {
      stmt.close();
    }
  }

  /// Removes a persisted KB sync preference for [key].
  void deleteSyncPref(String key) {
    final db = _db;
    if (db == null) {
      _fallback!.deleteSyncPref(key);
      return;
    }
    final stmt = db.prepare(
      'DELETE FROM kb_sync_prefs WHERE pref_key = ?;',
    );
    try {
      stmt.execute([key]);
    } finally {
      stmt.close();
    }
  }

  Map<String, int> _searchLexical(String query, {required int limit}) {
    final db = _db;
    if (db == null) return _fallback!.searchLexical(query, limit: limit);
    final ftsMatch = buildSafeFtsQuery(query);
    if (ftsMatch == null) return const <String, int>{};

    final tokens = _extractQueryTokens(query);
    final bigrams = _extractQueryBigrams(tokens);

    final rows = db.select(
      '''
      SELECT node_id, title, keywords_synonym,
             bm25(kb_fts, 20.0, 12.0, 3.0, 0.5) AS best_rank
      FROM kb_fts
      WHERE kb_fts MATCH ?
      ORDER BY best_rank ASC, node_id ASC
      LIMIT ?;
      ''',
      [ftsMatch, limit * 4],
    );

    final bestByNode = <String, double>{};
    for (final row in rows) {
      final nodeId = row['node_id'] as String;
      final title = (row['title'] as String? ?? '').toLowerCase();
      final kw = (row['keywords_synonym'] as String? ?? '').toLowerCase();
      final rawBm25 = (row['best_rank'] as num).toDouble();
      // FTS5 bm25() is negative (more negative = stronger match).
      var score = -rawBm25;
      for (final phrase in bigrams) {
        if (title.contains(phrase)) score += 12.0;
        if (kw.contains(phrase)) score += 6.0;
      }
      final prev = bestByNode[nodeId];
      if (prev == null || score > prev) {
        bestByNode[nodeId] = score;
      }
    }

    final sorted = bestByNode.entries.toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });

    final ranked = <String, int>{};
    for (final item in sorted.take(limit)) {
      ranked[item.key] = ranked.length + 1;
    }
    return ranked;
  }

  /// Returns the highest cosine similarity across stored KB vectors for
  /// [queryEmbedding] (filtered by [encoderVersion] when provided).
  double bestVectorCosine(
    List<double> queryEmbedding, {
    String? encoderVersion,
  }) {
    final db = _db;
    if (db == null) {
      return _fallback!.bestVectorCosine(
        queryEmbedding,
        encoderVersion: encoderVersion,
      );
    }
    var normSqQ = 0.0;
    for (final v in queryEmbedding) {
      if (!v.isFinite) return 0.0;
      normSqQ += v * v;
    }
    if (normSqQ <= 0.0) return 0.0;
    final normQ = math.sqrt(normSqQ);

    final rows = encoderVersion != null
        ? db.select(
            'SELECT dim, quant_scale, quant_zero, vec_int8 '
            'FROM kb_embeddings WHERE encoder_version = ?;',
            [encoderVersion],
          )
        : db.select(
            'SELECT dim, quant_scale, quant_zero, vec_int8 FROM kb_embeddings;',
          );
    var best = 0.0;
    for (final row in rows) {
      final dim = (row['dim'] as num).toInt();
      if (dim != queryEmbedding.length) continue;
      final scale = (row['quant_scale'] as num).toDouble();
      final zero = (row['quant_zero'] as num).toInt();
      final rawBytes = row['vec_int8'] as Uint8List;
      if (rawBytes.length != dim) continue;
      final vec = Int8List.view(
        rawBytes.buffer,
        rawBytes.offsetInBytes,
        rawBytes.lengthInBytes,
      );
      final cosine = _cosineSimilarity(queryEmbedding, normQ, vec, scale, zero);
      if (cosine > best) best = cosine;
    }
    return best;
  }

  /// Extracts normalized non-stopword query tokens for lexical/title checks.
  static List<String> extractMeaningfulTokens(String query) =>
      _extractQueryTokens(query);

  static List<String> _extractQueryBigrams(List<String> tokens) {
    if (tokens.length < 2) return const <String>[];
    final out = <String>[];
    for (var i = 0; i < tokens.length - 1; i++) {
      out.add('${tokens[i]} ${tokens[i + 1]}');
    }
    return out;
  }

  Map<String, int> _searchVector(
    List<double> queryEmbedding, {
    required int limit,
    String? encoderVersion,
  }) {
    final db = _db;
    if (db == null) {
      return _fallback!.searchVector(
        queryEmbedding,
        limit: limit,
        encoderVersion: encoderVersion,
      );
    }
    var normSqQ = 0.0;
    for (final v in queryEmbedding) {
      if (!v.isFinite) return const <String, int>{};
      normSqQ += v * v;
    }
    if (normSqQ <= 0.0) return const <String, int>{};
    final normQ = math.sqrt(normSqQ);

    final rows = encoderVersion != null
        ? db.select(
            'SELECT node_id, dim, quant_scale, quant_zero, vec_int8 '
            'FROM kb_embeddings WHERE encoder_version = ?;',
            [encoderVersion],
          )
        : db.select(
            'SELECT node_id, dim, quant_scale, quant_zero, vec_int8 FROM kb_embeddings;',
          );
    final sims = <({String nodeId, double cosine})>[];
    for (final row in rows) {
      final dim = (row['dim'] as num).toInt();
      if (dim != queryEmbedding.length) continue;
      final scale = (row['quant_scale'] as num).toDouble();
      final zero = (row['quant_zero'] as num).toInt();
      final rawBytes = row['vec_int8'] as Uint8List;
      if (rawBytes.length != dim) continue;

      final vec = Int8List.view(
        rawBytes.buffer,
        rawBytes.offsetInBytes,
        rawBytes.lengthInBytes,
      );
      final cosine = _cosineSimilarity(queryEmbedding, normQ, vec, scale, zero);
      if (cosine > 0.0) {
        sims.add((nodeId: row['node_id'] as String, cosine: cosine));
      }
    }

    return _rankCosineMatches(sims, limit: limit);
  }

  static double _cosineSimilarity(
    List<double> queryEmbedding,
    double normQ,
    Int8List vec,
    double scale,
    int zero,
  ) {
    final dim = queryEmbedding.length;
    if (vec.length != dim || normQ <= 0.0) return 0.0;
    var dot = 0.0;
    var normSqB = 0.0;
    for (var i = 0; i < dim; i++) {
      final dv = (vec[i] - zero) * scale;
      dot += queryEmbedding[i] * dv;
      normSqB += dv * dv;
    }
    if (normSqB <= 0.0) return 0.0;
    return dot / (normQ * math.sqrt(normSqB));
  }

  static Map<String, int> _rankCosineMatches(
    List<({String nodeId, double cosine})> sims, {
    required int limit,
  }) {
    sims.sort((a, b) {
      final cmp = b.cosine.compareTo(a.cosine);
      return cmp != 0 ? cmp : a.nodeId.compareTo(b.nodeId);
    });

    final ranked = <String, int>{};
    final capped = sims.take(limit).toList(growable: false);
    for (var i = 0; i < capped.length; i++) {
      ranked[capped[i].nodeId] = i + 1;
    }
    return ranked;
  }

  Map<String, ({SaraKbNode node, SaraKbLocalizedContent content})>
      _loadNodesWithLocalized(
    List<String> nodeIds, {
    required String preferredLang,
  }) {
    final db = _db;
    if (db == null) {
      return _fallback!.loadNodesWithLocalized(
        nodeIds,
        preferredLang: preferredLang,
      );
    }
    if (nodeIds.isEmpty) {
      return const <String, ({SaraKbNode node, SaraKbLocalizedContent content})>{};
    }
    final placeholders = List<String>.filled(nodeIds.length, '?').join(', ');
    final nodeRows = db.select(
      'SELECT node_id, pillar, node_kind, is_time_sensitive, effective_fy, '
      'effective_from, last_verified_at, calculator_id, disclaimer_kind '
      'FROM kb_nodes WHERE node_id IN ($placeholders);',
      nodeIds,
    );

    final nodesById = <String, SaraKbNode>{};
    for (final row in nodeRows) {
      final id = row['node_id'] as String;
      nodesById[id] = SaraKbNode(
        nodeId: id,
        pillar: SaraKbPillar.parse(row['pillar']),
        nodeKind: SaraKbNodeKind.parse(row['node_kind']),
        isTimeSensitive: (row['is_time_sensitive'] as num).toInt() == 1,
        effectiveFy: row['effective_fy'] as String?,
        effectiveFrom: row['effective_from'] as String?,
        lastVerifiedAt: row['last_verified_at'] as String?,
        calculatorId: row['calculator_id'] as String?,
        disclaimerKind: SaraKbDisclaimerKind.parse(row['disclaimer_kind']),
      );
    }

    final locRows = db.select(
      'SELECT node_id, lang, title, summary_concise, body_detailed, '
      'body_simple_steps, example_india, keywords_synonym '
      'FROM kb_node_localized WHERE node_id IN ($placeholders) '
      'AND lang IN (?, ?);',
      [...nodeIds, preferredLang, 'en'],
    );

    final localizedById = <String, SaraKbLocalizedContent>{};
    for (final row in locRows) {
      final id = row['node_id'] as String;
      final lang = row['lang'] as String;
      final existing = localizedById[id];
      if (existing != null && existing.lang == preferredLang) continue;
      localizedById[id] = SaraKbLocalizedContent(
        nodeId: id,
        lang: lang,
        title: row['title'] as String,
        summaryConcise: row['summary_concise'] as String,
        bodyDetailed: row['body_detailed'] as String,
        bodySimpleSteps: row['body_simple_steps'] as String,
        exampleIndia: row['example_india'] as String?,
        keywordsSynonym: (row['keywords_synonym'] as String?) ?? '',
      );
    }

    final out = <String, ({SaraKbNode node, SaraKbLocalizedContent content})>{};
    for (final id in nodeIds) {
      final node = nodesById[id];
      final content = localizedById[id];
      if (node != null && content != null) {
        out[id] = (node: node, content: content);
      }
    }
    return out;
  }

  /// Sanitizes an arbitrary user query into safe FTS5 `OR` prefix + bigram clauses.
  static String? buildSafeFtsQuery(String query) {
    final tokens = _extractQueryTokens(query);
    if (tokens.isEmpty) return null;
    final clauses = <String>[
      for (final phrase in _extractQueryBigrams(tokens)) '"$phrase"',
      for (final t in tokens) t.length >= 3 ? '$t*' : t,
    ];
    return clauses.isEmpty ? null : clauses.join(' OR ');
  }

  static List<String> _extractQueryTokens(String query) {
    final rawTokens = RegExp(r'[\p{L}\p{N}]+', unicode: true)
        .allMatches(query.toLowerCase())
        .map((m) => m.group(0)!)
        .where((t) => t.length >= 2 || RegExp(r'^[0-9]+$').hasMatch(t))
        .toList(growable: false);
    if (rawTokens.isEmpty) return const <String>[];

    final filtered = rawTokens
        .where((t) => !_stopWords.contains(t))
        .toList(growable: false);
    return (filtered.isNotEmpty ? filtered : rawTokens)
        .toSet()
        .take(12)
        .toList(growable: false);
  }

  static String _normalizeLang(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower == 'hinglish') return 'hinglish';
    if (lower == 'hi' || lower == 'hindi') return 'hi';
    return 'en';
  }
}

/// Pure-Dart in-memory mirror of the SQLite KB schema used seamlessly on Web
/// when an async WASM `CommonDatabase` has not been mounted yet.
class _SaraKbMemoryFallback {
  final Map<String, SaraKbManifest> _manifests = <String, SaraKbManifest>{};
  final Map<String, SaraKbNode> _nodes = <String, SaraKbNode>{};
  final Map<String, Map<String, SaraKbLocalizedContent>> _localized =
      <String, Map<String, SaraKbLocalizedContent>>{};
  final Map<String, SaraKbEmbeddingRecord> _embeddings =
      <String, SaraKbEmbeddingRecord>{};
  final Map<String, String> _embeddingEncoderVersions = <String, String>{};
  final Map<String, SaraKbEdge> _edges = <String, SaraKbEdge>{};
  final Map<String, LocalConversationIndexEntry> _conversations =
      <String, LocalConversationIndexEntry>{};
  final Map<String, String> _slotTurns = <String, String>{};
  final Map<String, String> _syncPrefs = <String, String>{};

  void clear() {
    _manifests.clear();
    _nodes.clear();
    _localized.clear();
    _embeddings.clear();
    _embeddingEncoderVersions.clear();
    _edges.clear();
    _conversations.clear();
    _slotTurns.clear();
    _syncPrefs.clear();
  }

  SaraKbManifest applyPack({
    required SaraKbManifest manifest,
    required String recordedSha256,
    required String appliedAt,
    required int storageBytes,
    required List<SaraKbNode> nodes,
    required List<SaraKbLocalizedContent> localized,
    required List<SaraKbEdge> edges,
    required List<SaraKbEmbeddingRecord> embeddings,
  }) {
    final applied = SaraKbManifest(
      packId: manifest.packId,
      version: manifest.version,
      sha256: recordedSha256,
      encoderVersion: manifest.encoderVersion,
      nodeCount: _nodes.length + nodes.length,
      edgeCount: _edges.length + edges.length,
      generatedAt: manifest.generatedAt,
      appliedAt: appliedAt,
      storageBytes: storageBytes,
    );
    _manifests[manifest.packId] = applied;
    for (final node in nodes) {
      _nodes[node.nodeId] = node;
    }
    for (final item in localized) {
      (_localized[item.nodeId] ??= <String, SaraKbLocalizedContent>{})[item.lang] =
          item;
    }
    for (final emb in embeddings) {
      _embeddings[emb.nodeId] = emb;
      _embeddingEncoderVersions[emb.nodeId] = manifest.encoderVersion;
    }
    for (final edge in edges) {
      _edges['${edge.srcNodeId}|${edge.relType.wireName}|${edge.dstNodeId}'] =
          edge;
    }
    return SaraKbManifest(
      packId: applied.packId,
      version: applied.version,
      sha256: applied.sha256,
      encoderVersion: applied.encoderVersion,
      nodeCount: _nodes.length,
      edgeCount: _edges.length,
      generatedAt: applied.generatedAt,
      appliedAt: appliedAt,
      storageBytes: storageBytes,
    );
  }

  List<SaraKbManifest> getAppliedManifests() {
    final ids = _manifests.keys.toList()..sort();
    return ids.map((id) {
      final m = _manifests[id]!;
      return SaraKbManifest(
        packId: m.packId,
        version: m.version,
        sha256: m.sha256,
        encoderVersion: m.encoderVersion,
        nodeCount: _nodes.length,
        edgeCount: _edges.length,
        generatedAt: m.generatedAt,
        appliedAt: m.appliedAt,
        storageBytes: m.storageBytes,
      );
    }).toList(growable: false);
  }

  Map<String, int> searchLexical(String query, {required int limit}) {
    final tokens = SaraKbDatabase._extractQueryTokens(query);
    if (tokens.isEmpty) return const <String, int>{};
    final bigrams = SaraKbDatabase._extractQueryBigrams(tokens);

    final scored = <({String nodeId, double score})>[];
    for (final entry in _localized.entries) {
      var bestScore = 0.0;
      for (final loc in entry.value.values) {
        final title = loc.title.toLowerCase();
        final kw = loc.keywordsSynonym.toLowerCase();
        final concise = loc.summaryConcise.toLowerCase();
        final detailed = loc.bodyDetailed.toLowerCase();
        var s = 0.0;
        for (final t in tokens) {
          if (title.contains(t)) s += 20.0;
          if (kw.contains(t)) s += 12.0;
          if (concise.contains(t)) s += 3.0;
          if (detailed.contains(t)) s += 0.5;
        }
        for (final phrase in bigrams) {
          if (title.contains(phrase)) s += 18.0;
          if (kw.contains(phrase)) s += 10.0;
        }
        if (s > bestScore) bestScore = s;
      }
      if (bestScore > 0.0) {
        scored.add((nodeId: entry.key, score: bestScore));
      }
    }
    scored.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      return cmp != 0 ? cmp : a.nodeId.compareTo(b.nodeId);
    });
    final ranked = <String, int>{};
    for (final item in scored.take(limit)) {
      ranked[item.nodeId] = ranked.length + 1;
    }
    return ranked;
  }

  double bestVectorCosine(
    List<double> queryEmbedding, {
    String? encoderVersion,
  }) {
    var normSqQ = 0.0;
    for (final v in queryEmbedding) {
      if (!v.isFinite) return 0.0;
      normSqQ += v * v;
    }
    if (normSqQ <= 0.0) return 0.0;
    final normQ = math.sqrt(normSqQ);

    var best = 0.0;
    for (final emb in _embeddings.values) {
      if (encoderVersion != null &&
          (_embeddingEncoderVersions[emb.nodeId] ?? '') != encoderVersion) {
        continue;
      }
      final cosine = SaraKbDatabase._cosineSimilarity(
        queryEmbedding,
        normQ,
        emb.vecInt8,
        emb.quantScale,
        emb.quantZero,
      );
      if (cosine > best) best = cosine;
    }
    return best;
  }

  Map<String, int> searchVector(
    List<double> queryEmbedding, {
    required int limit,
    String? encoderVersion,
  }) {
    var normSqQ = 0.0;
    for (final v in queryEmbedding) {
      if (!v.isFinite) return const <String, int>{};
      normSqQ += v * v;
    }
    if (normSqQ <= 0.0) return const <String, int>{};
    final normQ = math.sqrt(normSqQ);

    final sims = <({String nodeId, double cosine})>[];
    for (final emb in _embeddings.values) {
      if (encoderVersion != null &&
          (_embeddingEncoderVersions[emb.nodeId] ?? '') != encoderVersion) {
        continue;
      }
      final cosine = SaraKbDatabase._cosineSimilarity(
        queryEmbedding,
        normQ,
        emb.vecInt8,
        emb.quantScale,
        emb.quantZero,
      );
      if (cosine > 0.0) {
        sims.add((nodeId: emb.nodeId, cosine: cosine));
      }
    }
    return SaraKbDatabase._rankCosineMatches(sims, limit: limit);
  }

  Map<String, ({SaraKbNode node, SaraKbLocalizedContent content})>
      loadNodesWithLocalized(
    List<String> nodeIds, {
    required String preferredLang,
  }) {
    final out = <String, ({SaraKbNode node, SaraKbLocalizedContent content})>{};
    for (final id in nodeIds) {
      final node = _nodes[id];
      final byLang = _localized[id];
      final content = byLang?[preferredLang] ?? byLang?['en'];
      if (node != null && content != null) {
        out[id] = (node: node, content: content);
      }
    }
    return out;
  }

  SaraKbTraversalResult expandGraph(
    List<SaraKbSearchHit> anchors, {
    required String preferredLang,
    required int maxDepth,
  }) {
    final anchorIdSet = anchors.map((a) => a.node.nodeId).toSet();
    final collectedEdges = <SaraKbEdge>[];
    final seenEdgeKeys = <String>{};
    final relatedIds = <String>{};
    var frontier = Set<String>.from(anchorIdSet);

    for (var depth = 0; depth < maxDepth; depth++) {
      final nextFrontier = <String>{};
      for (final edge in _edges.values) {
        final forward = frontier.contains(edge.srcNodeId);
        final reverseSym = depth == 0 &&
            anchorIdSet.contains(edge.dstNodeId) &&
            (edge.relType == SaraKbEdgeType.comparedWith ||
                edge.relType == SaraKbEdgeType.alternativeTo);
        if (!forward && !reverseSym) continue;
        final normalized = reverseSym && !forward
            ? SaraKbEdge(
                srcNodeId: edge.dstNodeId,
                relType: edge.relType,
                dstNodeId: edge.srcNodeId,
                weight: edge.weight,
                conditionJson: edge.conditionJson,
              )
            : edge;
        final key =
            '${normalized.srcNodeId}|${normalized.relType.wireName}|${normalized.dstNodeId}';
        if (seenEdgeKeys.add(key)) {
          collectedEdges.add(normalized);
        }
        if (!anchorIdSet.contains(normalized.dstNodeId)) {
          relatedIds.add(normalized.dstNodeId);
          nextFrontier.add(normalized.dstNodeId);
        }
        if (!anchorIdSet.contains(normalized.srcNodeId)) {
          relatedIds.add(normalized.srcNodeId);
        }
      }
      if (nextFrontier.isEmpty) break;
      frontier = nextFrontier;
    }

    collectedEdges.sort((a, b) {
      final w = b.weight.compareTo(a.weight);
      if (w != 0) return w;
      final r = a.relType.wireName.compareTo(b.relType.wireName);
      return r != 0 ? r : a.dstNodeId.compareTo(b.dstNodeId);
    });

    final relatedNodes = loadNodesWithLocalized(
      relatedIds.toList(growable: false),
      preferredLang: preferredLang,
    );
    return SaraKbDatabase._buildTraversalResult(
      anchors: anchors,
      relatedNodes: relatedNodes,
      edges: collectedEdges,
      anchorIdSet: anchorIdSet,
      preferredLang: preferredLang,
    );
  }

  void upsertConversationSummary({
    required String conversationUuid,
    String? ownerUid,
    required String summaryHash,
    required String title,
    required String description,
    required List<String> tags,
    required int updatedAtMs,
  }) {
    _conversations[conversationUuid] = LocalConversationIndexEntry(
      conversationUuid: conversationUuid,
      ownerUid: ownerUid,
      summaryHash: summaryHash,
      title: title,
      description: description,
      tags: List<String>.unmodifiable(tags),
      updatedAtMs: updatedAtMs,
    );
  }

  List<LocalConversationIndexEntry> listConversationSummaries({
    String? ownerUid,
    required int limit,
  }) {
    final filtered = _conversations.values
        .where((e) => ownerUid == null ? e.ownerUid == null : e.ownerUid == ownerUid)
        .toList()
      ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return filtered.take(limit).toList(growable: false);
  }

  SaraLocalSlotTurn? loadSlotTurn(String conversationKey) {
    final raw = _slotTurns[conversationKey];
    if (raw == null) return null;
    try {
      return SaraLocalSlotTurn.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return null;
    }
  }

  void saveSlotTurn(String conversationKey, SaraLocalSlotTurn turn) {
    _slotTurns[conversationKey] = jsonEncode(turn.toJson());
  }

  void clearSlotTurn(String conversationKey) {
    _slotTurns.remove(conversationKey);
  }

  String? getSyncPref(String key) => _syncPrefs[key];

  void setSyncPref(String key, String value) {
    _syncPrefs[key] = value;
  }

  void deleteSyncPref(String key) {
    _syncPrefs.remove(key);
  }
}
