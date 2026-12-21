import Foundation
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
// Blueprint: | `MindMemoryJudgment+Promises.swift` | Group promises against checked open Desk items |

extension MindMemoryJudgment {
    public func capturePromises(_ promises: [MemoryManagerPromise],
                                open: [DeskItem], closed: [JSONValue], complaint: String?, admitted: ModelAdmission, call: LLMCall) async throws
        -> [MemoryManagerPromiseCapture] {
        guard !promises.isEmpty else { return [] }
        let route = Self.judgmentRoute(admitted: admitted)
        let candidates: [JSONValue] = promises.enumerated().map { index, promise in
            var row: [String: JSONValue] = ["id": .int(Int64(index)), "words": .string(promise.words),
                                            "when": .string(promise.when), "source": .string(promise.source)]
            if promise.prove == true { row["prove"] = .bool(true) }
            if case .existing(let id, _)? = promise.binding { row["changed_target"] = .string(id) }
            return .object(row)
        }
        let keptConditions = Self.keptConditions(open)
        var evidence: [String: JSONValue] = ["candidates": .array(candidates),
            "open": .array(Self.deskRows(open, keptConditions: keptConditions))]
        if !closed.isEmpty { evidence["closed_by_this_turn"] = .array(closed) }
        if let complaint { evidence["previous_rejection"] = .string(complaint) }
        let input = try JSONValue.object(evidence).serialize(pretty: false)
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
            let targets = groups.reduce(into: [String: Int]()) { counts, group in
                if let target = group["target"] as? String { counts[target, default: 0] += 1 }
            }
            var covered: Set<Int> = []
            var captures: [MemoryManagerPromiseCapture] = []
            for group in groups {
                guard let ids = group["candidates"] as? [Int], !ids.isEmpty,
                      Set(ids).count == ids.count, ids.allSatisfy({ promises.indices.contains($0) && !covered.contains($0) }),
                      let target = group["target"] as? String else {
                    throw invalid("Each candidate must belong to exactly one named group.")
                }
                covered.formUnion(ids)
                if target == "ignore" { captures.append(.ignore); continue }
                guard target == "new" || open.contains(where: { $0.handle == target }) else { throw invalid("The target is not an open Desk id: " + target) }
                let deskTarget = target == "new" ? nil : target
                func reject(_ reason: String) {
                    captures.append(.rejected(target: deskTarget, candidates: ids, reason: "Invalid promise capture: " + reason))
                }
                if deskTarget != nil, targets[target, default: 0] > 1 {
                    reject("A restatement must be grouped on its one target: " + target)
                    continue
                }
                let members = ids.map { promises[$0] }
                if members.contains(where: {
                    if case .existing(let id, _)? = $0.binding { return id != deskTarget }
                    return false
                }) {
                    reject("A reviewed item changed. Keep its exact id or ignore the superseded commitment.")
                    continue
                }
                guard let words = group["words"] as? String, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let source = group["source"] as? String, members.contains(where: { $0.source == source }),
                      let namedWhen = group["when"] as? String else { throw invalid("Kept groups need words, when and exact candidate evidence.") }
                let when: String
                if namedWhen == "keep" {
                    guard let deskTarget, let condition = keptConditions[deskTarget] else {
                        reject("Only a target with can_keep=true has a condition to keep.")
                        continue
                    }
                    when = condition
                } else {
                    guard members.contains(where: { $0.when == namedWhen }) else {
                        reject("The group invented a time its candidates never named.")
                        continue
                    }
                    when = namedWhen
                }
                let evidence = members.map(\.source).reduce(into: [String]()) { result, source in
                    if !result.contains(source) { result.append(source) }
                }.joined(separator: "\n")
                let prove = when == "own_turn" && members.allSatisfy { $0.prove == true }
                var promise = MemoryManagerPromise(words: words.trimmingCharacters(in: .whitespacesAndNewlines),
                                                   when: when, source: evidence, prove: prove)
                if let item = open.first(where: { $0.handle == deskTarget }) {
                    promise.binding = .existing(id: item.handle, updatedAt: item.updatedAt)
                }
                captures.append(.keep(promise, target: deskTarget, candidates: ids))
            }
            guard covered == Set(promises.indices) else { throw invalid("The judgment left candidates unclassified.") }
            return captures
        }
    }

}
