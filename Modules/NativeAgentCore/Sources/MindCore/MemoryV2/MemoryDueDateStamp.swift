import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryDueDateStamp.swift` | `MemoryDueDateStamp`: what marks a memory as a plan: its short words, what would end it, who has the move, and the day or instant it names, if any, with the end of that day |

public enum MemoryDueDateStamp {
    public static let dueAtKey = "due_at"
    public static let dueSourceKey = "due_source"
    public static let dueWordsKey = "due_words"

    public static let endsKey = "plan_ends"
    public static let moveKey = "plan_move"

    static let carriedKeys = [dueAtKey, dueSourceKey, dueWordsKey, endsKey, moveKey]

    static func isPlan(_ fields: [String: JSONValue]) -> Bool { fields[dueAtKey] != nil || fields[dueWordsKey] != nil }

    static func carry(from held: [String: JSONValue], into fields: inout [String: JSONValue]) {
        guard !isPlan(fields), isPlan(held) else { return }
        for key in carriedKeys { fields[key] = held[key] }
    }

    public struct Due: Sendable, Equatable {
        public let at: Date
        public let allDay: Bool
        public let dayEnds: Date
    }

    public static func due(_ raw: String, calendar: Calendar = .current) -> Due? {
        let day = NativeTimestampFormat.parseCalendarDay(raw, timeZone: calendar.timeZone)
        guard let at = day ?? MemoryRecallScoring.parseTimestamp(raw),
              let ends = calendar.dateInterval(of: .day, for: at)?.end else { return nil }
        return Due(at: day == nil ? at : ends.addingTimeInterval(-1), allDay: day != nil, dayEnds: ends)
    }

    public static func due(in metadata: JSONValue?) -> Due? {
        guard case .object(let object)? = metadata,
              object[dueSourceKey] != .string("write_extractor_v1"),
              case .string(let raw)? = object[dueAtKey] else { return nil }
        return due(raw)
    }
}
