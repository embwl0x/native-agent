import Foundation
// Blueprint: | `CognitiveCareLine.swift` | Presented care, its open questions in the order shown and exact judgment identity |

public struct CognitiveCareLine: Codable, Sendable, Equatable {
    public let key: String
    public let id: UUID
    public let text: String
    public let questions: [CognitiveCare.Question]?

    public init(key: String, id: UUID, text: String, questions: [CognitiveCare.Question]? = nil) {
        self.key = key
        self.id = id
        self.text = text
        self.questions = questions
    }
}
