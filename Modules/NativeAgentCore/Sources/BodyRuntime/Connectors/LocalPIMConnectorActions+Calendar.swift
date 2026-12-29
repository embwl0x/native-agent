import SenseCore
import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
// Blueprint: | `LocalPIMConnectorActions+Calendar.swift` | EventKit events and availability over exact date windows, distinguishing no matching calendars from no matching events |

extension LocalPIMConnectorActions {
    struct CalendarListWindow: Equatable, Sendable {
        let start: Date
        let end: Date
        let hoursAhead: Int
        let day: String?
    }

    public static func calendarListUpcoming(input: [String: JSONValue], handsBack: Bool,
                                            includesNextEntry: Bool, reach: Reach = .mind) async throws -> JSONValue {
        let window = try calendarListWindow(input: input)
        try Task.checkCancellation()
        if let refusal = readRefusal(.event, actionId: "mac.calendar_list_upcoming", handsBack: handsBack) { return refusal }
        let limit = reach.rows(try input["limit"].map { try ConnectorActions.connectorInputInt($0, default: 20) }, usual: 20, most: 100)
        let calendarName = input["calendar_name"]?.scalarText?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let calendarID = ThingArgument.id(input["calendar_id"])
        guard let answer = try await upcomingEventRows(window: window, calendarName: calendarName, calendarID: calendarID,
            query: input["query"]?.scalarText ?? "", limit: limit, includesNextEntry: includesNextEntry) else {
            return noCalendar(calendarID != nil || calendarName?.isEmpty == false)
        }
        return try answer.answer()
    }

