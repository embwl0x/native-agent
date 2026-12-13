import Foundation
// Blueprint: | `ProviderConnectionWrite.swift` | Provider connection credential request |

public struct ProviderConnectionWrite: Codable, Sendable, Equatable {
    public var id: String
    public var secret: Data?
    public var authMode: String
    public var defaultModel: String
    public var expectedRevision: String?
    public init(id: String, secret: Data?, authMode: String, defaultModel: String, expectedRevision: String?) {
        self.id = id
        self.secret = secret
        self.authMode = authMode
        self.defaultModel = defaultModel
        self.expectedRevision = expectedRevision
    }
}
