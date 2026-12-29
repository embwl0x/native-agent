import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MemoryStore+Proposals.swift` | `MemoryStore`: `propose`, `acceptProposal`, `supersedingAcceptance` |

extension MemoryStore {


    public func propose(
        content: String,
        source: String? = nil,
        confidence: Double? = nil,
        kind: String? = nil,
        supportingSessionIDs: [String] = [],
        recurrenceCount: Int? = nil,
        extraMetadata: [String: JSONValue] = [:],
        replacing target: MemoryManagerReviewedTarget? = nil,
        context: MemoryWriteContext
    ) async throws -> ProposalRecord {
        guard ["confidence", "recurrence_count", "supporting_session_ids"].allSatisfy({ extraMetadata[$0] == nil }) else {
            throw MemoryV2Error.underlying("proposal confidence, recurrence and supporting sessions must use the typed arguments")
        }
        if let confidence, !confidence.isFinite || !(0...1).contains(confidence) {
            throw MemoryV2Error.underlying("proposal confidence must be a finite number in 0...1")
        }
        if let recurrenceCount, recurrenceCount <= 0 {
            throw MemoryV2Error.underlying("proposal recurrence_count must be a positive integer")
        }
        let content = MemoryTextClip.memoryDisplayText(content, kind: kind)
        guard !content.isEmpty else { throw MemoryV2Error.invalidQuery }
        if let reason = MemoryCandidateQuality.rejectionReason(text: content) {
            throw MemoryV2Error.rejectedCandidate(reason)
        }
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        let sessions = Array(Set(supportingSessionIDs.compactMap { raw -> String? in
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        })).sorted().prefix(32)
        let mergedMetadata: @Sendable (StoredProposal) throws -> JSONValue? = { existing in
            if let error = MemoryProposalEvidence(metadata: existing.metadata).error {
                throw MemoryV2Error.underlying("stage proposal: saved evidence is malformed: \(error)")
            }
            var merged: [String: JSONValue]
            if case .object(let m)? = existing.metadata { merged = m } else { merged = [:] }
            if kind == "correction" || merged["kind"] == .string("correction") {
                guard kind == "correction", merged["kind"] == .string("correction"),
                      case .string(let subject)? = merged["correction_subject"],
                      extraMetadata["correction_subject"] == .string(subject),
                      case .string(let priorTimestamp)? = merged["observed_at"],
                      case .string(let incomingTimestamp)? = extraMetadata["observed_at"],
                      let priorDate = MemoryRecallScoring.parseTimestamp(priorTimestamp),
                      let incomingDate = MemoryRecallScoring.parseTimestamp(incomingTimestamp),
                      priorDate <= incomingDate else {
                    throw MemoryStorageError.invalidTemporalEvidence(
                        "pending correction merge requires the same subject and a nonolder originating turn")
                }
            }
            var sessionSet = Set<String>()
            if case .array(let arr)? = merged["supporting_session_ids"] {
                for case .string(let s) in arr { sessionSet.insert(s) }
            }
            sessionSet.formUnion(sessions)
            if !sessionSet.isEmpty {
                merged["supporting_session_ids"] = .array(sessionSet.sorted().prefix(32).map(JSONValue.string))
            }
            if let prior = try MemoryProposalEvidence.recurrence(in: merged), let recurrenceCount {
                let (next, overflow) = prior.addingReportingOverflow(recurrenceCount)
                guard !overflow else {
                    throw MemoryV2Error.underlying("stage proposal: recurrence_count overflow")
                }
                merged["recurrence_count"] = .int(Int64(next))
            } else {
                merged.removeValue(forKey: "recurrence_count")
            }
            let limited = merged[MemoryLimit.key]?.objectValue != nil
            let incomingLimit = extraMetadata[MemoryLimit.key]
            if limited, incomingLimit != nil {
                merged["valid_to"] = nil
            }
            if let confidence {
                if let recorded = merged["confidence"] {
                    guard let prior = recorded.numberValue(coercingStrings: false, finiteOnly: true),
                          (0...1).contains(prior) else {
                        throw MemoryV2Error.underlying("stage proposal: saved confidence is malformed")
                    }
                    if incomingLimit == .null {
                        merged["confidence"] = .double(confidence)
                    } else if !limited {
                        merged["confidence"] = incomingLimit == nil ? .double(max(confidence, prior)) : .double(confidence)
                    }
                } else { merged["confidence"] = .double(confidence) }
            }
            if merged["kind"] == nil, let kind, !kind.isEmpty {
                merged["kind"] = .string(kind)
            }
            if extraMetadata["evidence"] != nil { merged[MemoryPersonNames.key] = nil }
            for (key, value) in extraMetadata where key != "kind" && key != "sense_versions" {
                merged[key] = value
            }
            if limited, let held = existing.metadata?.objectValue, incomingLimit?.objectValue != nil {
                MemoryLimit.carry(from: held, into: &merged)
            }
            return merged.isEmpty ? nil : .object(merged)
        }
        var meta: [String: JSONValue] = extraMetadata
        if let confidence { meta["confidence"] = .double(confidence) }
        if let kind, !kind.isEmpty { meta["kind"] = .string(kind) }
        if !sessions.isEmpty {
            meta["supporting_session_ids"] = .array(sessions.map(JSONValue.string))
        }
        if let recurrenceCount {
            meta["recurrence_count"] = .int(Int64(recurrenceCount))
        }
        var proposal = StoredProposal(
            id: UUID().uuidString,
            content: content,
            source: source,
            stagedAt: NativeTimestampFormat.plainZulu(Date()),
            status: "pending",
            metadata: meta.isEmpty ? nil : .object(meta)
        )

        if let merged = try await storage.stagePendingProposal(
            proposal,
            replacing: target, insertIfAbsent: false,
            merge: mergedMetadata, context: context
        ) {
            return ProposalRecord(stored: merged)
        }
        let embedded = try await embedOneWithEpoch(content)
        proposal.embedding = embedded.vector
        proposal.embeddingEpoch = embedded.epoch.rawValue
        guard let staged = try await storage.stagePendingProposal(
            proposal,
            replacing: target, insertIfAbsent: true,
            merge: mergedMetadata, context: context
        ) else { throw MemoryV2Error.storageUnavailable }
        return ProposalRecord(stored: staged)
    }

    public func acceptProposal(id: String, context: MemoryWriteContext) async throws -> MemoryRecord {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        guard let proposal = try await storage.getProposal(id: id) else {
            throw MemoryV2Error.recordNotFound
        }
        _ = try MemoryProposalEvidence.confidence(in: proposal.metadata)
        if let reason = MemoryCandidateQuality.rejectionReason(text: proposal.content) {
            let rejection = "quality gate at acceptance: \(reason)"
            try await storage.rejectProposal(id: id, reason: rejection)
            requestEmbeddingEpochReconcile()
            throw MemoryV2Error.rejectedCandidate("\(reason); the proposal was marked rejected.", effects: .occurred)
        }
        if try await storage.repeatsTombstone(content: proposal.content) {
            try await storage.rejectProposal(id: id, reason: "tombstoned at acceptance")
            requestEmbeddingEpochReconcile()
            throw MemoryV2Error.forgottenContent("Proposal content matches a forgotten or rejected memory; the proposal was marked rejected.",
                effects: .occurred)
        }
        let superseding = Self.supersedingAcceptance(from: proposal.metadata)
        if let targetId = Self.supersedesTargetId(from: proposal.metadata), superseding == nil {
            throw ToolFailureError("The replacement target has no recorded fingerprint (\(targetId)); the proposal remains pending.",
                effects: .none, nextCall: ToolFailureError.call("app", ["action": .string("memory.list")]),
                code: "memory_supersession_review_required", status: .refused,
                instruction: "Read the current target and stage a newly reviewed replacement; do not resubmit this unverified proposal.", recovery: .inspect)
        }
        return MemoryRecord(stored: try await storage.acceptProposal(id: id, superseding: superseding, context: context))
    }

    static func supersedingAcceptance(from metadata: JSONValue?) -> SupersedingAcceptance? {
        guard case .object(let meta)? = metadata,
              let targetId = Self.supersedesTargetId(from: metadata),
              case .string(let hash)? = meta[MemoryManagerLane.supersedesHashKey],
              !hash.isEmpty else { return nil }
        return SupersedingAcceptance(
            targetId: targetId,
            expectedContentHash: hash,
            reason: "superseded by memory-manager update"
        )
    }

    static func supersedesTargetId(from metadata: JSONValue?) -> String? {
        metadata?.objectValue?[MemoryManagerLane.supersedesKey]?.nonemptyString
    }

    func replayReplacement(_ target: MemoryManagerReviewedTarget, successor: String, operation: String) async throws {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        try await storage.replayReplacement(target, successor: successor, operation: operation)
    }

    public func repairSupersededProposals() async {
        do { try await ensureCanonicalAttachment() }
        catch { emitDiagnostic("[MemoryV2] Supersession repair attachment failed: \(error)"); return }
        guard let storage else { return }
        do { try await storage.repairSupersededProposals() }
        catch { nativeLog("MemoryV2: supersession repair failed: %@", String(describing: error)) }
    }

    public static func awaitsReview(content: String, metadata: JSONValue?) -> Bool {
        guard MemoryStorage.supersededByMarker(in: metadata) == nil else { return false }
        return MemoryCandidateQuality.isDurableCandidate(text: content)
    }

    @discardableResult
    public func rejectProposal(id: String, reason: String? = nil) async throws -> Bool {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        guard try await storage.getProposal(id: id) != nil else {
            throw MemoryV2Error.recordNotFound
        }
        try await storage.rejectProposal(id: id, reason: reason)
        requestEmbeddingEpochReconcile()
        return true
    }

    public func listProposals(status: String? = nil) async throws -> [ProposalRecord] {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        let rows = try await storage.listProposalRecords(status: status)
        guard status == "pending" else { return rows }
        return rows.filter { MemoryStorage.supersededByMarker(in: $0.metadata) == nil }
    }

    func proposalsForSettlement(operations: [String], targets: [String]) async throws -> [ProposalRecord] {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        return try await storage.proposalsForSettlement(operations: operations, targets: targets)
    }
}
