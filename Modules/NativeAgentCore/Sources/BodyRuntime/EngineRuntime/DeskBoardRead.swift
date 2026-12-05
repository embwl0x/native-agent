// Share one retained revision; each source keeps its own failure without blanking siblings.

import Foundation
import PersistenceCore
import DeskCore
import NativeAgentShared
import MacNerves
// Blueprint: | `DeskBoardRead.swift` | Checked Desk snapshot and independent source failures |

public struct DeskBoardRead: Sendable {
    public var revision: UInt64 = 0
    public var deskState: DeskState?
    public var deskError: String?
    public var agentJobs: DeskLaneState<AgentJob> = .rows([])
    public var overview: WorkOverview?

    public var approvals: Result<[ApprovalRecord], Error> = .success([])
    public var inbox: Result<[InboxItemRecord], Error> = .success([])

    public var items: [DeskItem] { deskState?.items ?? [] }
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
