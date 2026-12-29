import Foundation
import GRDB
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Admission.swift` | Transactional memory admission and duplicate folding |

extension MemoryStore {
    func extendAgreement(_ target: MemoryManagerReviewedTarget, statement: String, kind: String,
                         surface: String, source: String, turnMetadata: [String: JSONValue], context: MemoryWriteContext) async throws {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        guard ContextCorrectionScope.standingMemoryKinds.contains(kind),
              MemoryCandidateQuality.rejectionReason(text: statement) == nil,
              MemoryDataProvenance.steering(context.through, dataRoot: storage.dataRoot).isEmpty else { return }
        let metadata = try context.stamping(.object(turnMetadata), dataRoot: storage.dataRoot)
        let incoming = StoredMemory(content: statement, source: source, metadata: metadata)
        try await storage.extendAgreement(target, with: incoming, kind: kind, surface: surface)
    }
}

extension MemoryStorage {
    fileprivate func extendAgreement(_ target: MemoryManagerReviewedTarget, with incoming: StoredMemory,
                                     kind: String, surface: String) async throws {
        let saved = try await dbPool.write { db -> StoredMemory? in
            guard let row = try Self.admissionDuplicate(of: incoming, requiredID: target.id, in: db),
                  MemoryManagerLane.contentFingerprint(row.content) == target.fingerprint,
                  MemoryKindStamp.kind(of: row.metadata) == kind,
                  !Self.metadataFlag(row.metadata, Self.pendingAdmissionKey),
                  MemoryRecallScoring.hasStarted(validFrom: row.validFrom, at: Date()),
                  MemoryRecordDisclosurePolicy.classify(MemoryRecord(stored: row))?.permits(surface: surface, personaID: nil) == true
            else { return nil }
            let held = row.metadata?.objectValue?["context_topics"]
            guard Self.mergedTopics(held, incoming.metadata?.objectValue?["context_topics"]) != held else { return nil }
            return try Self.foldDuplicate(dataRoot: self.dataRoot, incoming, into: row, in: db)
        }
        if let saved { await pokeProjectionHooks([saved]) }
    }

    public func admitMemory(
        _ memory: StoredMemory, insertIfMissing: Bool, preserveID: Bool,
        superseding: [SupersedingAcceptance] = []
    ) async throws -> (memory: StoredMemory, superseded: [String])? {
        try Self.validateTemporalEvidence(memory)
        _ = try MemoryRoot.roots(in: memory.metadata)
        let (saved, demoted) = try await dbPool.write { db -> (StoredMemory?, [StoredMemory]) in
            try Self.requireWritableEpoch(in: db, vector: memory.embedding, epoch: memory.embeddingEpoch)
            try Self.requireNotTombstoned(memory, in: db)
            if var row = try Self.admissionDuplicate(of: memory, requiredID: preserveID ? memory.id : nil,
                                                     excludingIDs: superseding.map(\.targetId), in: db) {
                if Self.metadataFlag(row.metadata, Self.pendingAdmissionKey) {
                    for review in superseding {
                        _ = try Self.reviewedSupersessionTarget(review, replacing: row.id, in: db)
                    }
                }
                if let conflict = try Self.deferSupersessions(superseding, on: &row) { throw conflict }
                try Self.recordCorrectionOccurrence(metadata: memory.metadata, rowID: memory.id, createdAt: memory.createdAt, on: row.id, in: db)
                var saved = try Self.foldDuplicate(dataRoot: self.dataRoot, memory, into: row, in: db)
                if Self.metadataFlag(saved.metadata, Self.pendingAdmissionKey), !superseding.isEmpty {
                    return (saved, [])
                }
                let named = Self.namesScope(saved)
                let demoted = try superseding.map {
                    try Self.demoteSuperseded(dataRoot: self.dataRoot, $0, by: &saved, in: db, namedScope: named)
                }
                if !demoted.isEmpty { try self.classifyPassages(saved, in: db) }
                return (saved, demoted)
            }
            guard insertIfMissing else { return (nil, []) }
            try self.executeMemoryInsert(memory, in: db)
            var replacement = memory
            let named = Self.namesScope(memory)
            let demoted = try superseding.map {
                try Self.demoteSuperseded(dataRoot: self.dataRoot, $0, by: &replacement, in: db, namedScope: named)
            }
            return (try self.savedReplacement(memory.id, in: db), demoted)
        }
        if let saved {
            await pokeProjectionHooks([saved] + demoted)
            return (saved, demoted.map(\.id))
        }
        return nil
    }

    static func namesScope(_ memory: StoredMemory) -> Bool {
        !JSONValue.trimmedStringArray(memory.metadata?.objectValue?["context_topics"]).isEmpty
    }

    static func mergedTopics(_ held: JSONValue?, _ added: JSONValue?) -> JSONValue? {
        var seen: Set<String> = []
        let topics = (JSONValue.trimmedStringArray(held) + JSONValue.trimmedStringArray(added)).filter { seen.insert($0.lowercased()).inserted }
        return topics.isEmpty ? nil : .array(topics.prefix(MemoryCommitArguments.topicLimit).map(JSONValue.string))
    }

    static func canonicalHash(_ content: String) -> String {
        SHA256Hex.of(utf8: sameWordsKey(content))
    }

    static func admissionDuplicate(of memory: StoredMemory, requiredID: String? = nil,
                                   excludingIDs: [String] = [], in db: Database) throws -> StoredMemory? {
        let now = Date()
        let start = memory.validFrom.flatMap(MemoryRecallScoring.parseTimestamp)
        let end = memory.validTo.flatMap(MemoryRecallScoring.parseTimestamp)
        let started = start.map { $0 <= now } ?? true
        let explicitValidity = metadataFlag(memory.metadata, explicitValidityKey)
        let historical = explicitValidity && end.map { $0 <= now } == true
        let record = MemoryRecord(stored: memory)
        guard historical || MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: memory.validTo, at: now),
              MemoryRecordDisclosurePolicy.classify(personaID: record.personaId, status: record.status,
                  lifecycle: record.lifecycle, tags: record.tags, metadata: record.extras) != nil
        else { return nil }
        let scope = disclosureScopeKey(personaId: memory.personaId, metadata: memory.metadata)
        let statuses = historical ? "('active', 'archived')" : "('active')"
        var sql = """
            SELECT * FROM memories WHERE status IN \(statuses) AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)
                AND canonical_hash(content) = ?
            """
        var arguments: StatementArguments = [canonicalHash(memory.content)]
        if let requiredID { sql += " AND id = ?"; arguments += [requiredID] }
        if !excludingIDs.isEmpty {
            let placeholders = excludingIDs.map { _ in "?" }.joined(separator: ", ")
            sql += " AND id NOT IN (\(placeholders))"
            arguments += StatementArguments(excludingIDs)
        }
        let matches = try Row.fetchAll(db, sql: sql + " ORDER BY rowid", arguments: arguments).map(decodeMemory).filter { row in
            if metadataFlag(row.metadata, pendingAdmissionKey) {
                if row.status != "active", !excludingIDs.isEmpty { return false }
                let reviews = row.metadata?.objectValue?[pendingSupersedesKey]?.arrayValue
                if reviews?.contains(where: { $0.objectValue?["id"] == .string(memory.id) }) == true { return false }
            }
            let rowStart = row.validFrom.flatMap(MemoryRecallScoring.parseTimestamp)
            let rowEnd = row.validTo.flatMap(MemoryRecallScoring.parseTimestamp)
            let rowExplicit = metadataFlag(row.metadata, explicitValidityKey)
            let keepsLimit = !explicitValidity && end == nil && row.metadata?.objectValue?[MemoryLimit.key]?.objectValue?["through"] != nil
            return (rowEnd == end || keepsLimit) && (historical || MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: row.validTo, at: now))
                && (rowStart.map { $0 <= now } ?? true) == started
                && (!(explicitValidity || rowExplicit) || rowStart == start)
                && disclosureScopeKey(personaId: row.personaId, metadata: row.metadata) == scope
        }
        return historical ? matches.first : matches.max { $0.createdAt < $1.createdAt }
    }

    static let preservesIDKey = "admission_preserves_id"
    public static let pendingAdmissionKey = "admission_pending"
    static let pendingSupersedesKey = "admission_supersedes"
    package static let explicitValidityKey = "explicit_validity"

    static func owingAdmission(_ metadata: JSONValue?, preservingID: Bool,
                               superseding: [SupersedingAcceptance] = []) -> JSONValue {
        var object: [String: JSONValue] = [:]
        if case .object(let current)? = metadata { object = current }
        object[pendingAdmissionKey] = .bool(true)
        if preservingID { object[preservesIDKey] = .bool(true) }
        if !superseding.isEmpty {
            object[pendingSupersedesKey] = .array(superseding.map {
                .object(["id": .string($0.targetId), "hash": .string($0.expectedContentHash), "reason": .string($0.reason),
                         "restatesOwnPast": .bool($0.restatesOwnPast), "readByNight": .bool($0.readByNight)])
            })
        }
        return .object(object)
    }

    public static func owedSupersessions(_ metadata: JSONValue?) throws -> [SupersedingAcceptance] {
        guard case .object(let object)? = metadata, let pending = object[pendingSupersedesKey] else { return [] }
        guard case .array(let rows) = pending else { throw MemoryV2Error.staleSupersession("Unreadable owed supersession intent.") }
        return try rows.map { row in
            guard case .object(let fields) = row, case .string(let id)? = fields["id"],
                  case .string(let hash)? = fields["hash"], case .string(let reason)? = fields["reason"],
                  hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  case .bool(let restatesOwnPast)? = fields["restatesOwnPast"] else {
                throw MemoryV2Error.staleSupersession("Owed supersession lacks readable restatement intent; review it before admission.")
            }
            return SupersedingAcceptance(targetId: id, expectedContentHash: hash, reason: reason,
                                         restatesOwnPast: restatesOwnPast, readByNight: fields["readByNight"] == .bool(true))
        }
    }

    public static func metadataFlag(_ metadata: JSONValue?, _ key: String) -> Bool {
        if case .object(let object)? = metadata, object[key] == .bool(true) { return true }
        return false
    }

    static func deferSupersessions(_ incoming: [SupersedingAcceptance], on row: inout StoredMemory) throws -> ToolFailureError? {
        guard metadataFlag(row.metadata, pendingAdmissionKey) else { return nil }
        var owed = try owedSupersessions(row.metadata)
        for intent in incoming {
            if let index = owed.firstIndex(where: { $0.targetId == intent.targetId }) {
                guard owed[index].expectedContentHash == intent.expectedContentHash else {
                    return MemoryV2Error.staleSupersession("Pending reviews disagree on the content of target \(intent.targetId).")
                }
                if intent.restatesOwnPast && !owed[index].restatesOwnPast { owed[index] = intent }
            } else {
                owed.append(intent)
            }
        }
        row.metadata = owingAdmission(row.metadata, preservingID: metadataFlag(row.metadata, preservesIDKey), superseding: owed)
        return nil
    }

    static func foldDuplicate(dataRoot: URL, _ memory: StoredMemory, into existing: StoredMemory, in db: Database,
                              carryingHistory: Bool = false) throws -> StoredMemory {
        var row = existing
        if memory.embedding == nil {
            try Self.requireNotTombstoned(row, in: db)
        }
        var metadata: [String: JSONValue] = [:]
        if case .object(let existing)? = row.metadata { metadata = existing }
        var count: Int64 = 0
        if case .int(let value)? = metadata["recall_count"] { count = value }
        if case .double(let value)? = metadata["recall_count"] {
            guard let value = Int64(exactly: value.rounded(.towardZero)) else {
                throw MemoryStorageError.databaseUnavailable("duplicate write: recall_count is outside Int64 range")
            }
            count = value
        }
        let (next, overflow) = count.addingReportingOverflow(1)
        guard !overflow else {
            throw MemoryStorageError.databaseUnavailable("duplicate write: recall_count overflow")
        }
        var patch = MemoryStore.duplicateProvenancePatch(
            existing: MemoryRecord(stored: row), newSource: memory.source, newMetadata: memory.metadata)
        let declared = memory.metadata?.objectValue ?? [:]
        if let added = declared["context_topics"], let merged = Self.mergedTopics(metadata["context_topics"], added) {
            patch["context_topics"] = merged
        }
        if let kind = declared["kind"]?.stringValue, MemoryKindStamp.agreementKinds.contains(kind),
           metadata["kind"] != .string(kind), metadata["pinned"] != .bool(true) {
            metadata["kind"] = .string(kind)
            metadata.removeValue(forKey: "kind_source")
        }
        MemoryLimit.carry(from: declared, into: &metadata)
        MemoryDueDateStamp.carry(from: declared, into: &metadata)
        if Self.metadataFlag(memory.metadata, Self.explicitValidityKey) {
            patch[Self.explicitValidityKey] = .bool(true)
        }
        for (key, value) in patch {
            if key == "observed_at", case .string(let observed) = value {
                row.observedAt = observed
            } else {
                metadata[key] = value
            }
        }
        metadata["recall_count"] = .int(next)
        if carryingHistory, case .object(let own)? = memory.metadata {
            for key in ["source_history", "duplicate_occurrences"] {
                guard case .array(let carried)? = own[key] else { continue }
                var merged: [JSONValue] = []
                if case .array(let kept)? = metadata[key] { merged = kept }
                for value in carried where !merged.contains(value) { merged.append(value) }
                metadata[key] = .array(Array(merged.suffix(MemoryStore.duplicateProvenanceCap)))
            }
        }
        let held = try MemoryRoot.roots(in: existing.metadata)
        let incoming = try MemoryRoot.roots(in: memory.metadata)
        let principals = (held + incoming).flatMap(\.through)
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, [], principals: principals)
        if !MemoryDataProvenance.steering(principals, trust: trust).isEmpty {
            guard let first = MemoryRoot.firstKnown(held.map { MemoryDataProvenance.presented($0, trust: trust) })?.date else {
                throw MemoryStorageError.databaseUnavailable("duplicate write: the held roots have no readable first-known time")
            }
            for root in incoming {
                guard let at = root.date else {
                    throw MemoryStorageError.databaseUnavailable("duplicate write: an incoming root has no readable time")
                }
                guard root.how != .remembered, at >= first else {
                    throw MemoryStorageError.databaseUnavailable(
                        "duplicate write: incoming provenance restates the agent's past across an untrusted source boundary"
                    )
                }
            }
        }
        row.metadata = MemoryRoot.setting(MemoryRoot.union([held, incoming]), in: .object(metadata))
        row.updatedAt = NativeTimestampFormat.fractionalZulu(Date())
        try Self.validateTemporalEvidence(row)
        try db.execute(sql: """
            UPDATE memories SET metadata_json = ?, observed_at = ?, updated_at = ? WHERE id = ?
        """, arguments: [Self.encodeMetadata(row.metadata), row.observedAt, row.updatedAt, row.id])
        try Self.settleDreamLesson(memory.metadata, on: row.id, in: db)
        if carryingHistory, memory.id != row.id {
            if try Row.fetchOne(db, sql: """
                SELECT 1 FROM correction_occurrences a JOIN correction_occurrences b ON a.origin_id = b.origin_id
                WHERE a.memory_id = ? AND b.memory_id = ?
                  AND (a.occurred_at IS NOT b.occurred_at OR a.session_id IS NOT b.session_id OR a.history IS NOT b.history)
                LIMIT 1
                """, arguments: [memory.id, row.id]) != nil {
                throw MemoryStorageError.invalidTemporalEvidence("duplicate corrections disagree about the same occurrence")
            }
            try db.execute(sql: """
                INSERT INTO correction_occurrences (memory_id, origin_id, at, occurred_at, session_id, history, review)
                SELECT ?, origin_id, at, occurred_at, session_id, history, review
                FROM correction_occurrences WHERE memory_id = ?
                ON CONFLICT(memory_id, origin_id) DO UPDATE SET review = coalesce(correction_occurrences.review, excluded.review)
                """, arguments: [row.id, memory.id])
            try db.execute(sql: "DELETE FROM correction_occurrences WHERE memory_id = ?", arguments: [memory.id])
            try db.execute(sql: "UPDATE dream_lessons SET memory_id = ? WHERE memory_id = ?", arguments: [row.id, memory.id])
        }
        guard let saved = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [row.id]).map(Self.decodeMemory) else {
            throw MemoryStorageError.databaseUnavailable("committed memory is missing")
        }
        return saved
    }
}
