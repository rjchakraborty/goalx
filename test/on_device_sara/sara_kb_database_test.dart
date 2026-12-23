import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/kb/sara_kb_database.dart';
import 'package:sqlite3/sqlite3.dart' as ffi_sqlite;

void main() {
  late SaraKbDatabase db;
  late Uint8List seedBytes;
  late String seedSha256;

  setUp(() {
    db = SaraKbDatabase.inMemory();
    final manifestJson = jsonDecode(
      File('assets/sara_kb/manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    seedSha256 = manifestJson['sha256'] as String;
    seedBytes = File('assets/sara_kb/seed_pack.json.gz').readAsBytesSync();
  });

  tearDown(() {
    db.close();
  });

  test('loads bundled seed pack with SHA-256 verification and rejects tampering',
      () {
    final tampered = Uint8List.fromList(seedBytes);
    tampered[tampered.length - 1] ^= 0xFF;

    expect(
      () => db.applyPackBytes(tampered, expectedSha256: seedSha256),
      throwsA(isA<FormatException>()),
    );

    final applied = db.applyPackBytes(seedBytes, expectedSha256: seedSha256);
    expect(applied.packId, 'seed_indian_finance');
    expect(applied.nodeCount, greaterThanOrEqualTo(35));
    expect(applied.edgeCount, greaterThanOrEqualTo(50));

    final manifests = db.getAppliedManifests();
    expect(manifests, hasLength(1));
    expect(manifests.first.sha256, seedSha256);
  });

  test('FTS5 handles English, Hinglish, and punctuation-heavy queries safely',
      () {
    db.applyPackBytes(seedBytes, expectedSha256: seedSha256);

    final ppfVsElss = db.searchHybrid(query: 'PPF vs ELSS', preferredLang: 'en');
    expect(ppfVsElss, isNotEmpty);
    expect(
      ppfVsElss.any((h) => h.node.nodeId == 'schemes.ppf_vs_elss'),
      isTrue,
    );

    final hinglish80c = db.searchHybrid(
      query: '80C tax kaise bachaye?',
      preferredLang: 'hinglish',
    );
    expect(hinglish80c, isNotEmpty);
    expect(hinglish80c.first.content.lang, 'hinglish');
    expect(
      hinglish80c.any((h) => h.node.nodeId == 'tax.sec_80c'),
      isTrue,
    );

    final harassment = db.searchHybrid(
      query: 'loan app harassment 1930',
      preferredLang: 'en',
    );
    expect(harassment, isNotEmpty);
    expect(harassment.first.node.nodeId, 'safety.loan_app_harassment');

    final archiveHelp = db.searchHybrid(
      query: 'archive account?',
      preferredLang: 'en',
    );
    expect(archiveHelp, isNotEmpty);
    expect(archiveHelp.first.node.nodeId, 'help.account_archive');

    final punctuated = db.searchHybrid(
      query: 'What is 80CCD(1B) / NPS? ₹50,000!',
      preferredLang: 'en',
    );
    expect(punctuated, isNotEmpty);
  });

  test('hybrid INT8 vector cosine + RRF retrieves semantic match without lexical overlap',
      () {
    final packMap = <String, dynamic>{
      'manifest': {
        'packId': 'vector_test',
        'version': 1,
        'sha256': sha256.convert(utf8.encode('vector_test')).toString(),
        'encoderVersion': 'test-int8-v1',
        'nodeCount': 2,
        'edgeCount': 0,
        'generatedAt': '2026-12-03T00:00:00Z',
      },
      'nodes': [
        {
          'nodeId': 'node.alpha',
          'pillar': 'savings_fd',
          'nodeKind': 'concept',
          'isTimeSensitive': false,
          'disclaimerKind': 'none',
        },
        {
          'nodeId': 'node.beta',
          'pillar': 'taxation',
          'nodeKind': 'tax_rule',
          'isTimeSensitive': true,
          'effectiveFy': 'FY 2026-27',
          'lastVerifiedAt': '2026-12-01',
          'disclaimerKind': 'tax_verify',
        },
      ],
      'localized': [
        {
          'nodeId': 'node.alpha',
          'lang': 'en',
          'title': 'Alpha Liquidity',
          'summaryConcise': 'Short buffer concept.',
          'bodyDetailed': 'Detailed buffer text.',
          'bodySimpleSteps': 'Step 1.',
          'keywordsSynonym': 'cash',
        },
        {
          'nodeId': 'node.beta',
          'lang': 'en',
          'title': 'Beta Taxation',
          'summaryConcise': 'Tax rule summary.',
          'bodyDetailed': 'Detailed tax text.',
          'bodySimpleSteps': 'Step 1.',
          'keywordsSynonym': 'itr',
        },
      ],
      'edges': const <Map<String, dynamic>>[],
      'embeddings': [
        {
          'nodeId': 'node.alpha',
          'dim': 4,
          'quantScale': 0.01,
          'quantZero': 0,
          'vecInt8': [100, 0, 0, 0],
        },
        {
          'nodeId': 'node.beta',
          'dim': 4,
          'quantScale': 0.01,
          'quantZero': 0,
          'vecInt8': [0, 100, 0, 0],
        },
      ],
    };

    db.applyPackMap(packMap);

    final vectorOnlyHits = db.searchHybrid(
      query: 'unrelated query words',
      queryEmbedding: const [0.0, 0.99, 0.0, 0.0],
      limit: 2,
    );

    expect(vectorOnlyHits, hasLength(1));
    expect(vectorOnlyHits.first.node.nodeId, 'node.beta');
    expect(vectorOnlyHits.first.matchedByVector, isTrue);
    expect(vectorOnlyHits.first.matchedByLexical, isFalse);
  });

  test('expandGraph performs 1-2 hop recursive traversal and collects calculators & follow-ups',
      () {
    db.applyPackBytes(seedBytes, expectedSha256: seedSha256);

    final anchors = db.searchHybrid(
      query: 'Public Provident Fund PPF',
      preferredLang: 'en',
      limit: 2,
    );
    expect(anchors, isNotEmpty);

    final ppfAnchor = [
      anchors.firstWhere((h) => h.node.nodeId == 'schemes.ppf'),
    ];
    final traversal = db.expandGraph(
      ppfAnchor,
      preferredLang: 'en',
      maxDepth: 2,
    );

    expect(traversal.relatedNodes.containsKey('tax.sec_80c'), isTrue);
    expect(traversal.relatedNodes.containsKey('schemes.ppf_vs_elss'), isTrue);
    expect(traversal.calculatorIds, contains('calc.tax_regime'));
    expect(traversal.followUpPrompts, isNotEmpty);
  });

  test('upserts and lists local conversation summaries scoped by ownerUid', () {
    db.upsertConversationSummary(
      conversationUuid: 'conv-1',
      ownerUid: 'user-a',
      summaryHash: 'hash-1',
      title: 'Emergency fund target',
      description: 'Calculated 6-month buffer.',
      tags: const ['savings'],
      updatedAtMs: 1000,
    );
    db.upsertConversationSummary(
      conversationUuid: 'conv-2',
      ownerUid: null,
      summaryHash: 'hash-2',
      title: 'Signed-out SIP check',
      description: 'Checked step-up SIP.',
      tags: const ['portfolio'],
      updatedAtMs: 2000,
    );

    final userASummaries = db.listConversationSummaries(ownerUid: 'user-a');
    expect(userASummaries, hasLength(1));
    expect(userASummaries.first.title, 'Emergency fund target');

    final localOnly = db.listConversationSummaries(ownerUid: null);
    expect(localOnly, hasLength(1));
    expect(localOnly.first.conversationUuid, 'conv-2');
  });

  test('migrates v1 kb_embeddings to v2 encoder_version and isolates vector spaces',
      () {
    // 1. Create a legacy v1 SQLite database WITHOUT encoder_version column.
    final tempDir = Directory.systemTemp.createTempSync('sara-kb-v1-mig-');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final dbPath = '${tempDir.path}/legacy_v1.db';

    final rawV1 = ffi_sqlite.sqlite3.open(dbPath);
    rawV1.execute('''
      CREATE TABLE kb_manifest (
        pack_id TEXT PRIMARY KEY, version INTEGER NOT NULL, sha256 TEXT NOT NULL,
        encoder_version TEXT NOT NULL, applied_at TEXT NOT NULL, storage_bytes INTEGER NOT NULL DEFAULT 0
      );
      CREATE TABLE kb_nodes (
        node_id TEXT PRIMARY KEY, pillar TEXT NOT NULL, node_kind TEXT NOT NULL,
        is_time_sensitive INTEGER NOT NULL DEFAULT 0, effective_fy TEXT, effective_from TEXT,
        last_verified_at TEXT, calculator_id TEXT, disclaimer_kind TEXT NOT NULL DEFAULT 'none'
      );
      CREATE TABLE kb_node_localized (
        node_id TEXT NOT NULL, lang TEXT NOT NULL, title TEXT NOT NULL,
        summary_concise TEXT NOT NULL, body_detailed TEXT NOT NULL, body_simple_steps TEXT NOT NULL,
        example_india TEXT, keywords_synonym TEXT NOT NULL DEFAULT '',
        PRIMARY KEY (node_id, lang)
      );
      CREATE TABLE kb_embeddings (
        node_id TEXT PRIMARY KEY, dim INTEGER NOT NULL, quant_scale REAL NOT NULL,
        quant_zero INTEGER NOT NULL, vec_int8 BLOB NOT NULL
      );
    ''');
    rawV1.execute(
      "INSERT INTO kb_nodes VALUES ('legacy.node', 'savings_fd', 'concept', 0, NULL, NULL, NULL, NULL, 'none');",
    );
    rawV1.execute(
      "INSERT INTO kb_node_localized VALUES ('legacy.node', 'en', 'Legacy Node', 'Legacy summary', 'Legacy detail', 'Step 1', NULL, 'legacy');",
    );
    final blob = Uint8List.fromList(<int>[100, 0, 0, 0]);
    rawV1.execute(
      'INSERT INTO kb_embeddings (node_id, dim, quant_scale, quant_zero, vec_int8) VALUES (?, ?, ?, ?, ?);',
      ['legacy.node', 4, 0.01, 0, blob],
    );
    rawV1.close();

    // 2. Opening with SaraKbDatabase idempotently migrates encoder_version column.
    final migrated = SaraKbDatabase.openNativeFile(dbPath);
    addTearDown(migrated.close);

    migrated.applyPackMap({
      'manifest': {
        'packId': 'v2_pack',
        'version': 2,
        'sha256': sha256.convert(utf8.encode('v2_pack')).toString(),
        'encoderVersion': 'goalx-sara-nlu-v1',
        'nodeCount': 1,
        'edgeCount': 0,
        'generatedAt': '2026-12-04T00:00:00Z',
      },
      'nodes': [
        {
          'nodeId': 'v2.node',
          'pillar': 'savings_fd',
          'nodeKind': 'concept',
          'isTimeSensitive': false,
          'disclaimerKind': 'none',
        },
      ],
      'localized': [
        {
          'nodeId': 'v2.node',
          'lang': 'en',
          'title': 'V2 Node',
          'summaryConcise': 'V2 summary',
          'bodyDetailed': 'V2 detail',
          'bodySimpleSteps': 'Step 1',
          'keywordsSynonym': 'modern',
        },
      ],
      'edges': const <Map<String, dynamic>>[],
      'embeddings': [
        {
          'nodeId': 'v2.node',
          'dim': 4,
          'quantScale': 0.01,
          'quantZero': 0,
          'vecInt8': [0, 100, 0, 0],
        },
      ],
    });

    // Query vector aligned with legacy.node [1, 0, 0, 0] must NOT match when
    // filtering by encoderVersion = 'goalx-sara-nlu-v1'.
    final v2Only = migrated.searchHybrid(
      query: 'unrelated token',
      queryEmbedding: const [1.0, 0.0, 0.0, 0.0],
      encoderVersion: 'goalx-sara-nlu-v1',
      limit: 5,
    );
    expect(v2Only, isEmpty);

    final v2Match = migrated.searchHybrid(
      query: 'unrelated token',
      queryEmbedding: const [0.0, 1.0, 0.0, 0.0],
      encoderVersion: 'goalx-sara-nlu-v1',
      limit: 5,
    );
    expect(v2Match, hasLength(1));
    expect(v2Match.single.node.nodeId, 'v2.node');

    // Pure-Dart Web fallback also isolates vector spaces by encoderVersion.
    final memDb = SaraKbDatabase.pureInMemory();
    addTearDown(memDb.close);
    memDb.applyPackMap({
      'manifest': {
        'packId': 'old_pack',
        'version': 1,
        'sha256': sha256.convert(utf8.encode('old_pack')).toString(),
        'encoderVersion': 'legacy-enc',
        'nodeCount': 1,
        'edgeCount': 0,
        'generatedAt': '2026-12-03T00:00:00Z',
      },
      'nodes': [
        {
          'nodeId': 'old.node',
          'pillar': 'savings_fd',
          'nodeKind': 'concept',
          'isTimeSensitive': false,
        },
      ],
      'localized': [
        {
          'nodeId': 'old.node',
          'lang': 'en',
          'title': 'Old Node',
          'summaryConcise': 'Old summary',
          'bodyDetailed': 'Old detail',
          'bodySimpleSteps': 'Step 1',
        },
      ],
      'edges': const <Map<String, dynamic>>[],
      'embeddings': [
        {
          'nodeId': 'old.node',
          'dim': 4,
          'quantScale': 0.01,
          'quantZero': 0,
          'vecInt8': [100, 0, 0, 0],
        },
      ],
    });
    expect(
      memDb.searchHybrid(
        query: 'unrelated token',
        queryEmbedding: const [1.0, 0.0, 0.0, 0.0],
        encoderVersion: 'goalx-sara-nlu-v1',
      ),
      isEmpty,
    );
  });

  test('Day-0 FTS5 fallback ranks emergency fund nodes #1 for emergency planning queries',
      () {
    db.applyPackBytes(seedBytes, expectedSha256: seedSha256);

    final hits = db.searchHybrid(
      query: 'Explain emergency fund planning in India',
      preferredLang: 'en',
      limit: 5,
    );
    expect(hits, isNotEmpty);
    expect(hits.first.node.nodeId, startsWith('emergency.'));
  });
}
