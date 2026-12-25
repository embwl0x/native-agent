import NativeAgentShared
import PersistenceCore
// Blueprint: | `ProvidersFacade+Kinds.swift` | `ProviderEntry`: one AI account as the provider actions answer and take it; the account list and a connection test's answers |

public struct ProviderEntry: DoorThing {
    public static let kind = "provider"

    public let id: String
    public let name: String
    public let connected: Bool
    public let models: [String]
    public let modelsNote: String?
    public let modelsFetched: String?
    public let fallbackModel: String?
    public let authState: String
    public let detail: String
    public let changed: Bool?

    init(_ account: ProviderInfo) {
        self.init(account, connected: account.auth_status.eligible, fallbackModel: account.default_model, authState: account.auth_status.state,
                  detail: account.auth_status.detail)
    }

    init(_ account: ProviderInfo, connected: Bool, fallbackModel: String?, authState: String, detail: String, changed: Bool? = nil) {
        id = account.provider_id
        name = account.display_name
        self.connected = connected
        models = connected ? account.offeredModels.map(\.id) : []
        modelsNote = account.models_note
        modelsFetched = account.models_fetched
        self.fallbackModel = fallbackModel
        self.authState = authState
        self.detail = detail
        self.changed = changed
    }
}

public struct ProvidersAnswer: DoorAnswer {
    public let accounts: [ProviderEntry]
    public let detail: String?
    public let readBackAt: String?
}

public struct ProviderTestAnswer: DoorAnswer {
    public let works: Bool?
    public let tested: Bool
    public let id: String
    public let name: String
    public let modelUsed: String?
    public let detail: String
}
