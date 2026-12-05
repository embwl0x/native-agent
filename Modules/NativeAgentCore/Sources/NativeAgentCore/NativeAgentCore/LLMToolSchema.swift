import Foundation
// Blueprint: | `LLMToolSchema.swift` | Tool schema and declared local effects |

/// Offered JSON schema and its local effect declaration. Policy fields never enter CodingKeys; adapters retain the same provider-visible contract.
public struct LLMToolSchema: Sendable, Codable, Equatable {
    public let name: String
    public let description: String
    /// Local catalog prose carried with the turn's volatile context, outside the provider's tool contract.
    public var volatileCatalogAppendix = ""
    /// Retain canonical JSON-Schema bytes so every adapter offers the same argument contract.
    public let parametersJSON: Data
    public let toolClass: ToolClass?
    public let reach: ToolReach
    public let capabilities: CapabilitySet
    public let effectInputPolicy: ToolEffectInputPolicy
    /// Local app/axis declaration; absent for tools without a Mac integration and never sent to providers.
    public let macIntegration: MacIntegrationAccess?
    /// A create: the field of its own receipt that carries the id of the thing its call brought into being.
    public let makes: String?
    /// A removal of one thing: the field of its input that names the thing it removes. Removing what the agent's own create made
    /// (`makes`) is the agent undoing its own act.
    public let removes: String?

    public init(
        name: String,
        toolClass: ToolClass? = nil,
        reach: ToolReach = .agent,
        capabilities: CapabilitySet? = nil,
        effectInputPolicy: ToolEffectInputPolicy = .fixed,
        macIntegration: MacIntegrationAccess? = nil,
        makes: String? = nil,
        removes: String? = nil,
        description: String,
        parametersJSON: Data
    ) {
        self.name = name
        self.description = description
        self.parametersJSON = parametersJSON
        self.toolClass = toolClass
        self.reach = reach
        self.capabilities = capabilities ?? toolClass?.baseCapabilities ?? []
        self.effectInputPolicy = effectInputPolicy
        self.macIntegration = macIntegration
        self.makes = makes
        self.removes = removes
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, parametersJSON
    }

    /// The offered contract; the class is policy, not part of it.
    public static func == (lhs: LLMToolSchema, rhs: LLMToolSchema) -> Bool {
        lhs.name == rhs.name && lhs.description == rhs.description
            && lhs.parametersJSON == rhs.parametersJSON
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.description = try container.decode(String.self, forKey: .description)
        self.parametersJSON = try container.decode(Data.self, forKey: .parametersJSON)
        self.toolClass = nil
        self.reach = .person
        self.capabilities = []
        self.effectInputPolicy = .fixed
        self.macIntegration = nil
        self.makes = nil
        self.removes = nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(description, forKey: .description)
        try container.encode(parametersJSON, forKey: .parametersJSON)
    }
}
