import Foundation
// Blueprint: | `OAuthPresentationRequest.swift` | Authorization URL and presentation identity |

public struct OAuthPresentationRequest: Codable, Sendable, Equatable {
    public var operation: UUID
    public var provider: String
    public var authorizationURL: String
    public var callbackScheme: String
    public init(operation: UUID, provider: String, authorizationURL: String, callbackScheme: String) {
        self.operation = operation
        self.provider = provider
        self.authorizationURL = authorizationURL
        self.callbackScheme = callbackScheme
    }
}
