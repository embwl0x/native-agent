import Foundation
// Blueprint: | `DeskCirculation.swift` | The Desk as a page reads it: the board, its counts and the plan, good until the next deferral ends |

public struct DeskCirculation: Sendable {
    public let state: DeskState
    public let boardItems: [DeskItem]
    public let boardCountSummary: String
    public let plan: DeskSequencing.Plan
    package let computedAt: Date
    package let nextDeferBoundary: Date?
    package let timeZoneID: String

    package func planValid(at now: Date, timeZoneID: String = TimeZone.current.identifier) -> Bool {
        timeZoneID == self.timeZoneID && now >= computedAt && (nextDeferBoundary.map { now < $0 } ?? true)
    }

    package func sequencingPlan(at now: Date, timeZoneID: String = TimeZone.current.identifier) -> DeskSequencing.Plan {
        planValid(at: now, timeZoneID: timeZoneID) ? plan : DeskSequencing.compute(state, now: now)
    }

    package static func nextDeferBoundary(in items: [DeskItem], after now: Date) -> Date? {
        var earliest: Date?
        for item in items {
            guard let raw = item.deferUntil?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty, let until = DeskSequencing.parseDeferStamp(raw), until > now else { continue }
            if let current = earliest {
                if until < current { earliest = until }
            } else {
                earliest = until
            }
        }
        return earliest
    }

    static func build(
        state: DeskState,
        now: Date,
        timeZoneID: String
    ) -> DeskCirculation {
        let boardItems = state.items.filter(DeskState.isBoardItem)
        let plan = DeskSequencing.compute(state, now: now)
        let boundary = nextDeferBoundary(in: state.items, after: now)
        return DeskCirculation(
            state: state, boardItems: boardItems, boardCountSummary: state.boardCountSummary,
            plan: plan,
            computedAt: now, nextDeferBoundary: boundary, timeZoneID: timeZoneID
        )
    }
}
