import Foundation
// Blueprint: | `CardAnswer.swift` | Exact card revision and submitted fields |

public struct CardAnswer: Codable, Sendable, Equatable {
    public var identity: CardIdentity
    public var choice: String
    public var fields: [String: PartFace.Value]
    public var secrets: [String: Data]
    public init(identity: CardIdentity, choice: String, fields: [String: PartFace.Value], secrets: [String: Data]) {
        self.identity = identity
        self.choice = choice
        self.fields = fields
        self.secrets = secrets
    }
}
