import Foundation
// Blueprint: | `DeskCirculation.swift` | The Desk as a page reads it: the board, its counts and the plan, good until the next deferral ends |

public struct DeskCirculation: Sendable {
    public let state: DeskState
    public let boardItems: [DeskItem]
    public let boardCountSummary: String
    public let plan: DeskSequencing.Plan
    package let computedAt: Date
    package let timeZoneID: String

    package func planValid(at now: Date, timeZoneID: String = TimeZone.current.identifier) -> Bool {
        timeZoneID == self.timeZoneID && now >= computedAt && (plan.nextDeferBoundary.map { now < $0 } ?? true)
    }

    package func sequencingPlan(at now: Date, timeZoneID: String = TimeZone.current.identifier) -> DeskSequencing.Plan {
        planValid(at: now, timeZoneID: timeZoneID) ? plan : DeskSequencing.compute(state, now: now)
    }

    static func build(state: DeskState, now: Date, timeZoneID: String) -> DeskCirculation {
        DeskCirculation(state: state, boardItems: state.items.filter(DeskState.isBoardItem), boardCountSummary: state.boardCountSummary,
                        plan: DeskSequencing.compute(state, now: now), computedAt: now, timeZoneID: timeZoneID)
    }
}
