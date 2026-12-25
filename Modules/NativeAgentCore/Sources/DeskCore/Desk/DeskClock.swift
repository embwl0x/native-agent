import Foundation
import Synchronization
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `DeskClock.swift` | `DeskClock` enum; `nowISO`, `commitStamp` |


public enum DeskClock {
    private static let lastIssuedMs = Mutex<Int64>(0)

    public static func nowISO() -> String {
        isoFromMs(issueMs(floorMs: 0))
    }

    public static func commitStamp(notBefore lastCommitted: String?) -> String {
        var floorMs: Int64 = 0
        if let lastCommitted, let d = parseISO(lastCommitted) {
            floorMs = Int64((d.timeIntervalSince1970 * 1000.0).rounded())
        }
        return isoFromMs(issueMs(floorMs: floorMs))
    }

    private static func issueMs(floorMs: Int64) -> Int64 {
        let wallMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded(.down))
        return lastIssuedMs.withLock {
            $0 = max(wallMs, max($0, floorMs) + 1)
            return $0
        }
    }

    private static func isoFromMs(_ ms: Int64) -> String {
        nowISO(Date(timeIntervalSince1970: (Double(ms) + 0.1) / 1000.0))
    }

    public static func nowISO(_ date: Date) -> String {
        NativeTimestampFormat.sixDigitUTCOffset(date)
    }
    public static func parseISO(_ s: String) -> Date? {
        NativeTimestampFormat.parseISO8601FractionalFirst(s)
    }

    public static func parseDay(_ s: String) -> Date? {
        NativeTimestampFormat.parseCalendarDay(s)
    }

    public static func isParseableDate(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return false }
        if NativeTimestampFormat.parseCalendarDay(t) != nil { return true }
        return parseISO(t) != nil
    }

    public static func normalizedDay(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if NativeTimestampFormat.parseCalendarDay(t) != nil { return t }
        if let d = parseISO(t) { return dayStamp(d) }
        return nil
    }

    public static func dayStamp(_ date: Date) -> String {
        NativeTimestampFormat.calendarDay(date)
    }

    public static func newHandle() -> String { handle(UUID()) }
    package static func handle(_ id: UUID) -> String { "desk_" + id.uuidString.lowercased() }
    public static func newRefId() -> String { "deskref_" + UUID().uuidString.lowercased() }
    public static func newOpId() -> String { "deskop_" + UUID().uuidString.lowercased() }
}
