import Foundation
import PersistenceCore
// Blueprint: | `ReplyCompletionLedger+Locations.swift` | Completion receipt locations for Claude, contact and human replies. |

extension ReplyCompletionLedger {
    static func claudeReplies(dataRoot: URL) -> Self {
        let root = InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot)
        return Self(receiptURL: root.appendingPathComponent("claude-bridge/message-replies.jsonl"), dataRoot: dataRoot)
    }

    static func contactReplies(dataRoot: URL) -> Self {
        Self(receiptURL: dataRoot.appendingPathComponent("agent-conversations/completions.jsonl"),
             ownerInstanceId: processOwnerInstanceId, dataRoot: dataRoot)
    }

    static func humanReplies(dataRoot: URL, ownerInstanceId: String = ReplyCompletionLedger.processOwnerInstanceId) -> Self {
        Self(receiptURL: dataRoot.appendingPathComponent("chat/human-reply-delivery/receipts.jsonl"),
             ownerInstanceId: ownerInstanceId, dataRoot: dataRoot)
    }
}
