import Foundation
import NativeAgentCore
// Blueprint: | `ContextPreparedTurn+CameToMind.swift` | Prepared turn ambient recall: what a step's words touch is weighed over the mind table and checked in one read; standing agreements the moment meets first, then memory that stands out above what the turn already holds, never what the turn already holds or has read nor a second moment of a care it holds; disclosed items and degradation |

package struct ContextAmbientRecallResult: Sendable {
    package let items: [ContextPacketItem]
    package let agreements: Set<ContextAtomID>
    package let unavailable: [ContextDegradedSourceNotice]
}

package struct ContextMoment: Sendable {
    let text: String
    let embedding: ContextQueryEmbeddingValue
    let excluding: Set<ContextAtomID>
    let limit: Int

    package init(_ text: String, embedding: ContextQueryEmbeddingValue, excluding: Set<ContextAtomID>, limit: Int) {
        self.text = text
        self.embedding = embedding
        self.excluding = excluding
        self.limit = limit
    }
}

extension ContextPreparedTurn {
    package func reminded(by moment: ContextMoment) async -> Result<ContextAmbientRecallResult, any Error> {
        let picked: (agreements: [ContextPacketItem], ranked: [ContextPacketItem])
        do { picked = try touched(by: moment) } catch { return .failure(error) }
        let candidates = picked.agreements + picked.ranked
        let check = await verify(candidates.flatMap { generation.atoms(id: $0.pointer.atomID) })
        var met: [ContextPacketItem] = []
        var unavailable = ContextSelector.degradedSources(in: generation, readFailures: packet.degradedSources)
        for item in candidates where !Task.isCancelled {
            if let closeTo = item.closeTo { guard met.contains(where: { $0.pointer.atomID == closeTo }) else { continue } }
            else if met.lazy.filter({ $0.closeTo == nil }).count >= moment.limit { continue }
            let notices = check.unverified.filter { $0.sourceID == item.pointer.sourceID }
            unavailable += notices
            guard notices.isEmpty else { break }
            if !check.atomIDs.contains(item.pointer.atomID) { met.append(item) }
        }
        let agreements = Set(picked.agreements.map(\.pointer.atomID)).intersection(met.map(\.pointer.atomID))
        return .success(ContextAmbientRecallResult(items: met, agreements: agreements, unavailable: unavailable))
    }

    public static func acts(of atom: ContextAtomDraft) -> Set<String> {
        Set(atom.entities.lazy.filter { $0.kind == ContextEntity.actKind }.map(\.label))
    }

    func standsForRecall() -> [Bool] {
        let table = lease.snapshot.table
        let remembering = Set(table.order.lazy.map { table[$0] }.filter(\.isMemory).map(\.atom.draft.sourceID))
        var standing = [Bool](repeating: false, count: table.slots)
        for row in table.order {
            let atom = table[row].atom, sourceID = atom.draft.sourceID
            guard atom.draft.injectionPolicy != .withAct, remembering.contains(sourceID), !need.precoveredSourceIDs.contains(sourceID),
                  let source = generation.sources(id: sourceID).first else { continue }
            standing[row] = ContextSelector.commonEligibilityFailure(
                for: atom, generationID: generation.generation.id, source: source, need: need, now: nil) == nil
        }
        return standing
    }

    private func touched(by moment: ContextMoment) throws -> (agreements: [ContextPacketItem], ranked: [ContextPacketItem]) {
        let table = lease.snapshot.table
        let held = Set(packet.selectedItems.map(\.pointer.atomID)).union(moment.excluding).union(packet.receipt.withheldAgreements.keys)
            .union(heldByReading)
        var selector = ContextSelector(memoryStandout: ContextSelectionConfiguration.ambientStandoutDeviations, excludedMemoryIDs: held)
        selector.standingLines = standingLines
        var standing = self.standing
        for sourceID in Set(held.compactMap { id in table.row(of: id).map { table[$0].atom.draft.sourceID } })
        where ContextSelector.isLived(sourceID, in: generation) {
            for atom in generation.atoms(sourceID: sourceID) where !held.contains(atom.draft.id) {
                if let row = table.row(of: atom.draft.id) { standing[row] = false }
            }
        }
        let query = need.moment(moment.text, embedding: moment.embedding, limit: moment.limit)
        let (run, best) = try selector.measureRecall(query, from: generation, pinnedTo: lease.snapshot, standing: standing)
        _ = selector.weigh(run, best: best)
        let met = Set(run.memoryRecall.lazy.filter { $0.rank != nil }.map(\.atomID))
        let agreements = table.order.filter { row in
            let facts = table[row], id = facts.atom.draft.id
            guard facts.occasion.isStandingAgreement, run.eligible[row], !held.contains(id) else { return false }
            guard facts.occasion.hasTopics else { return met.contains(id) }
            if !met.contains(id), selector.alreadyStanding(facts.atom.draft) { return false }
            return facts.occasion.protects(in: run.scope)
        }.map { table[$0].atom }
        .sorted { ($0.draft.freshness.updatedAt, $0.draft.id) > ($1.draft.freshness.updatedAt, $1.draft.id) }
        .map { ContextPacketItem(atom: $0, generationID: generation.generation.id, text: $0.draft.body, representation: .body, mandatory: false) }
        let agreementIDs = Set(agreements.map(\.pointer.atomID))
        let familiar = held.compactMap(table.row(of:)).compactMap { row -> Double? in
            guard table[row].isMemory, !table[row].occasion.isStandingAgreement else { return nil }
            return run.touch.relevance[row]
        }.max()
        run.memoryPicks = run.memoryPicks.filter { row in
            if agreementIDs.contains(run.id(row)) { return true }
            guard run.cleared.contains(row), let strength = run.touch.relevance[row] else { return false }
            return familiar.map { strength > $0 } ?? true
        }
        selector.pack(run)
        return (agreements, run.selectedItems.filter {
            ContextSelector.memoryKinds.contains($0.pointer.kind) && !held.contains($0.pointer.atomID) && !agreementIDs.contains($0.pointer.atomID)
        })
    }
}
