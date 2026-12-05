import PersistenceCore
import MindCore
// Blueprint: | `HumanConversationSnapshot.swift` | Transcript extent and delivery provenance |

public struct HumanConversationSnapshot: Sendable {
    public let sessionID: String
    public let title: String
    public let source: String?
    public let revision: String?
    public let sourceRevision: String?
    public let lastMessageID: String?
    public let latestUserMessageID: String?
    public let route: TurnEnvelope?
    public let messages: [HistoryChatMessage]
    public let complete: Bool
    /// Readable user/assistant rows after the newest gap; older damage cannot make an intact requested tail partial.
    let intactRecentMessages: Int
    public let unavailableFields: [String: String]
    public let recentRead: JSONValue
}
