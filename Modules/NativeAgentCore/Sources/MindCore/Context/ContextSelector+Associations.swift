import Dispatch
import Foundation
import NativeAgentCore
// Blueprint: | `ContextSelector+Associations.swift` | Verified indirect context pointers and their selection receipt |

extension ContextSelector {
    struct Places: Sendable {
        var remaining: Int
        let memoryLimit: Int
        var sourceCounts: [ContextSourceID: Int] = [:]
        var kindCounts: [ContextAtomKind: Int] = [:]
        var hasMemoryRoom: Bool { remaining > 0 && kindCounts[.memory, default: 0] < memoryLimit }

        mutating func take(_ pointer: ContextAtomPointer) {
            remaining -= 1
            sourceCounts[pointer.sourceID, default: 0] += 1
            kindCounts[ContextSelector.memoryKinds.contains(pointer.kind) ? .memory : pointer.kind, default: 0] += 1
        }
    }

    func quotaAllows(_ atom: ContextStoredAtom, in places: Places) -> Bool {
        let kind = atom.draft.kind
        let memory = Self.memoryKinds.contains(kind)
        let limit = memory ? configuration.maximumMemoryAtomsPerSource : configuration.maximumAtomsPerSource
        guard places.remaining > 0,
              places.sourceCounts[atom.draft.sourceID, default: 0] < limit else { return false }
        return memory ? places.hasMemoryRoom : places.kindCounts[kind, default: 0] < configuration.maximumAtoms(forKind: kind)
    }

    func hasAssociationRoom(in packet: ContextPacket, places: Places) -> Bool {
        places.hasMemoryRoom
            && packet.expandablePointers.count < configuration.maximumDynamicAtoms && packet.characterCount < packet.budget.characterLimit
    }

    func addingAssociations(to packet: ContextPacket, seeds: [ContextAtomID], places: Places, graph: ContextAssociationGraph,
                            verified: Set<ContextAtomID>, studioAllowed: Bool, need: NeedSignal, generation: ContextStoredGeneration) -> ContextPacket {
        let eligible = Set(packet.receipt.eligibility.filter(\.eligible).map(\.atomID)).subtracting(packet.receipt.withheldAgreements.keys)
        let degraded = Set(packet.degradedSources.map(\.sourceID))
        let now = Date()
        func current(_ atom: ContextStoredAtom) -> Bool {
            guard !degraded.contains(atom.draft.sourceID),
                  let source = generation.sources(id: atom.draft.sourceID).first else { return false }
            return Self.commonEligibilityFailure(for: atom, generationID: packet.generationID,
                                                source: source, need: need, now: now) == nil
        }
        let memories = verified.intersection(eligible).compactMap { generation.atoms(id: $0).first }.filter {
            !need.precoveredSourceIDs.contains($0.draft.sourceID) && current($0)
        }
        let partitions = Dictionary(uniqueKeysWithValues: memories.map {
            ($0.draft.id, Set(ContextMemoryLead.untrustedSources(for: $0.draft)))
        })
        let relations = Set(graph.edges.compactMap(\.relation)).filter { id in
            generation.atoms(id: id).first.map(current) == true
        }
        let studio = Set(graph.edges.compactMap { edge in
            studioAllowed && edge.relation == edge.witness && relations.contains(edge.witness) ? edge.witness : nil
        })
        let touched = Set(packet.receipt.memoryRecall.map(\.atomID) + packet.receipt.selectedAtomIDs)
        let indirect = memories.filter {
            $0.draft.kind == .memory && !touched.contains($0.draft.id)
                && !alreadyStanding($0.draft)
        }.map(\.draft.id).sorted()
        guard seeds.contains(where: { partitions[$0] != nil }), !graph.edges.isEmpty, indirect.count >= 3 else { return packet }
        let start = DispatchTime.now().uptimeNanoseconds
        let hits = graph.walk(seeds: seeds, partitions: partitions, relations: relations, studio: studio, indirect: indirect)
        let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000)
        let telling = need.tellingWords
        var receipt = packet.receipt
        var pointers = packet.expandablePointers
        var places = places
        var used = packet.characterCount, added = 0
        for hit in hits {
            guard places.hasMemoryRoom, pointers.count < configuration.maximumDynamicAtoms else { break }
            guard let scent = hit.scent, Self.isTold(scent, by: telling), let atom = generation.atoms(id: hit.atom).first, quotaAllows(atom, in: places) else { continue }
            let pointer = ContextAtomPointer(atom: atom, generationID: packet.generationID, scent: scent)
            let cost = ContextPacket.associationCost(pointer, first: added == 0)
            guard cost <= need.characterBudget - used else { continue }
            var why = ContextMemoryRecallScore(atomID: hit.atom, relevance: nil,
                reachability: need.memoryReachability[hit.atom] ?? MemoryStrength.unusedReachability, passed: false)
            why.associationSeed = hit.seed
            receipt.memoryRecall.append(why)
            receipt.pointerAtomIDs.append(hit.atom)
            pointers.append(pointer)
            used += cost
            added += 1
            places.take(pointer)
        }
        if added > 0 {
            receipt.budget = ContextBudgetUsage(characterLimit: need.characterBudget, usedCharacters: used,
                                                mandatoryCharacters: packet.budget.mandatoryCharacters)
            receipt.id = ContextStableID.digest(parts: [receipt.needFingerprint, String(packet.generationID), packet.sourceFingerprint]
                + receipt.selectedAtomIDs.map(\.rawValue) + receipt.pointerAtomIDs.map(\.rawValue))
        }
        return ContextPacket(generationID: packet.generationID, sourceFingerprint: packet.sourceFingerprint,
            selectedItems: packet.selectedItems, expandablePointers: pointers, degradedSources: packet.degradedSources,
            budget: receipt.budget, receipt: receipt, associationWalkMicroseconds: elapsed)
    }
}
