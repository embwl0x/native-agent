import Foundation
import PersistenceCore
// Blueprint: | `TurnTraceGrouping.swift` | Stable turn grouping and checked trace measurements |

public struct TurnTraceGroup: Identifiable, Sendable {
    public let id: String
    public let surface: String?
    public let sessionId: String?
    public let events: [TurnTraceEvent]
    public let startedAt: Date
    public let lastAt: Date
    public var eventCount: Int { events.count }
    public var wallMs: Int { max(0, Int(lastAt.timeIntervalSince(startedAt) * 1000)) }
}

public enum TurnTraceGrouping {
    public static func group(_ events: [TurnTraceEvent]) -> [TurnTraceGroup] {
        guard !events.isEmpty else { return [] }
        var byTurn: [String: [(index: Int, event: TurnTraceEvent)]] = [:]
        for (i, ev) in events.enumerated() { byTurn[ev.turnId, default: []].append((i, ev)) }

        var cards: [TurnTraceGroup] = []
        cards.reserveCapacity(byTurn.count)
        for (turnId, group) in byTurn {
            let sortedPairs = group.sorted {
                if $0.event.ts != $1.event.ts { return $0.event.ts < $1.event.ts }
                return $0.index < $1.index
            }
            let sorted = sortedPairs.map(\.event)
            guard let started = sorted.first?.ts, let last = sorted.last?.ts else { continue }
            let surface = sorted.lazy.compactMap { $0.surface }.first
            let session = sorted.lazy.compactMap { $0.sessionId }.first
            cards.append(TurnTraceGroup(
                id: turnId,
                surface: surface,
                sessionId: session,
                events: sorted,
                startedAt: started,
                lastAt: last
            ))
        }
        return cards.sorted {
            if $0.startedAt != $1.startedAt { return $0.startedAt > $1.startedAt }
            return $0.id > $1.id
        }
    }
}

enum TraceMeasurement {
    static func value(_ value: JSONValue?, field: String) throws -> Int64? {
        guard let value, value != .null else { return nil }
        guard case .int(let n) = value, n >= 0 else {
            throw PersistenceCoreError.ioFailure("Damaged trace measurement: \(field) must be a nonnegative integer.")
        }
        return n
    }

    static func add(_ lhs: Int64, _ rhs: Int64, field: String) throws -> Int64 {
        let sum = lhs.addingReportingOverflow(rhs)
        guard !sum.overflow else {
            throw PersistenceCoreError.ioFailure("Damaged trace evidence: \(field) total exceeds the representable integer range.")
        }
        return sum.partialValue
    }
}
