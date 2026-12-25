import Foundation
// Blueprint: | `LLMToolSchema.swift` | Tool schema, declared local effects and whose words the answer holds |

public struct LLMToolSchema: Sendable, Codable, Equatable {
    public let name: String
    public let description: String
    public var volatileCatalogAppendix = ""
    public let parametersJSON: Data
    public let toolClass: ToolClass?
    public let reach: ToolReach
    public let capabilities: CapabilitySet
    public let effectInputPolicy: ToolEffectInputPolicy
    public let macIntegration: MacIntegrationAccess?
    public let makes: String?
    public let removes: String?
    public var whose: WhoseWords?

    public init(
        name: String,
        toolClass: ToolClass? = nil,
        reach: ToolReach = .agent,
        capabilities: CapabilitySet? = nil,
        effectInputPolicy: ToolEffectInputPolicy = .fixed,
        macIntegration: MacIntegrationAccess? = nil,
        makes: String? = nil,
        removes: String? = nil,
        whose: WhoseWords? = nil,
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
        self.whose = whose
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, parametersJSON
    }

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
        self.whose = nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(description, forKey: .description)
        try container.encode(parametersJSON, forKey: .parametersJSON)
    }
}
