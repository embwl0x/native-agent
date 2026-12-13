// Blueprint: | `ProviderTestReply.swift` | Provider connection test outcome |

public struct ProviderTestReply: Codable, Sendable {
    public var result: ProviderTestResult
    public var credentialReady: Bool
    public var credentialMatches: Bool
    public init(result: ProviderTestResult, credentialReady: Bool, credentialMatches: Bool) {
        self.result = result
        self.credentialReady = credentialReady
        self.credentialMatches = credentialMatches
    }
}
