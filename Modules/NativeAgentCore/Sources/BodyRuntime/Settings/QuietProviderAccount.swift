// Blueprint: | `QuietProviderAccount.swift` | Provider account facts used in Settings |

public struct QuietProviderAccount: Sendable {
    public let id: String
    public let authState: String
    public let eligible: Bool
    public let models: [QuietProviderModel]

    public init(id: String, authState: String, eligible: Bool, models: [QuietProviderModel]) {
        self.id = id
        self.authState = authState
        self.eligible = eligible
        self.models = models
    }
}
