import NativeAgentCore
import DeskCore
import NativeAgentShared
import Foundation
import PersistenceCore
// Blueprint: | `ToolDispatcher+DelegationStatus.swift` | `ToolDispatcher` `impl_delegation_status` |


extension ToolDispatcher {

    func impl_delegation_status(context: ActionContext, input: DelegationStatusArgs) async throws -> JSONValue {
        let turn = context.turn, invocation = context.invocation
        let agent = try Self.delegationStatusAgentFilter(conversation: invocation.conversation, input.agent, dataRoot: dataRoot)
        let detail = input.detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let detail, AgentJob.isID(detail) || detail.range(of: #"^job-[0-9a-f]{8}$"#, options: .regularExpression) != nil {
            guard input.project == nil, input.limit == nil, input.offset == nil else {
                throw ToolFailureError("For one job omit project, limit and offset.", argumentPath: "detail", effects: .none, status: .refused)
            }
            let workspace = ChatWorkspaceBinding.operation(turn: turn, invocation: invocation, jobs: jobStore)
            return try await AgentJobs.answer(tool: "agent_read", id: detail, agent: agent, destination: nil, surface: context.surface,
                turn: turn, audience: .init(workspace, scope: turn.verifiedSessionID, root: dataRoot), dataRoot: dataRoot)
        }
        let mode = detail?.lowercased()
        guard mode == nil || ["now", "compact", "full"].contains(mode ?? "") else {
            throw ToolFailureError("detail takes now, compact, full or a job ID.", argumentPath: "detail", effects: .none, code: "invalid_input", status: .refused)
        }
        if mode == "now" || input.project != nil {
            let workspace = ChatWorkspaceBinding.operation(turn: turn, invocation: invocation, jobs: jobStore)
            let audience = AgentScreen.WorkAudience(workspace, scope: turn.verifiedSessionID, root: dataRoot).opened
            guard Presences.shown(to: turn) else {
                throw JobRefusal("I need a trusted conversation with file access to read across sessions.")
            }
            let origin = SecurityOriginContext.currentTurn(turn: turn, surface: context.surface)
            let permission = await SecurityCenter(dataRoot: dataRoot).drivenAgentLaunchPermission(origin: origin, turn: turn)
            if case .denied(let reason) = permission { throw JobRefusal(reason) }
            let files = try await fullMacToolAccess(turn: turn, surface: context.surface).fileOpsAllowed
            return try await WorkGiven.now(workspace: workspace, audience: audience, turn: turn, root: dataRoot, surface: context.surface, agent: agent, input: input,
                                           files: files && permission == .fullMac && !turn.fileAccessCeiling.workspace)
        }
        let reach = turn.reach
        let page = try WorkGiven.read(store: jobStore, dataRoot: dataRoot, turn: turn, agent: agent,
            limit: reach.rows(input.limit, usual: 8, most: 12), offset: max(0, input.offset ?? 0), reach: reach,
            settled: mode != nil, whole: mode == "full")
        return try page.answer(status: page.status)
    }

    static func delegationStatusAgentFilter(conversation: AgentConversationContext, _ agent: String?, dataRoot: URL) throws -> String? {
        guard let s = agent else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "all" { return nil }
        let named = try AgentConversationRouting.namingSavedContact(conversation: conversation, "agent_read", ["agent": .string(trimmed)],
            dataRoot: dataRoot)
        if case .string(let target)? = named["agent"] { return target }
        return trimmed
    }
}
