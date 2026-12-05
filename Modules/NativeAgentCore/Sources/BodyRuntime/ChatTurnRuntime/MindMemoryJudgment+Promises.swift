import Foundation
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
// Blueprint: | `MindMemoryJudgment+Promises.swift` | Group promises against checked open Desk items |

extension MindMemoryJudgment {
    public func capturePromises(_ promises: [MemoryManagerPromise], reply: String,
                                open: [DeskItem], call: LLMCall) async throws
        -> [MemoryManagerPromiseCapture] {
        guard !promises.isEmpty else { return [] }
        let route = try await Self.judgmentRoute()
        let candidates: [JSONValue] = promises.enumerated().map { index, promise in
            var row: [String: JSONValue] = ["id": .int(Int64(index)), "words": .string(promise.words),
                                            "when": .string(promise.when), "source": .string(promise.source)]
            if promise.prove == true { row["prove"] = .bool(true) }
            return .object(row)
        }
        let input = try JSONValue.object(["candidates": .array(candidates), "open": .array(Self.deskRows(open)),
            "reply": .string(reply)]).serialize(pretty: false)
        let text = try await judgedText(prompt: completionPolicy("turn-interpretation", section: "promise-capture", arguments: [input]),
            system: SystemPromptSegments(stable: completionPolicy("turn-interpretation", section: "promise-capture-system"), dynamic: ""),
            purpose: "memory_promise", policyScope: .promiseCapture, route: route, call: call)
        var captureCall = call
        captureCall.purpose = "memory_promise"
        return try await Self.settledObject(text: text, route: route, call: captureCall) { fields in
            func invalid(_ words: String) -> AfterTurnMemoryFailure {
                route.failed(.invalidMemories, recovery: "Invalid promise capture: " + words)
            }
            guard let groups = fields["captures"]?.foundationObject as? [[String: Any]] else { throw invalid("captures must be an array of groups.") }
            var covered: Set<Int> = [], targets: Set<String> = []
            var captures: [MemoryManagerPromiseCapture] = []
            for group in groups {
                guard let ids = group["candidates"] as? [Int], !ids.isEmpty,
                      Set(ids).count == ids.count, ids.allSatisfy({ promises.indices.contains($0) && !covered.contains($0) }),
                      let target = group["target"] as? String else { throw invalid("Each candidate must belong to exactly one named group.") }
                covered.formUnion(ids)
                if target == "ignore" { captures.append(.ignore); continue }
                let item = open.first { $0.handle == target }
                guard target == "new" || item != nil else { throw invalid("The target is not an open Desk id: " + target) }
                if target != "new", !targets.insert(target).inserted { throw invalid("A restatement must be grouped on its one target: " + target) }
                let members = ids.compactMap { id in promises.indices.contains(id) ? promises[id] : nil }
                guard let words = group["words"] as? String, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let source = group["source"] as? String, members.contains(where: { $0.source == source }), reply.contains(source),
                      let namedWhen = group["when"] as? String else { throw invalid("Kept groups need words, when and exact candidate evidence.") }
                let when: String
                if namedWhen == "keep" {
                    guard let step = item?.step else { throw invalid("Only an existing step has a condition to keep.") }
                    if step.when == "after_card" {
                        guard let card = step.card else { throw invalid("The target's approval condition has no card.") }
                        when = "after_card " + card
                    } else { when = step.when }
                } else {
                    guard members.contains(where: { $0.when == namedWhen }) else { throw invalid("The group invented a time its candidates never named.") }
                    when = namedWhen
                }
                let evidence = members.map(\.source).reduce(into: [String]()) { result, source in
                    if !result.contains(source) { result.append(source) }
                }.joined(separator: "\n")
                let prove = when == "own_turn" && members.allSatisfy { $0.prove == true }
                captures.append(.keep(MemoryManagerPromise(words: words.trimmingCharacters(in: .whitespacesAndNewlines), when: when, source: evidence,
                                                           prove: prove),
                                      target: target == "new" ? nil : target, candidates: ids))
            }
            guard covered == Set(promises.indices) else { throw invalid("The judgment left candidates unclassified.") }
            return captures
        }
    }

    /// Required sections form a complete interpretation or name their failure.
    /// Optional promises may be absent/empty; malformed present promises keep the turn owed.
}
