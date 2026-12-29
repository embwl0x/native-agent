import Foundation
import MindCore
// Blueprint: | `CopyWords.swift` | How a moment, a size and what a copy holds are said to a person |

enum CopyWords {
    static let driveOff = "iCloud Drive is off. Monthly copies stop. Earlier copies stay in iCloud."

    static func moment(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "today, " + time }
        if calendar.isDateInYesterday(date) { return "yesterday, " + time }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
        return date.formatted(sameYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year()) + ", " + time
    }

    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    static func reach(_ at: Date, through: Date?, earliest: Date?) -> String {
        guard let through else { return "I can't check for later requests to forget or settled tasks." }
        return "I can check later requests to forget and settled tasks to \(limit(at, through: through, earliest: earliest))."
    }

    static func arrived(_ at: Date, through: Date?, earliest: Date?) -> String {
        let start = at.formatted(date: .numeric, time: .shortened)
        guard let through else {
            return "I have my chats to \(start). I couldn't check for later requests to forget or settled tasks."
        }
        return "I have my chats to \(start) and checked requests to forget and settled tasks to \(limit(at, through: through, earliest: earliest))."
    }

    private static func limit(_ at: Date, through: Date, earliest: Date?) -> String {
        let end = through.formatted(date: .numeric, time: .shortened)
        let first = earliest?.formatted(date: .numeric, time: .shortened) ?? end
        return first == end ? (through > at ? end : "only " + end) : first + " or later"
    }

    static func includesMemory(_ covers: [String]) -> Bool {
        CopyLaw.isCovered(MemoryStorage.databaseRelativePath, by: covers)
    }

    static func holds(_ summary: CopySummary) -> String {
        func count(_ value: Int, _ one: String, _ many: String) -> String { value.formatted() + " " + (value == 1 ? one : many) }
        return ([count(summary.conversations, "chat", "chats")]
            + (summary.memories.map { [count($0, "memory", "memories")] } ?? [])
            + [count(summary.made, "creation", "creations"), count(summary.files, "file", "files") + " (" + size(summary.bytes) + ")"])
            .joined(separator: ", ")
    }
}
