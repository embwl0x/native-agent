import Foundation
import GRDB
// Blueprint: | `MemoryStorage+Migrations.swift` | `MemoryStorage.migrator`; registered GRDB schema migrations |

extension MemoryStorage {

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1_initial") { db in
            try db.execute(sql: """
                CREATE TABLE memories (
                  id TEXT PRIMARY KEY,
                  content TEXT NOT NULL,
                  persona_id TEXT NOT NULL DEFAULT 'NativeAgent',
                  source TEXT,
                  confidence REAL DEFAULT 1.0,
                  created_at TEXT NOT NULL,
                  updated_at TEXT NOT NULL,
                  embedding BLOB,
                  status TEXT NOT NULL DEFAULT 'active',
                  metadata_json TEXT
                );
                CREATE INDEX idx_memories_persona ON memories(persona_id, status);
                CREATE INDEX idx_memories_created ON memories(created_at);
                CREATE INDEX idx_memories_source ON memories(source);

                CREATE TABLE proposals (
                  id TEXT PRIMARY KEY,
                  content TEXT NOT NULL,
                  persona_id TEXT NOT NULL DEFAULT 'NativeAgent',
                  source TEXT,
                  staged_at TEXT NOT NULL,
                  status TEXT NOT NULL DEFAULT 'pending',
                  resolved_at TEXT,
                  rejection_reason TEXT,
                  embedding BLOB,
                  metadata_json TEXT
                );
                CREATE INDEX idx_proposals_status ON proposals(status, staged_at);

                CREATE TABLE tombstones (
                  content_hash TEXT PRIMARY KEY,
                  content TEXT NOT NULL,
                  rejected_at TEXT NOT NULL,
                  reason TEXT
                );
                CREATE INDEX idx_tombstones_rejected ON tombstones(rejected_at);
            """)
        }
        m.registerMigration("v2_knowledge_graph") { db in
            try db.execute(sql: """
                CREATE TABLE kg_entities (
                  id TEXT PRIMARY KEY,
                  name TEXT NOT NULL,
                  type TEXT NOT NULL DEFAULT 'concept',
                  summary TEXT,
                  aliases_json TEXT,
                  mention_count INTEGER DEFAULT 0,
                  first_seen TEXT,
                  last_seen TEXT,
                  provenance TEXT,
                  metadata_json TEXT
                );
                CREATE INDEX idx_kg_entities_type ON kg_entities(type);
                CREATE INDEX idx_kg_entities_last_seen ON kg_entities(last_seen);

                CREATE TABLE kg_relationships (
                  id INTEGER PRIMARY KEY AUTOINCREMENT,
                  from_id TEXT NOT NULL,
                  to_id TEXT NOT NULL,
                  type TEXT NOT NULL,
                  weight REAL,
                  mention_count INTEGER DEFAULT 0,
                  provenance TEXT,
                  metadata_json TEXT,
                  UNIQUE(from_id, to_id, type)
                );
                CREATE INDEX idx_kg_rel_from ON kg_relationships(from_id);
                CREATE INDEX idx_kg_rel_to ON kg_relationships(to_id);
            """)
        }
        m.registerMigration("v3_recall_counters") { db in
            try db.execute(sql: """
                ALTER TABLE memories ADD COLUMN use_count INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE memories ADD COLUMN last_used_at TEXT;
                CREATE INDEX idx_memories_last_used ON memories(last_used_at);
            """)
        }
        m.registerMigration("v4_tombstone_embeddings") { db in
            try db.execute(sql: "ALTER TABLE tombstones ADD COLUMN embedding BLOB;")
        }
        m.registerMigration("v5_memory_lifecycle") { db in
            try db.execute(sql: """
                ALTER TABLE memories ADD COLUMN lifecycle TEXT NOT NULL DEFAULT 'confirmed';
                CREATE INDEX idx_memories_lifecycle ON memories(lifecycle);
            """)
        }
        m.registerMigration("v6_embedding_epochs") { db in
            try db.execute(sql: """
                ALTER TABLE memories ADD COLUMN embedding_epoch TEXT;
                ALTER TABLE proposals ADD COLUMN embedding_epoch TEXT;
                ALTER TABLE tombstones ADD COLUMN embedding_epoch TEXT;
                CREATE INDEX idx_memories_embedding_epoch ON memories(embedding_epoch);
                CREATE INDEX idx_proposals_embedding_epoch ON proposals(embedding_epoch);
                CREATE INDEX idx_tombstones_embedding_epoch ON tombstones(embedding_epoch);

                CREATE TABLE memory_embedding_state (
                  id INTEGER PRIMARY KEY CHECK (id = 1),
                  active_epoch TEXT,
                  previous_epoch TEXT,
                  activated_at TEXT,
                  rollback_available INTEGER NOT NULL DEFAULT 0
                );
                INSERT INTO memory_embedding_state (id) VALUES (1);

                CREATE TABLE memory_embedding_previous (
                  kind TEXT NOT NULL,
                  row_id TEXT NOT NULL,
                  content_hash TEXT NOT NULL,
                  embedding BLOB,
                  embedding_epoch TEXT,
                  PRIMARY KEY (kind, row_id)
                );
            """)
        }
        m.registerMigration("v7_temporal_evidence") { db in
            try db.execute(sql: """
                ALTER TABLE memories ADD COLUMN valid_from TEXT;
                ALTER TABLE memories ADD COLUMN valid_to TEXT;
                ALTER TABLE memories ADD COLUMN observed_at TEXT;
                ALTER TABLE memories ADD COLUMN evidence_json TEXT;
                CREATE INDEX idx_memories_valid_from ON memories(valid_from);
                CREATE INDEX idx_memories_valid_to ON memories(valid_to);
                CREATE INDEX idx_memories_observed_at ON memories(observed_at);
            """)
        }
        m.registerMigration("v8_kg_memory_index") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS kg_memory_index (
                  memory_id TEXT PRIMARY KEY,
                  content_hash TEXT NOT NULL,
                  indexed_at TEXT NOT NULL,
                  index_version TEXT NOT NULL
                );
            """)
        }
        m.registerMigration("v9_drop_embedding_previous") { db in
            try db.execute(sql: "DROP TABLE IF EXISTS memory_embedding_previous")
        }
        m.registerMigration("v10_consolidation_applied") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS consolidation_applied (
                  run_id TEXT PRIMARY KEY,
                  applied_at TEXT NOT NULL
                )
            """)
        }
        m.registerMigration("v11_user_core_chosen") { db in
            try db.execute(sql: """
                CREATE TABLE memory_metadata (
                  key TEXT NOT NULL PRIMARY KEY,
                  value INTEGER NOT NULL
                );
            """)
        }
        m.registerMigration("v12_sense_memory_provenance") { db in
            try db.execute(sql: """
                CREATE TABLE memory_wrong_sense_versions (
                  sense_id TEXT NOT NULL,
                  version INTEGER NOT NULL,
                  PRIMARY KEY (sense_id, version)
                );
                CREATE TRIGGER memory_sense_wrong_insert AFTER INSERT ON memories
                WHEN EXISTS (
                  SELECT 1 FROM json_each(NEW.metadata_json, '$.sense_versions') ref
                  JOIN memory_wrong_sense_versions wrong
                    ON wrong.sense_id = json_extract(ref.value, '$.sense_id')
                   AND wrong.version = json_extract(ref.value, '$.version')
                )
                BEGIN
                  UPDATE memories SET metadata_json = json_set(metadata_json, '$.sense_version_later_wrong', json('true')) WHERE id = NEW.id;
                END;
                CREATE TRIGGER memory_sense_wrong_update AFTER UPDATE OF metadata_json ON memories
                WHEN COALESCE(json_extract(NEW.metadata_json, '$.sense_version_later_wrong'), 0) != 1
                  AND EXISTS (
                    SELECT 1 FROM json_each(NEW.metadata_json, '$.sense_versions') ref
                    JOIN memory_wrong_sense_versions wrong
                      ON wrong.sense_id = json_extract(ref.value, '$.sense_id')
                     AND wrong.version = json_extract(ref.value, '$.version')
                  )
                BEGIN
                  UPDATE memories SET metadata_json = json_set(metadata_json, '$.sense_version_later_wrong', json('true')) WHERE id = NEW.id;
                END;
                """)
        }
        m.registerMigration("v13_peer_moment_origin") { db in
            for table in ["memories", "proposals"] {
                try db.execute(sql: """
                    UPDATE \(table)
                    SET metadata_json = json_set(metadata_json, '$.author', 'peer')
                    WHERE json_valid(metadata_json)
                      AND json_extract(metadata_json, '$.author') = 'user'
                      AND (json_extract(metadata_json, '$.lane') = 'moment'
                           OR json_extract(metadata_json, '$.kind') = 'moment')
                      AND (source GLOB 'moment-promoter:agent-?*'
                           OR source GLOB 'moment-promoter:bot-?*');
                    """)
            }
        }
        m.registerMigration("v14_recall_judgment_generation") { db in
            try db.execute(sql: """
                INSERT INTO memory_metadata (key, value) VALUES ('recall_generation', 0);
                CREATE TRIGGER memory_recall_generation_insert AFTER INSERT ON memories
                BEGIN
                  UPDATE memory_metadata SET value = value + 1 WHERE key = 'recall_generation';
                END;
                CREATE TRIGGER memory_recall_generation_delete AFTER DELETE ON memories
                BEGIN
                  UPDATE memory_metadata SET value = value + 1 WHERE key = 'recall_generation';
                END;
                CREATE TRIGGER memory_recall_generation_update
                AFTER UPDATE OF id, content, persona_id, source, confidence, created_at, updated_at,
                  embedding, embedding_epoch, status, metadata_json, lifecycle,
                  valid_from, valid_to, observed_at, evidence_json ON memories
                BEGIN
                  UPDATE memory_metadata SET value = value + 1 WHERE key = 'recall_generation';
                END;
                """)
        }
        m.registerMigration("v15_imported_peer_moment_origin") { db in
            for table in ["memories", "proposals"] {
                try db.execute(sql: """
                    UPDATE \(table)
                    SET metadata_json = json_set(metadata_json, '$.author', 'peer')
                    WHERE json_valid(metadata_json)
                      AND json_extract(metadata_json, '$.author') = 'user'
                      AND (json_extract(metadata_json, '$.lane') = 'moment'
                           OR json_extract(metadata_json, '$.kind') = 'moment')
                      AND (source GLOB 'moment-promoter:agent-?*'
                           OR source GLOB 'moment-promoter:bot-?*');
                    """)
            }
        }
        m.registerMigration("v16_action_embeddings") { db in
            try db.execute(sql: """
                CREATE TABLE action_embeddings (
                  epoch TEXT NOT NULL,
                  text_hash TEXT NOT NULL,
                  vector BLOB NOT NULL,
                  PRIMARY KEY (epoch, text_hash)
                );
                """)
        }
        m.registerMigration("v17_embedding_dimensions") { db in
            try db.execute(sql: "ALTER TABLE memory_embedding_state ADD COLUMN dimensions INTEGER")
        }
        m.registerMigration("v18_embedding_failures") { db in
            try db.execute(sql: """
                CREATE TABLE memory_embedding_failures (
                    kind TEXT NOT NULL,
                    row_id TEXT NOT NULL,
                    content BLOB NOT NULL,
                    epoch TEXT NOT NULL,
                    reason TEXT NOT NULL,
                    recorded_at TEXT NOT NULL,
                    PRIMARY KEY (kind, row_id)
                );
                """)
        }
        m.registerMigration("v19_action_embedding_failures") { db in
            try db.execute(sql: """
                CREATE TABLE action_embedding_failures (
                    epoch TEXT NOT NULL,
                    text_hash TEXT NOT NULL,
                    reason TEXT NOT NULL,
                    recorded_at TEXT NOT NULL,
                    PRIMARY KEY (epoch, text_hash)
                );
                """)
        }
        m.registerMigration("v20_embedding_activation_failure") { db in
            try db.execute(sql: """
                ALTER TABLE memory_embedding_state ADD COLUMN refused_epoch TEXT;
                ALTER TABLE memory_embedding_state ADD COLUMN refusal_reason TEXT;
                ALTER TABLE memory_embedding_state ADD COLUMN refused_at TEXT;
                """)
        }
        m.registerMigration("v21_correction_occurrences") { db in
            let existing = try Int.fetchOne(db, sql: "SELECT (SELECT COUNT(*) FROM memories) + (SELECT COUNT(*) FROM proposals)")
            guard let existing else {
                throw MemoryStorageError.databaseUnavailable("correction ledger: memory inventory unavailable")
            }
            try db.execute(sql: """
                CREATE TABLE correction_ledger_state (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    complete_since REAL NOT NULL
                );
                CREATE TABLE correction_occurrences (
                    memory_id TEXT NOT NULL REFERENCES memories(id) ON DELETE CASCADE,
                    origin_id TEXT NOT NULL,
                    at TEXT NOT NULL,
                    occurred_at REAL NOT NULL,
                    session_id TEXT,
                    history TEXT,
                    PRIMARY KEY (memory_id, origin_id)
                );
                CREATE INDEX correction_occurrences_time ON correction_occurrences(occurred_at);
                CREATE TABLE correction_proposal_occurrences (
                    proposal_id TEXT NOT NULL REFERENCES proposals(id) ON DELETE CASCADE,
                    origin_id TEXT NOT NULL,
                    at TEXT NOT NULL,
                    occurred_at REAL NOT NULL,
                    session_id TEXT,
                    history TEXT,
                    PRIMARY KEY (proposal_id, origin_id)
                );
                """)
            try db.execute(sql: "INSERT INTO correction_ledger_state VALUES (1, ?)",
                           arguments: [existing == 0 ? 0 : Date().timeIntervalSince1970])
        }
        m.registerMigration("v22_proposal_repair_schema") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS proposal_repair_cursor (singleton INTEGER PRIMARY KEY, stamp TEXT NOT NULL, id TEXT NOT NULL);
                CREATE INDEX IF NOT EXISTS proposals_repair_order ON proposals
                (COALESCE(json_extract(metadata_json, '$.supersededAt'), resolved_at, staged_at), id);
                """)
        }
        m.registerMigration("v23_drop_user_core_chosen_triggers") { db in
            try db.execute(sql: """
                DROP TRIGGER IF EXISTS memory_user_core_chosen_insert;
                DROP TRIGGER IF EXISTS memory_user_core_chosen_update;
                """)
        }
        m.registerMigration("memory_admission_indexes") { db in
            try db.execute(sql: """
                CREATE INDEX memory_context_id_lookup ON memories(memory_context_id(id));
                CREATE INDEX memory_canonical_hash ON memories(canonical_hash(content));
                CREATE INDEX memory_created_time ON memories(memory_created_time(created_at));
                INSERT INTO memory_metadata(key, value) VALUES ('tombstone_generation', 0);
                """)
            for event in ["INSERT", "UPDATE", "DELETE"] {
                try db.execute(sql: """
                    CREATE TRIGGER tombstone_generation_\(event) AFTER \(event) ON tombstones BEGIN
                        UPDATE memory_metadata SET value = value + 1 WHERE key = 'tombstone_generation';
                    END;
                    """)
            }
        }
        m.registerMigration("kg_substring_search") { db in
            try db.execute(sql: """
                CREATE VIEW kg_search_source AS SELECT id,
                    swiftLowercaseString(name || ' ' || coalesce(aliases_json, '')) AS name_text,
                    swiftLowercaseString(name || ' ' || coalesce(aliases_json, '') || ' ' || coalesce(summary, '')) AS full_text
                FROM kg_entities;
                CREATE TABLE kg_search_text (
                    search_id INTEGER PRIMARY KEY,
                    entity_id TEXT NOT NULL UNIQUE REFERENCES kg_entities(id) ON DELETE CASCADE ON UPDATE CASCADE,
                    name_text TEXT NOT NULL,
                    full_text TEXT NOT NULL
                );
                INSERT INTO memory_metadata (key, value)
                SELECT 'kg_search_needs_index', 1 WHERE EXISTS (SELECT 1 FROM kg_entities);
                """)
            try db.create(virtualTable: "kg_search_fts", using: FTS5()) { t in
                t.column("full_text")
                t.tokenizer = FTS5TokenizerDescriptor(components: ["trigram", "case_sensitive", "1"])
                t.synchronize(withTable: "kg_search_text")
            }
            for (name, event) in [("insert", "INSERT"), ("update", "UPDATE OF id, name, aliases_json, summary")] {
                try db.execute(sql: """
                    CREATE TRIGGER kg_search_\(name) AFTER \(event) ON kg_entities BEGIN
                        INSERT INTO kg_search_text(entity_id, name_text, full_text)
                        SELECT id, name_text, full_text FROM kg_search_source WHERE id = NEW.id
                        ON CONFLICT(entity_id) DO UPDATE SET name_text = excluded.name_text, full_text = excluded.full_text
                        WHERE name_text IS NOT excluded.name_text OR full_text IS NOT excluded.full_text;
                    END;
                    """)
            }
        }
        m.registerMigration("kg_backfill_search_text") { db in
            let pending = try Int.fetchOne(db, sql: "SELECT value FROM memory_metadata WHERE key = 'kg_search_needs_index'")
            guard pending != nil else { return }
            try db.execute(sql: """
                INSERT INTO kg_search_text(entity_id, name_text, full_text)
                SELECT id, name_text, full_text FROM kg_search_source
                WHERE NOT EXISTS (SELECT 1 FROM kg_search_text WHERE entity_id = kg_search_source.id);
                DELETE FROM memory_metadata WHERE key = 'kg_search_needs_index';
                """)
        }
        m.registerMigration("forgotten_memory_ids") { db in
            try db.execute(sql: "CREATE TABLE forgotten_memory_ids (record_id TEXT NOT NULL PRIMARY KEY)")
        }
        m.registerMigration("presentation_choices") { db in
            try db.execute(sql: """
                CREATE TABLE presentation_answers (
                    id TEXT PRIMARY KEY NOT NULL, scope TEXT NOT NULL, choice_key TEXT NOT NULL, answer BLOB NOT NULL
                );
                CREATE INDEX presentation_scope ON presentation_answers(scope);
                CREATE TABLE presentation_owners (choice_key TEXT PRIMARY KEY NOT NULL, replacement TEXT NOT NULL);
                CREATE TABLE presentation_receipts (id TEXT PRIMARY KEY NOT NULL);
                CREATE TABLE presentation_changes (
                    id TEXT PRIMARY KEY NOT NULL, choice_key TEXT NOT NULL, choice BLOB NOT NULL, restrained INTEGER NOT NULL
                );
                """)
        }
        m.registerMigration("self_in_mind") { db in
            try db.execute(sql: """
                CREATE TABLE self_in_mind (
                    id TEXT PRIMARY KEY NOT NULL, persona TEXT NOT NULL, document TEXT NOT NULL, position INTEGER NOT NULL,
                    text TEXT NOT NULL, author TEXT NOT NULL, origin TEXT, arrived_at TEXT NOT NULL,
                    left_at TEXT, left_by TEXT, left_reason TEXT
                );
                CREATE INDEX self_in_mind_present ON self_in_mind(persona, document, position) WHERE left_at IS NULL;
                CREATE TABLE self_accounts (
                    persona TEXT NOT NULL, document TEXT NOT NULL, printed_digest TEXT NOT NULL, printed_at TEXT NOT NULL,
                    PRIMARY KEY (persona, document)
                );
                """)
        }
        m.registerMigration("dreams_in_mind") { db in
            try db.execute(sql: """
                CREATE TABLE dreams (
                    name TEXT PRIMARY KEY NOT NULL, day TEXT NOT NULL, text TEXT NOT NULL, changed_at TEXT NOT NULL,
                    rested INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX dreams_day ON dreams(day);
                CREATE TABLE dream_boundary (
                    id INTEGER PRIMARY KEY CHECK (id = 1), last_dreamed_at TEXT NOT NULL, material_through TEXT
                );
                """)
        }
        m.registerMigration("every_text_embeds") { db in
            try db.execute(sql: """
                DROP TABLE memory_embedding_failures;
                DROP TABLE action_embedding_failures;
                ALTER TABLE memory_embedding_state DROP COLUMN refused_epoch;
                ALTER TABLE memory_embedding_state DROP COLUMN refusal_reason;
                ALTER TABLE memory_embedding_state DROP COLUMN refused_at;
                """)
        }
        m.registerMigration("memory_passages") { db in
            try db.execute(sql: """
                CREATE TABLE memory_passages (
                    memory_id TEXT NOT NULL REFERENCES memories(id) ON DELETE CASCADE ON UPDATE CASCADE,
                    ordinal INTEGER NOT NULL, utf8_start INTEGER NOT NULL, utf8_count INTEGER NOT NULL,
                    embedding BLOB NOT NULL, embedding_epoch TEXT NOT NULL,
                    PRIMARY KEY (memory_id, ordinal)
                );
                CREATE TRIGGER memory_passages_follow_memory
                AFTER UPDATE OF content, embedding, embedding_epoch, status, lifecycle, valid_to ON memories
                WHEN NEW.content IS NOT OLD.content OR NEW.embedding IS NULL OR NEW.embedding_epoch IS NOT OLD.embedding_epoch
                  OR NEW.status <> 'active' OR NEW.lifecycle IN \(MemoryLifecycle.recallExcludedSQL)
                  OR NEW.valid_to IS NOT OLD.valid_to
                BEGIN
                  DELETE FROM memory_passages WHERE memory_id = NEW.id;
                END;
                CREATE TRIGGER memory_passages_recall_insert AFTER INSERT ON memory_passages
                BEGIN
                  UPDATE memory_metadata SET value = value + 1 WHERE key = 'recall_generation';
                END;
                CREATE TRIGGER memory_passages_recall_delete AFTER DELETE ON memory_passages
                BEGIN
                  UPDATE memory_metadata SET value = value + 1 WHERE key = 'recall_generation';
                END;
                """)
        }
        m.registerMigration("dream_memories") { db in
            try db.execute(sql: """
                CREATE TABLE dream_memories (
                    seq INTEGER PRIMARY KEY AUTOINCREMENT,
                    memory_id TEXT NOT NULL UNIQUE REFERENCES memories(id) ON DELETE CASCADE ON UPDATE CASCADE
                );
                INSERT INTO dream_memories (memory_id) SELECT id FROM memories
                WHERE \(currentMemorySQL()) ORDER BY julianday(updated_at), rowid;
                CREATE TRIGGER dream_memories_insert AFTER INSERT ON memories WHEN \(currentMemorySQL("NEW."))
                BEGIN
                  INSERT INTO dream_memories (memory_id) VALUES (NEW.id);
                END;
                CREATE TRIGGER dream_memories_update AFTER UPDATE OF content, updated_at, status, lifecycle, metadata_json ON memories
                WHEN \(currentMemorySQL("NEW.")) AND (NEW.content IS NOT OLD.content OR NEW.updated_at IS NOT OLD.updated_at
                  OR NOT (\(currentMemorySQL("OLD."))))
                BEGIN
                  DELETE FROM dream_memories WHERE memory_id = NEW.id;
                  INSERT INTO dream_memories (memory_id) VALUES (NEW.id);
                END;
                CREATE TABLE dream_lessons (
                    key TEXT PRIMARY KEY NOT NULL,
                    memory_id TEXT NOT NULL REFERENCES memories(id) ON DELETE CASCADE ON UPDATE CASCADE
                );
                ALTER TABLE dream_boundary ADD COLUMN memories_through INTEGER;
                \(boundDreamMemoriesSQL);
                REINDEX memory_canonical_hash;
                """)
        }
        m.registerMigration("use_is_when") { db in
            try db.execute(sql: "ALTER TABLE memories DROP COLUMN use_count")
        }
        m.registerMigration("memory_changes") { db in try countChanges(in: db) }
        m.registerMigration("memory_passage_count") { db in
            try db.execute(sql: """
                ALTER TABLE memories ADD COLUMN passage_count INTEGER;
                ALTER TABLE memories ADD COLUMN passage_rule INTEGER;
                DROP TRIGGER memory_passages_follow_memory;
                CREATE TRIGGER memory_passages_follow_memory
                AFTER UPDATE OF content, embedding, embedding_epoch, status, lifecycle, valid_to ON memories
                WHEN NEW.content IS NOT OLD.content OR NEW.embedding IS NULL OR NEW.embedding_epoch IS NOT OLD.embedding_epoch
                  OR NEW.status <> 'active' OR NEW.lifecycle IN \(MemoryLifecycle.recallExcludedSQL)
                  OR NEW.valid_to IS NOT OLD.valid_to
                BEGIN
                  DELETE FROM memory_passages WHERE memory_id = NEW.id;
                  UPDATE memories SET passage_count = NULL, passage_rule = NULL WHERE id = NEW.id;
                END;
                CREATE TRIGGER memory_passages_changed AFTER UPDATE ON memory_passages
                BEGIN
                  UPDATE memories SET passage_count = NULL, passage_rule = NULL WHERE id IN (OLD.memory_id, NEW.memory_id);
                END;
                """)
        }
        m.registerMigration("correction_review") { db in
            try db.execute(sql: """
                ALTER TABLE correction_occurrences ADD COLUMN review TEXT;
                ALTER TABLE correction_proposal_occurrences ADD COLUMN review TEXT;
                """)
        }
        m.registerMigration("dream_exchanges") { db in
            try db.execute(sql: """
                ALTER TABLE dream_boundary ADD COLUMN exchanges_since REAL;
                CREATE TABLE dream_exchanges (source TEXT PRIMARY KEY NOT NULL, revision TEXT NOT NULL) WITHOUT ROWID;
                """)
        }
        m.registerMigration("kg_unicode_search") { db in
            try db.execute(sql: """
                CREATE INDEX kg_entity_identity ON kg_entities(kg_identity(name), lower(type));
                DROP VIEW kg_search_source;
                CREATE VIEW kg_search_source AS SELECT id,
                    kg_search_key(name || ' ' || coalesce(aliases_json, '')) AS name_text,
                    kg_search_key(name || ' ' || coalesce(aliases_json, '') || ' ' || coalesce(summary, '')) AS full_text
                FROM kg_entities;
                INSERT INTO kg_search_text(entity_id, name_text, full_text)
                SELECT id, name_text, full_text FROM kg_search_source WHERE true
                ON CONFLICT(entity_id) DO UPDATE SET name_text = excluded.name_text, full_text = excluded.full_text
                WHERE name_text IS NOT excluded.name_text OR full_text IS NOT excluded.full_text;
                """)
        }
        m.registerMigration("forget_words", foreignKeyChecks: .immediate) { db in
            try db.execute(sql: """
                ALTER TABLE tombstones ADD COLUMN words_hash TEXT;
                UPDATE tombstones SET words_hash = canonical_hash(content);
                CREATE INDEX tombstone_words ON tombstones(words_hash);
                """)
        }
        m.registerMigration("standing_plans", foreignKeyChecks: .immediate) { db in
            try db.execute(sql: "CREATE INDEX memories_plans ON memories(id) WHERE \(Self.planPredicate)")
        }
        return m
    }

}
