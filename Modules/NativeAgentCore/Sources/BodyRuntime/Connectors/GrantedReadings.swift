@unsafe @preconcurrency import EventKit
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `GrantedReadings.swift` | `GrantedReadings`: one short true line per granted source ("Three things today, next at 2:30 PM."), read from the source itself with no model, and nil while the source may not be read; and what this Mac still lacks for one, a calendar or a mail account |

public enum GrantedReadings {
    public static let sources = GrantedSenses.Source.allCases.map(\.rawValue)

    @concurrent public static func line(_ id: String, dataRoot: URL) async -> String? {
        guard let source = GrantedSenses.Source(rawValue: id) else { return nil }
        if source != .files, GrantedSenses.gate(.init(source: source), dataRoot: dataRoot) != .open { return nil }
        do {
            return switch source {
            case .calendar: calendar(at: Date())
            case .reminders: try await reminders(at: Date())
            case .mail: try mail()
            case .messages: try await messages(dataRoot: dataRoot)
            case .files: try await files(dataRoot: dataRoot)
            }
        } catch { return "I couldn't read it just now: " + error.localizedDescription }
    }

    @concurrent static func nothingYet(_ id: String, line: String?, dataRoot: URL) async -> String? {
        if id == MacIntegrationID.calendar, line == noCalendars { return noCalendars }
        guard id == MacIntegrationID.mail, line == nil, case .unknown = GrantedSenses.gate(.init(source: .mail), dataRoot: dataRoot),
              MacIntegrationFacade.mailReadPathGap()?.word == MacIntegrationFacade.mailNeedsAccount else { return nil }
        return MacIntegrationFacade.mailNeedsAccount
    }

    static let noCalendars = "I can’t see any calendars in Apple Calendar."

    private static func count(_ number: Int, _ one: String, _ many: String) -> String {
        let words = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine"]
        return (words.indices.contains(number) ? words[number] : String(number)) + " " + (number == 1 ? one : many)
    }

    private static func calendar(at now: Date) -> String {
        let store = EKEventStore(), clock = Calendar.current
        let calendars = store.calendars(for: .event)
        guard !calendars.isEmpty else { return noCalendars }
        let start = clock.startOfDay(for: now)
        let tomorrow = clock.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: start.addingTimeInterval(8 * 86_400), calendars: calendars))
            .filter { $0.status != .canceled }.sorted { $0.startDate < $1.startDate }
        let today = events.filter { $0.startDate < tomorrow && $0.endDate > start }
        let next = events.first { !$0.isAllDay && $0.startDate > now }
        guard !today.isEmpty else {
            return next.map { "Nothing today in Apple Calendar. Next " + GrantedSenses.shown($0.startDate) + "." }
                ?? (events.isEmpty ? "Nothing in Apple Calendar for seven days." : "Nothing today in Apple Calendar.")
        }
        let lead = count(DayAgenda.grouped(today, now: now).count, "thing", "things") + " today"
        guard let next, next.startDate < tomorrow else { return lead + ", nothing timed left." }
        return lead + ", next at " + next.startDate.formatted(date: .omitted, time: .shortened) + "."
    }

    @MainActor private static func reminders(at now: Date) async throws -> String {
        guard let tomorrow = Calendar.current.dateInterval(of: .day, for: now)?.end else { throw CocoaError(.formatting) }
        let counts = try await LocalPIMConnectorActions.openReminders(store: LocalPIMStore()) { found in
            var today = 0, late = 0
            for reminder in found {
                guard let due = LocalPIMConnectorActions.reminderDue(reminder), due.at < tomorrow else { continue }
                if due.overdue(at: now) { late += 1 } else { today += 1 }
            }
            return (open: found.count, today: today, late: late)
        }
        guard counts.open > 0 else { return "No open reminders." }
        return count(counts.open, "open reminder", "open reminders") + (counts.today > 0 ? ", \(counts.today) due today" : "")
            + (counts.late > 0 ? ", \(counts.late) overdue" : "") + "."
    }

    private static func mail() throws -> String {
        let since = Int64(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        let rows = try GrantedSenses.mailRows("""
            SELECT coalesce(sum(m.read = 0), 0), count(*) FROM messages m
            WHERE m.deleted = 0 AND m.date_received >= ?1 AND \(GrantedSenses.inboxes)
            """, [.int(since)], limit: 1)
        guard let unread = rows.first?.first?.integerValue, let today = rows.first?.last?.integerValue else {
            throw PersistenceCoreError.ioFailure("Mail's index gave no count.")
        }
        guard today > 0 else { return "No new mail in Apple Mail today." }
        return count(Int(today), "email", "emails") + " in today" + (unread == 0 ? ", none unread." : ", \(unread) unread.")
    }

    private static func messages(dataRoot: URL) async throws -> String {
        let total = try await GrantedSenses.shared.unreadConversations(dataRoot: dataRoot)
        return total == 0 ? "No conversation is waiting unread." : count(total, "conversation waits unread", "conversations wait unread") + "."
    }

    private static func files(dataRoot: URL) async throws -> String? {
        let folders = try ConnectorRegistryActions.listWorkspaces(root: dataRoot).filter { $0.permissions.contains("read") }
        guard !folders.isEmpty else { return nil }
        return count(folders.count, "shared folder", "shared folders") + ": " + folders.map(\.name).joined(separator: ", ") + "."
    }
}
