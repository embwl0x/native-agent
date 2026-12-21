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
        sessionsProcessed: Int,
        errors: [String],
        entries: [DreamDiarySnippet]
    ) -> String {
        var lines: [String] = []
        if entriesWritten <= 0, !errors.isEmpty {
            lines.append("Dream cycle hit a provider or runtime error before writing a diary entry.")
            if let detail = firstErrorDetailLine(errors) {
                lines.append(detail)
            }
            lines.append("No dream was published. Repair remains owed; app mind.dream runs the pass again.")
            if sessionsProcessed > 0 {
                lines.append("Recent conversations scanned: \(sessionsProcessed).")
            }
        } else if entriesWritten > 0 {
            lines.append("""
                Dream cycle wrote \(entriesWritten) entr\(entriesWritten == 1 ? "y" : "ies") across \(sessionsProcessed) recent \
                conversation\(sessionsProcessed == 1 ? "" : "s").
                """)
        } else {
            lines.append("Dream cycle ran, but there were no new dream entries to write.")
            if sessionsProcessed > 0 {
                lines.append("Recent conversations scanned: \(sessionsProcessed).")
            }
        }
        for entry in entries.prefix(3) {
            if !entry.title.isEmpty {
                lines.append(entry.title)
            }
            if !entry.summary.isEmpty {
                lines.append(entry.summary)
            }
        }
        if !errors.isEmpty {
            lines.append("Errors: \(errors.prefix(3).joined(separator: "; "))")
        }
        return lines.joined(separator: "\n\n")
    }

    static func firstErrorDetailLine(_ errors: [String], limit: Int = 160) -> String? {
        for error in errors {
            for raw in error.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty { continue }
                if line.count <= limit { return line }
                return String(line.prefix(limit - 1)) + "…"
            }
        }
        return nil
    }

    static func remInboxMessage(
        proposalsGenerated: Int,
        archivedEntries: Int,
        tombstoneSkips: Int,
        growthMDEvicted: Bool
    ) -> String {
        var parts: [String] = [
            "Weekly REM consolidation generated \(proposalsGenerated) proposal\(proposalsGenerated == 1 ? "" : "s").",
        ]
        if tombstoneSkips > 0 {
            parts.append("\(tombstoneSkips) tombstoned proposal\(tombstoneSkips == 1 ? "" : "s") skipped.")
        }
        if archivedEntries > 0 {
            parts.append("\(archivedEntries) old dream entr\(archivedEntries == 1 ? "y" : "ies") archived.")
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
