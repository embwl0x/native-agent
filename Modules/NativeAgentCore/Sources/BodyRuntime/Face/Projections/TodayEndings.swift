import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TodayEndings.swift` | `TodayEndings`: the other agents' sessions that ended while the user was away from this Mac, the agent's own jobs left out; one stands until the user has seen it, its session goes on, or until the day after it ended is over |

struct TodayEndings: Sendable {
    private var missed: [String: Date] = [:]

    mutating func read(_ engine: NativeAgentEngine) async -> TodaySource {
        var source = TodaySource()
        let presences = await Presences.at(engine.dataRoot).known().presences
        let jobs: [AgentJob]
        do {
            jobs = try AgentJobStore(dataRoot: engine.dataRoot).jobs()
        } catch {
            source.input["endings"] = .object(["state": .string("unavailable"), "rows": .array([])])
            source.unavailable.append("I can't tell which agents' sessions are my own work right now: " + error.localizedDescription)
            return source
        }
        let calendar = Calendar.autoupdatingCurrent, away = !MacPersonInput.presence().here, lastInput = MacPersonInput.lastInput
        let oldest = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: Date())) ?? .distantPast
        var standing: [String: Date] = [:]
        let notes = ForPerson.at(engine.dataRoot)
        var rows: [(at: Date, row: JSONValue)] = []
        for here in presences {
            let id = here.address
            guard !here.commissioned(jobs), let since = here.since, since >= oldest, let ending = Self.words(here),
                  missed[id] == since || (away && since > lastInput) else { continue }
            let key = "ending:" + SHA256Hex.of(utf8: here.agent + "/" + Presences.endingKey(here, at: since))
            let title = TodayWords.line(WorkOverviewRead.safe(ending.title), limit: 120)
            let about = (ending.failed ? here.why : nil) ?? here.closing ?? ""
            let detail = TodayWords.firstSentence(WorkOverviewRead.safe(about))
            do {
                if let note = try await notes.matter(key), !ForPerson.isUnknown(note) { continue }
            } catch {
                source.unavailable.append("Session ending \(id): " + error.localizedDescription)
            }
            standing[id] = since
            source.endingNotes[key] = Matter(id: key, form: .words, from: "session_ending", title: title, summary: detail)
            rows.append((since, .object(["key": .string(key), "title": .string(title), "detail": .string(detail),
                "failed": .bool(ending.failed), "at": .double(since.timeIntervalSince1970)])))
        }
        rows.sort { $0.at > $1.at }
        missed = standing
        source.input["endings"] = .object(["state": .string("available"), "rows": .array(rows.map(\.row))])
        return source
    }

    static func words(_ here: Presence) -> (title: String, failed: Bool)? {
        guard here.launcher == nil, here.exchange.question == nil, let stop = here.stop, stop != .asks else { return nil }
        let about = here.title.map { (stop == .finished ? " \"" : " in \"") + $0 + "\"" } ?? ""
        return (here.name + " " + stop.rawValue + about, stop != .finished)
    }
}
