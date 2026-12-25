import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ApprovalExecution+TakenBack.swift` | An ask nobody answered that is taken back leaves everything that waited on it: the steps queued after it and its rows in the conversations; its record stays |

extension ApprovalExecution {
    private static let leftKey = "takenBack"

    public func takeBackOnEveryResolve() async {
        let events = await ApprovalLifecycleBus.shared.events()
        await Self.takeBackUnfinished(dataRoot: dataRoot)
        for await event in events where event.phase == .resolved && event.record.takenBack {
            guard !Task.isCancelled else { return }
            await Self.takeBackUnfinished(dataRoot: dataRoot)
            guard let record = try? await ApprovalInbox(root: dataRoot).get(event.record.id) else { continue }
            _ = await Self.reconcileUnappliedApprovalExecutions(kinds: approvalExecutors(turn: nil), records: [record])
            _ = await reconcileUnappliedConnectorActionApprovals(dataRoot: dataRoot, records: [record])
        }
    }

    static func takeBackUnfinished(dataRoot: URL) async {
        do {
            for record in try await ApprovalInbox(root: dataRoot).list(filter: .resolved)
            where record.takenBack && !record.isAgentsOwnDecision && record.chatCard?.objectValue?[leftKey] != .bool(true) {
                guard !Task.isCancelled else { return }
                await settle { await takeBack(record, dataRoot: dataRoot) }
            }
        } catch { nativeLog("[approvals] asks taken back could not be read: %@", error.localizedDescription) }
    }

    private static func takeBack(_ record: ApprovalRecord, dataRoot: URL) async {
        let inbox = ApprovalInbox(root: dataRoot)
        do {
            _ = await AgentScreen.resume(card: record.id, decision: AgentScreen.takenBack, completed: false, handOff: false, dataRoot: dataRoot)
            try await ApprovalChatCards.takeBack(record.id, dataRoot: dataRoot)
            if record.payload.objectValue?["toolName"] == .string("agent_message") {
                _ = try AgentConversationStore(dataRoot: dataRoot).records()
                AgentConversationRunning.shared.changed()
            }
            if record.executedAction == nil, let replay = chatToolApprovalReplay(from: record) {
                try await inbox.annotateExecution(record.id, executedAction: ToolNotRunStatus.approvalCanceled.reporting(.object([
                    "op": .string("chat_tool_approval_canceled"), "tool": .string(replay.toolName), "surface": .string(replay.surface),
                ])), detail: ToolNotRunStatus.approvalCanceled.sentence(), onlyIfMissing: true)
            }
            try await inbox.markChatCard(record.id, [leftKey: .bool(true)])
        } catch { nativeLog("[approvals] ask %@ was taken back but still shows somewhere: %@", record.id, error.localizedDescription) }
    }
}
