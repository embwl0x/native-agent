import SenseCore
import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
// Blueprint: | `LocalPIMConnectorActions+Calendar.swift` | EventKit calendar and free-busy reads, title-only projection and exact date bounds. |

extension LocalPIMConnectorActions {
    struct CalendarListWindow: Equatable, Sendable {
        let start: Date
        let end: Date
        let hoursAhead: Int
        let day: String?
    }

    nonisolated static let nextWindowEntryKey = "nextWindowEntry"

    public static func calendarListUpcoming(input: [String: JSONValue], titlesOnly: Bool = false, handsBack: Bool,
                                            includesNextEntry: Bool) async throws -> JSONValue {
        let window = try calendarListWindow(input: input)
        let store = LocalPIMStore()
        let granted = try await store.requestCalendarAccess(.read)
        try Task.checkCancellation()
        guard granted else {
            return permissionEnvelope(
                actionId: "mac.calendar_list_upcoming",
                source: "calendar",
                status: calendarAuthorizationState(), handsBack: handsBack
            )
        }

        let limit = try MacAppleScriptBridge.clampedInt(input["limit"], defaultValue: 20, min: 1, max: 100)
        let calendarName = input["calendar_name"]?.scalarText?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let calendarID = input["calendar_id"]?.scalarText
        if let calendarID, !store.calendars(for: .event).contains(where: { $0.calendarIdentifier == calendarID }) {
            return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string("Unknown calendar_id.")])
        }
        let (events, total, nextEntry) = try await upcomingEventRows(window: window, calendarName: calendarName, calendarID: calendarID,
            query: input["query"]?.scalarText ?? "", limit: limit, titlesOnly: titlesOnly, includesNextEntry: includesNextEntry)

        var payload: [String: JSONValue] = [
            "status": .string("completed"),
            "actionId": .string("mac.calendar_list_upcoming"),
            "source": .string("eventkit"),
            "access": .string(calendarAuthorizationState()),
            "rangeStart": .string(iso(window.start)),
            "rangeEnd": .string(iso(window.end)),
            "timeZone": .string(TimeZone.current.identifier),
            "count": .int(Int64(events.count)),
            "total": .int(Int64(total)),
            "truncated": .bool(total > events.count),
            "events": .array(events),
        ]
        if let day = window.day {
            payload["day"] = .string(day)
        } else {
            payload["hoursAhead"] = .int(Int64(window.hoursAhead))
        }
        if includesNextEntry {
            payload[nextWindowEntryKey] = nextEntry.map { .double($0.timeIntervalSinceReferenceDate) } ?? .null
        }
        return .object(payload)
    }

    /// Read EventKit off-actor in its own store; cancellation still awaits enumeration and returns its JSON.
    nonisolated private static func upcomingEventRows(
        window: CalendarListWindow,
        calendarName: String?,
        calendarID: String?,
        query: String,
        limit: Int,
        titlesOnly: Bool,
        includesNextEntry: Bool
    ) async throws -> (rows: [JSONValue], total: Int, nextEntry: Date?) {
        try Task.checkCancellation()
        let read = Task.detached(priority: .userInitiated) { () throws -> ([JSONValue], Int, Date?) in
            try Task.checkCancellation()
            let calendarMatches: (@Sendable (String) -> Bool)? = calendarName.flatMap { name in
                guard !name.isEmpty else { return nil }
                let needle = name.lowercased()
                return { $0.lowercased().contains(needle) }
            }
            let calendarIDs = calendarID.map { [$0] }
            @Sendable func matchesQuery(_ event: EKEvent) -> Bool {
                query.isEmpty || (event.title ?? "").localizedCaseInsensitiveContains(query)
                    || (!titlesOnly && (event.notes ?? "").localizedCaseInsensitiveContains(query))
            }
            let (rows, total, shownLeaves) = LocalPIMStore.withEvents(
                start: window.start, end: window.end, calendarIDs: calendarIDs, calendarMatches: calendarMatches) { events, _ in
                let matches = events.filter(matchesQuery)
                let shown = matches
                    .sorted { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) }
                    .prefix(limit)
                let leaves = matches.count > limit ? shown.compactMap(\.endDate).filter { $0 > window.start }.min() : nil
                return (shown.map { eventJSON($0, titlesOnly: titlesOnly) }, matches.count, leaves)
            }
            guard includesNextEntry else { return (rows, total, nil) }
            try Task.checkCancellation()
            let nextStart = LocalPIMStore.withEvents(
                start: window.end, end: .distantFuture, calendarIDs: calendarIDs, calendarMatches: calendarMatches) { events, _ in
                events.lazy.filter(matchesQuery).compactMap(\.startDate).filter { $0 > window.end }.min()
            }
            let nextEntry = [nextStart?.addingTimeInterval(-window.end.timeIntervalSince(window.start)), shownLeaves].compactMap { $0 }.min()
            return (rows, total, nextEntry)
        }
        return try await withTaskCancellationHandler {
            try await settle { await read.result }.get()
        } onCancel: { read.cancel() }
    }

    public static func calendarCalendars(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        let store = LocalPIMStore()
        guard try await store.requestCalendarAccess(.read) else {
            return permissionEnvelope(actionId: "mac.calendar_calendars", source: "calendar", status: calendarAuthorizationState(), handsBack: handsBack)
        }
        return .object(["status": .string("completed"), "calendars": .array(store.calendars(for: .event).map {
            .object(["calendarId": .string($0.calendarIdentifier), "title": .string($0.title),
                     "source": .string($0.source.title), "writable": .bool($0.allowsContentModifications)])
        })])
    }

    public static func calendarFreeBusy(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        let values: [JSONValue]
        switch input["calendar_ids"] {
        case nil, .null?: values = []
        case .array(let given)?: values = given
        default: values = [.null]
        }
        guard values.count <= 50, values.allSatisfy({ $0.scalarText?.isEmpty == false }),
              let start = parseInputDate(input["start"]), let end = parseInputDate(input["end"]),
              end > start, end.timeIntervalSince(start) <= 31 * 86_400 else {
            return .object(["status": .string(
                "failed"), "effects": .string("none"), "reason": .string(
                "Provide a valid start/end window of at most 31 days, and optionally up to 50 exact calendar_ids (omit for all calendars).")])
        }
        let store = LocalPIMStore()
        guard try await store.requestCalendarAccess(.read) else {
            return permissionEnvelope(actionId: "mac.calendar_free_busy", source: "calendar", status: calendarAuthorizationState(), handsBack: handsBack)
        }
        try Task.checkCancellation()
        let calendars = store.calendars(for: .event)
        let titles = Dictionary(calendars.map { ($0.calendarIdentifier, $0.title) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let calendarIDs = values.isEmpty ? calendars.map(\.calendarIdentifier) : values.compactMap { $0.scalarText }.filter { seen.insert($0).inserted }
        let unknown = calendarIDs.filter { titles[$0] == nil }
        guard unknown.isEmpty else {
            return .object(["status": .string(
                "failed"), "effects": .string("none"), "reason": .string(
                "Unknown calendar_id: \(unknown.joined(separator: ", ")). Omit calendar_ids to check every calendar.")])
        }
        let read = Task.detached(priority: .userInitiated) { () throws -> [JSONValue] in
            try Task.checkCancellation()
            return LocalPIMStore.withEvents(
                start: start, end: end, calendarIDs: calendarIDs, calendarMatches: nil) { events, observedCalendarIDs -> [JSONValue] in
                let byCalendar = Dictionary(
                    grouping: events.filter { $0.status != .canceled && $0.availability != .free }, by: { $0.calendar.calendarIdentifier })
                return calendarIDs.map { calendarID -> JSONValue in
                    let intervals = byCalendar[calendarID] ?? []
                    let unknown = !observedCalendarIDs.contains(calendarID)
                        || intervals.contains { eventAvailability($0.availability) == "unknown" || $0.startDate == nil || $0.endDate == nil }
                    return .object(["calendarId": .string(calendarID), "calendar": .string(titles[calendarID] ?? ""),
                        "availability": .string(unknown ? "unknown" : intervals.isEmpty ? "free" : "busy"),
                        "intervals": .array(intervals.map { event in .object([
                            "start": event.startDate.map { .string(iso(max(start, $0))) } ?? .null,
                            "end": event.endDate.map { .string(iso(min(end, $0))) } ?? .null,
                            "timeZone": .string(TimeZone.current.identifier),
                            "availability": .string(eventAvailability(event.availability))]) })])
                }
            }
        }
        let rows = try await withTaskCancellationHandler {
            try await settle { await read.result }.get()
        } onCancel: { read.cancel() }
        return .object(["status": .string(
            "completed"), "scope": .string("local_events"), "start": .string(iso(start)), "end": .string(iso(end)), "timeZone": .string(TimeZone.current
            .identifier), "calendars": .array(rows)])
    }

    static func filteredCalendars(_ calendars: [EKCalendar], matching name: String?) -> [EKCalendar]? {
        guard let name, !name.isEmpty else { return nil }
        let needle = name.lowercased()
        let filtered = calendars.filter { $0.title.lowercased().contains(needle) }
        return filtered.isEmpty ? [] : filtered
    }


    nonisolated private static func eventAvailability(_ availability: EKEventAvailability) -> String {
        switch availability {
        case .free: "free"
        case .busy: "busy"
        case .tentative: "tentative"
        case .unavailable: "unavailable"
        default: "unknown"
        }
    }

    nonisolated private static func eventJSON(_ event: EKEvent, titlesOnly: Bool = false) -> JSONValue {
        if titlesOnly {
            var row: [String: JSONValue] = [
                "title": .string(NativeAppSecretRedactor.redactText(event.title ?? "(Untitled event)")),
                "allDay": .bool(event.isAllDay),
            ]
            if let start = event.startDate { row["startAt"] = .string(iso(start)) }
            return .object(row)
        }
        let status: String = switch event.status {
        case .none: "none"
        case .confirmed: "confirmed"
        case .tentative: "tentative"
        case .canceled: "canceled"
        @unknown default: "unknown"
        }
        var obj: [String: JSONValue] = [
            "id": .string(event.eventIdentifier ?? ""),
            "title": .string(NativeAppSecretRedactor.redactText(event.title ?? "(Untitled event)")),
            "calendar": .string(event.calendar.title),
            "calendarId": .string(event.calendar.calendarIdentifier),
            "availability": .string(eventAvailability(event.availability)),
            "status": .string(status),
            "isRecurring": .bool(event.hasRecurrenceRules || event.isDetached),
            "allDay": .bool(event.isAllDay),
            "timeZone": .string(TimeZone.current.identifier),
        ]
        if let start = event.startDate { obj["startAt"] = .string(iso(start)) }
        if let end = event.endDate { obj["endAt"] = .string(iso(end)) }
        // A watch knows an edited event (moved, renamed) by when it last changed, as it knows a new one by its id.
        if let modified = event.lastModifiedDate { obj["modifiedAt"] = .string(iso(modified)) }
        if let location = event.location, !location.isEmpty {
            obj["location"] = .string(NativeAppSecretRedactor.redactText(location))
        }
        if let notes = event.notes, !notes.isEmpty {
            obj["notesPreview"] = .string(String(NativeAppSecretRedactor.redactText(notes).prefix(300)))
        }
        if let url = event.url {
            obj["url"] = .string(NativeAppSecretRedactor.redactText(url.absoluteString))
        }
        if let organizer = event.organizer { obj["organizer"] = participantJSON(organizer) }
        if let attendees = event.attendees {
            let page = attendees.prefix(20)
            obj["attendees"] = .array(page.map(participantJSON))
            obj["attendeesTruncated"] = .bool(page.count < attendees.count)
        }
        return .object(obj)
    }

    nonisolated private static func participantJSON(_ participant: EKParticipant) -> JSONValue {
        var row: [String: JSONValue] = ["url": .string(NativeAppSecretRedactor.redactText(participant.url.absoluteString))]
        if let name = participant.name?.trimmedNonEmpty { row["name"] = .string(NativeAppSecretRedactor.redactText(name)) }
        return .object(row)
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
        let hoursAhead = try MacAppleScriptBridge.clampedInt(
            input["hours_ahead"],
            defaultValue: 24,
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

    private static func calendarDayWindow(
        _ raw: String,
        now: Date,
        calendar: Calendar
    ) -> (label: String, start: Date, end: Date)? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let window = NativeTimestampFormat.dateWordWindow(lower, now: now, calendar: calendar) {
            return (lower, window.start, window.end)
        }
        let fields = lower.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.map(\.count) == [4, 2, 2],
              fields.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let parts = fields.compactMap { Int($0) }
        guard parts.count == 3, (1...9999).contains(parts[0]),
              (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        let comps = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: parts[0], month: parts[1], day: parts[2])
        guard let parsed = calendar.date(from: comps), let window = calendar.dateInterval(of: .day, for: parsed) else { return nil }
        let actual = calendar.dateComponents([.year, .month, .day], from: parsed)
        guard actual.year == comps.year, actual.month == comps.month, actual.day == comps.day else { return nil }
        return (lower, window.start, window.end)
    }
}
