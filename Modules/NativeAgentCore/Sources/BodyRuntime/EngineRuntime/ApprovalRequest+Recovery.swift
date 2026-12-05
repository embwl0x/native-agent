import NativeAgentShared
import MacNerves
// Blueprint: | `ApprovalRequest+Recovery.swift` | Project retained approval decisions and recovery routes |

extension ApprovalRequest {
    public init(record: ApprovalRecord) {
        let outcome = record.executedAction.map { _ in record.executionResultClass }
        let summary = record.executedAction.map { _ in record.decisionWords }
        self.init(
            id: record.id,
            title: record.title,
            action: record.action,
            risk: record.risk,
            reason: record.reason,
            status: record.status,
            createdAt: record.createdAt,
            resolvedAt: record.resolvedAt,
            decision: record.decision,
            payloadPreview: record.payloadPreview,
            localOnly: record.localOnly,
            remoteResolvable: record.remoteResolvable,
            // Route the phone card to the conversation that received the approval’s chat card, or its originating conversation.
            chatOriginSessionId: record.chatCardSessionId ?? record.chatOriginSessionId,
            lastRequestedAt: record.lastRequestedAt,
            executionOutcome: outcome?.rawValue,
            executionSummary: summary?.isEmpty == false ? summary : nil
        )
    }
}
