import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
// Blueprint: | `ApprovedChatToolReplay+Matching.swift` | Match approved replay to the admitted call |

extension ApprovedChatToolReplay {
    package func matches(turn: Turn,
        tool: String,
        surface: String,
        input: [String: JSONValue],
        verifiedSessionID: String?
    ) -> Bool {
        !approvalID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && CanonicalToolNameDispatcher.canonical(self.tool)
                == CanonicalToolNameDispatcher.canonical(tool)
            && self.surface == surface
            && self.input == input
            && self.verifiedSessionID == verifiedSessionID
            && verifiedChatID == turn.envelope?.verifiedChatId
            && verifiedUserID == turn.envelope?.verifiedUserId
    }
}
