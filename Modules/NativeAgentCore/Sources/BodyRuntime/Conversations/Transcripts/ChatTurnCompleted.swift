import Foundation
// Blueprint: | `ChatTurnCompleted.swift` | Typed terminal-turn notification |

public struct ChatTurnCompleted: NotificationCenter.MainActorMessage {
    public typealias Subject = NSString
    public let sessionID: String?

    @MainActor public static func post(sessionID: String?) {
        let message = Self(sessionID: sessionID)
        if let sessionID {
            NotificationCenter.default.post(message, subject: sessionID as NSString)
        } else {
            NotificationCenter.default.post(message)
        }
    }
}
