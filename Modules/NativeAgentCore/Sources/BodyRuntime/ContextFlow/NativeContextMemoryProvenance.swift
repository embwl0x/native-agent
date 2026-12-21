import MindCore
import Foundation

// Blueprint: | `NativeContextMemoryProvenance.swift` | `NativeContextMemoryProvenance.attach`: advisory lookup on the exact lease |

struct NativeContextMemoryProvenanceResolution: Sendable, Equatable {
    let requestedMemoryAtomCount: Int
    let resolvedMemoryAtomCount: Int

    var unresolvedMemoryAtomCount: Int {
        requestedMemoryAtomCount - resolvedMemoryAtomCount
    }
}

enum NativeContextMemoryProvenance {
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

        func recordID(for id: ContextAtomID) -> String? {
            for atom in generation.atoms(id: id) where atom.validToGeneration == nil {
                for source in generation.sources(id: atom.draft.sourceID) where source.descriptor.owner == MemoryContext.owner {
                    if let record = MemoryContext.recordID(inLocator: source.descriptor.canonicalLocator) { return record }
                }
            }
            return nil
        }
        var mapping: [ContextAtomID: String] = [:]
        for id in requested {
            if let record = recordID(for: id) { mapping[id] = record }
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
