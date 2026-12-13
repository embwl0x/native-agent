import Foundation
// Blueprint: | `ProviderTestRequest.swift` | Provider test connection and model selection |

public struct ProviderTestRequest: Codable, Sendable, Equatable {
    public var id: String
    public var authMode: String
    public var secret: Data?
    public var displayedRevision: String?
    public init(id: String, authMode: String, secret: Data?, displayedRevision: String?) {
        self.id = id
        self.authMode = authMode
        self.secret = secret
        self.displayedRevision = displayedRevision
    }
}
