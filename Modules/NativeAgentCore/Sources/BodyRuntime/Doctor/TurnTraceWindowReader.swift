import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TurnTraceWindowReader.swift` | Read framed trace events and report window coverage |


struct TurnTraceScanSummary: Sendable {
    let from: Date
    let through: Date
    let eventsRead: Int
    let unreadableRows: Int
    let observedDays: Int

    func standing(_ status: String) -> String {
        unreadableRows > 0 && ["ok", "unmeasured"].contains(status) ? "unread" : status
    }

    var recovery: String? {
        unreadableRows == 0 ? nil : """
            Keep experiences/experiences.sqlite as it is. The rows that could not be read leave this check when the kept record moves past \
            them; until then it judges only the rows it read.
            """
    }

    var isEmptyFeed: Bool { eventsRead == 0 && unreadableRows == 0 }

    var windowCovered: String {
        "record queried from \(NativeTimestampFormat.plainZulu(from)) through \(NativeTimestampFormat.plainZulu(through))"
            + "; \(eventsRead) event(s) read over \(observedDays) day(s) with matching events"
    }

    var coverageParts: [String] {
        var parts: [String] = []
        if unreadableRows > 0 {
            parts.append("\(unreadableRows) record row(s) could not decode as trace events")
        }
        return parts
    }

    var coverageDetail: String {
        "; " + ([windowCovered] + coverageParts).joined(separator: "; ")
    }
}

enum TurnTraceWindowReader {
    static let source = "experiences/experiences.sqlite"

    static func scan(
        root: URL,
        now: Date,
        floor: Date,
        kinds: Set<String>,
        handle: (TurnTraceEvent) -> Void
    ) async throws -> TurnTraceScanSummary {
        let read = try await TurnTracePersistLane(dataRootOverride: root).events(
            ExperienceStore.DetailQuery(kinds: kinds.sorted(), from: floor, through: now)
        )
        for event in read.events { handle(event) }
        return TurnTraceScanSummary(from: floor, through: now, eventsRead: read.events.count, unreadableRows: read.unreadable,
            observedDays: Set(read.events.map { TurnTracePersistLane.dayString(from: $0.ts) }).count)
    }
}

extension JSONValue {
    var intValue: Int? {
        if case .double(let number) = self { return Int(exactly: number.rounded()) }
        return integerValue.flatMap(Int.init(exactly:))
    }
}
