import Foundation
import NativeAgentShared
// Blueprint: | `ConversationApprovals.swift` | The approval IDs that keep a waiting question in the phone transcript |

enum ConversationApprovals {
    static func waiting(in session: String?, approvals: [ApprovalRequest]) -> Set<String> {
        guard let session else { return [] }
        return Set(approvals.compactMap {
            $0.chatOriginSessionId == session && $0.takenBack != true && $0.outcome == .pending ? $0.id : nil
        })
    }
}
