import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `Door+ApprovalReach.swift` | Resolve the user's conversation and verified transport doors for an approval |

extension Door {
    public static func asking(thread: Door?, unless origin: String?, dataRoot: URL, telegramDoor: () throws -> Door?) throws -> [Door] {
        let telegram = thread.map { if case .telegram = $0 { true } else { false } } == true ? nil : try telegramDoor()
        return person(thread: thread) + [telegram, try usersConversation(unless: origin, dataRoot: dataRoot)].compactMap { $0 }
    }

    /// The user's own conversation as a matter's door: the anchored direct conversation, unless the matter was raised there (its own row
    /// already holds the card). One rule for every ask that reaches the user, approvals and interactions alike.
    public static func usersConversation(unless origin: String?, dataRoot: URL) throws -> Door? {
        guard let anchor = try ConversationAnchor.checkedCurrent(dataRoot: dataRoot)?.sessionId,
              NativeAgentChatSessionID.normalizedPathComponent(anchor) == anchor,
              origin != anchor else { return nil }
        return .conversation(anchor)
    }
}
