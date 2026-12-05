import Dispatch
import Foundation
// Blueprint: | `ContextSelector+Associations.swift` | Verified indirect context pointers and their selection receipt |

extension ContextSelector {
    struct SelectionUnit {
        let stableKey: String
        let atoms: [ContextStoredAtom]
    }

    func quotaAllows(
        _ unit: SelectionUnit,
        sourceCounts: [ContextSourceID: Int],
        kindCounts: [ContextAtomKind: Int],
        memoryAtomRowLimit: Int?
    ) -> Bool {
        for atom in unit.atoms {
            if sourceCounts[atom.draft.sourceID, default: 0] + 1
                > configuration.maximumAtomsPerSource { return false }
            let kind = atom.draft.kind
            let memoryLane = kind == .memory || kind == .correction
            var cap = configuration.maximumAtoms(forKind: memoryLane ? .memory : kind)
            // The caller's memory row limit also bounds the kind quota; mandatory atoms bypass it.
            if memoryLane, let memoryAtomRowLimit {
                cap = min(cap, memoryAtomRowLimit)
            }
            let used = memoryLane
                ? kindCounts[.memory, default: 0] + kindCounts[.correction, default: 0]
                : kindCounts[kind, default: 0]
            if used + 1 > cap { return false }
        }
        return true
    }

    func hasAssociationRoom(in packet: ContextPacket, rowLimit: Int?) -> Bool {
        let dynamic = packet.selectedItems.filter { !$0.mandatory }
        let memories = dynamic.filter { $0.pointer.kind == .memory || $0.pointer.kind == .correction }
        return dynamic.count < configuration.maximumDynamicAtoms && packet.expandablePointers.count < configuration.maximumDynamicAtoms
            && memories.count < min(rowLimit ?? Int.max, configuration.maximumAtoms(forKind: .memory))
            && packet.characterCount < packet.budget.characterLimit
    }

    func addingAssociations(to packet: ContextPacket, seeds: [ContextAtomID], rowLimit: Int?, graph: ContextAssociationGraph,
                            verified: Set<ContextAtomID>, studioAllowed: Bool, need: NeedSignal, generation: ContextStoredGeneration) -> ContextPacket {
        let eligible = Set(packet.receipt.eligibility.filter(\.eligible).map(\.atomID))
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
                && (need.servedTurnsAgo[$0.draft.id] ?? Int.max) >= configuration.memoryRestTurns
        }.map(\.draft.id).sorted()
        guard seeds.contains(where: { partitions[$0] != nil }), !graph.edges.isEmpty, indirect.count >= 3 else { return packet }
        let start = DispatchTime.now().uptimeNanoseconds
        let hits = graph.walk(seeds: seeds, partitions: partitions, relations: relations, studio: studio, indirect: indirect)
        let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000)
        var receipt = packet.receipt
        var pointers = packet.expandablePointers
        let dynamic = packet.selectedItems.filter { !$0.mandatory }
        var sourceCounts = Dictionary(grouping: dynamic, by: \.pointer.sourceID).mapValues(\.count)
        var kindCounts = Dictionary(grouping: dynamic, by: \.pointer.kind).mapValues(\.count)
        var used = packet.characterCount, added = 0
        for hit in hits {
            guard dynamic.count + added < configuration.maximumDynamicAtoms, pointers.count < configuration.maximumDynamicAtoms else { break }
            guard let atom = generation.atoms(id: hit.atom).first,
                  quotaAllows(SelectionUnit(stableKey: hit.atom.rawValue, atoms: [atom]), sourceCounts: sourceCounts,
                              kindCounts: kindCounts, memoryAtomRowLimit: rowLimit) else { continue }
            let pointer = ContextAtomPointer(atom: atom, generationID: packet.generationID, scent: hit.scent)
            let cost = pointer.lazyLine.count + (added == 0 ? "\n\n# Deeper context\n".count : 1)
            guard cost <= need.characterBudget - used else { continue }
            var why = ContextMemoryRecallScore(atomID: hit.atom, relevance: nil,
                reachability: need.memoryReachability[hit.atom] ?? 1, rested: false)
            why.associationSeed = hit.seed
            receipt.memoryRecall.append(why)
            receipt.pointerAtomIDs.append(hit.atom)
            pointers.append(pointer)
            used += cost
            added += 1
            sourceCounts[pointer.sourceID, default: 0] += 1
            kindCounts[pointer.kind, default: 0] += 1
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
