import Foundation
// Blueprint: | `GrokCredentialWrite.swift` | Submitted Grok credential fields |

public struct GrokCredentialWrite: Codable, Sendable, Equatable {
    public var operation: UUID
    public var contact: String
    public var secret: Data
    public init(operation: UUID, contact: String, secret: Data) {
        self.operation = operation
        self.contact = contact
        self.secret = secret
    }
}
