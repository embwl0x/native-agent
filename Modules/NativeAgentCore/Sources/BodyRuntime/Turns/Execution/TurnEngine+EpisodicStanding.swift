import DeskCore
import Foundation
import MacNerves
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TurnEngine+EpisodicStanding.swift` | The changes that stand inside a failed or unknown act, each named once by its outermost standing receipt; the one walk that finds outermost standing receipts |

extension TurnEngine {
    static func standingChanges(_ experience: Experience, children: [String: [String]], recent: [String: Experience],
                                receipts: [String: TurnTraceEvent], sessionID: String, includePersonActs: Bool,
                                includeMindActs: Bool, includeStandalone: Bool, store: ExperienceStore) async throws -> (words: String, represented: Set<String>)? {
        guard experience.kind == .act, let status = experience.outcome?.status, status == "failed" || status == "unknown" else { return nil }
        var standing: [String] = [], represented: Set<String> = []
        for change in standingReceipts(under: Array((children[experience.id] ?? []).reversed()), children: children, acts: recent) {
            let child = change.act, done = change.outcome
            let event = receipts[child.id]
            let scope = try await lifeScope(child, event: event, sessionID: sessionID,
                includePersonActs: includePersonActs, includeMindActs: includeMindActs, includeStandalone: includeStandalone, store: store)
            guard scope.included else { continue }
            represented.formUnion(change.subtree)
            guard scope.local || AgentScreen.disclosesRecentLifeWords(child) else { standing.append(lifeLine(done.domain)); continue }
            let payload = event?.payload.objectValue
            let action = payload?["receipt"]?.objectValue?["action"]?.trimmedString ?? done.domain
            standing.append(lifeLine(action) + (lifeSubject(payload, action: action).map { " on “" + lifeLine($0) + "”" } ?? ""))
        }
        guard !standing.isEmpty else { return nil }
        let more = standing.count > 3 ? " and \(standing.count - 3) more" : ""
        return (lifeLine("changes that stand: " + standing.prefix(3).joined(separator: ", ") + more), represented)
    }

    static func standingReceipts(under roots: [String], children: [String: [String]], acts: [String: Experience])
        -> [(act: Experience, outcome: Experience.Outcome, subtree: [String])] {
        func below(_ id: String) -> [String] { (children[id] ?? []).reversed() }
        var queue = roots, index = 0, found: [(act: Experience, outcome: Experience.Outcome, subtree: [String])] = []
        while index < queue.count {
            let id = queue[index]
            index += 1
            guard let act = acts[id], let done = act.outcome, done.status == "ok", done.effects == .occurred else {
                queue += below(id).filter { !queue.contains($0) }
                continue
            }
            var subtree = [id], walked = 0
            while walked < subtree.count {
                subtree += below(subtree[walked]).filter { !subtree.contains($0) }
                walked += 1
            }
            found.append((act: act, outcome: done, subtree: subtree))
        }
        return found
    }

    private static func lifeSubject(_ payload: [String: JSONValue]?, action: String) -> String? {
        let answer = payload?["receipt"]?.objectValue?["resultReceipt"].map(ToolResult.stepAnswer)
        if let target = lifeTarget(answer?.objectValue) { return target }
        guard let raw = payload?["args"]?.stringValue, !raw.contains("…[+"),
              let input = (try? JSONValue.parse(Data(raw.utf8)))?.objectValue else { return nil }
        let args = input["args"]?.objectValue ?? input
        let subjects = (AppActionBinding.declaredBinding(action)?.subject ?? []).compactMap { args[$0]?.scalarText }.filter { !$0.isEmpty }
        return subjects.isEmpty ? nil : subjects.joined(separator: " / ")
    }
}
