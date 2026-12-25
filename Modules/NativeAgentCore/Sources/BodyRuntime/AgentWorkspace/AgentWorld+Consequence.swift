import Foundation
import SenseCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AgentWorld+Consequence.swift` | What a thought changed: per invocation of its turn, every distinct handle a folded act with an occurred effect changed, else the outermost standing receipt |

extension AgentWorld {
    struct Consequence: Sendable {
        let action: String
        let handle: String?
        let disclosed: Bool
    }

    static func consequences(of thought: Experience, store: ExperienceStore, dataRoot: URL) async throws -> [Consequence] {
        guard thought.outcome?.thought == .hit, let run = thought.thought?.run,
              let turn = try await store.experience(Experience.answer(run: run))?.cause.first else { return [] }
        var query = ExperienceStore.DetailQuery(subjects: [turn], kinds: ["tool.dispatch"])
        query.holding["$.payload.phase"] = try JSONValue.string("end").serialize(pretty: false)
        var order: [String] = [], receipts: [String: [String: JSONValue]] = [:]
        for event in try await TurnTracePersistLane(dataRootOverride: dataRoot).events(query).events {
            guard let payload = event.payload.objectValue, let id = payload["receipt"]?.objectValue?["id"]?.stringValue,
                  receipts[id] == nil else { continue }
            order.append(id)
            receipts[id] = payload
        }
        let read = try await store.acts(order)
        let acts = Dictionary(read.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var invocations: [String] = [], tops: [String: [String]] = [:], children: [String: [String]] = [:]
        for id in order {
            let invocation = receipts[id]?["invocationID"]?.stringValue ?? id
            if let parent = receipts[id]?["parentId"]?.stringValue, let above = receipts[parent],
               (above["invocationID"]?.stringValue ?? parent) == invocation {
                children[parent, default: []].append(id)
                continue
            }
            if tops[invocation] == nil { invocations.append(invocation) }
            tops[invocation, default: []].append(id)
        }
        return invocations.flatMap { invocation -> [Consequence] in
            let standing = Self.standingReceipts(under: tops[invocation] ?? [], children: children, acts: acts)
            var named: [Consequence] = [], seen: Set<String> = []
            for change in standing {
                let action = receipts[change.act.id]?["receipt"]?.objectValue?["action"]?.stringValue ?? change.outcome.domain
                for id in change.subtree {
                    guard let act = acts[id], act.outcome?.status == "ok", act.outcome?.effects == .occurred else { continue }
                    for handle in handles(act, receipts[id]) where seen.insert(handle).inserted {
                        named.append(Consequence(action: action, handle: handle, disclosed: Self.disclosesWords(act)))
                    }
                }
            }
            guard named.isEmpty, let first = standing.first else { return named }
            let action = receipts[first.act.id]?["receipt"]?.objectValue?["action"]?.stringValue ?? first.outcome.domain
            return [Consequence(action: action, handle: nil, disclosed: Self.disclosesWords(first.act))]
        }
    }

    private static func standingReceipts(under roots: [String], children: [String: [String]], acts: [String: Experience])
        -> [(act: Experience, outcome: Experience.Outcome, subtree: [String])] {
        var queue = roots, index = 0, found: [(act: Experience, outcome: Experience.Outcome, subtree: [String])] = []
        while index < queue.count {
            let id = queue[index]
            index += 1
            guard let act = acts[id], let done = act.outcome, done.status == "ok", done.effects == .occurred else {
                queue += children[id] ?? []
                continue
            }
            var subtree = [id], walked = 0
            while walked < subtree.count {
                subtree += children[subtree[walked]] ?? []
                walked += 1
            }
            found.append((act: act, outcome: done, subtree: subtree))
        }
        return found
    }

    private static func disclosesWords(_ row: Experience) -> Bool {
        if row.kind != .act, let happening = row.happening { return (happening.peers ?? []).isEmpty && (happening.elevated ?? []).isEmpty }
        return row.steeredBy == []
    }

    private static func handles(_ act: Experience, _ payload: [String: JSONValue]?) -> [String] {
        let kept = act.claims.filter { $0.claim == "changed" }.flatMap(\.evidence).filter { $0.source == "handle" }.map(\.id)
        let returned = payload?["receipt"]?.objectValue?["resultReceipt"]?.objectValue
        let traced = [returned?["handle"]?.stringValue, returned?["result"]?.objectValue?["handle"]?.stringValue].compactMap { $0 }
        return kept + traced.filter { !kept.contains($0) }
    }
}
