import SenseCore
import Foundation
@unsafe @preconcurrency import EventKit
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore

// Blueprint: | `EngineDaySense.swift` | Clock-driven day perception with authorized calendar titles, posted once per local day as a world happening |

@MainActor
enum EngineDaySense {
    private static var posting = false

    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .current
        return value
    }

    static func formatter(_ format: String) -> DateFormatter {
        let value = DateFormatter()
        value.locale = Locale(identifier: "en_US_POSIX")
        value.calendar = calendar
        value.timeZone = calendar.timeZone
        value.dateFormat = format
        return value
    }

    static func dayKey(_ date: Date) -> String { formatter("yyyy-MM-dd").string(from: date) }

    static func post(dataRoot: URL) async {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL, !posting, !Task.isCancelled else { return }
        posting = true
        defer { posting = false }
        let start = calendar.startOfDay(for: Date())
        let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth",
            "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth",
            "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth", "twenty-first",
            "twenty-second", "twenty-third", "twenty-fourth", "twenty-fifth", "twenty-sixth",
            "twenty-seventh", "twenty-eighth", "twenty-ninth", "thirtieth", "thirty-first"]
        let day = calendar.component(.day, from: start)
        var line = "It's \(formatter("EEEE").string(from: start)) the \(ordinals[day - 1]) of \(formatter("MMMM").string(from: start))."
        do {
            let agenda = try await calendarWords(dataRoot: dataRoot, start: start)
            guard !Task.isCancelled, start == calendar.startOfDay(for: Date()) else { return }
            if let agenda, try await calendarAllowed(dataRoot: dataRoot) { line += agenda }
        } catch is CancellationError {
            return
        } catch {
            nativeLog("Day calendar unavailable: %@", error.localizedDescription)
            guard !Task.isCancelled, start == calendar.startOfDay(for: Date()) else { return }
            Attention.post(Happening(.world, subject: "clock:day", door: "clock:day",
                words: line + " The calendar is unavailable: \(error.localizedDescription)",
                once: "clock:day:" + dayKey(start) + ":calendar-unavailable"), dataRoot: dataRoot)
            return
        }
        guard !Task.isCancelled, start == calendar.startOfDay(for: Date()) else { return }
        Attention.post(Happening(.world, subject: "clock:day", door: "clock:day", words: line, once: "clock:day:" + dayKey(start)), dataRoot: dataRoot)
    }

    private static func calendarAllowed(dataRoot: URL) async throws -> Bool {
        guard try await MacIntegrationPermissionStore(dataRoot: dataRoot).allows(
            MacIntegrationID.calendar, mode: .read
        ) else { return false }
        return LocalPIMConnectorActions.authorizationAllowsRead(EKEventStore.authorizationStatus(for: .event))
    }

    private static func calendarWords(dataRoot: URL, start: Date) async throws -> String? {
        guard let tomorrow = calendar.dateInterval(of: .day, for: start)?.end else { throw CocoaError(.formatting) }
        let clock = formatter("HH:mm"), now = Date()
        var remaining = 6
        var days: [String] = []
        for (label, date) in [("today", start), ("Tomorrow", tomorrow)] {
            guard remaining > 0 else { break }
            guard try await calendarAllowed(dataRoot: dataRoot),
                  let agenda = try await DayAgenda.read(on: date, now: now) else { return nil }
            let shown = agenda.scheduled.prefix(remaining)
            let closed = agenda.closed.prefix(remaining - shown.count)
            remaining -= shown.count + closed.count
            var words = shown.map { row -> String in
                let event = row.facts
                let title = TodayWords.bounded(event.title, limit: 120)
                guard !event.allDay, let at = event.start else { return title }
                return (at < date ? "cont." : clock.string(from: at)) + " " + title
            }
            for row in closed {
                let state = row.phase == .canceled ? "canceled" : "ended"
                words.append(state + " " + TodayWords.bounded(row.facts.title, limit: 120))
            }
            let more = agenda.scheduled.count + agenda.closed.count - shown.count - closed.count
            let rest = more > 0 ? " (+\(more))" : ""
            days.append(label + ": " + (words.isEmpty ? "none" : words.joined(separator: ", ")) + rest)
        }
        return " Apple Calendar " + days.joined(separator: ". ") + "."
    }
}
