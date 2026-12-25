import Foundation
import SenseCore
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `ClockWork+Cycles.swift` | The dream and REM cards' wording and today's diary entries |

extension ClockWork {
    static func dreamEntriesForToday(dataRoot: URL, dateKey: String, written: Int) async throws -> [DreamDiarySnippet] {
        try await DreamDiary(dataRoot: dataRoot).entries(on: dateKey).prefix(5).flatMap { entry in
            let dreams = DreamNight(entry.text).dreams.suffix(max(1, written)).reversed()
            guard !dreams.isEmpty else { return [DreamDiarySnippet(title: "", summary: "")] }
            return dreams.map { DreamDiarySnippet(title: $0.title ?? "", summary: $0.summary) }
        }
    }

    static func dreamInboxMessage(
        entriesWritten: Int,
        errors: [String],
        entries: [DreamDiarySnippet]
    ) -> String {
        var lines: [String] = []
        if entriesWritten <= 0, !errors.isEmpty {
            lines = ["I still owe it. Dream now, on Dreams, tries again."] + errors
        }
        for entry in entries.prefix(3) {
            if !entry.title.isEmpty {
                lines.append(entry.title)
            }
            if !entry.summary.isEmpty {
                lines.append(entry.summary)
            }
        }
        if lines.isEmpty { lines.append("It's in my diary.") }
        if entriesWritten > 0, !errors.isEmpty {
            lines.append("Something went wrong along the way: \(errors.joined(separator: "; "))")
        }
        return lines.joined(separator: "\n\n")
    }

    static func remInboxMessage(
        proposalsGenerated: Int,
        archivedEntries: Int,
        tombstoneSkips: Int,
        growthMDEvicted: Bool
    ) -> String {
        var parts: [String] = [
            proposalsGenerated == 1 ? "I'd like to keep it, if you say yes." : "I'd like to keep them, if you say yes.",
        ]
        if tombstoneSkips > 0 {
            parts.append("\(tombstoneSkips) more came back that I had already let go of, so I left \(tombstoneSkips == 1 ? "it" : "them") out.")
        }
        if archivedEntries > 0 {
            parts.append("I put \(archivedEntries) old \(archivedEntries == 1 ? "dream" : "dreams") away.")
        }
        if growthMDEvicted {
            parts.append("The oldest lessons in GROWTH came to rest as memories.")
        }
        return parts.joined(separator: " ")
    }

    static func remRelatedPaths(dataRoot: URL) -> [String] {
        [
            dataRoot.appendingPathComponent("rem_proposals.jsonl").path,
            dataRoot.appendingPathComponent("rem_pins.json").path,
        ].filter { FileManager.default.fileExists(atPath: $0) }
    }

    static func anyInt(_ value: Any?) -> Int {
        if let int = value as? Int { return int }
        if let int64 = value as? Int64 { return Int(int64) }
        if let double = value as? Double { return Int(exactly: double.rounded(.towardZero)) ?? 0 }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String, let int = Int(string) { return int }
        return 0
    }

    static func anyBool(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            return ["1", "true", "yes", "y"].contains(string.lowercased())
        }
        return false
    }
}
