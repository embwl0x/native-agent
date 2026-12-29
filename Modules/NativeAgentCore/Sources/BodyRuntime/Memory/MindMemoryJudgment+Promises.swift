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
        let rows = open.map { DeskRow($0, matching: true) }
        let handles = DeskRow.handles(rows)
        let candidates: [JSONValue] = promises.enumerated().map { index, promise in
            var row: [String: JSONValue] = ["id": .int(Int64(index)), "words": .string(promise.words),
                                            "when": .string(promise.when), "source": .string(promise.source)]
            if promise.prove == true { row["prove"] = .bool(true) }
            if let aim = promise.aim { row["met"] = .string(aim.met) }
            if case .existing(let id, _)? = promise.binding {
                row["changed_target"] = .string(handles.first { $0.value == id }?.key ?? id)
            }
            return .object(row)
        }
        var evidence: [String: JSONValue] = ["candidates": .array(candidates),
            "open": .array(rows.map(\.whole))]
        if !closed.isEmpty { evidence["closed_by_this_turn"] = .array(closed) }
        if let complaint { evidence["previous_rejection"] = .string(complaint) }
        let input = try JSONValue.object(evidence).receiptText()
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
                let members = ids.map { promises[$0] }, proofs = members.filter { $0.prove == true }.count
                if target == "ignore" {
                    for id in ids {
                        let member = promises[id]
                        if member.prove == true || member.aim != nil {
                            captures.append(.keep(member.independent(), target: nil, candidates: [id]))
                        } else { captures.append(.ignore) }
                    }
                    continue
                }
                if proofs == members.count, closed.contains(where: {
                    $0.objectValue?["id"] == .string(target) && $0.objectValue?["prove"] == .bool(true)
                }) {
                    for id in ids { captures.append(.keep(promises[id], target: target, candidates: [id])) }
                    continue
                }
                let deskTarget = handles[target]
                guard target == "new" || deskTarget != nil else { throw invalid("The target is not a unique open Desk id: " + target) }
                func reject(_ reason: String) {
                    captures.append(.rejected(target: deskTarget, candidates: ids, reason: "Invalid promise capture: " + reason))
                }
                if let deskTarget, rows.contains(where: { $0.handle == deskTarget && $0.whole.objectValue?["partial"] == .bool(true) }) {
                    reject("The chosen Desk item could only be shown in part.")
                    continue
                }
                if deskTarget != nil, targets[target, default: 0] > 1 {
                    reject("A restatement must be grouped on its one target: " + target)
                    continue
                }
                let aims = members.compactMap(\.aim)
                guard aims.count <= 1, proofs == 0 || proofs == members.count || proofs + aims.count == members.count else {
                    reject("Group claims only with their one unfinished ask or with the same proof.")
                    continue
                }
                if members.contains(where: {
                    if case .existing(let id, _)? = $0.binding { return id != deskTarget && !($0.prove == true && deskTarget == nil) }
                    return false
                }) {
                    reject("A reviewed item changed. Keep its exact id or separate a distinct claim.")
                    continue
                }
                guard let words = group["words"] as? String, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let source = group["source"] as? String, members.contains(where: { MemoryManagerPromise.clause(source, in: $0.source) == $0.source }),
                      let namedWhen = group["when"] as? String else { throw invalid("Kept groups need words, when and exact candidate evidence.") }
                let evidence = members.map(\.evidence).reduce(into: [String]()) { result, source in
                    if !result.contains(source) { result.append(source) }
                }.joined(separator: "\n")
                var promise = MemoryManagerPromise(words: words.trimmingCharacters(in: .whitespacesAndNewlines),
                    when: namedWhen, source: evidence, prove: proofs == members.count, aim: aims.first)
                promise.instant = members.first(where: { $0.when == namedWhen })?.instant
                if promise.prove == true, members.allSatisfy({ $0.subjects?.isEmpty == false }) {
                    promise.subjects = members.flatMap { $0.subjects ?? [] }
                }
                if deskTarget == nil, promise.prove == true {
                    promise = promise.independent()
                } else if namedWhen == "keep" {
                    guard let deskTarget, rows.contains(where: { $0.handle == deskTarget && $0.canKeep }) else {
                        reject("Only a target with can_keep=true has a condition to keep.")
                        continue
                    }
                } else if !members.contains(where: { $0.when == namedWhen }) {
                    reject("The group invented a time its candidates never named.")
                    continue
                }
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
