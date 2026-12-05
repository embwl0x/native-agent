import Foundation
// Blueprint: | `CognitiveCareLine.swift` | Presented care and exact judgment identity |

public struct CognitiveCareLine: Codable, Sendable, Equatable {
    public let key: String
    public let id: UUID
    public let text: String

    public init(key: String, id: UUID, text: String) {
        self.key = key
        self.id = id
        self.text = text
    }
}
