import Foundation
import Synchronization
import GRDB
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage.swift` | Memory database pool, canonical row mutation and projection state |


public actor MemoryStorage {
    let dbPool: DatabasePool
    nonisolated let dataRoot: URL
    public let path: URL
    nonisolated let passageWriter = Mutex<PassageWriter?>(nil)
    var spotlightHook: (@Sendable (StoredMemory, Bool) async -> Void)?
    public private(set) var spotlightProjectionFailure: String?

    func recordSpotlightProjectionFailure(_ message: String?) {
        spotlightProjectionFailure = message
        if let message { nativeLog("MemoryV2 Spotlight: %@", message) }
    }
    var knowledgeGraphHook: (@Sendable (Bool) async -> Void)?
    var spotlightProjectionTail: Task<Void, Never>?
    var knowledgeGraphProjectionTail: Task<Void, Never>?
    var spotlightProjectionID: UUID?
    var knowledgeGraphChanged = false
    var projectionsClosed = false

    let presentationRead = LatestRead()
    var publishPresentation: (@Sendable (SettingsFace.Window) -> Void)?
    var presentationConnection: UUID?
    var recallCache: RecallCache?
    let recallRead = LatestRead()
    var searchHeld: (changes: Int, value: MemorySearchable)?
    var searchWatch: AnyDatabaseCancellable?
    nonisolated let searchChanges = Mutex<Int?>(0)
    let searchRead = LatestRead()
    let actionIndexRead = LatestRead()
    var actionIndex: ActionEmbeddingIndex?
    static let actionIndexCommits = Mutex<[String: UUID]>([:])
    package static let databaseRelativePath = "memory/memory.sqlite"

    static func databaseConfiguration() -> Configuration {
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.busyMode = .immediateError
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_size_limit = 4194304; PRAGMA temp_store = MEMORY")
            db.add(function: DatabaseFunction("memory_context_id", argumentCount: 1, pure: true) { args in
                String.fromDatabaseValue(args[0]).map(Self.contextRecordID)
            })
            db.add(function: DatabaseFunction("canonical_hash", argumentCount: 1, pure: true) { args in
                String.fromDatabaseValue(args[0]).map(Self.canonicalHash)
            })
            db.add(function: DatabaseFunction("memory_tombstone_hash", argumentCount: 1, pure: true) { args in
                String.fromDatabaseValue(args[0]).map(Self.contentHash)
            })
            db.add(function: DatabaseFunction("memory_created_time", argumentCount: 1, pure: true) { args in
                String.fromDatabaseValue(args[0]).flatMap(MemoryRecallScoring.parseTimestamp)?.timeIntervalSince1970
            })
            db.add(function: DatabaseFunction("memory_trimmed_created_time", argumentCount: 1, pure: true) { args in
                NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(String.fromDatabaseValue(args[0]))?.timeIntervalSince1970
            })
            db.add(function: DatabaseFunction("usable_vector", argumentCount: 2, pure: true) { args in
                guard case .blob(let data) = args[0].storage else { return false }
                return VectorMath.saved(data, dimensions: Int.fromDatabaseValue(args[1])) != nil
            })
            db.add(function: DatabaseFunction("kg_identity", argumentCount: 1, pure: true) { args in
                String.fromDatabaseValue(args[0]).map(KnowledgeGraphIndexer.identityKey)
            })
            db.add(function: DatabaseFunction("kg_search_key", argumentCount: 1, pure: true) { args in
                String.fromDatabaseValue(args[0]).map(RecallLexicalNormalization.searchKey)
            })
            db.add(function: DatabaseFunction("kg_mention_count", argumentCount: 1, pure: true) { $0[0].graphMentionCount })
            db.add(collation: DatabaseCollation("memory_curation_order") { lhs, rhs in
                lhs == rhs ? .orderedSame : lhs < rhs ? .orderedAscending : .orderedDescending
            })
        }
        return config
    }

    public init(dataRoot: URL) throws {
        let path = dataRoot.appendingPathComponent(Self.databaseRelativePath)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        self.dataRoot = dataRoot
        self.path = path
        let pool = try DatabasePool(path: path.path, configuration: Self.databaseConfiguration())
        try MemoryStorage.migrator.migrate(pool)
        try pool.write { db in
            try Self.oweDamagedVectors(in: db)
            try Self.oweDamagedPassages(in: db)
        }
        try pool.read { db in
            try Self.requireSemanticIntegrity(in: db)
        }
        try pool.write { db in
            try Self.pruneTerminalProposals(in: db)
            try Self.arriveDreams(in: db, dataRoot: dataRoot)
            try Self.arriveEarlierForm(in: db, dataRoot: dataRoot)
        }
        self.dbPool = pool
    }



    @discardableResult
    public func insertMemory(
        _ memory: StoredMemory,
        superseding: [SupersedingAcceptance] = []
    ) async throws -> (memory: StoredMemory, superseded: [String]) {
        _ = try MemoryRoot.roots(in: memory.metadata)
        let (saved, demoted) = try await dbPool.write { db -> (StoredMemory, [StoredMemory]) in
            var memory = memory
            try Self.requireNotTombstoned(memory, in: db)
            try Self.validateTemporalEvidence(memory)
            try Self.requireWritableEpoch(
                in: db,
                vector: memory.embedding,
                epoch: memory.embeddingEpoch
            )
            let pending = Self.metadataFlag(memory.metadata, Self.pendingAdmissionKey)
            if pending, !superseding.isEmpty {
                for review in superseding {
                    _ = try Self.reviewedSupersessionTarget(review, replacing: memory.id, in: db)
                }
                memory.metadata = Self.owingAdmission(memory.metadata, preservingID: true, superseding: superseding)
            }
            try self.executeMemoryInsert(memory, in: db)
            var replacement = memory
            let named = Self.namesScope(memory)
            let demoted = try (pending ? [] : superseding).map {
                try Self.demoteSuperseded(dataRoot: self.dataRoot, $0, by: &replacement, in: db, namedScope: named)
            }
            return (try self.savedReplacement(memory.id, in: db), demoted)
        }
        await pokeProjectionHooks([saved] + demoted)
        return (saved, demoted.map(\.id))
    }

    nonisolated func savedReplacement(_ id: String, in db: Database) throws -> StoredMemory {
        guard let saved = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [id]).map(Self.decodeMemory) else {
            throw MemoryStorageError.databaseUnavailable("committed memory is missing")
        }
        try classifyPassages(saved, in: db)
        return saved
    }

    nonisolated func executeMemoryInsert(_ memory: StoredMemory, in db: Database, recordCorrection: Bool = true) throws {
        try db.execute(sql: """
            INSERT INTO memories
              (id, content, persona_id, source, confidence,
               created_at, updated_at, embedding, status, metadata_json,
               last_used_at, lifecycle, embedding_epoch,
               valid_from, valid_to, observed_at, evidence_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, arguments: [
            memory.id, memory.content, memory.personaId, memory.source, memory.confidence,
            memory.createdAt, memory.updatedAt,
            Self.encodeEmbedding(memory.embedding),
            memory.status,
            Self.encodeMetadata(memory.metadata),
            memory.lastUsedAt,
            MemoryLifecycle.normalized(memory.lifecycle),
            memory.embeddingEpoch,
            memory.validFrom, memory.validTo, memory.observedAt,
            Self.encodeMetadata(memory.evidence)
        ])
        try Self.settleDreamLesson(memory.metadata, on: memory.id, in: db)
        if recordCorrection {
            try Self.recordCorrectionOccurrence(metadata: memory.metadata, rowID: memory.id, createdAt: memory.createdAt,
                                               on: memory.id, in: db)
        }
    }


    public nonisolated static func contextRecordID(_ id: String) -> String {
        id.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func memories(ids: [String]) async throws -> [StoredMemory] {
        guard !ids.isEmpty else { return [] }
        return try await dbPool.read { db in
            let keys = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
            return try Row.fetchAll(db, sql: "SELECT * FROM memories WHERE id IN (SELECT value FROM json_each(?))",
                                    arguments: [keys]).map(Self.decodeMemory)
        }
    }

    public func memory(id: String) async throws -> StoredMemory? {
        try await dbPool.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [id]) else {
                return nil
            }
            return try Self.decodeMemory(row)
        }
    }

    public func updateMemory(
        id: String, patch: MemoryPatch, expectedContent: String? = nil,
        onlyIf: (@Sendable (StoredMemory) -> Bool)? = nil,
        reviewedRestore: MemoryRecord? = nil,
        context: MemoryWriteContext
    ) async throws -> (memory: StoredMemory, changed: Bool)? {
        let turnProvenance = try MemorySenseProvenance.stamping(nil, reads: context.senseReads)
        let (updated, changed, demoted) = try await dbPool.write { db -> (StoredMemory?, Bool, [StoredMemory]) in
            guard let prior = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [id]).map(Self.decodeMemory) else {
                return (nil, false, [])
            }
            try Self.requireCurrentRestore(reviewedRestore, row: prior)
            if let expectedContent, prior.content != expectedContent { return (nil, false, []) }
            if let onlyIf, !onlyIf(prior) { return (nil, false, []) }
            let priorMetadata = prior.metadata
            var existing = try self.applying(patch, to: prior, context: context, turnProvenance: turnProvenance, in: db)
            var demoted: [StoredMemory] = []
            let admittingOwedVector = existing.status == "active" && existing.embedding != nil
                && Self.metadataFlag(priorMetadata, Self.pendingAdmissionKey)
            if Self.unchanged(prior, existing) { return (prior, false, []) }
            if patch.content != nil || patch.embedding != nil || admittingOwedVector {
                try Self.requireNotTombstoned(existing, in: db)
            }
            if admittingOwedVector {
                demoted = try Self.demoteSuperseded(dataRoot: self.dataRoot, Self.owedSupersessions(priorMetadata), by: &existing, in: db)
                if case .object(var metadata)? = existing.metadata {
                    for key in [Self.pendingAdmissionKey, Self.preservesIDKey, Self.pendingSupersedesKey] { metadata[key] = nil }
                    existing.metadata = .object(metadata)
                }
            }
            existing.updatedAt = NativeTimestampFormat.fractionalZulu(Date())
            try Self.validateTemporalEvidence(existing)
            try Self.requireWritableEpoch(
                in: db,
                vector: patch.embedding,
                epoch: patch.embeddingEpoch
            )
            try db.execute(sql: """
                UPDATE memories SET
                  content = ?, source = ?, confidence = ?,
                  updated_at = ?, embedding = ?, embedding_epoch = ?, status = ?, lifecycle = ?,
                  valid_from = ?, valid_to = ?, observed_at = ?, evidence_json = ?, metadata_json = ?
                WHERE id = ?
            """, arguments: [
                existing.content, existing.source, existing.confidence,
                existing.updatedAt,
                Self.encodeEmbedding(existing.embedding),
                existing.embeddingEpoch,
                existing.status,
                existing.lifecycle,
                existing.validFrom,
                existing.validTo,
                existing.observedAt,
                Self.encodeMetadata(existing.evidence),
                Self.encodeMetadata(existing.metadata),
                existing.id
            ])
            try self.classifyPassages(existing, in: db)
            return (try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [existing.id]).map(Self.decodeMemory),
                    true, demoted)
        }
        guard let updated else { return nil }
        guard changed else { return (updated, false) }
        await pokeProjectionHooks([updated] + demoted)
        return (updated, true)
    }

    private nonisolated func applying(_ patch: MemoryPatch, to prior: StoredMemory, context: MemoryWriteContext,
                                     turnProvenance: JSONValue?, in db: Database) throws -> StoredMemory {
        var existing = prior
        let priorMetadata = prior.metadata
        if let value = patch.contextTopics {
            var metadata = priorMetadata?.objectValue ?? [:]
            let topics = try MemoryCommitArguments.restatedContextTopics(value, kind: metadata["kind"]?.stringValue)
            let heldTopics = metadata["context_topics"] ?? .array([])
            let held = try? (MemoryCommitArguments.contextTopics(heldTopics, kind: nil) ?? [])
            let heldKeys = held.map { Set($0.compactMap { $0.stringValue?.lowercased() }) }
            if heldKeys != Set(topics.map { $0.lowercased() }) {
                if metadata["kind"] == .string("correction"), metadata["lesson"]?.stringValue == nil {
                    metadata["lesson"] = .string(MemoryRecoveryReadout.lesson(metadata: priorMetadata, text: prior.content))
                }
                metadata["context_topics"] = topics.isEmpty ? nil : .array(topics.map(JSONValue.string))
                existing.metadata = .object(metadata)
            }
        }
        let contentChanged = patch.content.map { $0 != existing.content } == true
        if contentChanged, let content = patch.content, let reason = MemoryCandidateQuality.rejectionReason(text: content) {
            throw MemoryV2Error.rejectedCandidate(reason)
        }
        let owesVector = contentChanged && patch.embedding == nil
        if let c = patch.content { existing.content = c }
        if let s = patch.source { existing.source = s }
        if let conf = patch.confidence { existing.confidence = conf }
        if let e = patch.embedding { existing.embedding = e }
        if patch.embedding != nil { existing.embeddingEpoch = patch.embeddingEpoch }
        if let st = patch.status { existing.status = st }
        if let lifecycle = patch.lifecycle { existing.lifecycle = MemoryLifecycle.normalized(lifecycle) }
        if let validFrom = patch.validFrom { existing.validFrom = validFrom }
        if patch.status == "active", MemoryLifecycle.isRecallEligible(existing.lifecycle) {
            if var fields = existing.metadata?.objectValue, fields[MemoryLimit.key]?.objectValue?["through"] != nil {
                let end = fields["valid_to"]?.stringValue
                if let end, MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: end, at: Date()) {
                    existing.validTo = end
                } else {
                    fields[MemoryLimit.key] = nil
                    fields["valid_to"] = nil
                    existing.metadata = .object(fields)
                    existing.validTo = nil
                }
            } else {
                existing.validTo = MemoryDueDateStamp.due(in: existing.metadata).flatMap {
                    $0.dayEnds > Date() ? NativeTimestampFormat.plainZulu($0.dayEnds) : nil
                }
            }
            if let fields = existing.metadata?.objectValue, fields[MemoryEnding.key] != nil || fields[MemoryEnding.brokeKey] != nil {
                existing.metadata = .object(fields.filter { $0.key != MemoryEnding.key && $0.key != MemoryEnding.brokeKey })
            }
        }
        if let validTo = patch.validTo { existing.validTo = validTo }
        if let observedAt = patch.observedAt { existing.observedAt = observedAt }
        if let evidence = patch.evidence { existing.evidence = evidence }
        if let m = patch.metadata { existing.metadata = m }
        if let merge = patch.metadataMerge, !merge.isEmpty {
            var metadata: [String: JSONValue] = [:]
            if case .object(let current)? = existing.metadata { metadata = current }
            if merge["pinned"] == .bool(true), metadata["pinned"] != .bool(true) {
                let kind: String? = if case .string(let value)? = metadata["kind"] { value } else { nil }
                if let refusal = UserPicture.pinFailure(kind: kind) {
                    throw refusal
                }
                let last = try Int64.fetchOne(db, sql: """
                    SELECT MAX(CAST(json_extract(metadata_json, '$.pinned_order') AS INTEGER)) FROM memories
                """) ?? 0
                let (next, overflow) = last.addingReportingOverflow(1)
                guard !overflow else { throw MemoryStorageError.pinOrderExhausted }
                metadata["pinned_order"] = .int(next)
            }
            for (key, value) in merge { metadata[key] = value }
            existing.metadata = .object(metadata)
        }
        existing.metadata = try MemorySenseProvenance.preserving(existing: priorMetadata, incoming: existing.metadata)
        if patch.contextTopics == nil || patch.restating != nil || contentChanged {
            let priorRoots = try MemoryRoot.roots(in: priorMetadata)
            let roots = try Self.rewrittenRoots(dataRoot: dataRoot, prior: priorRoots, patch: patch, contentChanged: contentChanged, context: context)
            existing.metadata = MemoryRoot.setting(roots, in: existing.metadata)
            if patch.restating != nil, roots != priorRoots, let first = MemoryRoot.firstKnown(roots)?.at {
                if !Self.metadataFlag(priorMetadata, Self.explicitValidityKey) { existing.validFrom = first }
                existing.observedAt = first
            }
        }
        if case .object(var fields) = existing.metadata, fields[MemoryPersonNames.key] != nil,
           contentChanged || existing.evidence != prior.evidence
            || MemoryPersonNames.read(metadata: existing.metadata, evidence: existing.evidence, text: existing.content) == nil {
            fields[MemoryPersonNames.key] = nil
            existing.metadata = .object(fields)
        }
        existing.metadata = MemorySenseProvenance.addingVersions(from: turnProvenance, to: existing.metadata)
        if owesVector {
            existing.embedding = nil
            existing.embeddingEpoch = nil
            existing.metadata = Self.owingAdmission(existing.metadata, preservingID: true)
        }
        return existing
    }

    static func requireCurrentRestore(_ reviewed: MemoryRecord?, row: StoredMemory) throws {
        guard let reviewed else { return }
        guard row.content.utf8.elementsEqual(reviewed.text.utf8), MemoryRecord(stored: row) == reviewed else {
            throw ToolFailureError("The memory changed while it was being restored.", effects: .none,
                nextCall: ToolFailureError.call("app", ["action": .string("memory.list")]),
                code: "memory_restore_stale", status: .refused,
                instruction: "Review the current memory before restoring it again.", recovery: .inspect)
        }
    }

    static func rewrittenRoots(dataRoot: URL, prior held: [MemoryRoot], patch: MemoryPatch, contentChanged: Bool,
                               context: MemoryWriteContext) throws -> [MemoryRoot] {
        var roots = held
        if let restating = patch.restating {
            let restated = restating.map { telling in
                let proposed = context.rooting(telling, dataRoot: dataRoot)
                if let teller = proposed.teller {
                    return held.first { $0.how == proposed.how && $0.teller == teller && Set($0.through) == Set(proposed.through) } ?? proposed
                }
                return held.first { Self.restates(telling, $0) } ?? proposed
            }
            let turnSteered = !MemoryDataProvenance.steering(context.through, dataRoot: dataRoot).isEmpty
            let kept = turnSteered ? held : held.filter { !$0.through.isEmpty || !$0.from.isEmpty }
            roots = MemoryRoot.union([kept, restated])
        }
        guard contentChanged else { return roots }
        return MemoryRoot.union([roots, [try context.root(dataRoot: dataRoot)]])
    }

    static func restates(_ telling: MemoryRoot.Telling, _ root: MemoryRoot) -> Bool {
        guard telling.how == root.how, telling.by?.lowercased() == root.by?.lowercased() else { return false }
        guard let since = telling.since else { return true }
        return root.date.map { abs($0.timeIntervalSince(since)) < 0.001 } ?? false
    }

    static func unchanged(_ prior: StoredMemory, _ next: StoredMemory) -> Bool {
        prior.content == next.content && prior.source == next.source && prior.confidence == next.confidence
            && prior.status == next.status && prior.lifecycle == next.lifecycle && prior.validFrom == next.validFrom
            && prior.validTo == next.validTo && prior.observedAt == next.observedAt && prior.evidence == next.evidence
            && prior.metadata == next.metadata && prior.embeddingEpoch == next.embeddingEpoch
            && (prior.embedding == nil) == (next.embedding == nil)
    }

    public func renamePrincipal(_ from: String, to: String, teller: String? = nil) async throws -> Int {
        guard !from.isEmpty, !to.isEmpty, from != to else { return 0 }
        let teller = teller.flatMap(MemoryRoot.validName)
        let changed = try await dbPool.write { db -> [String] in
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM memories WHERE id IN (
                    SELECT m.id FROM memories m, json_each(m.metadata_json, '$.\(MemoryRoot.key)') r, json_each(r.value, '$.through') t
                    WHERE t.value = ?)
                """, arguments: [from]).map(Self.decodeMemory)
            for row in rows {
                let roots = try MemoryRoot.roots(in: row.metadata).map { root in
                    guard root.through.contains(from) else { return root }
                    let renamed = root.how == .told && root.by?.caseInsensitiveCompare(from) == .orderedSame ? teller : nil
                    return MemoryRoot(how: root.how, by: renamed ?? root.by, at: root.at,
                                      written: root.written, through: root.through.map { $0 == from ? to : $0 },
                                      teller: root.teller == from ? to : root.teller, from: root.from)
                }
                try db.execute(sql: "UPDATE memories SET metadata_json = ? WHERE id = ?",
                               arguments: [Self.encodeMetadata(MemoryRoot.setting(roots, in: row.metadata)), row.id])
            }
            return rows.map(\.id)
        }
        if !changed.isEmpty {
            invalidateRecallCache()
            await Self.publishMemoryChanges(changed, at: path)
        }
        return changed.count
    }

    @discardableResult
    public func deleteMemory(id: String) async throws -> Bool {
        if PresentationChoice.isMemory(id) { return try forgetPresentation(id: id) }
        let result: (deleted: Bool, rows: [StoredMemory]) = try await dbPool.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [id]).map(Self.decodeMemory) else {
                return (false, [])
            }
            let hash = Self.contentHash(row.content)
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM memories WHERE memory_tombstone_hash(content) = ?",
                                        arguments: [hash]).map(Self.decodeMemory)
            for copy in rows {
                try db.execute(sql: "DELETE FROM memories WHERE id = ?", arguments: [copy.id])
                let recordID = Self.contextRecordID(copy.id)
                if !recordID.isEmpty {
                    try db.execute(sql: "INSERT OR IGNORE INTO forgotten_memory_ids (record_id) VALUES (?)", arguments: [recordID])
                }
            }
            try Self.upsertTombstone(
                db: db, hash: hash, words: Self.canonicalHash(row.content), content: "", reason: Self.forgottenMemoryReason,
                embedding: row.embedding,
                embeddingEpoch: row.embeddingEpoch
            )
            try Self.removeForgottenProposals(in: db)
            return (true, rows)
        }
        await pokeProjectionHooks(result.rows, deleted: true)
        return result.deleted
    }


    public func recordRecallHits(ids: [String], at when: String = NativeTimestampFormat.fractionalZulu(Date())) async throws {
        guard !ids.isEmpty else { return }
        try await dbPool.write { db in
            try Self.recordRecallHits(ids: ids, at: when, in: db)
        }
    }

    static func recordRecallHits(ids: [String], at when: String, in db: Database) throws {
        guard !ids.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        var args: [DatabaseValueConvertible] = [when]
        args.append(contentsOf: ids)
        try db.execute(
            sql: "UPDATE memories SET last_used_at = ? WHERE id IN (\(placeholders))",
            arguments: StatementArguments(args)
        )
    }

}
