import Foundation
import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Proposals.swift` | `MemoryStorage`: `repairSupersededProposals`, `stagePendingProposal` |

extension MemoryStorage {
    private static let terminalProposalStatuses = "('accepted', 'rejected', 'superseded')"
    static let visibleProposalSQL = """
        (CASE WHEN proposals.status = 'pending' THEN NOT \(repeatTombstoneSQL(content: "proposals.content"))
         ELSE NOT \(exactTombstoneSQL(content: "proposals.content", matching: forgottenMemorySQL)) END)
        """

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
                    AND \(exactTombstoneSQL(content: "proposals.content"))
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

    private static func proposal(_ id: String, in db: Database) throws -> StoredProposal? {
        try Row.fetchOne(db, sql: "SELECT * FROM proposals WHERE id = ?", arguments: [id]).map(decodeProposal)
    }

    struct StalePendingReplacement: Error {}

    func replayReplacement(_ target: MemoryManagerReviewedTarget, successor: String, operation: String) async throws {
        try await dbPool.write { db in
            guard let prior = try Self.proposal(successor, in: db),
                prior.metadata?.objectValue?[AdaptiveMemoryPromoter.momentOperationKey] == .string(operation)
            else { throw StalePendingReplacement() }
            guard let old = try Self.pendingTarget(target, replaying: successor, in: db) else { return }
            try Self.retire(old, by: prior, in: db)
        }
    }

    private static func pendingTarget(_ target: MemoryManagerReviewedTarget?, replaying successor: String? = nil,
                                      in db: Database) throws -> StoredProposal? {
        guard let target else { return nil }
        guard target.pending, let old = try Self.proposal(target.id, in: db), MemoryManagerLane.contentFingerprint(old.content) == target.fingerprint
        else { throw StalePendingReplacement() }
        if let error = MemoryProposalEvidence(metadata: old.metadata).error {
            throw MemoryV2Error.underlying("replace proposal: saved evidence is malformed: \(error)")
        }
        let link = supersededByMarker(in: old.metadata)
        if old.metadata?.objectValue?["supersededBy"] != nil && link == nil {
            throw MemoryV2Error.underlying("Unreadable successor for \(old.id)")
        }
        switch old.status {
        case "superseded" where successor != nil && link == successor: return nil
        case "pending" where link == nil || link == successor: return old
        case "accepted", "rejected", "superseded", "pending": throw StalePendingReplacement()
        default: throw MemoryV2Error.underlying("Unreadable proposal status for \(old.id)")
        }
    }

    private static func retire(_ old: StoredProposal?, by successor: StoredProposal, in db: Database) throws {
        guard let old, old.id != successor.id else { return }
        try writeProposalSupersession(old, by: successor.id, in: db)
        try pruneTerminalProposals(in: db)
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
    func stagePendingProposal(
        _ proposal: StoredProposal,
        replacing target: MemoryManagerReviewedTarget?, insertIfAbsent: Bool,
        merge: @Sendable (StoredProposal) throws -> JSONValue?,
        context: MemoryWriteContext
    ) async throws -> StoredProposal? {
        var stamped = proposal
        stamped.metadata = try context.stamping(stamped.metadata, dataRoot: dataRoot)
        let incoming = stamped
        return try await dbPool.write { db -> StoredProposal? in
            let old = try Self.pendingTarget(target, in: db)
            var proposal = incoming
            if try Self.repeatsTombstone(content: proposal.content, in: db) {
                throw MemoryStorageError.tombstoned(proposal.id)
            }
            let changingKind = proposal.metadata?.objectValue?["kind"] == .string("correction") && old?.metadata?.objectValue?["kind"] != .string("correction")
            if let existing = try Row.fetchOne(db, sql: """
                SELECT * FROM proposals WHERE status = 'pending' AND canonical_hash(content) = ?
                  AND id IS NOT ? AND \(Self.visibleProposalSQL) ORDER BY staged_at DESC LIMIT 1
                """, arguments: [Self.canonicalHash(proposal.content), changingKind ? old?.id : nil]).map(Self.decodeProposal) {
                var merged = try MemorySenseProvenance.preserving(existing: existing.metadata, incoming: merge(existing))
                let roots = try [MemoryRoot.roots(in: existing.metadata), MemoryRoot.roots(in: proposal.metadata)]
                merged = MemoryRoot.setting(MemoryRoot.union(roots), in: merged)
                merged = MemorySenseProvenance.addingVersions(from: proposal.metadata, to: merged)
                try db.execute(sql: """
                    UPDATE proposals SET metadata_json = ?
                    WHERE id = ? AND status = 'pending'
                """, arguments: [Self.encodeMetadata(merged), existing.id])
                try Self.recordProposedCorrection(proposal, on: existing.id, review: context.correctionReview, in: db)
                try Self.retire(old, by: existing, in: db)
                guard let updated = try Self.proposal(existing.id, in: db) else { throw MemoryV2Error.recordNotFound }
                return updated
            }
            guard insertIfAbsent else { return nil }
            if let close = try Self.closeRejection(to: proposal.embedding, epoch: proposal.embeddingEpoch, in: db) {
                var metadata = proposal.metadata?.objectValue ?? [:]
                metadata[Self.closeRejectionKey] = .string(close)
                proposal.metadata = .object(metadata)
            }
            try Self.requireWritableEpoch(in: db, vector: proposal.embedding, epoch: proposal.embeddingEpoch)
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
            try Self.recordProposedCorrection(proposal, on: proposal.id, review: context.correctionReview, in: db)
            if let old { try Self.retire(old, by: proposal, in: db) }
            else { try Self.pruneTerminalProposals(in: db) }
            return proposal
        }
    }

    static func checkCorrectionTarget(_ metadata: JSONValue?, created: String, observed: String?, subject: String, at date: Date) throws {
        let fields = metadata?.objectValue
        let rule = fields?["kind"] == .string("correction")
        if rule || fields?["correction_subject"] != nil {
            guard fields?["correction_subject"] == .string(subject) else {
                throw MemoryV2Error.staleSupersession("The correction and its target have different subjects.")
            }
        }
        let stamp = rule ? observed : (fields?["turn_at"] ?? .string(created)).stringValue
        guard let stamp, let prior = MemoryRecallScoring.parseTimestamp(stamp) else {
            throw MemoryStorageError.invalidTemporalEvidence("The correction target has no valid originating time.")
        }
        guard prior <= date else {
            throw MemoryV2Error.staleSupersession("The memory being corrected is newer than the correction.")
        }
    }

    public func acceptProposal(
        id: String,
        superseding: SupersedingAcceptance? = nil,
        context: MemoryWriteContext
    ) async throws -> StoredMemory {
        let turnProvenance = try MemorySenseProvenance.stamping(nil, reads: context.senseReads)
        enum AcceptOutcome {
            case accepted(StoredMemory, demoted: [StoredMemory])
            case tombstoned
        }
        let outcome = try await dbPool.write { db -> AcceptOutcome in
            guard var proposal = try Self.proposal(id, in: db) else {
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
            proposal.metadata = MemorySenseProvenance.addingVersions(from: turnProvenance, to: proposal.metadata)
            if try Self.repeatsTombstone(content: proposal.content, in: db) {
                try db.execute(sql: """
                    UPDATE proposals SET status = 'rejected', resolved_at = ?, rejection_reason = ?
                    WHERE id = ?
                """, arguments: [NativeTimestampFormat.fractionalZulu(Date()), "tombstoned: exact match to a rejected claim", id])
                try Self.pruneTerminalProposals(in: db)
                return .tombstoned
            }
            let now = NativeTimestampFormat.fractionalZulu(Date())
            let proposalMeta: [String: JSONValue] = {
                if case .object(let o)? = proposal.metadata { return o }
                return [:]
            }()
            var replaced: [StoredMemory] = []
            let correction: (subject: String, at: Date)?
            if case .string("correction")? = proposalMeta["kind"] {
                guard case .string(let subject)? = proposalMeta["correction_subject"],
                      case .string(let observedAt)? = proposalMeta["observed_at"],
                      let ruleDate = MemoryRecallScoring.parseTimestamp(observedAt) else {
                    throw MemoryStorageError.invalidTemporalEvidence("standing correction requires its subject and originating turn time")
                }
                correction = (subject, ruleDate)
                replaced = try Row.fetchAll(db, sql: """
                    SELECT * FROM memories WHERE persona_id = ? AND status = 'active'
                      AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)
                      AND json_extract(metadata_json, '$.kind') = 'correction'
                      AND json_extract(metadata_json, '$.correction_subject') = ?
                    """, arguments: [proposal.personaId, subject]).map(Self.decodeMemory)
            } else { correction = nil }
            if let superseding, !replaced.contains(where: { $0.id == superseding.targetId }) {
                replaced.append(try Self.reviewedSupersessionTarget(superseding, replacing: proposal.id, in: db))
            }
            if let correction {
                for target in replaced {
                    try Self.checkCorrectionTarget(target.metadata, created: target.createdAt, observed: target.observedAt,
                                                   subject: correction.subject, at: correction.at)
                }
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
            try self.executeMemoryInsert(mem, in: db, recordCorrection: false)
            try db.execute(sql: """
                INSERT INTO correction_occurrences (memory_id, origin_id, at, occurred_at, session_id, history, review)
                SELECT ?, origin_id, at, occurred_at, session_id, history, review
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
            for predecessor in replaced where predecessor.id != superseding?.targetId {
                demoted.append(try Self.demoteSuperseded(dataRoot: self.dataRoot, SupersedingAcceptance(
                    targetId: predecessor.id, expectedContentHash: SHA256Hex.of(utf8: predecessor.content),
                    reason: "superseded by explicit standing correction on the same subject"
                ), by: &mem, in: db, namedScope: named))
            }
            try Self.pruneTerminalProposals(in: db)
            return .accepted(try self.savedReplacement(mem.id, in: db), demoted: demoted)
        }
        switch outcome {
        case .tombstoned:
            throw MemoryV2Error.forgottenContent("""
                Proposal content matches a forgotten or rejected memory; the proposal was marked rejected. Proposal id: \(id)
                """, effects: .occurred)
        case .accepted(let result, let demoted):
            await pokeProjectionHooks([result] + demoted)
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
        if superseding.readByNight, metadataFlag(row.metadata, pendingAdmissionKey)
            || !MemoryDataProvenance.sources(in: row.metadata, dataRoot: dataRoot).isEmpty {
            throw MemoryV2Error.staleSupersession("memory this lesson replaces (\(superseding.targetId)) is no longer one a night may read")
        }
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
        let replacementAt = replacement.validFrom.flatMap(MemoryRecallScoring.parseTimestamp) ?? committedAt
        let heldRoots = try MemoryRoot.roots(in: replacement.metadata)
        let roots = MemoryRoot.union([heldRoots, try MemoryRoot.roots(in: row.metadata)])
        var metadata = MemoryRoot.setting(roots, in: replacement.metadata)
        if case .object(var fields) = metadata, let held = row.metadata?.objectValue {
            if MemoryKindStamp.agreementKinds.contains(fields["kind"]?.stringValue ?? ""),
               Self.disclosureScopeKey(personaId: row.personaId, metadata: row.metadata)
                == Self.disclosureScopeKey(personaId: replacement.personaId, metadata: metadata) {
                if !namedScope { fields["context_topics"] = Self.mergedTopics(fields["context_topics"], held["context_topics"]) }
                if MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: row.validTo, at: replacementAt) {
                    MemoryLimit.carry(from: held, into: &fields)
                    if fields[MemoryLimit.key]?.objectValue?["through"] != nil,
                       let end = fields["valid_to"]?.stringValue, let date = MemoryRecallScoring.parseTimestamp(end),
                       MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: replacement.validTo, at: date) {
                        replacement.validTo = end
                    }
                }
            }
            if !MemoryDueDateStamp.isPlan(fields), MemoryDueDateStamp.isPlan(held) {
                MemoryDueDateStamp.carry(from: held, into: &fields)
                replacement.validTo = replacement.validTo ?? row.validTo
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
            if let refusal = UserPicture.pinFailure(kind: fields["kind"]?.stringValue) { throw refusal }
            fields["pinned"] = .bool(true)
            fields["pinned_order"] = row.metadata?.objectValue?["pinned_order"]
            metadata = .object(fields)
        }
        if metadata != replacement.metadata {
            replacement.metadata = metadata
            replacement.updatedAt = now
            try db.execute(sql: "UPDATE memories SET metadata_json = ?, updated_at = ?, valid_to = ? WHERE id = ?",
                           arguments: [Self.encodeMetadata(replacement.metadata), now, replacement.validTo, replacement.id])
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
        let begun = row.validFrom.flatMap(MemoryRecallScoring.parseTimestamp)
        let priorEnd = row.validTo.flatMap(MemoryRecallScoring.parseTimestamp)
        if let begun, replacementAt < begun {
            row.validTo = row.validFrom
        } else if priorEnd.map({ replacementAt < $0 }) ?? true {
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
            guard let proposal = try Self.proposal(id, in: db) else {
                throw MemoryStorageError.notFound(id)
            }
            guard proposal.status == "pending" else {
                throw MemoryStorageError.alreadyResolved(id)
            }
            let now = NativeTimestampFormat.fractionalZulu(Date())
            try Self.upsertTombstone(
                db: db, hash: Self.contentHash(proposal.content), words: Self.canonicalHash(proposal.content),
                content: proposal.content, reason: reason == Self.forgottenMemoryReason ? nil : reason,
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
            try Self.proposal(id, in: db)
        }
    }

    public func visibleProposal(id: String) async throws -> StoredProposal? {
        try await dbPool.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM proposals WHERE id = ? AND \(Self.visibleProposalSQL)",
                             arguments: [id]).map(Self.decodeProposal)
        }
    }

    public func listProposals(status: String? = "pending", limit: Int? = nil) async throws -> [StoredProposal] {
        try await listedProposals(columns: "*", status: status, limit: limit, decode: Self.decodeProposal)
    }

    func listProposalRecords(status: String?) async throws -> [ProposalRecord] {
        try await listedProposals(columns: Self.proposalProjectionColumns, status: status, limit: nil) {
            try ProposalRecord(stored: Self.decodeProposalProjection($0))
        }
    }

    func proposalsForSettlement(operations: [String], targets: [String]) async throws -> [ProposalRecord] {
        try await dbPool.read { db in
            let keys = String(decoding: try JSONEncoder().encode(operations), as: UTF8.self)
            let ids = String(decoding: try JSONEncoder().encode(targets), as: UTF8.self)
            return try Row.fetchAll(db, sql: """
                SELECT \(Self.proposalProjectionColumns) FROM proposals
                WHERE id IN (SELECT value FROM json_each(?))
                   OR json_extract(metadata_json, '$.\(AdaptiveMemoryPromoter.momentOperationKey)') IN (SELECT value FROM json_each(?))
                ORDER BY staged_at DESC
                """, arguments: [ids, keys]).map { try ProposalRecord(stored: Self.decodeProposalProjection($0)) }
        }
    }

    private func listedProposals<Value: Sendable>(columns: String, status: String?, limit: Int?,
                                                  decode: @escaping @Sendable (Row) throws -> Value) async throws -> [Value] {
        try await dbPool.read { db in
            var sql = "SELECT \(columns) FROM proposals WHERE \(Self.visibleProposalSQL)"
            var args: [DatabaseValueConvertible] = []
            if let status { sql += " AND status = ?"; args.append(status) }
            sql += " ORDER BY staged_at DESC"
            if let limit { sql += " LIMIT ?"; args.append(max(0, limit)) }
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return try rows.map(decode)
        }
    }

}
