import Foundation
import NativeAgentCore
// Blueprint: | `ContextPreparedTurn+MetAct.swift` | The one standing agreement, or the one lesson about an act, nearest to what the agent wrote in a call it is about to make or that did not go through: measured among all it knows without ranking a packet, past the best that chance gives among them, and never one that is already in front of the agent. |

package struct ContextMetAct: Sendable {
    package let item: ContextPacketItem
    package let standing: Double
    package let bar: Double
}

extension ContextPreparedTurn {
    package func agreement(metBy written: String, embedding: ContextQueryEmbeddingValue, inFront: Set<ContextAtomID>) async -> ContextMetAct? {
        await near(to: written, embedding: embedding, lessons: [], agreements: true, inFront: inFront)
    }

    package func lesson(metBy written: String, embedding: ContextQueryEmbeddingValue, about acts: Set<String>,
                        inFront: Set<ContextAtomID>) async -> ContextMetAct? {
        await near(to: written, embedding: embedding, lessons: lessons(about: acts), agreements: false, inFront: inFront)
    }

    package func hasLesson(about acts: Set<String>) -> Bool { !lessons(about: acts).isEmpty }

    private func lessons(about acts: Set<String>) -> Set<Int> {
        let table = lease.snapshot.table, now = Date()
        return Set(acts.flatMap { table.acts[$0] }).filter { row in
            let atom = table[row].atom
            guard atom.draft.injectionPolicy == .withAct,
                  let source = generation.sources(id: atom.draft.sourceID).first else { return false }
            return ContextSelector.commonEligibilityFailure(
                for: atom, generationID: generation.generation.id, source: source, need: need, now: now) == nil
        }
    }

    private func near(to written: String, embedding: ContextQueryEmbeddingValue, lessons: Set<Int>, agreements: Bool,
                      inFront: Set<ContextAtomID>) async -> ContextMetAct? {
        guard agreements || !lessons.isEmpty else { return nil }
        let table = lease.snapshot.table
        var standing = self.standing
        for row in lessons { standing[row] = true }
        var selector = ContextSelector(memoryStandout: ContextSelectionConfiguration.ambientStandoutDeviations)
        selector.isOpening = false
        selector.standingLines = standingLines
        guard let (run, _) = try? selector.measureRecall(need.moment(written, embedding: embedding), from: generation,
                                                        pinnedTo: lease.snapshot, standing: standing),
              VectorMath.isCrowd(run.touch.weighed) else { return nil }
        let bar = max(selector.memoryStandout, VectorMath.bestOfChance(among: run.touch.looks))
        let mark = selector.nearMark(among: run.touch.weighed, model: run.need.queryEmbeddingModelID)
        var near: (atom: ContextStoredAtom, standing: Double)?
        for row in table.order where run.eligible[row] {
            guard lessons.contains(row) || agreements && table[row].occasion.isStandingAgreement,
                  let strength = run.touch.relevance[row], strength >= bar,
                  !selector.isFar(row, in: run.touch, past: mark),
                  near.map({ strength > $0.standing }) ?? true else { continue }
            near = (table[row].atom, strength)
        }
        guard let near else { return nil }
        let draft = near.atom.draft, id = draft.id
        guard !inFront.contains(id), !packet.selectedItems.contains(where: { $0.pointer.atomID == id }), !heldByReading.contains(id),
              !delivered.contains(id), packet.receipt.withheldAgreements[id] == nil, !selector.alreadyStanding(draft) else { return nil }
        let check = await verify([near.atom])
        guard !check.atomIDs.contains(id), !check.unverified.contains(where: { $0.sourceID == draft.sourceID }) else { return nil }
        return ContextMetAct(item: ContextPacketItem(atom: near.atom, generationID: generation.generation.id, text: draft.body,
                                                     representation: .body, mandatory: false),
                             standing: near.standing, bar: bar)
    }
}
