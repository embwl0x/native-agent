// Blueprint: | `QuietChatSessionScope.swift` | Conversation scope for a mounted chat command |

public struct QuietChatSessionScope: Sendable {
    public var selectedSessionID: String
    public var detachedSessionIDs: Set<String>
    public init(selectedSessionID: String, detachedSessionIDs: Set<String>) {
        self.selectedSessionID = selectedSessionID
        self.detachedSessionIDs = detachedSessionIDs
    }
}
