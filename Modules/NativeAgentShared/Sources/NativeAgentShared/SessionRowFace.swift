import Foundation
// Blueprint: | `SessionRowFace.swift` | Conversation list row title, preview and unread state |

public struct SessionRowFace: FaceValue {
    public let title: String
    public let preview: String
    public let surface: String
    public let date: Date?
    public let isUnread: Bool
    public let isPinned: Bool?
    public let isRunning: Bool
    public let isPresent: Bool
    public let issue: String?

    public init(title: String, preview: String, surface: String, date: Date?, isUnread: Bool,
                isPinned: Bool?, isRunning: Bool, isPresent: Bool = true, issue: String? = nil) {
        self.title = title; self.preview = preview; self.surface = surface; self.date = date
        self.isUnread = isUnread; self.isPinned = isPinned; self.isRunning = isRunning; self.isPresent = isPresent
        self.issue = issue
    }
}
