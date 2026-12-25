import DeskCore
import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `Met+Night.swift` | What the night is shown of the day's asks: the user's, each an entry of its id, its day, the work it took and how it ended, so work that went well can teach as a surprise does. A lesson cites the entry; the words are read from the ask through its id, here and wherever they are wanted, and an ask let go reads as gone |

extension Met {
    static func night(dataRoot: URL, since: Date, through: Date) async throws -> String {
        let original = try await ExperienceStore.at(dataRoot).met(since: since, through: through, audience: "user", limit: 8)
        let met = try await repaired(original, audience: "user", dataRoot: dataRoot)
        let entries = DreamSurprises.block(sections: [(heading: nil, lines: met.map(entry))])
        guard !entries.isEmpty else { return "" }
        return entries + "Read only, never cite:\n" + met.map(said).joined(separator: "\n") + "\n"
    }

    static func ask(in entry: String) -> String? {
        entry.prefixMatch(of: /ask (\S+) \(/).map { String($0.output.1) }
    }

    static func told(_ ask: String, dataRoot: URL) async throws -> String {
        guard let held = try await ExperienceStore.at(dataRoot).ask(ask) else { return "The ask this came from is gone." }
        return MyQueue.shown(held.at) + ": " + AgentScreen.clip(held.words, 400)
    }

    private static func entry(_ meeting: Meeting) -> String {
        let ending = meeting.ending == "completed" ? "" : ", ended \(meeting.ending ?? "without an outcome I kept")"
        return "ask \(meeting.id) (\(NativeTimestampFormat.calendarDay(meeting.at))\(ending)) took \(steps(meeting.calls))"
    }

    private static func said(_ meeting: Meeting) -> String {
        let line = "\(meeting.id.prefix(8)): \"\(DreamSurprises.flat(AgentScreen.clip(meeting.words, 100)))\""
        guard !meeting.challenged.isEmpty else { return line }
        let corrected = meeting.calls.filter { meeting.challenged.contains($0.id) }
        return line + ", corrected \(steps(corrected))" + (meeting.repairs.isEmpty ? "" : ", then used \(steps(meeting.repairs))")
    }
}
