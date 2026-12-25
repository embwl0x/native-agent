import MindCore
import Foundation

// Blueprint: | `NativeContextMemoryProvenance.swift` | `NativeContextMemoryProvenance.attach`: advisory lookup on the exact lease, and what an item that came by ordinary recall is: its source and the revision of its words, never one pinned, mandatory or tied to an act |

struct NativeContextMemoryProvenanceResolution: Sendable, Equatable {
    let requestedMemoryAtomCount: Int
    let resolvedMemoryAtomCount: Int

    var unresolvedMemoryAtomCount: Int {
        requestedMemoryAtomCount - resolvedMemoryAtomCount
    }
}

enum NativeContextMemoryProvenance {
    private static func recordID(for id: ContextAtomID, in generation: ContextStoredGeneration) -> String? {
        for atom in generation.atoms(id: id) where atom.validToGeneration == nil {
            for source in generation.sources(id: atom.draft.sourceID) where source.descriptor.owner == MemoryContext.owner {
                if let record = MemoryContext.recordID(inLocator: source.descriptor.canonicalLocator) { return record }
            }
        }
        return nil
    }

    static func recalled(_ item: ContextPacketItem, in prepared: ContextPreparedTurn, score: ContextMemoryRecallScore? = nil) -> RecalledMemory? {
        guard !item.mandatory, let draft = prepared.generation.atoms(id: item.pointer.atomID).first(where: { $0.validToGeneration == nil })?.draft,
              draft.injectionPolicy != .withAct, !MemoryContext.isPinned(draft) else { return nil }
        let source = recordID(for: draft.id, in: prepared.generation).map { "memory:" + $0 } ?? LivedMomentContext.origin(of: draft)?.source
        return source.map { RecalledMemory(draft, source: $0, score: score) }
    }

    static func recalledLine(_ item: ContextPacketItem, line: String, in prepared: ContextPreparedTurn) -> RecalledLine? {
        let score = prepared.packet.receipt.memoryRecall.first { $0.atomID == item.pointer.atomID }
        guard item.expansionLead(thresholdChars: prepared.need.packetAtomExpandThresholdChars)?.isEmpty != true,
              let memory = recalled(item, in: prepared, score: score) else { return nil }
        return RecalledLine(memory: memory, line: line)
    }

    static func attach(
        to prepared: ContextPreparedTurn
    ) -> NativeContextMemoryProvenanceResolution {
        let packet = prepared.packet
        let generation = prepared.generation
        let memoryAtomIDs = packet.selectedItems.compactMap { item -> ContextAtomID? in
            let pointer = item.pointer
            guard pointer.kind == .memory || pointer.kind == .correction,
                  generation.sources(id: pointer.sourceID).contains(where: { $0.descriptor.owner == MemoryContext.owner })
            else { return nil }
            return pointer.atomID
        }
        let selectedIDs = Set(memoryAtomIDs)
        var requested = selectedIDs
        requested.formUnion(packet.receipt.candidateScores.lazy.map(\.atomID))
        requested.formUnion(packet.associationPointers.lazy.map(\.atomID))
        requested.formUnion(packet.receipt.withheldAgreements.keys)

        var mapping: [ContextAtomID: String] = [:]
        for id in requested {
            if let record = recordID(for: id, in: generation) { mapping[id] = record }
        }
        let selected = selectedIDs.compactMap { mapping[$0] }
        if !mapping.isEmpty {
            prepared.attachMemoryRecordProvenance(selected, atomRecords: mapping)
        }
        return NativeContextMemoryProvenanceResolution(
            requestedMemoryAtomCount: memoryAtomIDs.count,
            resolvedMemoryAtomCount: selected.count
        )
    }
}
