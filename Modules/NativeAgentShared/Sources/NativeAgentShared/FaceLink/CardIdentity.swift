// Blueprint: | `CardIdentity.swift` | Card identity and exact revision |

public struct CardIdentity: Codable, Sendable, Equatable {
    public var card: String
    public var session: String
    public var revision: Int
    public init(card: String, session: String, revision: Int) {
        self.card = card
        self.session = session
        self.revision = revision
    }
}
