import Foundation
import PersistenceCore
// Blueprint: | `MemoryManagerSettlement.swift` | Promise completion and settlement evidence |

/// The shared judgment retains how work ended, what proves it and the exact row revision it reviewed.
public struct MemoryManagerSettlement: Codable, Sendable {
    public enum Outcome: String, Codable, Sendable { case done, letGo = "let_go" }
    public enum Evidence: Codable, Sendable {
        case personWords(String)
        case act(id: String, source: String)
        case reply(String)

        public var basis: String {
            switch self {
            case .personWords: "person_words"
            case .act: "act"
            case .reply: "reply"
            }
        }
    }
    public let id: String
    public let updatedAt: String
    public let outcome: Outcome
    public let evidence: Evidence
    public let reason: String

    public init(id: String, updatedAt: String, outcome: Outcome, evidence: Evidence, reason: String) {
        self.id = id; self.updatedAt = updatedAt; self.outcome = outcome; self.evidence = evidence; self.reason = reason
    }
}
