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

    struct CalendarArgumentError: Error {
        let action: String
        let reason: String
        var result: JSONValue {
            .object(["status": .string("failed"), "actionId": .string(action), "effects": .string("none"), "reason": .string(reason)])
        }
    }

    /// Pure parsing must not construct a store or prompt for access.
    public static func argumentRefusal(tool: String, input: [String: JSONValue]) -> JSONValue? {
        do throws(CalendarArgumentError) {
            switch tool {
            case "mac_calendar_modify_event": _ = try calendarModifyArguments(input: input)
            case "mac_calendar_delete_event": _ = try calendarDeleteExpectation(input: input)
            case "mac_reminders_query": _ = try remindersQueryFlags(input: input)
            case "mac_reminders_delete": _ = try reminderDeleteExpectation(input: input)
            case "mac_reminders_update": _ = try reminderUpdateArguments(input: input)
            default: break
            }
            return nil
        } catch {
            return error.result
        }
    }

    public static func authorizationStatusPayload(localId: String, wizardStatus: String) -> [String: JSONValue] {
        let state: String = switch wizardStatus {
        case "granted", "authorized": "ready"
        case "not_determined": "probe_needed"
        case "limited", "denied", "restricted": "needs_permission"
        default: "unknown"
        }
        switch localId {
        case "local_calendar":
            return statusPayload(source: "calendar", state: state, authorization: wizardStatus)
        case "local_reminders":
            return statusPayload(source: "reminders", state: state, authorization: wizardStatus)
        default:
            return [:]
        }
    }

    static func parseInputDate(_ raw: JSONValue?, periodEnd: Bool = false) -> Date? {
        switch raw {
        case .string(let s):
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return nil }
            if let window = NativeTimestampFormat.dateWordWindow(trimmed) { return periodEnd ? window.end : window.start }
            if let date = NativeTimestampFormat.parseISO8601(trimmed) { return date }
            if let epoch = TimeInterval(trimmed) {
                return Date(timeIntervalSince1970: epoch)
            }
            let local = DateFormatter()
            local.locale = Locale(identifier: "en_US_POSIX")
            local.timeZone = .current
            for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
                local.dateFormat = format
                if let d = local.date(from: trimmed) { return d }
            }
            return nil
        case .int(let i):
            return Date(timeIntervalSince1970: TimeInterval(i))
        case .double(let d):
            return Date(timeIntervalSince1970: d)
        default:
            return nil
        }
    }

    static func calendarAuthorizationState() -> String {
        LocalPIMStore.authorizationState(for: .event)
    }

    static func reminderAuthorizationState() -> String {
        LocalPIMStore.authorizationState(for: .reminder)
    }

    private static func statusPayload(source: String, state: String, authorization: String) -> [String: JSONValue] {
        switch state {
        case "ready":
            return [
                "status": .string("ready"),
                "detail": .string("NativeAgent has read access to local \(source) data through EventKit."),
            ]
        case "probe_needed":
            return [
                "status": .string("probe_needed"),
                "detail": .string("NativeAgent can request local \(source) access directly from macOS."),
                "remedy": .object(["kind": .string("inspect"),
                    "instruction": .string("Read the \(source) grant in Mac Integration when access is needed.")]),
            ]
        case "needs_permission":
            let upgrade = source == "calendar" && authorization == "limited" ? SystemPermissionPreflight.remedy(source, mode: .read) : nil
            return [
                "status": .string("needs_permission"),
                "detail": .string("macOS has not granted NativeAgent read access to local \(source) data."),
                "remedy": upgrade ?? withheldGrantRemedy(source, authorization: authorization) ?? .object(["kind": .string("inspect"),
                    "instruction": .string("Read the \(source) grant in Mac Integration for its current access level.")]),
            ]
        default:
            return [
                "status": .string(state),
                "detail": .string("NativeAgent could not determine local \(source) access."),
            ]
        }
    }

    private static func withheldGrantRemedy(_ source: String, authorization: String) -> JSONValue? {
        guard ["denied", "restricted"].contains(authorization),
              let capability = SystemPermissionPreflight.cardSettingsCapability(source) else { return nil }
        return Repair.why(owner: "macOS \(capability.displayName) grant", tap: SystemPermissionPreflight.settingsPath(capability))
    }

    static func permissionEnvelope(actionId: String, source: String, status: String, mode: InlineInteraction.AccessMode? = nil,
                                   handsBack: Bool) -> JSONValue {
        // A skill never opens a macOS prompt or asks for a grant: it hands back to the agent.
        if handsBack { return SkillRunContext.handBack("macOS \(source.capitalized) permission") }
        let authorization = source == "calendar" ? currentCalendarAuthorizationStatus() : currentReminderAuthorizationStatus()
        let withheld = withheldGrantRemedy(source, authorization: authorization)
        let message = withheld == nil ? "NativeAgent needs \(source.capitalized). Allow it on the permission card."
            : "NativeAgent needs \(source.capitalized) access. The user controls this grant in System Settings."
        return .object([
            "status": .string("needs_permission"),
            "actionId": .string(actionId),
            "source": .string("eventkit"),
            "access": .string(status),
            "message": .string(message),
            "remedy": withheld ?? SystemPermissionPreflight.remedy(source, mode: mode) ?? .null,
        ])
    }

    static func inputBool(_ input: [String: JSONValue], key: String, defaultValue: Bool, action: String) throws(CalendarArgumentError) -> Bool {
        guard let raw = input[key] else { return defaultValue }
        guard case .bool(let value) = raw else {
            throw CalendarArgumentError(action: action, reason: "Invalid field: \(key) (must be a boolean)")
        }
        return value
    }

    nonisolated static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter.string(from: date)
    }
}
