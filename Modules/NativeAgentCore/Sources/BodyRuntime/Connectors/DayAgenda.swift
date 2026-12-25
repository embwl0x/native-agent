import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DayAgenda.swift` | Occurrence grouping across calendars for Today, the morning, Trust and Calendar reads |

struct DayAgenda: Sendable {
    struct Source: Sendable, Hashable {
        let calendar: String?
        let item: String
        let event: String?
        let occurrence: Date?

        var id: String {
            let stamp = occurrence.map { String($0.timeIntervalSinceReferenceDate) } ?? ""
            return [calendar ?? "", item, event ?? "", stamp].joined(separator: "@")
        }
    }

    struct Facts: Sendable, Hashable {
        let start: Date?
        let end: Date?
        let allDay: Bool
        let canceled: Bool
        let title: String
        let place: String?
    }

    struct Occurrence: Sendable {
        enum Phase: String, Sendable { case ongoing, upcoming, other, ended, canceled }

        let facts: Facts
        var sources: [Source]
        let phase: Phase

        var id: String { sources[0].id }
    }

    let scheduled: [Occurrence]
    let leadingCount: Int
    let closed: [Occurrence]
    let deadline: Date?

    @concurrent static func read(on date: Date, now: Date) async throws -> Self? {
        try Task.checkCancellation()
        guard LocalPIMConnectorActions.currentEventKitAuthorization(for: .event) == .granted else { return nil }
        guard let day = Calendar.current.dateInterval(of: .day, for: date) else { throw CocoaError(.formatting) }
        let result: Self? = LocalPIMStore.withEvents(start: day.start, end: day.end, calendarIDs: nil, calendarMatches: nil) { events, ids in
            ids.isEmpty ? nil : Self(events, now: now)
        }
        try Task.checkCancellation()
        return LocalPIMConnectorActions.currentEventKitAuthorization(for: .event) == .granted ? result : nil
    }

    static func grouped(_ events: some Sequence<EKEvent>, now: Date) -> [Occurrence] {
        var seen = Set<Source>(), groups: [Facts: [Int]] = [:], rows: [Occurrence] = []
        for event in events.sorted(by: { $0.calendarItemIdentifier < $1.calendarItemIdentifier }) {
            let source = Source(calendar: event.calendar?.calendarIdentifier, item: event.calendarItemIdentifier,
                event: event.eventIdentifier, occurrence: event.occurrenceDate ?? event.startDate)
            guard seen.insert(source).inserted else { continue }
            let facts = Facts(start: event.startDate, end: PIMEvent.end(event), allDay: event.isAllDay, canceled: event.status == .canceled,
                title: PIMEvent.title(event).trimmedNonEmpty ?? "(Untitled event)",
                place: PIMEvent.place(event)?.trimmedNonEmpty)
            if source.calendar != nil, facts.start != nil, facts.end != nil, event.title?.trimmedNonEmpty != nil {
                if let index = groups[facts]?.first(where: { index in
                    !rows[index].sources.contains { $0.calendar == source.calendar }
                }) {
                    rows[index].sources.append(source)
                    continue
                }
                groups[facts, default: []].append(rows.count)
            }
            let phase: Occurrence.Phase
            if facts.canceled { phase = .canceled }
            else if let end = facts.end, end <= now { phase = .ended }
            else if !facts.allDay, let start = facts.start, start > now { phase = .upcoming }
            else if !facts.allDay, facts.start != nil, facts.end != nil { phase = .ongoing }
            else { phase = .other }
            rows.append(Occurrence(facts: facts, sources: [source], phase: phase))
        }

        return rows
    }

    private init(_ events: [EKEvent], now: Date) {
        let rows = Self.grouped(events, now: now)
        var current: [Occurrence] = [], future: [Occurrence] = [], rest: [Occurrence] = [], past: [Occurrence] = []
        var boundary: Date?
        for row in rows.sorted(by: { ($0.facts.start ?? .distantFuture) < ($1.facts.start ?? .distantFuture) }) {
            switch row.phase {
            case .ongoing: current.append(row)
            case .upcoming: future.append(row)
            case .other: rest.append(row)
            case .ended, .canceled: past.append(row); continue
            }
            for case let at? in [row.facts.start, row.facts.end] where at > now {
                boundary = min(boundary ?? at, at)
            }
        }
        if !future.isEmpty { current.insert(future.removeFirst(), at: min(1, current.count)) }
        leadingCount = current.count
        scheduled = current + future + rest
        closed = past
        deadline = boundary
    }
}
