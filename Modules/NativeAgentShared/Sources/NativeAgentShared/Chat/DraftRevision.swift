import Foundation
// Blueprint: | `DraftRevision.swift` | The answer and version opened in Revise, with the visible draft as it stood before the edit. The user row itself holds the edit |

public struct DraftRevision: Codable, Hashable, Sendable {
    public static let key = "draftRevision"

    public let answer: String
    public let version: String
    public let original: String

    public init(answer: String, original: String) {
        self.answer = answer
        self.original = TurnSecretRedactor.redactText(original)
        version = SHA256Hex.of(utf8: self.original)
    }
}
