import Foundation
// Blueprint: | `ConnectorCredentialWrite.swift` | Credential input for a connected account |

public struct ConnectorCredentialWrite: Codable, Sendable, Equatable {
    public var operation: UUID
    public var id: String
    public var fields: [String: Data]
    public init(operation: UUID, id: String, fields: [String: Data]) {
        self.operation = operation
        self.id = id
        self.fields = fields
    }
}
