// Blueprint: | `VisibleReplyTarget.swift` | Message and turn identity for a visible reply |

public struct VisibleReplyTarget: Codable, Sendable, Equatable {
    public var message: String
    public var turn: String
    public init(message: String, turn: String) { self.message = message; self.turn = turn }
}
