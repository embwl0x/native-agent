// Blueprint: | `ContactMessageStanding.swift` | The words a sent message's standing is shown in, and what pressing them says |

public struct ContactMessageStanding: Codable, Sendable, Equatable {
    public var word: String
    public var detail: String?

    public init(word: String, detail: String? = nil) {
        (self.word, self.detail) = (word, detail)
    }
}
