// Blueprint: | `SaidWords.swift` | `SaidWords`: the newest thing the agent said to the user in a conversation, known by its turn (its message when it has none), which settlement does not change; the message that draws it, whether it is still being written, its length, and whether it asks something or the conversation waits on the user |

public struct SaidWords: Codable, Sendable, Equatable {
    public var id: String
    public var message: String
    public var writing: Bool
    public var length: Int
    public var asks: Bool

    public init(id: String, message: String, writing: Bool, length: Int, asks: Bool) {
        self.id = id
        self.message = message
        self.writing = writing
        self.length = length
        self.asks = asks
    }
}
