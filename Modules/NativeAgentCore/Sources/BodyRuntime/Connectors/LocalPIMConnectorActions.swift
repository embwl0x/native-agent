import SenseCore
import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
// Blueprint: | `LocalPIMConnectorActions.swift` | Shared EventKit grants, checked query flags and Calendar/Reminders refusals |

@MainActor
public enum LocalPIMConnectorActions {

    struct ExpectedReminder {
        let id: String
        let title: String?
    }

    struct ExpectedEvent {
        let id: String
        let title: String?
        let start: Date?
    }

    struct CalendarArgumentError: Error {
        let action: String
        let reason: String
        var result: JSONValue {
            .object(["status": .string("failed"), "actionId": .string(action), "effects": .string("none"), "reason": .string(reason)])
        }
    }

    public static func argumentRefusal(tool: String, input: [String: JSONValue]) -> JSONValue? {
        do throws(CalendarArgumentError) {
            switch tool {
            case "mac_calendar_modify_event": _ = try calendarModifyArguments(input: input)
            case "mac_calendar_delete_event": _ = try expectedEvent(input, action: "mac.calendar_delete_event")
            case "mac_reminders_query": _ = try remindersQueryFlags(input: input)
            case "mac_reminders_delete": _ = try expectedReminder(input, action: "mac.reminders_delete")
            case "mac_reminders_update": _ = try reminderUpdateArguments(input: input)
            default: break
            }
            return nil
        } catch {
            return error.result
        }
    }

    struct Time: Sendable {
        let at: Date
        let allDay: Bool

        var components: DateComponents {
            let fields: Set<Calendar.Component> = allDay
                ? [.calendar, .year, .month, .day]
                : [.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second]
            return Calendar(identifier: .gregorian).dateComponents(fields, from: at)
        }

        func overdue(at now: Date) -> Bool {
            at < (allDay ? Calendar.current.startOfDay(for: now) : now)
        }
    }

    static func parseInputDate(_ raw: JSONValue?, periodEnd: Bool = false, now: Date = Date()) -> Date? {
        inputTime(raw, periodEnd: periodEnd, now: now)?.at
    }

    static func inputTime(_ raw: JSONValue?, periodEnd: Bool = false, now: Date = Date()) -> Time? {
        guard let text = raw?.scalarText?.trimmedNonEmpty else { return nil }
        if let window = calendarDayWindow(text, now: now, calendar: .current) {
            return Time(at: periodEnd && window.named ? window.end : window.start, allDay: true)
        }
        if let epoch = TimeInterval(text), epoch.isFinite {
            return Time(at: Date(timeIntervalSince1970: epoch), allDay: false)
        }
        if let date = NativeTimestampFormat.parseISO8601(text) { return Time(at: date, allDay: false) }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = .current
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            local.dateFormat = format
            if let date = local.date(from: text) { return Time(at: date, allDay: false) }
        }
        return nil
    }

    static func readRefusal(_ entity: EKEntityType, actionId: String, handsBack: Bool) -> JSONValue? {
        let access = currentEventKitAuthorization(for: entity)
        guard access != .granted else { return nil }
        return permissionEnvelope(actionId: actionId, source: entity == .event ? "calendar" : "reminders",
                                  authorization: access, handsBack: handsBack)
    }

    private static func withheldGrantRemedy(_ source: String, authorization: EventKitAuthorization) -> JSONValue? {
        guard authorization == .denied || authorization == .restricted,
              let capability = SystemPermissionPreflight.cardSettingsCapability(source) else { return nil }
        return Repair.why(owner: "macOS \(capability.displayName) grant", tap: SystemPermissionPreflight.settingsPath(capability))
    }

    static func permissionEnvelope(actionId: String, source: String, authorization: EventKitAuthorization, mode: InlineInteraction.AccessMode? = nil,
                                   handsBack: Bool) -> JSONValue {
        if handsBack { return SkillRunContext.handBack("macOS \(source.capitalized) permission") }
        let withheld = withheldGrantRemedy(source, authorization: authorization)
        let message = withheld == nil ? "NativeAgent needs \(source.capitalized). Allow it on the permission card."
            : "NativeAgent needs \(source.capitalized) access. The user controls this grant in System Settings."
        return .object([
            "status": .string("needs_permission"),
            "actionId": .string(actionId),
            "source": .string("eventkit"),
            "access": .string(authorization.readState),
            "message": .string(message),
            "remedy": withheld ?? SystemPermissionPreflight.remedy(source, mode: mode) ?? .null,
        ])
    }

    static func expectedReminder(_ input: [String: JSONValue], action: String) throws(CalendarArgumentError) -> ExpectedReminder {
        guard let id = ThingArgument.id(input["id"])?.trimmedNonEmpty else {
            throw CalendarArgumentError(action: action, reason: "Give the reminder, or its exact id.")
        }
        return ExpectedReminder(id: id, title: ThingArgument.saw("title", in: input["id"]))
    }

    static func expectedEvent(_ input: [String: JSONValue], action: String) throws(CalendarArgumentError) -> ExpectedEvent {
        guard let id = ThingArgument.id(input["id"])?.trimmedNonEmpty else {
            throw CalendarArgumentError(action: action, reason: "Give the event, or its exact id.")
        }
        let start = ThingArgument.saw("start_at", in: input["id"])
        let at = start.flatMap { parseInputDate(.string($0)) }
        guard start == nil || at != nil else { throw CalendarArgumentError(action: action, reason: "The event's start_at is not a time.") }
        return ExpectedEvent(id: id, title: ThingArgument.saw("title", in: input["id"]), start: at)
    }

    static func changed(_ event: EKEvent, since expected: ExpectedEvent) -> Bool {
        if let title = expected.title, title != PIMEvent.title(event) { return true }
        if let start = expected.start, !LocalPIMStore.startMatches(event.startDate, start) { return true }
        return false
    }

    static func inputBool(_ input: [String: JSONValue], key: String, defaultValue: Bool, action: String) throws(CalendarArgumentError) -> Bool {
        guard let raw = input[key] else { return defaultValue }
        guard case .bool(let value) = raw else {
            throw CalendarArgumentError(action: action, reason: "Invalid field: \(key) (must be a boolean)")
        }
        return value
    }

    nonisolated static let isoFields: Set<String> = ["now", "range_start", "range_end", "start", "end", "start_at", "end_at",
        "modified_at", "due_at", "due_date", "completed_at"]

    nonisolated static func iso(_ date: Date) -> String {
        NativeTimestampFormat.zoned(date, in: .current)
    }
}
