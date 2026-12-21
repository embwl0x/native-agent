import Foundation
import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Proposals.swift` | `MemoryStorage`: `repairSupersededProposals`, `stagePendingProposal` |

extension MemoryStorage {
    private static let terminalProposalStatuses = "('accepted', 'rejected', 'superseded')"
    static let visibleProposalSQL = "NOT " + tombstoneExistsSQL(
        hash: "memory_tombstone_hash(proposals.content)", matching: "proposals.status = 'pending' OR \(forgottenMemorySQL)")

    static func supersededByMarker(in metadata: JSONValue?) -> String? {
        metadata?.objectValue?["supersededBy"]?.nonemptyString
    }

    func repairSupersededProposals() async throws {
        try await dbPool.write { db in
            let cursor = try Row.fetchOne(db, sql: "SELECT stamp, id FROM proposal_repair_cursor WHERE singleton = 1")
            let stamp: String = cursor?["stamp"] ?? ""
            let id: String = cursor?["id"] ?? ""
            let rows = try Row.fetchAll(db, sql: """
                SELECT *, COALESCE(json_extract(metadata_json, '$.supersededAt'), resolved_at, staged_at) AS repair_stamp
                FROM proposals
                WHERE status = 'pending'
                  AND (COALESCE(json_extract(metadata_json, '$.supersededAt'), resolved_at, staged_at), id) > (?, ?)
                ORDER BY COALESCE(json_extract(metadata_json, '$.supersededAt'), resolved_at, staged_at), id
                LIMIT 256
                """, arguments: [stamp, id])
            for raw in rows {
                let row = try Self.decodeProposal(raw)
                guard let successor = Self.supersededByMarker(in: row.metadata) else { continue }
                let recordedAt: String = try raw.decode(forColumn: "repair_stamp")
                try Self.writeProposalSupersession(row, by: successor, recordedAt: recordedAt, in: db)
            }
            if let last = rows.last {
                let stamp: String = last["repair_stamp"]
                let id: String = last["id"]
                try db.execute(sql: "INSERT OR REPLACE INTO proposal_repair_cursor VALUES (1, ?, ?)", arguments: [stamp, id])
            }
        }
    }

    static func pruneTerminalProposals(in db: Database, at now: Date = Date()) throws {
        let terminalCount = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM proposals WHERE status IN \(terminalProposalStatuses)
            """) ?? 0
        guard terminalCount > 512 else { return }
        let dayStart = NativeTimestampFormat.plainZulu(Calendar.current.startOfDay(for: now))
        try db.execute(sql: """
            WITH RECURSIVE retained(id) AS (
                SELECT id FROM proposals WHERE status NOT IN \(terminalProposalStatuses)
                UNION
                SELECT id FROM proposals WHERE julianday(staged_at) >= julianday(?)
                UNION
                SELECT id FROM (
                    SELECT id FROM proposals WHERE status IN \(terminalProposalStatuses)
                    ORDER BY COALESCE(resolved_at, staged_at) DESC, id LIMIT 512
                )
                UNION
                SELECT p.id FROM proposals p JOIN memories m ON m.id = p.id
                UNION
                SELECT p.id FROM memories m, json_tree(m.metadata_json) link
                    JOIN proposals p ON p.id = link.value WHERE link.type = 'text'
                UNION
                SELECT id FROM proposals WHERE status = 'rejected'
                    AND \(tombstoneExistsSQL(hash: "memory_tombstone_hash(proposals.content)"))
                UNION
                SELECT id FROM proposals WHERE status = 'superseded' AND (
                    json_extract(metadata_json, '$.supersededBy') IS NULL
                    OR content IN (SELECT content FROM tombstones)
                )
                UNION
                SELECT target.id FROM retained r JOIN proposals p ON p.id = r.id,
                    json_tree(p.metadata_json) link JOIN proposals target ON target.id = link.value
                    WHERE link.type = 'text'
                UNION
                SELECT p.id FROM retained r JOIN proposals p
                    ON json_extract(p.metadata_json, '$.supersededBy') = r.id
            )
            DELETE FROM proposals WHERE status IN \(terminalProposalStatuses)
                AND id NOT IN (SELECT id FROM retained)
            """, arguments: [dayStart])
    }

    public func supersedeProposal(id: String, by successorId: String) async throws -> Bool {
        guard id != successorId else { return false }
        return try await dbPool.write { db in
            guard let proposal = try Row.fetchOne(
                db, sql: "SELECT * FROM proposals WHERE id = ?", arguments: [id]
            ).map(Self.decodeProposal) else { throw MemoryV2Error.recordNotFound }
            let successor = Self.supersededByMarker(in: proposal.metadata)
            if proposal.status == "superseded" { return successor == successorId }
            if proposal.status == "rejected", try Self.isTombstoned(content: proposal.content, in: db, matching: Self.forgottenMemorySQL) {
                return true
            }
            guard proposal.status == "pending", successor == nil || successor == successorId else { return false }
            try Self.writeProposalSupersession(proposal, by: successorId, in: db)
            try Self.pruneTerminalProposals(in: db)
            return true
        }
    }

    private static func writeProposalSupersession(_ proposal: StoredProposal, by successorId: String,
                                                  recordedAt: String? = nil, in db: Database) throws {
        var metadata = proposal.metadata?.objectValue ?? [:]
        let now = NativeTimestampFormat.fractionalZulu(Date())
        metadata["supersededBy"] = .string(successorId)
        metadata["supersededAt"] = .string(recordedAt ?? now)
        try db.execute(sql: """
            UPDATE proposals SET metadata_json = ?, status = 'superseded',
                resolved_at = ?, rejection_reason = ? WHERE id = ? AND status = 'pending'
            """, arguments: [Self.encodeMetadata(.object(metadata)), now, "superseded by a correction: \(successorId)", proposal.id])
    }

    @discardableResult
    public func stagePendingProposal(
        _ proposal: StoredProposal,
        insertIfAbsent: Bool,
        foldedKey: @Sendable (String) -> String,
        merge: @Sendable (StoredProposal) throws -> JSONValue?,
        context: MemoryWriteContext
    ) async throws -> StoredProposal? {
        var stamped = proposal
        stamped.metadata = try context.stamping(stamped.metadata, dataRoot: dataRoot)
        let proposal = stamped
        return try await dbPool.write { db -> StoredProposal? in
            if try Self.isTombstoned(content: proposal.content, in: db) {
                throw MemoryStorageError.tombstoned(proposal.id)
            }
            let key = foldedKey(proposal.content)
            let pending = try Row.fetchAll(
                db,
                sql: "SELECT * FROM proposals WHERE status = 'pending' AND \(Self.visibleProposalSQL) ORDER BY staged_at DESC"
            ).map(Self.decodeProposal)
            if let existing = pending.first(where: { foldedKey($0.content) == key }) {
                var merged = try MemorySenseProvenance.preserving(existing: existing.metadata, incoming: merge(existing))
                let roots = try [MemoryRoot.roots(in: existing.metadata), MemoryRoot.roots(in: proposal.metadata)]
                merged = MemoryRoot.setting(MemoryRoot.union(roots), in: merged)
                let provenance = MemorySenseProvenance.merging(existing: merged, incoming: proposal.metadata)
                if !provenance.isEmpty {
                    var metadata: [String: JSONValue] = [:]
                    if case .object(let values)? = merged { metadata = values }
                    metadata.merge(provenance) { _, new in new }
                    merged = .object(metadata)
                }
                try db.execute(sql: """
                    UPDATE proposals SET metadata_json = ?
                    WHERE id = ? AND status = 'pending'
                """, arguments: [Self.encodeMetadata(merged), existing.id])
                try Self.recordProposedCorrection(proposal, on: existing.id, in: db)
                return try Row.fetchOne(
                    db, sql: "SELECT * FROM proposals WHERE id = ?", arguments: [existing.id]
                ).map(Self.decodeProposal)
            }
            guard insertIfAbsent else { return nil }
            try Self.requireWritableEpoch(
                in: db,
                vector: proposal.embedding,
                epoch: proposal.embeddingEpoch
            )
            try db.execute(sql: """
                INSERT INTO proposals
                  (id, content, persona_id, source, staged_at, status,
                   resolved_at, rejection_reason, embedding, metadata_json, embedding_epoch)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                proposal.id, proposal.content, proposal.personaId, proposal.source,
                proposal.stagedAt, proposal.status,
                proposal.resolvedAt, proposal.rejectionReason,
                Self.encodeEmbedding(proposal.embedding),
                Self.encodeMetadata(proposal.metadata),
                proposal.embeddingEpoch
            ])
            try Self.recordProposedCorrection(proposal, on: proposal.id, in: db)
            try Self.pruneTerminalProposals(in: db)
            return proposal
        }
    }

    public func acceptProposal(
        id: String,
        superseding: SupersedingAcceptance? = nil,
        context: MemoryWriteContext
    ) async throws -> StoredMemory {
        let turnProvenance = try MemorySenseProvenance.stamping(nil, reads: context.senseReads)
        enum AcceptOutcome {
            case accepted(StoredMemory, evicted: [StoredMemory], demoted: [StoredMemory])
            case tombstoned
        }
        let tombstones = try await readTombstoneIndex()
        let outcome = try await dbPool.write { db -> AcceptOutcome in
            guard var proposal = try Row.fetchOne(db, sql: "SELECT * FROM proposals WHERE id = ?", arguments: [id]).map(Self.decodeProposal) else {
                throw MemoryStorageError.notFound(id)
            }
            guard proposal.status == "pending" else {
                throw MemoryStorageError.alreadyResolved(id)
            }
            let currentTarget = MemoryStore.supersedesTargetId(from: proposal.metadata).map { Data($0.utf8) }
            let reviewedTarget = superseding.map { Data($0.targetId.utf8) }
            let currentFingerprint = MemoryStore.supersedingAcceptance(from: proposal.metadata)?.expectedContentHash
            guard currentTarget == reviewedTarget, currentFingerprint == superseding?.expectedContentHash else {
                throw MemoryV2Error.staleSupersession("The proposal's replacement target changed after it was read; review it again.")
            }
            let stampedConfidence = try MemoryProposalEvidence.confidence(in: proposal.metadata)
            let provenance = MemorySenseProvenance.merging(existing: proposal.metadata, incoming: turnProvenance)
            if !provenance.isEmpty {
                var metadata: [String: JSONValue] = [:]
                if case .object(let existing)? = proposal.metadata { metadata = existing }
                metadata.merge(provenance) { _, incoming in incoming }
                proposal.metadata = .object(metadata)
            }
            if try Self.isTombstoned(content: proposal.content, in: db) {
                try db.execute(sql: """
                    UPDATE proposals SET status = 'rejected', resolved_at = ?, rejection_reason = ?
                    WHERE id = ?
                """, arguments: [NativeTimestampFormat.fractionalZulu(Date()), "tombstoned: exact match to a rejected claim", id])
                try Self.pruneTerminalProposals(in: db)
                return .tombstoned
            }
            if let pe = proposal.embedding,
               try Self.tombstoneMatch(
                   db: db,
                   content: proposal.content,
                   query: pe,
                   cached: tombstones, queryEpoch: proposal.embeddingEpoch
               ) {
                try db.execute(sql: """
                    UPDATE proposals SET status = 'rejected', resolved_at = ?, rejection_reason = ?
                    WHERE id = ?
                """, arguments: [NativeTimestampFormat.fractionalZulu(Date()), "tombstoned: semantic match to a rejected claim", id])
                try Self.pruneTerminalProposals(in: db)
                return .tombstoned
            }
            let now = NativeTimestampFormat.fractionalZulu(Date())
            let proposalMeta: [String: JSONValue] = {
                if case .object(let o)? = proposal.metadata { return o }
                return [:]
            }()
            var subjectPredecessors: [StoredMemory] = []
            if case .string("correction")? = proposalMeta["kind"] {
                guard case .string(let subject)? = proposalMeta["correction_subject"],
                      case .string(let observedAt)? = proposalMeta["observed_at"],
                      let ruleDate = MemoryRecallScoring.parseTimestamp(observedAt) else {
                    throw MemoryStorageError.invalidTemporalEvidence("standing correction requires its subject and originating turn time")
                }
                subjectPredecessors = try Row.fetchAll(db, sql: """
                    SELECT * FROM memories WHERE persona_id = ? AND status = 'active'
                      AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)
                      AND json_extract(metadata_json, '$.kind') = 'correction'
                      AND json_extract(metadata_json, '$.correction_subject') = ?
                    """, arguments: [proposal.personaId, subject]).map(Self.decodeMemory)
                for predecessor in subjectPredecessors {
                    guard let observedAt = predecessor.observedAt,
                          let priorDate = MemoryRecallScoring.parseTimestamp(observedAt) else {
                        throw MemoryStorageError.invalidTemporalEvidence("prior standing correction time is not ISO-8601")
                    }
                    guard priorDate <= ruleDate else {
                        throw MemoryV2Error.underlying("a newer standing correction already governs this subject")
                    }
                }
            }
            var replaced = subjectPredecessors
            if let superseding, !replaced.contains(where: { $0.id == superseding.targetId }),
               let target = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [superseding.targetId])
                   .map(Self.decodeMemory) {
                replaced.append(target)
            }
            let roots = try [MemoryRoot.roots(in: proposal.metadata)] + replaced.map { try MemoryRoot.roots(in: $0.metadata) }
            proposal.metadata = MemoryRoot.setting(MemoryRoot.union(roots), in: proposal.metadata)
            var mem = StoredMemory(
                id: proposal.id,
                content: proposal.content,
                personaId: proposal.personaId,
                source: proposal.source,
                confidence: stampedConfidence,
                createdAt: now,
                updatedAt: now,
                embedding: proposal.embedding,
                embeddingEpoch: proposal.embeddingEpoch,
                status: "active",
                validFrom: proposalMeta["valid_from"]?.stringValue,
                validTo: proposalMeta["valid_to"]?.stringValue,
                observedAt: proposalMeta["observed_at"]?.stringValue,
                evidence: proposalMeta["evidence"],
                metadata: MemoryKindStamp.stampingDefaultKind(proposal.metadata)
            )
            try Self.validateTemporalEvidence(mem)
            try Self.recordProposedCorrection(proposal, on: proposal.id, in: db)
            try Self.executeMemoryInsert(mem, in: db, recordCorrection: false)
            try db.execute(sql: """
                INSERT INTO correction_occurrences (memory_id, origin_id, at, occurred_at, session_id, history)
                SELECT ?, origin_id, at, occurred_at, session_id, history
                FROM correction_proposal_occurrences WHERE proposal_id = ?
                ON CONFLICT(memory_id, origin_id) DO NOTHING
                """, arguments: [mem.id, proposal.id])
            try db.execute(sql: "DELETE FROM correction_proposal_occurrences WHERE proposal_id = ?", arguments: [proposal.id])
            try db.execute(sql: """
                UPDATE proposals SET status = 'accepted', resolved_at = ? WHERE id = ?
            """, arguments: [now, id])
            var demoted: [StoredMemory] = []
            let named = Self.namesScope(mem)
            if let superseding {
                demoted.append(try Self.demoteSuperseded(dataRoot: self.dataRoot, superseding, by: &mem, in: db, namedScope: named))
            }
            for predecessor in subjectPredecessors where predecessor.id != superseding?.targetId {
                demoted.append(try Self.demoteSuperseded(dataRoot: self.dataRoot, SupersedingAcceptance(
                    targetId: predecessor.id, expectedContentHash: SHA256Hex.of(utf8: predecessor.content),
                    reason: "superseded by explicit standing correction on the same subject"
                ), by: &mem, in: db, namedScope: named))
            }
            let evicted = try Self.pruneMemoriesToBound(
                in: db,
                limit: memoryLimit,
                preservingIDs: [mem.id]
            )
            try Self.pruneTerminalProposals(in: db)
            guard let stored = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [mem.id]) else {
                throw MemoryStorageError.notFound(mem.id)
            }
            return .accepted(try Self.decodeMemory(stored), evicted: evicted, demoted: demoted)
        }
        switch outcome {
        case .tombstoned:
            throw MemoryV2Error.forgottenContent("""
                Proposal content matches a forgotten or rejected memory; the proposal was marked rejected. Proposal id: \(id)
                """, effects: .occurred)
        case .accepted(let result, let evicted, let demoted):
            await pokeProjectionHooks([result] + demoted + evicted)
            return result
        }
    }

    static func demoteSuperseded(dataRoot: URL, _ reviews: [SupersedingAcceptance],
                                 by replacement: inout StoredMemory, in db: Database) throws -> [StoredMemory] {
        let restatesOwnPast = reviews.contains(where: \.restatesOwnPast)
        let named = namesScope(replacement)
        return try reviews.map {
            try demoteSuperseded(dataRoot: dataRoot, $0, by: &replacement, in: db, namedScope: named, restatesOwnPast: restatesOwnPast)
        }
    }

    static func reviewedSupersessionTarget(
        _ superseding: SupersedingAcceptance,
        replacing replacementID: String,
        in db: Database
    ) throws -> StoredMemory {
        guard superseding.targetId != replacementID else {
            throw ToolFailureError("Update target is the accepted memory itself; nothing to supersede.", effects: .none,
                code: "memory_supersession_self", status: .refused,
                instruction: "Keep the existing record; a memory cannot supersede itself.", recovery: .terminal)
        }
        guard let row = try Row.fetchOne(db, sql: """
            SELECT * FROM memories
            WHERE id = ? AND status = 'active'
              AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)
        """, arguments: [superseding.targetId]).map(Self.decodeMemory) else {
            throw MemoryV2Error.staleSupersession(
                "memory this update replaces (\(superseding.targetId)) is gone or already superseded"
            )
        }
        if SHA256Hex.of(utf8: row.content) != superseding.expectedContentHash {
            throw MemoryV2Error.staleSupersession(
                "memory this update replaces (\(superseding.targetId)) changed since the update was staged"
            )
        }
        return row
    }

    static func demoteSuperseded(
        dataRoot: URL,
        _ superseding: SupersedingAcceptance,
        by replacement: inout StoredMemory,
        in db: Database,
        namedScope: Bool,
        restatesOwnPast: Bool = false
    ) throws -> StoredMemory {
        var row = try reviewedSupersessionTarget(superseding, replacing: replacement.id, in: db)
        if row.metadata?.objectValue?["pinned"] == .bool(true) {
            func rulingDate(_ memory: StoredMemory) throws -> Date {
                let raw: String
                if let supplied = memory.metadata?.objectValue?["turn_at"] {
                    guard case .string(let value) = supplied else {
                        throw MemoryStorageError.invalidTemporalEvidence("Pinned belief turn_at is not a timestamp string")
                    }
                    raw = value
                } else {
                    raw = memory.createdAt
                }
                guard var date = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(raw) else {
                    throw MemoryStorageError.invalidTemporalEvidence("Pinned belief ruling time is not ISO-8601")
                }
                if let supplied = memory.metadata?.objectValue?["duplicate_occurrences"] {
                    guard case .array(let occurrences) = supplied else {
                        throw MemoryStorageError.invalidTemporalEvidence("Pinned belief occurrences are not an array")
                    }
                    for occurrence in occurrences {
                        guard case .object(let fields) = occurrence else {
                            throw MemoryStorageError.invalidTemporalEvidence("Pinned belief occurrence is not an object")
                        }
                        if let supplied = fields["turn_at"] {
                            guard case .string(let raw) = supplied, let at = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(raw) else {
                                throw MemoryStorageError.invalidTemporalEvidence("Pinned belief occurrence time is not ISO-8601")
                            }
                            date = max(date, at)
                        }
                    }
                }
                if let latest = try Double.fetchOne(db, sql: "SELECT MAX(occurred_at) FROM correction_occurrences WHERE memory_id = ?",
                                                    arguments: [memory.id]) {
                    guard latest.isFinite else {
                        throw MemoryStorageError.invalidTemporalEvidence("Pinned belief correction time is not finite")
                    }
                    date = max(date, Date(timeIntervalSince1970: latest))
                }
                return date
            }
            guard try rulingDate(replacement) >= rulingDate(row) else {
                throw MemoryV2Error.staleSupersession("A newer ruling owns this pin; the older replacement was not admitted.")
            }
        }
        let committedAt = Date()
        let now = NativeTimestampFormat.fractionalZulu(committedAt)
        if !MemoryRecallScoring.hasStarted(validFrom: replacement.validFrom, at: committedAt) {
            throw MemoryStorageError.invalidTemporalEvidence("replacement validity must have begun before it can supersede a memory")
        }
        let heldRoots = try MemoryRoot.roots(in: replacement.metadata)
        let roots = MemoryRoot.union([heldRoots, try MemoryRoot.roots(in: row.metadata)])
        var metadata = MemoryRoot.setting(roots, in: replacement.metadata)
        if case .object(var fields) = metadata, let held = row.metadata?.objectValue {
            if !namedScope, MemoryKindStamp.agreementKinds.contains(fields["kind"]?.stringValue ?? ""),
               Self.disclosureScopeKey(personaId: row.personaId, metadata: row.metadata)
                == Self.disclosureScopeKey(personaId: replacement.personaId, metadata: metadata) {
                fields["context_topics"] = Self.mergedTopics(fields["context_topics"], held["context_topics"])
            }
            if fields[MemoryDueDateStamp.dueAtKey] == nil, let due = held[MemoryDueDateStamp.dueAtKey] {
                fields[MemoryDueDateStamp.dueAtKey] = due
                fields[MemoryDueDateStamp.dueSourceKey] = held[MemoryDueDateStamp.dueSourceKey]
            }
            metadata = .object(fields)
        }
        let steer = MemoryDataProvenance.sources(in: metadata, dataRoot: dataRoot)
        if restatesOwnPast || superseding.restatesOwnPast, let teller = steer.first {
            throw ToolFailureError("These words came through \(steer.joined(separator: ", ")); they cannot become your own past through supersession.",
                argumentPath: "since / provenance", accepted: "provenance told by \(teller), without since", effects: .none,
                code: "memory_restatement_steered", status: .refused,
                instruction: "Save it as told by \(teller) without since, or leave the memory as it is.", recovery: .correctArguments)
        }
        if row.metadata?.objectValue?["pinned"] == .bool(true), metadata.objectValue?["pinned"] != .bool(true) {
            guard case .object(var fields) = metadata else {
                throw MemoryStorageError.databaseUnavailable("Replacement roots have no metadata object")
            }
            if let refusal = UserMDGenerator.pinFailure(kind: fields["kind"]?.stringValue) { throw refusal }
            fields["pinned"] = .bool(true)
            fields["pinned_order"] = row.metadata?.objectValue?["pinned_order"]
            metadata = .object(fields)
        }
        if metadata != replacement.metadata {
            replacement.metadata = metadata
            replacement.updatedAt = now
            try db.execute(sql: "UPDATE memories SET metadata_json = ?, updated_at = ? WHERE id = ?",
                           arguments: [Self.encodeMetadata(replacement.metadata), now, replacement.id])
        }
        var meta: [String: JSONValue] = [:]
        if case .object(let existing)? = row.metadata { meta = existing }
        meta.removeValue(forKey: "pinned")
        meta.removeValue(forKey: "pinned_order")
        meta["corrected_by"] = .string(replacement.id)
        meta["corrected_at"] = .string(now)
        meta["correction_reason"] = .string(superseding.reason)
        var history: [JSONValue] = []
        if case .array(let existing)? = meta["correction_history"] { history = existing }
        history.append(.object([
            "by": .string(replacement.id),
            "at": .string(now),
            "reason": .string(superseding.reason),
        ]))
        meta["correction_history"] = .array(history)
        meta["superseded_by"] = .string(replacement.id)
        row.metadata = .object(meta)
        row.lifecycle = MemoryLifecycle.corrected
        row.updatedAt = now
        let replacementStart = replacement.validFrom ?? now
        let end = replacement.validFrom.flatMap(MemoryRecallScoring.parseTimestamp) ?? committedAt
        let begun = row.validFrom.flatMap(MemoryRecallScoring.parseTimestamp)
        let priorEnd = row.validTo.flatMap(MemoryRecallScoring.parseTimestamp)
        if let begun, end < begun {
            row.validTo = row.validFrom
        } else if priorEnd.map({ end < $0 }) ?? true {
            row.validTo = replacementStart
        }
        try db.execute(sql: """
            UPDATE memories SET lifecycle = ?, updated_at = ?, metadata_json = ?, valid_to = ?
            WHERE id = ? AND status = 'active'
              AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)
        """, arguments: [row.lifecycle, row.updatedAt, Self.encodeMetadata(row.metadata), row.validTo, row.id])
        guard db.changesCount > 0 else {
            throw ToolFailureError("Could not demote the memory this update replaces (\(superseding.targetId)).", effects: .none,
                owner: "memory store", nextCall: ToolFailureError.call("app", ["page": .string("memories")]),
                code: "memory_supersession_write_failed",
                instruction: "Inspect memory diagnostics and repair the reported write error before superseding.")
        }
        return row
    }

    public func rejectProposal(id: String, reason: String?) async throws {
        try await dbPool.write { db in
            guard let proposal = try Row.fetchOne(db, sql: "SELECT * FROM proposals WHERE id = ?", arguments: [id]).map(Self.decodeProposal) else {
                throw MemoryStorageError.notFound(id)
            }
            guard proposal.status == "pending" else {
                throw MemoryStorageError.alreadyResolved(id)
            }
            let now = NativeTimestampFormat.fractionalZulu(Date())
            try Self.upsertTombstone(
                db: db, content: proposal.content, reason: reason == Self.forgottenMemoryReason ? nil : reason,
                embedding: proposal.embedding,
                embeddingEpoch: proposal.embeddingEpoch
            )
            try db.execute(sql: """
                UPDATE proposals SET status = 'rejected', resolved_at = ?, rejection_reason = ?
                WHERE id = ?
            """, arguments: [now, reason, id])
            try Self.pruneTerminalProposals(in: db)
        }
    }

    func getProposal(id: String) async throws -> StoredProposal? {
        try await dbPool.read { db in
            try Row.fetchOne(
                db,
                sql: "SELECT * FROM proposals WHERE id = ?",
                arguments: [id]
            ).map(Self.decodeProposal)
        }
    }

    public func visibleProposal(id: String) async throws -> StoredProposal? {
        try await dbPool.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM proposals WHERE id = ? AND \(Self.visibleProposalSQL)",
                             arguments: [id]).map(Self.decodeProposal)
        }
    }

    public func listProposals(status: String? = "pending", limit: Int? = nil) async throws -> [StoredProposal] {
        try await listedProposals(columns: "*", matching: Self.visibleProposalSQL, status: status, limit: limit, decode: Self.decodeProposal)
    }

    func listProposalRecords(status: String?) async throws -> [ProposalRecord] {
        try await listedProposals(columns: Self.proposalProjectionColumns, matching: Self.visibleProposalSQL, status: status, limit: nil) {
            try ProposalRecord(stored: Self.decodeProposalProjection($0))
        }
    }

    func proposalsForSettlement() async throws -> [ProposalRecord] {
        try await listedProposals(columns: Self.proposalProjectionColumns, matching: "1", status: nil, limit: nil) {
            try ProposalRecord(stored: Self.decodeProposalProjection($0))
        }
    }

    private func listedProposals<Value: Sendable>(columns: String, matching predicate: String, status: String?, limit: Int?,
                                                  decode: @escaping @Sendable (Row) throws -> Value) async throws -> [Value] {
        try await dbPool.read { db in
            var sql = "SELECT \(columns) FROM proposals WHERE \(predicate)"
            var args: [DatabaseValueConvertible] = []
            if let status { sql += " AND status = ?"; args.append(status) }
            sql += " ORDER BY staged_at DESC"
            if let limit { sql += " LIMIT ?"; args.append(max(0, limit)) }
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return try rows.map(decode)
        }
    }

}
