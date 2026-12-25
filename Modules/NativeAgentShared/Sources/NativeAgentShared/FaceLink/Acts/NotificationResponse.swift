import Foundation
// Blueprint: | `NotificationResponse.swift` | Notification response identity and selected action |

public struct NotificationResponse: Codable, Sendable, Equatable {
    public var press: UUID
    public var id: String?
    public var action: String
    public var text: String?
    public var category: String
    public var route: [String: String]
    public var title: String
    public var body: String
    public init(press: UUID = UUID(), id: String?, action: String, text: String?, category: String, route: [String: String], title: String, body: String) {
        self.press = press
        self.id = id
        self.action = action
        self.text = text
        self.category = category
        self.route = route
        self.title = title
        self.body = body
    }
}
