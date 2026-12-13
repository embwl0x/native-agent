import Foundation
import PersistenceCore
// Blueprint: | `MemoryManagerSettlement.swift` | Promise completion and settlement evidence |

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

    func deskReason(moment: String, turn: String?) -> String {
        let basis = switch evidence {
        case .personWords(let source): "person_words: \"" + source + "\""
        case .act(let id, let source): "act " + id + " (detail, turn " + (turn ?? moment) + "): \"" + source + "\""
        case .reply(let source): "reply: \"" + source + "\""
        }
        return outcome.rawValue + ": " + reason + " (" + moment + "; " + basis + ")"
    }

    public init(id: String, updatedAt: String, outcome: Outcome, evidence: Evidence, reason: String) {
        self.id = id; self.updatedAt = updatedAt; self.outcome = outcome; self.evidence = evidence; self.reason = reason
    }
}
