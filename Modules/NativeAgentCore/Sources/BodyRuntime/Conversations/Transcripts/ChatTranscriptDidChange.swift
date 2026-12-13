import Foundation
// Blueprint: | `ChatTranscriptDidChange.swift` | Typed transcript invalidation notification |

public struct ChatTranscriptDidChange: NotificationCenter.AsyncMessage {
    public typealias Subject = NSString
    public let sessionID: String

    public static func makeMessage(_ note: Notification) -> Self? {
        guard let sessionID = note.object as? String else { return nil }
        return Self(sessionID: sessionID)
    }

    public static func makeNotification(_ message: Self) -> Notification {
        Notification(name: name, object: message.sessionID)
    }
}