    private static func noCalendar(_ filtered: Bool) -> JSONValue {
        let problem = filtered ? "I couldn’t match that calendar in Apple Calendar. Check the list of calendars."
            : GrantedReadings.noCalendars + " Check your calendar app or site."
        return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string(problem)])
    }

    nonisolated private static func upcomingEventRows(
        window: CalendarListWindow,
        calendarName: String?,
        calendarID: String?,
        query: String,
        limit: Int,
        includesNextEntry: Bool
    ) async throws -> EventsAnswer? {
        try Task.checkCancellation()
        let read = Task.detached(priority: .userInitiated) { () throws -> EventsAnswer? in
            try Task.checkCancellation()
            let calendarMatches: (@Sendable (String) -> Bool)? = calendarName.flatMap { name in
                guard !name.isEmpty else { return nil }
                return { $0.localizedStandardContains(name) }
            }
            let calendarIDs = calendarID.map { [$0] }
            @Sendable func matchesQuery(_ event: EKEvent) -> Bool {
                query.isEmpty || (event.title ?? "").localizedStandardContains(query)
                    || (event.notes ?? "").localizedStandardContains(query)
            }
            let (rows, total, agendaCount, shownLeaves, sources) = LocalPIMStore.withEvents(
                start: window.start, end: window.end, calendarIDs: calendarIDs, calendarMatches: calendarMatches) { events, ids in
                let matches = events.filter(matchesQuery)
                let shown = matches
                    .sorted { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) }
                    .prefix(limit)
                let leaves = matches.count > limit ? shown.compactMap(\.endDate).filter { $0 > window.start }.min() : nil
                let count = shown.count > 1 && calendarID == nil ? DayAgenda.grouped(shown, now: window.start).count : shown.count
                let grouped: Int? = count < shown.count ? count : nil
                return (shown.map(PIMEvent.init), matches.count, grouped, leaves, ids.count)
            }
            guard sources > 0 else { return nil }
            var answer = EventsAnswer(events: rows, count: rows.count, total: total, agendaCount: agendaCount, truncated: total > rows.count,
                rangeStart: iso(window.start), rangeEnd: iso(window.end), day: window.day, hoursAhead: window.day == nil ? window.hoursAhead : nil,
                message: total == 0 && !includesNextEntry ? "I found no matches in Apple Calendar." : nil)
            guard includesNextEntry else { return answer }
            try Task.checkCancellation()
            let nextStart = LocalPIMStore.withEvents(
                start: window.end, end: .distantFuture, calendarIDs: calendarIDs, calendarMatches: calendarMatches) { events, _ in
                events.lazy.filter(matchesQuery).compactMap(\.startDate).filter { $0 > window.end }.min()
            }
            let nextEntry = [nextStart?.addingTimeInterval(-window.end.timeIntervalSince(window.start)), shownLeaves].compactMap { $0 }.min()
            answer.nextWindowEntry = nextEntry?.timeIntervalSinceReferenceDate
            return answer
        }
        return try await withTaskCancellationHandler {
            try await settle { try await read.value }
        } onCancel: { read.cancel() }
    }

    public static func calendarCalendars(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        if let refusal = readRefusal(.event, actionId: "mac.calendar_calendars", handsBack: handsBack) { return refusal }
        let store = LocalPIMStore()
        return try CalendarsAnswer(calendars: store.calendars(for: .event).map(PIMCalendar.init)).answer()
    }

    public static func calendarFreeBusy(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        let values: [JSONValue]
        switch input["calendar_ids"] {
        case nil, .null?: values = []
        case .array(let given)?: values = given
        default: values = [.null]
        }
        let now = Date()
        guard values.count <= 50, values.allSatisfy({ ThingArgument.id($0)?.isEmpty == false }),
              let start = parseInputDate(input["start"], now: now), let end = parseInputDate(input["end"], now: now),
              end > start, end.timeIntervalSince(start) <= 31 * 86_400 else {
            return .object(["status": .string(
                "failed"), "effects": .string("none"), "reason": .string(
                "Provide a valid start/end window of at most 31 days, and optionally up to 50 exact calendar_ids (omit for all calendars).")])
        }
        if let refusal = readRefusal(.event, actionId: "mac.calendar_free_busy", handsBack: handsBack) { return refusal }
        let store = LocalPIMStore()
        try Task.checkCancellation()
        let calendars = store.calendars(for: .event)
        guard !calendars.isEmpty else { return noCalendar(false) }
        let titles = Dictionary(calendars.map { ($0.calendarIdentifier, $0.title) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let calendarIDs = values.isEmpty ? calendars.map(\.calendarIdentifier) : values.compactMap(ThingArgument.id).filter { seen.insert($0).inserted }
        let unknown = calendarIDs.filter { titles[$0] == nil }
        guard unknown.isEmpty else {
            return .object(["status": .string(
                "failed"), "effects": .string("none"), "reason": .string(
                "Unknown calendar_id: \(unknown.joined(separator: ", ")). Omit calendar_ids to check every calendar.")])
        }
        let read = Task.detached(priority: .userInitiated) { () throws -> [FreeBusyAnswer.Calendar] in
            try Task.checkCancellation()
            return LocalPIMStore.withEvents(
                start: start, end: end, calendarIDs: calendarIDs, calendarMatches: nil) { events, observedCalendarIDs -> [FreeBusyAnswer.Calendar] in
                let byCalendar = Dictionary(
                    grouping: events.filter(countsForAvailability), by: { $0.calendar.calendarIdentifier })
                return calendarIDs.map { calendarID in
                    let intervals = byCalendar[calendarID] ?? []
                    let unknown = !observedCalendarIDs.contains(calendarID)
                        || intervals.contains { eventAvailability($0.availability) == "unknown" || $0.startDate == nil || $0.endDate == nil }
                    return FreeBusyAnswer.Calendar(id: calendarID, name: titles[calendarID] ?? "",
                        availability: unknown ? "unknown" : intervals.isEmpty ? "free" : "busy",
                        intervals: intervals.map { event in
                            .init(startAt: event.startDate.map { iso(max(start, $0)) }, endAt: event.endDate.map { iso(min(end, $0)) },
                                  availability: eventAvailability(event.availability))
                        })
                }
            }
        }
        let rows = try await withTaskCancellationHandler {
            try await settle { try await read.value }
        } onCancel: { read.cancel() }
        return try FreeBusyAnswer(calendars: rows, rangeStart: iso(start), rangeEnd: iso(end)).answer()
    }

    nonisolated static func countsForAvailability(_ event: EKEvent) -> Bool {
        event.status != .canceled && event.availability != .free
    }

    nonisolated static func eventAvailability(_ availability: EKEventAvailability) -> String {
        switch availability {
        case .free: "free"
        case .busy: "busy"
        case .tentative: "tentative"
        case .unavailable: "unavailable"
        default: "unknown"
        }
    }

    static func calendarListWindow(
        input: [String: JSONValue],
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> CalendarListWindow {
        var input = input
        if let raw = input["days"] {
            guard input["range"] == nil, let days = raw.exactIntegerValue, (1...30).contains(days) else {
                throw NSError(domain: "NativeAgentCalendar", code: -400, userInfo: [
                    NSLocalizedDescriptionKey: "days must be an integer from 1 to 30 and cannot be combined with range."])
            }
            input["range"] = .string("next \(days) days")
        }
        if let range = input["range"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "_", with: " "), !range.isEmpty {
            if let window = NativeTimestampFormat.dateWordWindow(range, now: now, calendar: calendar) {
                let start = range == "this week" ? now : window.start
                let lead = range == "next week" ? now : start
                return CalendarListWindow(start: start, end: window.end,
                    hoursAhead: max(1, Int(ceil(window.end.timeIntervalSince(lead) / 3600))),
                    day: range.hasSuffix(" week") ? nil : range)
            }
            let end: Date?
            let words = range.split(separator: " ")
            if words.count == 3, words[0] == "next", ["day", "days"].contains(words[2]),
                    let days = Int(words[1]), (1...30).contains(days) {
                end = calendar.date(byAdding: .day, value: days, to: now)
            } else { end = nil }
            guard let end else {
                throw NSError(domain: "NativeAgentCalendar", code: -400, userInfo: [
                    NSLocalizedDescriptionKey: "range must be today, tomorrow, yesterday, this week, next week, or next N days (1–30)."])
            }
            return CalendarListWindow(start: now, end: end,
                hoursAhead: max(1, Int(ceil(end.timeIntervalSince(now) / 3600))), day: nil)
        }
        let hoursAhead = try ConnectorActions.connectorInputInt(
            input["hours_ahead"],
            default: 24,
            min: 1,
            max: 24 * 30
        )
        let dayValue =
            input["day"] ??
                input["date"] ??
                input["date_scope"] ??
                input["dateScope"]
        if let dayValue {
            guard let dayRaw = dayValue.scalarText,
                  let scoped = calendarDayWindow(dayRaw, now: now, calendar: calendar) else {
                throw NSError(domain: "NativeAgentCalendar", code: -400, userInfo: [
                    NSLocalizedDescriptionKey: "day must be today, tomorrow, yesterday, this week, next week, or an exact date (YYYY-MM-DD)."])
            }
            let hours = max(1, Int(ceil(scoped.end.timeIntervalSince(scoped.start) / 3600)))
            return CalendarListWindow(
                start: scoped.start,
                end: scoped.end,
                hoursAhead: hours,
                day: scoped.label
            )
        }

        guard let end = calendar.date(byAdding: .hour, value: hoursAhead, to: now) else {
            throw NSError(domain: "NativeAgentCalendar", code: -400,
                userInfo: [NSLocalizedDescriptionKey: "Calendar could not form this time window. Correct the duration or calendar before reading again."])
        }
        return CalendarListWindow(start: now, end: end, hoursAhead: hoursAhead, day: nil)
    }

    static func calendarDayWindow(
        _ raw: String,
        now: Date,
        calendar: Calendar
    ) -> (label: String, start: Date, end: Date, named: Bool)? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let window = NativeTimestampFormat.dateWordWindow(lower, now: now, calendar: calendar) {
            return (lower, window.start, window.end, true)
        }
        let fields = lower.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.map(\.count) == [4, 2, 2],
              fields.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let parts = fields.compactMap { Int($0) }
        guard parts.count == 3, (1...9999).contains(parts[0]),
              (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let comps = DateComponents(calendar: gregorian, timeZone: gregorian.timeZone, year: parts[0], month: parts[1], day: parts[2])
        guard let parsed = gregorian.date(from: comps), let window = gregorian.dateInterval(of: .day, for: parsed) else { return nil }
        let actual = gregorian.dateComponents([.year, .month, .day], from: parsed)
        guard actual.year == comps.year, actual.month == comps.month, actual.day == comps.day else { return nil }
        return (lower, window.start, window.end, false)
    }
}
