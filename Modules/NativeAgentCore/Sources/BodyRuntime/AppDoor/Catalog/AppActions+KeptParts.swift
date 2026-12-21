import SenseCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import Dispatch
// Blueprint: | `AppActions+KeptParts.swift` | The turn's matched abilities and run evidence, or a bounded preview ordered by failure and recent use |

extension AppActions {
    @concurrent static func parts(_ message: String?, pages: PartFaces?, dataRoot: URL, turn: Turn?) async -> PreparedWorkspaceGlance {
        guard let pages else { return PreparedWorkspaceGlance("Your own parts could not be read: the app door has not started.") }
        do {
            _ = try await pages.authoredPageDescriptions()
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
            let files = Dictionary(uniqueKeysWithValues: catalog.files.filter { $0.kind == .part }.map { ($0.id, $0) })
            let own = callable.filter { _, action in
                guard let file = files[action.tool] else { return true }
                return !AbilityStore.isSeed(file)
            }
            func onItsOwn(_ action: AppAction) -> Bool {
                guard let file = files[action.tool] else { return false }
                return !(file.metadata["wake"]?.arrayValue ?? []).isEmpty
            }
            let rows = own.filter { !onItsOwn($0.1) }
            let autonomous = own.count - rows.count
            measured("states_kept")
            let preview = message == nil
            let namedIDs = named(message ?? "")
            let excluded = Set(rows.map { "-" + $0.0.lowercased() }).intersection(namedIDs)
            let clock = DateFormatter()
            clock.locale = Locale(identifier: "en_US_POSIX"); clock.dateFormat = "h:mm a"
            let lastRuns = Dictionary(uniqueKeysWithValues: Set(rows.map { $0.1.tool }).compactMap { id in
                files[id].flatMap { file in lastRunNote(file, state: states[id], store: store, clock: clock) }.map { (id, $0) }
            })
            let entries = rows.enumerated().compactMap { offset, row -> (
                offset: Int, id: String, named: Bool, evidence: Bool, failed: Bool, used: Date,
                heading: String, tool: String, detail: String
            )? in
                let (id, action) = row
                guard !excluded.contains("-" + id.lowercased()) else { return nil }
                let isNamed = namedIDs.contains(id.lowercased()) || namedIDs.contains(action.tool.lowercased())
                let description = firstSentence(action.schema?.description ?? action.label)
                let state = states[action.tool]
                var heading = "- " + (lineForm(action) ?? id)
                if case .int(let count)? = state?.objectValue?["useCount"] {
                    if count == 0 { heading += ", never used" }
                    if count == 1 { heading += ", used once" }
                }
                let lastRun = lastRuns[action.tool]
                let detail = (lastRun.map { ", " + $0.text } ?? "") + " — " + partDescription(description)
                return (offset, id, isNamed, lastRun != nil, lastRun?.failed == true,
                    preview ? usedAt(state) ?? .distantPast : .distantPast, heading, action.tool, detail)
            }
            let autonomousLine = autonomous > 0 ? "\n+\(autonomous) run on their own (find)" : ""
            measured("prepare")
            return PreparedWorkspaceGlance(rendering: { named, matches in
                let rank = Dictionary(matches.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
                let kept = entries.filter {
                    (preview || $0.named || rank[$0.id] != nil) && ($0.evidence || !named.contains($0.id))
                }.sorted {
                    if preview {
                        if $0.failed != $1.failed { return $0.failed }
                        if $0.used != $1.used { return $0.used > $1.used }
                    } else {
                        if $0.named != $1.named { return $0.named }
                        let left = rank[$0.id] ?? Int.max, right = rank[$1.id] ?? Int.max
                        if left != right { return left < right }
                    }
                    return $0.offset < $1.offset
                }
                guard !kept.isEmpty || (preview && !autonomousLine.isEmpty) else { return "" }
                var text = preview ? "My abilities, best matches first, then failed and recent:" : "My abilities for this turn:"
                let readPrefix = " (read: ability.read "
                var remaining = 900 - text.count - autonomousLine.count
                let reads = kept.allSatisfy {
                    remaining -= 1 + $0.heading.count + readPrefix.count + $0.tool.count + 1 + $0.detail.count
                    return remaining >= 0
                }
                for (count, entry) in kept.enumerated() {
                    let line = entry.heading + (reads ? readPrefix + entry.tool + ")" : "") + entry.detail
                    let more = count + 1 < kept.count ? "\n+\(kept.count - count - 1) more (find)" : ""
                    if text.count + 1 + line.count + autonomousLine.count + more.count > 900 { text += "\n+\(kept.count - count) more (find)"; break }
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
        guard let row = state?.objectValue, let last = row["lastRun"]?.objectValue,
              let version = store.identity(file), row["lastRunVersion"] == .string(version) else { return nil }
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
