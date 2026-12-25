import Foundation
import NativeAgentShared

// Blueprint: | `DreamNight.swift` | `DreamNight`, `DreamDiaryWeeks`. |

public struct DreamNight: Sendable, Equatable {
    public struct Dream: Sendable, Equatable {
        public var dreamtAgainAt: String?
        public var title: String?
        public var mood: String?
        public var firstLine: String
        public var summary: String = ""
    }

    public static let firstHeading = "# Dream — "
    public static let againHeading = "## Dreamt again — "

    static func lines(in content: String) -> [String] {
        content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    }

    static func againStamp(in line: String) -> String? {
        guard line.hasPrefix(againHeading) else { return nil }
        return line.dropFirst(againHeading.count).trimmingCharacters(in: .whitespaces)
    }

    static func hasReservedHeading(_ line: String) -> Bool {
        let unindented = String(line.drop(while: \.isWhitespace))
        return unindented.hasPrefix(firstHeading) || againStamp(in: unindented) != nil
    }

    public let dreams: [Dream]

    public var latest: Dream? { dreams.last }

    public init(_ content: String) {
        var dreams: [Dream] = []
        var current: Dream?
        for rawLine in Self.lines(in: content) {
            if let stamp = Self.againStamp(in: rawLine) {
                if let current { dreams.append(current) }
                current = Dream(dreamtAgainAt: stamp.isEmpty ? nil : stamp, firstLine: "")
                continue
            }
            if rawLine.hasPrefix(Self.firstHeading), current == nil {
                current = Dream(firstLine: "")
                continue
            }
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line == "---" { continue }
            var dream = current ?? Dream(firstLine: "")
            if dream.firstLine.isEmpty {
                dream.firstLine = line
                if line.count > 4, line.hasPrefix("**"), line.hasSuffix("**") {
                    let inner = String(line.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty, !inner.contains("**") { dream.title = inner }
                }
            } else if dream.mood == nil, line.hasPrefix("_Mood:") {
                var value = String(line.dropFirst("_Mood:".count))
                if value.hasSuffix("_") { value = String(value.dropLast()) }
                dream.mood = value.trimmingCharacters(in: .whitespaces)
            }
            if dream.summary.isEmpty, !line.hasPrefix("**"),
               !line.hasPrefix("_Mood:"), !line.hasPrefix("- ") {
                dream.summary = line
            }
            current = dream
        }
        if let current { dreams.append(current) }
        self.dreams = dreams
    }
}

extension DreamEntry {
    public var night: DreamNight { DreamNight(content ?? "") }

    public var nightTitle: String {
        if let title = night.latest?.title { return title }
        return NativeTimestampFormat.parseCalendarDay(String(date.prefix(10))).map { "The night of " + $0.formatted(.dateTime.month(.wide).day()) } ?? date
    }
}

public enum DreamDiaryWeeks {
    public struct Week: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let entries: [DreamEntry]
    }

    public static func weeks(_ entries: [DreamEntry], now: Date = Date(),
                             calendar: Calendar = Calendar.autoupdatingCurrent) -> [Week] {
        var order: [String] = []
        var grouped: [String: [DreamEntry]] = [:]
        var titles: [String: String] = [:]
        for entry in entries {
            let start = NativeTimestampFormat.parseCalendarDay(String(entry.date.prefix(10)), timeZone: calendar.timeZone).map {
                calendar.dateInterval(of: .weekOfYear, for: $0)?.start ?? $0
            }
            let key = start.map { NativeTimestampFormat.calendarDay($0, timeZone: calendar.timeZone) } ?? "undated"
            if grouped[key] == nil {
                order.append(key)
                titles[key] = start.map { title(weekStart: $0, now: now, calendar: calendar) } ?? "Undated"
            }
            grouped[key, default: []].append(entry)
        }
        return order.map { Week(id: $0, title: titles[$0] ?? "", entries: grouped[$0] ?? []) }
    }

    static func title(weekStart: Date, now: Date, calendar: Calendar) -> String {
        if let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start {
            if calendar.isDate(weekStart, inSameDayAs: thisWeek) { return "This week" }
            if let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: thisWeek),
               calendar.isDate(weekStart, inSameDayAs: lastWeek) { return "Last week" }
        }
        return "Week of " + weekStart.formatted(.dateTime.day().month(.abbreviated))
    }
}
