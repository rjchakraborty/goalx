/// SQLite schema definitions for GoalX's on-device knowledge graph and
/// local conversation summary index.
class SaraKbSchema {
  SaraKbSchema._();

  static const int schemaVersion = 2;

  static const List<String> createStatements = <String>[
    'PRAGMA foreign_keys = ON;',
    '''
    CREATE TABLE IF NOT EXISTS kb_manifest (
      pack_id TEXT PRIMARY KEY,
      version INTEGER NOT NULL,
      sha256 TEXT NOT NULL,
      encoder_version TEXT NOT NULL,
      applied_at TEXT NOT NULL,
      storage_bytes INTEGER NOT NULL DEFAULT 0
    );
    ''',
    '''
    CREATE TABLE IF NOT EXISTS kb_nodes (
      node_id TEXT PRIMARY KEY,
      pillar TEXT NOT NULL,
      node_kind TEXT NOT NULL,
      is_time_sensitive INTEGER NOT NULL DEFAULT 0,
      effective_fy TEXT,
      effective_from TEXT,
      last_verified_at TEXT,
      calculator_id TEXT,
      disclaimer_kind TEXT NOT NULL DEFAULT 'none'
    );
    ''',
    '''
    CREATE TABLE IF NOT EXISTS kb_node_localized (
      node_id TEXT NOT NULL,
      lang TEXT NOT NULL,
      title TEXT NOT NULL,
      summary_concise TEXT NOT NULL,
      body_detailed TEXT NOT NULL,
      body_simple_steps TEXT NOT NULL,
      example_india TEXT,
      keywords_synonym TEXT NOT NULL DEFAULT '',
      PRIMARY KEY (node_id, lang),
      FOREIGN KEY (node_id) REFERENCES kb_nodes(node_id) ON DELETE CASCADE
    );
    ''',
    '''
    CREATE VIRTUAL TABLE IF NOT EXISTS kb_fts USING fts5(
      node_id UNINDEXED,
      lang UNINDEXED,
      title,
      keywords_synonym,
      summary_concise,
      body_detailed,
      tokenize='unicode61 remove_diacritics 2'
    );
    ''',
    '''
    CREATE TABLE IF NOT EXISTS kb_embeddings (
      node_id TEXT PRIMARY KEY,
      dim INTEGER NOT NULL,
      quant_scale REAL NOT NULL,
      quant_zero INTEGER NOT NULL,
      vec_int8 BLOB NOT NULL,
      encoder_version TEXT NOT NULL DEFAULT '',
      FOREIGN KEY (node_id) REFERENCES kb_nodes(node_id) ON DELETE CASCADE
    );
    ''',
    '''
    CREATE TABLE IF NOT EXISTS kb_edges (
      src_node_id TEXT NOT NULL,
      rel_type TEXT NOT NULL,
      dst_node_id TEXT NOT NULL,
      weight REAL NOT NULL DEFAULT 1.0,
      condition_json TEXT,
      PRIMARY KEY (src_node_id, rel_type, dst_node_id)
    );
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_kb_edges_dst
      ON kb_edges (dst_node_id, rel_type);
    ''',
    '''
    CREATE TABLE IF NOT EXISTS local_conversation_index (
      conversation_uuid TEXT PRIMARY KEY,
      owner_uid TEXT,
      summary_hash TEXT NOT NULL,
      title TEXT NOT NULL,
      description TEXT NOT NULL,
      tags_json TEXT NOT NULL,
      vec_int8 BLOB,
      updated_at_ms INTEGER NOT NULL
    );
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_local_conv_owner_updated
      ON local_conversation_index (owner_uid, updated_at_ms DESC);
    ''',
    '''
    CREATE TABLE IF NOT EXISTS local_slot_turns (
      conversation_key TEXT PRIMARY KEY,
      turn_json TEXT NOT NULL,
      updated_at TEXT NOT NULL
    );
    ''',
    '''
    CREATE TABLE IF NOT EXISTS kb_sync_prefs (
      pref_key TEXT PRIMARY KEY,
      pref_value TEXT NOT NULL
    );
    ''',
  ];
}
