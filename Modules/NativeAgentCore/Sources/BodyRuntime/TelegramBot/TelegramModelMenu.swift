import ProviderRouting
// Blueprint: | `TelegramModelMenu.swift` | Telegram model choices, current route and callback selection mapping. |

public struct TelegramModelMenu: Sendable, Equatable {
    public let surface: String
    public let currentModel: String
    public let currentProvider: String
    public let providers: [TelegramModelProviderChoice]

    public init(
        surface: String,
        currentModel: String,
        currentProvider: String,
        providers: [TelegramModelProviderChoice]
    ) {
        self.surface = surface
        self.currentModel = currentModel
        self.currentProvider = currentProvider
        self.providers = providers
    }

    public var catalogIssues: String {
        providers.compactMap { $0.catalogIssue }.joined(separator: "\n")
    }

    public var currentCapabilities: (reasoningEfforts: [String]?, supportsFast: Bool?) {
        get throws {
            guard let provider = providers.first(where: { Self.providerIDsMatch($0.id, currentProvider) }) else {
                throw ProviderRoutingError.configurationFailed("The selected provider is unavailable. Read Providers.")
            }
            if let issue = provider.catalogIssue { throw ProviderRoutingError.configurationFailed(issue) }
            guard let model = provider.models.first(where: { $0.id == currentModel }) else {
                throw ProviderRoutingError.configurationFailed("The selected model is absent from its checked catalog. Refresh models in Providers.")
            }
            return (model.supportedReasoningEfforts, model.supportsFast)
        }
    }

    public static func providerIDsMatch(_ lhs: String, _ rhs: String) -> Bool {
        lhs == rhs
    }

}

public struct TelegramModelProviderChoice: Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let isCurrent: Bool
    public let models: [TelegramModelChoice]
    public let catalogIssue: String?

    public init(
        id: String,
        displayName: String,
        isCurrent: Bool = false,
        models: [TelegramModelChoice],
        catalogIssue: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.isCurrent = isCurrent
        self.models = models
        self.catalogIssue = catalogIssue
    }
}

public struct TelegramModelChoice: Sendable, Equatable {
    public let id: String
    public let name: String
    public let isCurrent: Bool
    public let supportedReasoningEfforts: [String]?
    public let supportsFast: Bool?

    public init(
        id: String,
        name: String,
        isCurrent: Bool = false,
        supportedReasoningEfforts: [String]?,
        supportsFast: Bool?
    ) {
        self.id = id
        self.name = name
        self.isCurrent = isCurrent
        self.supportedReasoningEfforts = supportedReasoningEfforts
        self.supportsFast = supportsFast
    }
}
