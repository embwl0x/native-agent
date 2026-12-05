import Foundation
// Blueprint: | `ContextPreparedTurn+CameToMind.swift` | Prepared turn ambient recall, disclosed items and degradation |

public struct ContextAmbientRecallResult: Sendable {
    public let items: [ContextPacketItem]
    public let unavailable: [ContextDegradedSourceNotice]
}

extension ContextPreparedTurn {
    public func cameToMind(
        by text: String,
        embedding: ContextQueryEmbeddingValue,
        excluding: Set<ContextAtomID> = [],
        limit: Int
    ) async throws -> ContextAmbientRecallResult {
        guard limit > 0, !text.isEmpty else { return ContextAmbientRecallResult(items: [], unavailable: []) }
        let memorySources = Set(generation.atoms.lazy.filter { ContextSelector.memoryKinds.contains($0.draft.kind) }.map(\.draft.sourceID))
        let others = Set(generation.atoms.lazy.map(\.draft.sourceID)).subtracting(memorySources)
        let held = Set(packet.selectedItems.map(\.pointer.atomID)).union(excluding)
        let selector = ContextSelector(memoryStandout: ContextSelectionConfiguration.ambientStandoutDeviations, excludedMemoryIDs: held)
        let picked = try selector.select(
            need.moment(text, embedding: embedding, limit: limit, covering: others),
            from: generation, pinnedTo: lease.snapshot, sourceReadFailures: packet.degradedSources
        )
        let candidates = Array(picked.selectedItems.lazy
            .filter { ContextSelector.memoryKinds.contains($0.pointer.kind) && !held.contains($0.pointer.atomID) }
            .prefix(limit))
        var verified: [ContextPacketItem] = []
        var unavailable = picked.degradedSources
        for item in candidates {
            let check = await verify(item.pointer)
            unavailable += check.unverified
            if !check.atomIDs.contains(item.pointer.atomID), check.unverified.isEmpty { verified.append(item) }
        }
        return ContextAmbientRecallResult(items: verified, unavailable: unavailable)
    }
}
