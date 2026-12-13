import SenseCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import Dispatch
// Blueprint: | `AppActions+KeptParts.swift` | Bounded kept-part glance and retained run evidence |

extension AppActions {
    @concurrent static func parts(_ message: String, pages: PartFaces?, dataRoot: URL, turn: Turn?) async -> PreparedWorkspaceGlance {
        guard let pages else { return PreparedWorkspaceGlance("Your own parts could not be read: the app door has not started.") }
        let index: [String: QuietToolPage]
        do {
            let descriptions = [.inbox] + QuietToolPage.all + (try await pages.authoredPageDescriptions())
            index = Dictionary(descriptions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        } catch {
            return PreparedWorkspaceGlance("Parts could not be ranked: " + error.localizedDescription)
        }
        var timings: [String: JSONValue] = [:]
        var readStart = DispatchTime.now().uptimeNanoseconds
        func measured(_ name: String) {
            let now = DispatchTime.now().uptimeNanoseconds
            timings[name] = .int(Int64((now - readStart) / 1_000_000)); readStart = now
        }
        defer { TurnTraceBus.fireFromContext(kind: "context.parts.summary", payload: .object(["stageMs": .object(timings)]), turn: turn) }
        func call(_ action: AppAction) -> String? { action.authored ? action.id : nil }
        do {
            let snapshot = try await inventory(dataRoot: dataRoot, turn: turn)
            measured("inventory")
            let callable = snapshot.actions.compactMap { action in call(action).map { ($0, action) } }
            if callable.isEmpty {
                return PreparedWorkspaceGlance(try AbilityStore(dataRoot: dataRoot).files(kind: .part).isEmpty
                    ? "Your abilities: no saved abilities."
                    : "Your abilities: none callable. Read ability.list for saved versions and their status.")
            }
            let store = AbilityStore(dataRoot: dataRoot)
            let catalog = try store.catalog()
            let states = catalog.states
            let recent = Dictionary(uniqueKeysWithValues: states.compactMap { id, state in usedAt(state).map { (id, $0) } })
            let files = Dictionary(uniqueKeysWithValues: catalog.files.filter { $0.kind == .part }.map { ($0.id, $0) })
            let own = callable.filter { _, action in
                guard let file = files[action.tool] else { return true }
                return !AbilityStore.isSeed(file)
            }
            let clock = DateFormatter()
            clock.locale = Locale(identifier: "en_US_POSIX"); clock.dateFormat = "h:mm a"
            let lastRuns = Dictionary(uniqueKeysWithValues: files.values.compactMap { file in
                lastRunNote(file, state: states[file.id], store: store, clock: clock).map { (file.id, $0) }
            })
            func onItsOwn(_ action: AppAction) -> Bool {
                guard let file = files[action.tool] else { return false }
                return !(file.metadata["wake"]?.arrayValue ?? []).isEmpty
            }
            let rows = own.enumerated().filter { !onItsOwn($0.element.1) }
            let autonomous = own.count - rows.count
            measured("states_kept")
            let rankedActions: [AppAction]
            if rows.count > 1 && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let memory = MemoryStore.resolvedOwner(dataRoot: dataRoot)
                let ranking = try await ranked(message, pages: index, dataRoot: dataRoot, memory: memory, inventory: snapshot, turn: turn)
                rankedActions = ranking.actions
            } else {
                rankedActions = []
            }
            measured("ranking")
            let rank = Dictionary(rankedActions.compactMap(call).enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            let ordered = rows.sorted {
                let left = $0.element, right = $1.element
                let leftRank = rank[left.0] ?? .max, rightRank = rank[right.0] ?? .max
                if leftRank != rightRank { return leftRank < rightRank }
                if leftRank == .max {
                    let leftFailed = lastRuns[left.1.tool]?.failed == true, rightFailed = lastRuns[right.1.tool]?.failed == true
                    if leftFailed != rightFailed { return leftFailed }
                    let leftUsed = recent[left.1.tool] ?? .distantPast
                    let rightUsed = recent[right.1.tool] ?? .distantPast
                    if leftUsed != rightUsed { return leftUsed > rightUsed }
                }
                return $0.offset < $1.offset
            }.map(\.element)
            func line(_ call: String, _ action: AppAction, reads: Bool) -> String {
                var used = ""
                if case .int(let count)? = states[action.tool]?.objectValue?["useCount"] {
                    if count == 0 { used = ", never used" }
                    if count == 1 { used = ", used once" }
                }
                let lastRun = lastRuns[action.tool].map { ", " + $0.text } ?? ""
                let form = lineForm(action) ?? call
                return "- " + form + used + (reads ? " (read: ability.read " + action.tool + ")" : "")
                    + lastRun + " — " + partDescription(firstSentence(action.schema?.description ?? action.label))
            }
            let entries = ordered.map { (id: $0.0, evidence: lastRuns[$0.1.tool] != nil,
                withRead: line($0.0, $0.1, reads: true), plain: line($0.0, $0.1, reads: false)) }
            let autonomousLine = autonomous > 0 ? "\n+\(autonomous) run on their own (find)" : ""
            measured("prepare")
            return PreparedWorkspaceGlance(rendering: { named in
                let kept = entries.filter { $0.evidence || !named.contains($0.id) }
                guard !kept.isEmpty || !autonomousLine.isEmpty else { return "" }
                var text = "My abilities, best matches first, then failed and recent:"
                let reads = kept.reduce(text.count + autonomousLine.count) { $0 + 1 + $1.withRead.count } <= 900
                let lines = kept.map { reads ? $0.withRead : $0.plain }
                for (count, line) in lines.enumerated() {
                    let more = count + 1 < lines.count ? "\n+\(lines.count - count - 1) more (find)" : ""
                    if text.count + 1 + line.count + autonomousLine.count + more.count > 900 { text += "\n+\(lines.count - count) more (find)"; break }
                    text += "\n" + line
                }
                return text + autonomousLine
            })
        } catch {
            return PreparedWorkspaceGlance("Your abilities could not be read: " + AgentScreen.readFailure(error,
                reason: "ability_inventory_unavailable", remedy: Repair.remedy(owner: "ability inventory",
                    nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("ability.list")])]),
                    tap: nil, instruction: "Read ability.list for the affected source and its repair; preserve saved versions and the user's authority.")))
        }
    }

    private static func partDescription(_ text: String) -> String {
        guard text.count > 100 else { return text }
        let end = text.index(text.startIndex, offsetBy: 99)
        let prefix = text[..<end]
        let boundary = text[end].isWhitespace ? end : prefix.lastIndex(where: \.isWhitespace) ?? text.startIndex
        return text[..<boundary].trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    private static func usedAt(_ state: JSONValue?) -> Date? {
        switch state?.objectValue?["lastUsedAt"] {
        case .string(let iso)?: NativeTimestampFormat.parseISO8601(iso)
        case .double(let stamp)?: Date(timeIntervalSinceReferenceDate: stamp)
        default: nil
        }
    }

    private static func lastRunNote(_ file: AbilityStore.File, state: JSONValue?, store: AbilityStore, clock: DateFormatter)
        -> (text: String, failed: Bool)? {
        guard let row = state?.objectValue, let version = store.identity(file), row["lastRunVersion"] == .string(version),
              let last = row["lastRun"]?.objectValue else { return nil }
        let outcome = AbilityStore.retainedRunOutcome(last)
        guard outcome != "ok" else { return nil }
        let fault = last["error"]?.objectValue ?? last["stopped"]?.objectValue ?? last
        let at = last["at"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601) ?? usedAt(state)
        let when = at.map { clock.string(from: $0) } ?? "(time unknown)"
        guard let outcome else { return ("last run " + when + " · outcome unavailable", false) }
        let reasonCode = fault["reason"]?.stringValue ?? last["reason"]?.stringValue
        let label = switch outcome {
        case "refused": "refused"
        case "cut" where reasonCode == "cancelled": "cancelled"
        default: "failed"
        }
        let detail = fault["message"]?.stringValue ?? fault["detail"]?.stringValue ?? fault["reason"]?.stringValue
            ?? last["error"]?.stringValue ?? outcome
        let reason = ContextSecretContentPolicy.redactedFragment(detail).split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")
        return (label + " last run " + when + ": " + (reason.isEmpty ? outcome : reason), outcome != "refused")
    }
}
