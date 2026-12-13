// Blueprint: | `MessageActionFace.swift` | Message identity and retry and remember availability |

public struct MessageActionFace: Codable, Sendable, Equatable {
    public var message: String
    public var canRetry: Bool
    public var canRemember: Bool
    public init(message: String, canRetry: Bool, canRemember: Bool) {
        self.message = message
        self.canRetry = canRetry
        self.canRemember = canRemember
    }
}
