import SenseCore
import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TrialLevers.swift` | `TrialLevers`: the night's trials as the user's levers, one producer for every page that draws them (Home, Today) |

public enum TrialLevers {
    public struct Line: Sendable {
        fileprivate enum Reading: Sendable {
            case trial(AbilityStore.TrialRecord)
            case unavailable(String)
        }

        fileprivate let part: String
        fileprivate let reading: Reading
    }

    static let shown: TimeInterval = 86_400
    public static let sectionID = "night", sectionTitle = "Trying a change"

    public static func read(dataRoot: URL) throws -> [Line] {
        try snapshot(dataRoot: dataRoot).lines
    }

    public static func reading(dataRoot: URL) throws -> JSONValue {
        try snapshot(dataRoot: dataRoot).reading
    }

    public static func rows(_ lines: [Line], now: Date, expires: (Date) -> Void = { _ in }) -> [PartFace.Row] {
        lines.compactMap { trial -> PartFace.Row? in
            let part = trial.part == "turn" ? "how I take my turns" : trial.part
            let record: AbilityStore.TrialRecord
            switch trial.reading {
            case .trial(let checked): record = checked
            case .unavailable(let reason):
                return PartFace.Row(id: "trial:" + trial.part, title: "Trial unavailable for \(trial.part)", detail: reason, tone: .failed)
            }
            let why = record.closure.flatMap { $0.verdict == .setAside ? $0.why : nil } ?? record.why
            let detail = [record.displayIssue, why].compactMap { $0 }.joined(separator: " ")
            let shownDetail = AgentScreen.clip(ContextSecretContentPolicy.redactedFragment(detail), 160)
            guard let closed = record.closure else {
                let aside = PartFace.Call("ability.save", ["id": .string(trial.part), "set_aside": .bool(true),
                    "why": .string("The user set it aside.")])
                return PartFace.Row(id: "trial:" + trial.part, title: "I'm trying a change to \(part)",
                    detail: shownDetail, value: "On trial", at: record.opening?.date.formatted(.iso8601), tone: .attention,
                    actions: [.init(id: "set_aside", label: "Set aside", role: .destructive, call: aside)])
            }
            let expiry = closed.at.addingTimeInterval(Self.shown)
            guard expiry > now, closed.verdict != .superseded else { return nil }
            expires(expiry)
            let kept = closed.verdict == .kept
            let value = kept ? "Kept" : closed.by == "person" ? "You set it aside" : closed.by == "agent" ? "I set it aside" : "Set aside"
            return PartFace.Row(id: "trial:" + trial.part, title: (kept ? "Kept the change to " : "Set aside the change to ") + part,
                detail: shownDetail, value: value, at: closed.at.formatted(.iso8601),
                tone: kept ? .done : .quiet)
        }
    }

    public static func section(_ read: Result<[Line], Error>, now: Date, expires: (Date) -> Void = { _ in }) -> PartFace.Section? {
        let rows: [PartFace.Row]
        switch read {
        case .success(let lines): rows = Self.rows(lines, now: now, expires: expires)
        case .failure(let error):
            rows = [.init(id: "trials:failed", title: "Trials unavailable", detail: "The trial record did not read: "
                + ContextSecretContentPolicy.redactedFragment(error.localizedDescription),
                tone: .failed)]
        }
        return rows.isEmpty ? nil : .init(id: Self.sectionID, title: Self.sectionTitle, style: .list, rows: rows)
    }

    private struct CachedTrials: Sendable {
        let revision: String
        let lines: [Line]
        let reading: JSONValue
    }

    private static let cache = Mutex<[String: CachedTrials]>([:])

    private static func snapshot(dataRoot: URL) throws -> CachedTrials {
        let store = AbilityStore(dataRoot: dataRoot)
        let rootKey = store.root.path
        let (revision, rows) = try store.accountingRevisionAndRows()
        if let cached = cache.withLock({ $0[rootKey] }), cached.revision == revision {
            return cached
        }
        let lines: [Line] = rows.sorted { $0.key < $1.key }.compactMap { id, value -> Line? in
            do {
                guard let trial = try AbilityStore.latestTrial(id: id, row: value) else { return nil }
                return Line(part: id, reading: .trial(trial))
            } catch {
                return Line(part: id, reading: .unavailable(ContextSecretContentPolicy.redactedFragment(error.localizedDescription)))
            }
        }
        let reading: JSONValue = .array(lines.map { line in
            switch line.reading {
            case .trial(let trial):
                let closed = trial.closure
                var fields: [String: JSONValue] = ["part": .string(line.part), "why": trial.why.map(JSONValue.string) ?? .null,
                    "opened": trial.opening.map { .string($0.text) } ?? .null,
                    "verdict": closed.map { .string($0.verdict.rawValue) } ?? .null, "closed": closed.map { .double($0.at.timeIntervalSince1970) } ?? .null,
                    "by": closed.map { .string($0.by) } ?? .null, "setAsideWhy": closed?.why.map(JSONValue.string) ?? .null]
                fields["error"] = trial.displayIssue.map(JSONValue.string)
                return .object(fields)
            case .unavailable(let reason):
                return .object(["part": .string(line.part), "error": .string(reason)])
            }
        })
        let built = CachedTrials(revision: revision, lines: lines, reading: reading)
        cache.withLock { entries in
            if entries.count >= 16, entries[rootKey] == nil { entries.removeAll(keepingCapacity: true) }
            entries[rootKey] = built
        }
        return built
    }
}
