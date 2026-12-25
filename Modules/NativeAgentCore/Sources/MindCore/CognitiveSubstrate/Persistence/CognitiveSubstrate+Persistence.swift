import NativeAgentShared
import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+Persistence.swift` | `persistAffectAndNodes`, shared affect checkpoint with memory cooldowns and the stages not yet saved |

extension CognitiveSubstrate {
    public func persistAffectAndNodes() async throws {
        guard configuration.enabled, configuration.persistenceEnabled else { return }
        guard store != nil else { throw CognitivePersistenceError.storeUnavailable }
        guard !forgettingInFlight else { throw CognitiveWriteDiscarded() }
        guard !persistenceHealth.writesBlocked else {
            throw CognitivePersistenceError.writesBlocked(
                status: persistenceHealth.status, detail: persistenceHealth.failureDetail)
        }
        let now = dependencies.now()
        try await persistMaintenanceTransition(
            epoch: mindEpoch, nodes: field.snapshot(at: now, configuration: configuration),
            artifacts: affectCheckpoint(), receipts: [], at: now
        )
    }

    func requireMindEpoch(_ epoch: UInt64) throws(CognitiveWriteDiscarded) {
        guard epoch == mindEpoch else { throw CognitiveWriteDiscarded() }
    }

    func affectArtifactPayload(at now: Date) -> JSONValue {
        affect.toJSON(lastUserPresenceAt: lastUserPresenceAt, lastWarmPresenceAt: lastWarmPresenceAt,
            refeltNodes: lastRefeltAt, refeltRecords: lastRefeltRecordAt, at: now)
    }

    func affectCheckpoint() -> [CognitiveArtifactWrite] {
        var artifacts = [CognitiveArtifactWrite(
            kind: "affect", id: stableArtifactID("affect"), status: "current",
            score: affect.arousal, payload: affectArtifactPayload(at: dependencies.now())
        ), CognitiveArtifactWrite(
            kind: "dream_residue", id: stableArtifactID("dream_residue"), status: "current",
            score: 0, payload: dreamResidueArtifactPayload()
        ), attentionCheckpoint()]
        if let chosen = affect.chosenRegister {
            artifacts.append(CognitiveArtifactWrite(kind: "register_choice", id: stableArtifactID("register:" + chosen.moment),
                status: "recorded", score: 0, payload: chosen.payload))
        }
        return artifacts
    }

    public func recordReceiptChecked(kind: String, payload: JSONValue, id: UUID = UUID(), mindEpoch: UInt64? = nil) async throws {
        guard configuration.enabled, configuration.persistenceEnabled, let store else {
            throw CognitivePersistenceError.storeUnavailable
        }
        try await store.appendReceipt(kind: kind, payload: payload, at: dependencies.now(), id: id, mindEpoch: mindEpoch)
    }

    public func recordReceipt(kind: String, payload: JSONValue = .object([:]), id: UUID = UUID()) async {
        guard configuration.enabled, configuration.persistenceEnabled, let store else { return }
        do { try await store.appendReceipt(kind: kind, payload: payload, at: dependencies.now(), id: id) } catch {
            nativeLog("cognition: receipt %@ was not saved: %@", kind, error.localizedDescription)
        }
    }

    func notingPersistence(_ stage: String, _ write: () async throws -> Void) async {
        do { try await checkingPersistence(stage, write) } catch {  }
    }

    func notingPersistenceRead(_ stage: String, _ read: () async throws -> Bool) async {
        do { try await checkingPersistenceOutcome(stage, read) } catch {  }
    }

    func checkingPersistence(_ stage: String, _ write: () async throws -> Void) async throws {
        try await checkingPersistenceOutcome(stage) {
            try await write()
            return true
        }
    }

    private func checkingPersistenceOutcome(_ stage: String, _ operation: () async throws -> Bool) async throws {
        guard store != nil else { throw CognitivePersistenceError.storeUnavailable }
        let epoch = mindEpoch
        do {
            guard try await operation() else { return }
            try requireMindEpoch(epoch)
            guard unsavedStages.remove(stage) != nil else { return }
            guard unsavedStages.isEmpty, persistenceHealth.failureStage == "unsaved", !persistenceHealth.writesBlocked else { return }
            persistenceHealth = CognitivePersistenceHealth(
                status: .healthy, writesBlocked: false,
                lastRestoreAttemptAt: persistenceHealth.lastRestoreAttemptAt,
                lastSuccessfulRestoreAt: persistenceHealth.lastSuccessfulRestoreAt)
        } catch {
            try requireMindEpoch(epoch)
            if let refusal = error as? CognitivePersistenceError, case .writesBlocked = refusal { throw error }
            if error is CognitiveWriteDiscarded { throw error }
            nativeLog("cognition: %@ was not saved: %@", stage, error.localizedDescription)
            if !stage.hasPrefix("receipt."), !persistenceHealth.writesBlocked {
                unsavedStages.insert(stage)
                persistenceHealth = CognitivePersistenceHealth(
                    status: .degraded, writesBlocked: false,
                    lastRestoreAttemptAt: persistenceHealth.lastRestoreAttemptAt,
                    lastSuccessfulRestoreAt: persistenceHealth.lastSuccessfulRestoreAt,
                    failureStage: "unsaved",
                    failureDetail: TextClipping.prefixOrWhole("unsaved: \(unsavedStages.sorted().joined(separator: ", ")); last cause: \(error)",
                                           maxCharacters: 320))
            }
            throw error
        }
    }

    public func receiptReadSnapshot(limit: Int = 40) async -> CognitiveReceiptRead {
        guard configuration.enabled else { return .unavailable(.cognitionDisabled) }
        guard configuration.persistenceEnabled else { return .unavailable(.persistenceDisabled) }
        guard let store else { return .unavailable(.storeUnavailable) }
        do {
            return .available(try await store.loadReceiptRecords(limit: limit))
        } catch {
            return .unavailable(.readFailed)
        }
    }

    func persistArtifactChecked(
        epoch: UInt64,
        kind: String,
        id: UUID,
        status: String,
        score: Double,
        payload: JSONValue
    ) async throws {
        try await persistArtifactTransition(
            epoch: epoch, artifacts: [CognitiveArtifactWrite(kind: kind, id: id, status: status, score: score, payload: payload)],
            at: dependencies.now()
        )
    }

    func persistArtifactTransition(
        epoch: UInt64, artifacts: [CognitiveArtifactWrite],
        at now: Date
    ) async throws {
        guard configuration.persistenceEnabled else { return }
        guard let store else { throw CognitivePersistenceError.storeUnavailable }
        guard !forgettingInFlight else { throw CognitiveWriteDiscarded() }
        guard !persistenceHealth.writesBlocked else {
            throw CognitivePersistenceError.writesBlocked(
                status: persistenceHealth.status, detail: persistenceHealth.failureDetail)
        }
        try await store.commitArtifactTransition(epoch: epoch, artifacts: artifacts, at: now)
    }

    func persistMaintenanceTransition(
        epoch: UInt64, nodes: [CognitiveNode],
        artifacts: [CognitiveArtifactWrite],
        receipts: [CognitiveReceiptWrite],
        at now: Date
    ) async throws {
        guard configuration.persistenceEnabled else { return }
        guard let store else { throw CognitivePersistenceError.storeUnavailable }
        guard !forgettingInFlight else { throw CognitiveWriteDiscarded() }
        guard !persistenceHealth.writesBlocked else {
            throw CognitivePersistenceError.writesBlocked(
                status: persistenceHealth.status,
                detail: persistenceHealth.failureDetail
            )
        }
        try requireMindEpoch(epoch)
        let clearEpoch = verificationEvictionEpoch
        let pendingEvictions = pendingVerificationEvictions
        pendingVerificationEvictions.removeAll(keepingCapacity: true)
        let evictionReceipts = pendingEvictions.map { eviction in
            CognitiveReceiptWrite(
                kind: "workspace.verification_eviction",
                payload: .object([
                    "evictedCount": .int(Int64(eviction.count)),
                    "sessionId": eviction.sessionId.map(JSONValue.string) ?? .null,
                ])
            )
        }
        do {
            try await store.commitMaintenance(
                epoch: epoch, nodes: nodes,
                artifacts: artifacts,
                deletedArtifactIDs: [],
                receipts: receipts + evictionReceipts,
                maxArtifacts: artifactCap(configuration),
                at: now
            )
        } catch {
            if !pendingEvictions.isEmpty, mindEpoch == epoch, verificationEvictionEpoch == clearEpoch {
                pendingVerificationEvictions.insert(contentsOf: pendingEvictions, at: 0)
            }
            throw error
        }
    }

    func artifactCap(_ configuration: CognitiveConfiguration) -> Int {
        let nodes = max(0, configuration.maximumActiveNodes)
        guard nodes <= Int.max - 64 else { return Int.max }
        let budget = max(0, configuration.dailyReflectionCallBudget)
        guard budget <= (Int.max - 64 - nodes) / 14 else { return Int.max }
        return nodes + budget * 14 + 64
    }

    var reflectionReceiptCap: Int {
        let budget = max(0, configuration.dailyReflectionCallBudget)
        return budget > Int.max / 4 ? Int.max : max(40, budget * 4)
    }

}


extension CognitiveSubstrate {

    private func evictOldest<Value>(
        from dict: inout [UUID: Value],
        cap: Int,
        timestamp: (Value) -> Date
    ) {
        guard cap >= 0, dict.count > cap else { return }
        let victims = dict
            .sorted { lhs, rhs in
                let lt = timestamp(lhs.value)
                let rt = timestamp(rhs.value)
                if lt != rt { return lt < rt }
                return lhs.key.uuidString < rhs.key.uuidString
            }
            .prefix(dict.count - cap)
            .map(\.key)
        for victim in victims { dict.removeValue(forKey: victim) }
    }

    func enforceEpisodeCap() {
        evictOldest(from: &episodes, cap: 120) { $0.occurredAt }
    }

    func enforceSchemaProposalCap() {
        evictOldest(from: &schemaProposals, cap: 120) { $0.createdAt }
    }

    func enforceDevelopmentalTimelineCap() {
        evictOldest(from: &developmentalTimeline, cap: 160) { $0.occurredAt }
    }

    func enforceReflectionReceiptCap() {
        guard reflectionReceipts.count > reflectionReceiptCap else { return }
        let settled = reflectionReceipts.values.filter { !$0.owesSettlement }.sorted { $0.createdAt > $1.createdAt }
        for receipt in settled.dropFirst(reflectionReceiptCap) { reflectionReceipts[receipt.id] = nil }
    }

    func enforceReplayEvidenceCap() {
        let cap = 120
        guard replayEvidenceIds.count > cap else { return }
        let referenced = Set(episodes.values.flatMap(\.externalEvidenceIds))
        replayEvidenceIds = replayEvidenceIds.filter { referenced.contains($0) }
    }
}

public struct CognitiveWriteDiscarded: Error, CustomStringConvertible {
    public init() {}
    public var description: String { "Clear discarded the write" }
}
