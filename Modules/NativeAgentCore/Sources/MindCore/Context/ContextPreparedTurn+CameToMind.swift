import Foundation
// Blueprint: | `ContextPreparedTurn+CameToMind.swift` | Prepared turn ambient recall: standing agreements the moment meets first, then ranked memory, walked in that order until the verified allowance fills, never what the turn already holds or has read; disclosed items and degradation |

public struct ContextAmbientRecallResult: Sendable {
    public let items: [ContextPacketItem]
    public let agreements: Set<ContextAtomID>
    public let unavailable: [ContextDegradedSourceNotice]
}

extension ContextPreparedTurn {
    public func cameToMind(
        by text: String,
        embedding: ContextQueryEmbeddingValue,
        excluding: Set<ContextAtomID> = [],
        limit: Int
    ) async throws -> ContextAmbientRecallResult {
        guard limit > 0, !text.isEmpty else { return ContextAmbientRecallResult(items: [], agreements: [], unavailable: []) }
        let memorySources = Set(generation.atoms.lazy.filter { ContextSelector.memoryKinds.contains($0.draft.kind) }.map(\.draft.sourceID))
        let others = Set(generation.atoms.lazy.map(\.draft.sourceID)).subtracting(memorySources)
        let held = Set(packet.selectedItems.map(\.pointer.atomID)).union(excluding).union(packet.receipt.withheldAgreements.keys)
            .union(heldByReading)
        let selector = ContextSelector(memoryStandout: ContextSelectionConfiguration.ambientStandoutDeviations, excludedMemoryIDs: held)
        let moment = need.moment(text, embedding: embedding, limit: limit, covering: others)
        let picked = try selector.select(moment, from: generation, pinnedTo: lease.snapshot, sourceReadFailures: packet.degradedSources)
        let agreements = metAgreements(by: text, in: picked, need: moment, held: held)
        let agreementIDs = Set(agreements.map(\.pointer.atomID))
        let ranked = picked.selectedItems.lazy.filter {
            ContextSelector.memoryKinds.contains($0.pointer.kind) && !held.contains($0.pointer.atomID) && !agreementIDs.contains($0.pointer.atomID)
        }
        var verified: [ContextPacketItem] = []
        var unavailable = picked.degradedSources
        for item in agreements + ranked where verified.count < limit && !Task.isCancelled {
            let check = await verify(item.pointer)
            unavailable += check.unverified
            guard check.unverified.isEmpty else { break }
            if !check.atomIDs.contains(item.pointer.atomID) { verified.append(item) }
        }
        return ContextAmbientRecallResult(items: verified, agreements: agreementIDs.intersection(verified.map(\.pointer.atomID)),
                                          unavailable: unavailable)
    }

    private func metAgreements(by text: String, in picked: ContextPacket, need moment: NeedSignal, held: Set<ContextAtomID>) -> [ContextPacketItem] {
        let eligible = Set(picked.receipt.eligibility.lazy.filter(\.eligible).map(\.atomID))
        let touched = Set(picked.receipt.memoryRecall.lazy.filter { $0.rank != nil }.map(\.atomID))
        let scope = ContextCorrectionScope.TurnScope(message: text, recentTurns: [])
        var seen: Set<ContextAtomID> = []
        return generation.atoms.filter { atom in
            let id = atom.draft.id
            guard eligible.contains(id), !held.contains(id), !moment.precoveredSourceIDs.contains(atom.draft.sourceID),
                  seen.insert(id).inserted,
                  ContextCorrectionScope.isStandingAgreement(atom.draft) else { return false }
            guard ContextCorrectionScope.hasTopics(atom.draft) else { return touched.contains(id) }
            return atom.draft.kind == .correction
                ? ContextCorrectionScope.applies(atom.draft, in: scope)
                : ContextCorrectionScope.names(atom.draft, message: text, recentTurns: [])
        }
        .sorted { ($0.draft.freshness.updatedAt, $0.draft.id) > ($1.draft.freshness.updatedAt, $1.draft.id) }
        .map { ContextPacketItem(atom: $0, generationID: generation.generation.id, text: $0.draft.body, representation: .body, mandatory: false) }
    }
}
