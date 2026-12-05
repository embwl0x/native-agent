import NativeAgentShared
// Blueprint: | `InboxActionVocabulary+ApprovalDecisions.swift` | Approval decisions within the signed Inbox action vocabulary. |

extension InboxActionVocabulary {
    static func isApprovalDecision(_ action: String) -> Bool {
        ["approve", "approve_task", "reject"].contains(action)
    }
}
