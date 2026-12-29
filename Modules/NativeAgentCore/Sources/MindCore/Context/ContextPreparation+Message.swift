import Foundation
import NativeAgentCore
// Blueprint: | `ContextPreparation+Message.swift` | Weigh this speaker's waiting work as memory against the current mind table without publishing it to other turns |

extension ContextPreparation {
    package func selected(_ candidates: [ContextAtomDraft], hearing words: String, rarity: [String: Double], reading: ContextQueryEmbeddingValue) throws -> Set<ContextAtomID> {
        guard let generation = activeStoredGeneration else { throw ContextTurnPreparationError.generationUnavailable }
        let lease = try acquireSnapshot()
        defer { lease.release() }
        let snapshot = lease.snapshot
        guard generation.generation.id == snapshot.generationID else { throw ContextTurnPreparationError.generationUnavailable }
        let additions = candidates.map {
            ContextStoredAtom(versionKey: $0.sourceHash, draft: $0, validFromGeneration: snapshot.generationID, validToGeneration: nil)
        }
        let scoped = try snapshot.patching(generation: generation.generation, mirrors: snapshot.requiredDocumentMirrors,
            removedAtomIDs: [], changedAtoms: additions)
        let table = scoped.table
        let ids = Set(candidates.map(\.id))
        let need = NeedSignal(message: words, surface: .chat, origin: .untrusted,
            authorization: .init(allowedOrigins: [], allowedPrivacy: [], allowedSourceIDs: []),
            wordRarity: rarity, queryReadings: reading.readings, participantNames: reading.participants,
            queryEmbeddingModelFingerprint: reading.modelFingerprint, queryEmbeddingModelID: reading.modelID)
        var standing = [Bool](repeating: false, count: table.slots)
        for row in table.order where table[row].isMemory {
            let draft = table[row].atom.draft
            standing[row] = ids.contains(draft.id) || draft.injectionPolicy == .adaptive
                && generation.sources(id: draft.sourceID).first?.health == .healthy
        }
        let (run, best) = try selector.measureRecall(need, from: generation, pinnedTo: scoped, standing: standing)
        _ = selector.weigh(run, best: best)
        run.memoryPicks = run.memoryPicks.filter { ids.contains(run.id($0)) }
        selector.pack(run)
        return ids.intersection(run.selectedIDs)
    }
}
