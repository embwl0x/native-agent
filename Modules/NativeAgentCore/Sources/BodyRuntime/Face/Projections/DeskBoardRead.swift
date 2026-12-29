import Foundation
import DeskCore
import NativeAgentShared
// Blueprint: | `DeskBoardRead.swift` | One circulation and job reading per revision, joined once for every view, with independently refreshed waiting and overview |

public struct DeskBoardRead: Sendable {
    public let revision: UInt64
    let circulation: DeskCirculation?
    public let deskError: String?
    public let agentJobs: DeskLaneState<AgentJob>
    let movement: DeskMovementPresentation
    public private(set) var overview: WorkOverview?
    public private(set) var waiting = WaitingList.Reading()

    public var deskState: DeskState? { circulation?.state }
    public var items: [DeskItem] { deskState?.items ?? [] }
    var boardItems: [DeskItem] { circulation?.boardItems ?? [] }
    var onUser: Set<String> { waiting.face.records }

    func reading(_ waiting: WaitingList.Reading, experiences: [Experience], unavailable: [String]) -> Self {
        var next = self
        next.waiting = waiting
        next.overview = WorkOverviewRead.project(board: next, experiences: experiences, unavailable: unavailable, now: Date())
        return next
    }

    init(revision: UInt64 = 0, circulation: DeskCirculation? = nil, deskError: String? = nil,
         agentJobs: DeskLaneState<AgentJob> = .rows([])) {
        self.revision = revision
        self.circulation = circulation
        self.deskError = deskError
        self.agentJobs = agentJobs
        movement = DeskMovementPresentation(agentJobs.items, items: circulation?.state.items ?? [])
    }
}
