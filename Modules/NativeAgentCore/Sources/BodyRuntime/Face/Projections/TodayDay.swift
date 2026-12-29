import Foundation
@unsafe @preconcurrency import EventKit
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TodayDay.swift` | `TodayDay`: the calendar agenda and open reminders the user lets the agent read, with the next change in either |

struct TodayDay: Sendable {
    struct Reminders: Sendable {
        var rows: [JSONValue] = []
        var overdue = 0
        var deadline: Date?
    }

    var events: DayAgenda?
    var reminders: Reminders?
    var gaps: [String] = []
    var remedies: [String] = []

    @concurrent static func read(dataRoot: URL) async -> Self {
        let allowed: MacIntegrationPermissionStore.Snapshot
        do { allowed = try await MacIntegrationPermissionStore(dataRoot: dataRoot).snapshotChecked() } catch {
            return Self(gaps: ["I can't check calendar and reminder access right now: " + error.localizedDescription])
        }
        let now = Date()
        var day = Self()
        if allowed.allows(MacIntegrationID.calendar, mode: .read) {
            do { day.events = try await DayAgenda.read(on: now, now: now) }
            catch { day.gaps.append("I can't read the calendar right now: " + error.localizedDescription) }
        }
        if allowed.allows(MacIntegrationID.reminders, mode: .read) {
            do { day.reminders = try await due(now: now) }
            catch { day.gaps.append("I can't read reminders right now: " + error.localizedDescription) }
        }
        if allowed.allows(MacIntegrationID.calendar, mode: .read), day.events == nil {
            day.access(LocalPIMConnectorActions.currentEventKitAuthorization(for: .event), name: "Calendars")
        }
        if allowed.allows(MacIntegrationID.reminders, mode: .read), day.reminders == nil {
            day.access(LocalPIMConnectorActions.currentEventKitAuthorization(for: .reminder), name: "Reminders")
        }
        return day
    }

    private mutating func access(_ status: LocalPIMConnectorActions.EventKitAuthorization, name: String) {
        switch status {
        case .denied, .limited:
            remedies.append("To show your \(name.lowercased()) here, give me full access to \(name) in System Settings under Privacy & Security.")
        case .restricted, .unknown: gaps.append("\(name) access is \(status.rawValue).")
        case .granted, .notDetermined: break
        }
    }

    @MainActor private static func due(now: Date) async throws -> Reminders? {
        guard LocalPIMConnectorActions.currentEventKitAuthorization(for: .reminder) == .granted else { return nil }
        let store = LocalPIMStore()
        guard let day = Calendar.current.dateInterval(of: .day, for: now) else { throw CocoaError(.formatting) }
        return try await LocalPIMConnectorActions.openReminders(store: store) { reminders -> Reminders in
            var result = Reminders()
            for item in reminders {
                guard let due = LocalPIMConnectorActions.reminderDue(item), due.at < day.end else { continue }
                if due.at < day.start { result.overdue += 1; continue }
                let overdue = due.overdue(at: now)
                if !due.allDay, !overdue { result.deadline = min(result.deadline ?? due.at, due.at) }
                let title = TodayWords.line(PIMReminder.title(item), limit: 120)
                let list = (item.calendar?.title).map(NativeAppSecretRedactor.redactText)
                result.rows.append(.object(["key": .string("day:reminder:" + item.calendarItemIdentifier), "title": .string(title),
                    "at": .double(due.at.timeIntervalSince1970), "allDay": .bool(due.allDay),
                    "overdue": .bool(overdue), "place": list.map(JSONValue.string) ?? .null]))
            }
            return result
        }
    }
}
