
import Foundation
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `DeskBoardRead.swift` | Checked Desk snapshot, what waits on the user as it stood, and independent source failures |

public struct DeskBoardRead: Sendable {
    public var revision: UInt64 = 0
    public var deskState: DeskState?
    public var deskError: String?
    public var agentJobs: DeskLaneState<AgentJob> = .rows([])
    public var overview: WorkOverview?

    public var waiting = WaitingList.Reading()

    public var items: [DeskItem] { deskState?.items ?? [] }
    var onUser: Set<String> { waiting.face.records }
    public init(
        deskState: DeskState? = nil,
        deskError: String? = nil,
        agentJobs: DeskLaneState<AgentJob> = .rows([])
    ) {
        self.deskState = deskState
        self.deskError = deskError
        self.agentJobs = agentJobs
    }

}
