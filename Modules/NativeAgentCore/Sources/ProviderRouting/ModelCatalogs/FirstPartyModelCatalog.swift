import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `FirstPartyModelCatalog.swift` | `FirstPartyModelCatalog`: shipped floor rows, route contracts, effective lookups and one output allowance |

public struct FirstPartyModelDescriptor: Sendable, Equatable {
    public let id: String
    public let name: String
    public let contextLength: Int
    public let supportsStreaming: Bool
    public let supportsVision: Bool
    public let supportsTools: Bool
    public let supportsJSONMode: Bool
    public let defaultReasoningEffort: String
    public let supportedReasoningEfforts: [String]
    public let supportsFast: Bool
    public let supportsMidConversationSystem: Bool
    public let adaptiveThinking: Bool
    public let usesResponses: Bool
    public let reasoningWire: ReasoningWire
    public let maxOutputTokens: Int?
    public let controlsNote: String?

    public enum ReasoningWire: Sendable, Equatable {
        case effort
        case thinkingSwitch
    }

    public init(
        id: String,
        name: String,
        contextLength: Int,
        supportsStreaming: Bool = true,
        supportsVision: Bool = true,
        supportsTools: Bool = true,
        supportsJSONMode: Bool = false,
        defaultReasoningEffort: String,
        supportedReasoningEfforts: [String],
        supportsFast: Bool = false,
        supportsMidConversationSystem: Bool = false,
        adaptiveThinking: Bool = true,
        usesResponses: Bool = false,
        reasoningWire: ReasoningWire = .effort,
        maxOutputTokens: Int? = nil,
        controlsNote: String? = nil
    ) {
        self.id = id
        self.name = name
        self.contextLength = contextLength
        self.supportsStreaming = supportsStreaming
        self.supportsVision = supportsVision
        self.supportsTools = supportsTools
        self.supportsJSONMode = supportsJSONMode
        self.defaultReasoningEffort = defaultReasoningEffort
        self.supportedReasoningEfforts = supportedReasoningEfforts
        self.supportsFast = supportsFast
        self.supportsMidConversationSystem = supportsMidConversationSystem
        self.adaptiveThinking = adaptiveThinking
        self.usesResponses = usesResponses
        self.reasoningWire = reasoningWire
        self.maxOutputTokens = maxOutputTokens
        self.controlsNote = controlsNote
    }

    func withLimits(id: String, contextLength stated: Int?, maxOutputTokens statedOutput: Int?) -> FirstPartyModelDescriptor {
        FirstPartyModelDescriptor(
            id: id, name: name, contextLength: Self.tighter(contextLength, stated) ?? 0, supportsStreaming: supportsStreaming,
            supportsVision: supportsVision, supportsTools: supportsTools, supportsJSONMode: supportsJSONMode,
            defaultReasoningEffort: defaultReasoningEffort, supportedReasoningEfforts: supportedReasoningEfforts, supportsFast: supportsFast,
            supportsMidConversationSystem: supportsMidConversationSystem, adaptiveThinking: adaptiveThinking, usesResponses: usesResponses,
            reasoningWire: reasoningWire, maxOutputTokens: Self.tighter(maxOutputTokens, statedOutput), controlsNote: controlsNote)
    }

    static func tighter(_ lhs: Int?, _ rhs: Int?) -> Int? {
        switch (lhs, rhs) {
        case let (left?, right?): min(left, right)
        case let (left?, nil): left
        case let (nil, right?): right
        case (nil, nil): nil
        }
    }

    public var providerModelInfo: ProviderModelInfo {
        ProviderModelInfo(
            id: id, name: name, context_length: contextLength, supports_streaming: supportsStreaming, supports_vision: supportsVision,
            supports_tools: supportsTools, supports_json_mode: supportsJSONMode, default_reasoning_effort: defaultReasoningEffort,
            supported_reasoning_efforts: supportedReasoningEfforts, supports_fast: supportsFast, controls_note: controlsNote)
    }

    public func providerJSON() -> [String: JSONValue] {
        var row: [String: JSONValue] = [
            "id": .string(id),
            "name": .string(name),
            "context_length": .int(Int64(contextLength)),
            "supports_streaming": .bool(supportsStreaming),
            "supports_vision": .bool(supportsVision),
            "supports_tools": .bool(supportsTools),
            "supports_json_mode": .bool(supportsJSONMode),
            "default_reasoning_effort": .string(defaultReasoningEffort),
            "supported_reasoning_efforts": .array(supportedReasoningEfforts.map { .string($0) }),
            "supports_fast": .bool(supportsFast),
            "supports_mid_conversation_system": .bool(supportsMidConversationSystem),
        ]
        if let controlsNote { row["controls_note"] = .string(controlsNote) }
        return row
    }
}

public enum FirstPartyModelCatalog {
    public static let gpt6AstraModelID = "gpt-6-astra"
    public static let publicGPT6AstraEfforts = ["low", "medium", "high", "xhigh", "max"]
    public static let publicGPT56Efforts = ["none", "low", "medium", "high", "xhigh", "max"]
    public static let fullClaudeEfforts = ["low", "medium", "high", "xhigh", "max"]
    public static let claude46Efforts = ["low", "medium", "high", "max"]
    public static let grok45Efforts = ["low", "medium", "high"]
    public static let publicGPT5Efforts = ["none", "low", "medium", "high", "xhigh"]
    public static let publicGPTProEfforts = ["medium", "high", "xhigh"]

    public static let publicOpenAIModels: [FirstPartyModelDescriptor] = [
        .init(id: "gpt-6.3-astra", name: "GPT-6.3-Astra", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT6AstraEfforts, supportsFast: true, usesResponses: true, maxOutputTokens: 128_000),
        .init(id: "gpt-6.2-astra", name: "GPT-6.2-Astra", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT6AstraEfforts, supportsFast: true, usesResponses: true, maxOutputTokens: 128_000),
        .init(id: "gpt-6.2-sol", name: "GPT-6.2-Sol", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT6AstraEfforts, supportsFast: true, usesResponses: true, maxOutputTokens: 128_000),
        .init(id: "gpt-5.6", name: "GPT-5.6 (Sol alias)", contextLength: 400_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT56Efforts, supportsFast: true),
        .init(id: "gpt-5.6-sol", name: "GPT-5.6 Sol", contextLength: 400_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT56Efforts, supportsFast: true),
        .init(id: "gpt-5.6-terra", name: "GPT-5.6 Terra", contextLength: 400_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT56Efforts, supportsFast: true),
        .init(id: "gpt-5.6-luna", name: "GPT-5.6 Luna", contextLength: 400_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT56Efforts, supportsFast: true),
        .init(id: "gpt-6.1-sol", name: "GPT-6.1-Sol", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT6AstraEfforts, supportsFast: true, usesResponses: true),
        .init(id: "gpt-6.1-terra", name: "GPT-6.1-Terra", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT56Efforts, supportsFast: true, usesResponses: true, maxOutputTokens: 128_000),
        .init(id: "gpt-6-sol", name: "GPT-6-Sol", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT56Efforts, supportsFast: true, usesResponses: true),
        .init(id: gpt6AstraModelID, name: "GPT-6-Astra", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT6AstraEfforts, supportsFast: true, usesResponses: true),
        .init(id: "gpt-6-luna", name: "GPT-6-Luna", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT56Efforts, supportsFast: true, usesResponses: true),
        .init(id: "gpt-5.5", name: "GPT-5.5", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT5Efforts, supportsFast: true, maxOutputTokens: 128_000),
        .init(id: "gpt-5.5-pro", name: "GPT-5.5 Pro", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPTProEfforts, usesResponses: true, maxOutputTokens: 128_000),
        .init(id: "gpt-5.4", name: "GPT-5.4", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT5Efforts, supportsFast: true, maxOutputTokens: 128_000),
        .init(id: "gpt-5.4-pro", name: "GPT-5.4 Pro", contextLength: 1_050_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPTProEfforts, usesResponses: true, maxOutputTokens: 128_000),
        .init(id: "gpt-5.4-mini", name: "GPT-5.4 Mini", contextLength: 400_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT5Efforts, supportsFast: true, maxOutputTokens: 128_000),
        .init(id: "gpt-5.2", name: "GPT-5.2", contextLength: 400_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPT5Efforts, supportsFast: true, maxOutputTokens: 128_000),
        .init(id: "gpt-5.2-pro", name: "GPT-5.2 Pro", contextLength: 400_000, supportsJSONMode: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: publicGPTProEfforts, usesResponses: true, maxOutputTokens: 128_000),
    ]

    public static let anthropicModels: [FirstPartyModelDescriptor] = [
        .init(id: "claude-opus-5-6", name: "Claude Opus 5.6", contextLength: 1_000_000, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: fullClaudeEfforts, supportsMidConversationSystem: true, maxOutputTokens: 128_000),
        .init(id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6", contextLength: 1_000_000, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: fullClaudeEfforts, supportsMidConversationSystem: true, maxOutputTokens: 128_000),
        .init(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", contextLength: 1_000_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: fullClaudeEfforts),
        .init(id: "claude-opus-5-5", name: "Claude Opus 5.5", contextLength: 1_000_000, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: fullClaudeEfforts, supportsMidConversationSystem: true),
        .init(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", contextLength: 1_000_000, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: fullClaudeEfforts, supportsMidConversationSystem: true),
        .init(id: "claude-opus-4-8", name: "Claude Opus 4.8", contextLength: 1_000_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: fullClaudeEfforts, supportsMidConversationSystem: true),
        .init(id: "claude-fable-5-2", name: "Claude Fable 5.2", contextLength: 1_000_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: fullClaudeEfforts, supportsMidConversationSystem: true),
        .init(id: "claude-fable-5-1", name: "Claude Fable 5.1", contextLength: 1_000_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: fullClaudeEfforts, supportsMidConversationSystem: true, maxOutputTokens: 128_000),
        .init(id: "claude-opus-5", name: "Claude Opus 5", contextLength: 1_000_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: fullClaudeEfforts, supportsMidConversationSystem: true),
        .init(id: "claude-fable-5", name: "Claude Fable 5", contextLength: 1_000_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: fullClaudeEfforts, supportsMidConversationSystem: true),
        .init(id: "claude-sonnet-5", name: "Claude Sonnet 5", contextLength: 1_000_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: fullClaudeEfforts),
        .init(id: "claude-opus-4-7", name: "Claude Opus 4.7", contextLength: 1_000_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: fullClaudeEfforts),
        .init(id: "claude-sonnet-4-6", name: "Claude Sonnet 4.6", contextLength: 1_000_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: claude46Efforts),
        .init(id: "claude-opus-4-6", name: "Claude Opus 4.6", contextLength: 1_000_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: claude46Efforts),
        .init(id: "claude-opus-4-5-20251101", name: "Claude Opus 4.5", contextLength: 200_000, defaultReasoningEffort: "high",
            supportedReasoningEfforts: ["low", "medium", "high"], adaptiveThinking: false),
        .init(id: "claude-haiku-4-5", name: "Claude Haiku 4.5", contextLength: 200_000, defaultReasoningEffort: "none", supportedReasoningEfforts: ["none"],
            adaptiveThinking: false),
        .init(id: "claude-sonnet-4-5-20250929", name: "Claude Sonnet 4.5", contextLength: 200_000, defaultReasoningEffort: "none",
            supportedReasoningEfforts: ["none"], adaptiveThinking: false),
    ]

    public static let xAIModels: [FirstPartyModelDescriptor] = [
        .init(id: "grok-4.7", name: "Grok 4.7", contextLength: 500_000, supportsJSONMode: true, defaultReasoningEffort: "high",
            supportedReasoningEfforts: ["low", "medium", "high", "xhigh"], supportsFast: true),
        .init(id: "grok-4.6", name: "Grok 4.6", contextLength: 500_000, supportsJSONMode: true, defaultReasoningEffort: "high",
            supportedReasoningEfforts: ["low", "medium", "high", "xhigh"], supportsFast: true),
        .init(id: "grok-4.5", name: "Grok 4.5", contextLength: 500_000, supportsJSONMode: true, defaultReasoningEffort: "high",
            supportedReasoningEfforts: grok45Efforts, supportsFast: true),
        .init(id: "grok-4.20-multi-agent-0309", name: "Grok 4.20 Multi-Agent", contextLength: 1_000_000, supportsJSONMode: true,
            defaultReasoningEffort: "high", supportedReasoningEfforts: ["low", "medium", "high", "xhigh"], supportsFast: true),
        .init(id: "grok-4.20-0309-reasoning", name: "Grok 4.20 Reasoning", contextLength: 1_000_000, supportsJSONMode: true, defaultReasoningEffort: "high",
            supportedReasoningEfforts: ["high"], supportsFast: true),
        .init(id: "grok-4.20-0309-non-reasoning", name: "Grok 4.20 Non-Reasoning", contextLength: 1_000_000, supportsJSONMode: true,
            defaultReasoningEffort: "none", supportedReasoningEfforts: ["none"], supportsFast: true),
        .init(id: "grok-4.3", name: "Grok 4.3", contextLength: 1_000_000, supportsJSONMode: true, defaultReasoningEffort: "low",
            supportedReasoningEfforts: ["none", "low", "medium", "high", "xhigh"], supportsFast: true),
        .init(id: "grok-build-0.1", name: "Grok Build 0.1", contextLength: 256_000, supportsJSONMode: true, defaultReasoningEffort: "high",
            supportedReasoningEfforts: ["high"], supportsFast: true),
    ]

    public static let moonshotModels: [FirstPartyModelDescriptor] = [
        .init(id: "kimi-k3.1-pro", name: "Kimi K3.1 Pro", contextLength: 1_048_576, supportsJSONMode: true, defaultReasoningEffort: "max",
            supportedReasoningEfforts: ["low", "high", "max"]),
        .init(id: "kimi-k3.1-pro-highspeed", name: "Kimi K3.1 Pro Highspeed", contextLength: 1_048_576, supportsJSONMode: true,
            defaultReasoningEffort: "max", supportedReasoningEfforts: ["low", "high", "max"]),
        .init(id: "kimi-k3", name: "Kimi K3", contextLength: 1_048_576, supportsJSONMode: true, defaultReasoningEffort: "max",
            supportedReasoningEfforts: ["max"]),
        .init(id: "kimi-k2.7-code-highspeed", name: "Kimi K2.7 Code Highspeed", contextLength: 262_144, supportsJSONMode: true,
            defaultReasoningEffort: "max", supportedReasoningEfforts: ["max"]),
        .init(id: "kimi-k2.7-code", name: "Kimi K2.7 Code", contextLength: 262_144, supportsJSONMode: true, defaultReasoningEffort: "max",
            supportedReasoningEfforts: ["max"]),
        .init(id: "kimi-k2.6", name: "Kimi K2.6", contextLength: 262_144, supportsJSONMode: true, defaultReasoningEffort: "high",
            supportedReasoningEfforts: ["none", "high"], reasoningWire: .thinkingSwitch),
    ]

    public static let amazonBedrockModels: [FirstPartyModelDescriptor] = [
        .init(id: "global.amazon.ergo-1.0", name: "Amazon Ergo", contextLength: 1_048_568, supportsVision: false,
              supportsTools: true, defaultReasoningEffort: "medium", supportedReasoningEfforts: ["low", "medium", "high", "xhigh", "max"],
              adaptiveThinking: false, maxOutputTokens: 131_072),
    ]

    public static let kimiCodeModels: [FirstPartyModelDescriptor] = [
        .init(id: "kimi-for-coding", name: "Kimi for Coding", contextLength: 262_144, supportsJSONMode: true, defaultReasoningEffort: "high",
            supportedReasoningEfforts: ["low", "high", "max"]),
        .init(id: "k3.1-pro", name: "Kimi K3.1 Pro", contextLength: 1_048_576, supportsJSONMode: true, defaultReasoningEffort: "max",
            supportedReasoningEfforts: ["low", "high", "max"]),
        .init(id: "k3.1-pro-highspeed", name: "Kimi K3.1 Pro (Highspeed)", contextLength: 1_048_576, supportsJSONMode: true, defaultReasoningEffort: "max",
            supportedReasoningEfforts: ["low", "high", "max"]),
        .init(id: "k3", name: "Kimi K3", contextLength: 1_048_576, supportsJSONMode: true, defaultReasoningEffort: "max", supportedReasoningEfforts: ["low",
            "high", "max"]),
        .init(id: "kimi-for-coding-highspeed", name: "Kimi for Coding (Highspeed)", contextLength: 262_144, supportsJSONMode: true,
            defaultReasoningEffort: "high", supportedReasoningEfforts: ["low", "high", "max"]),
        .init(id: "k3-256k", name: "Kimi K3 (256K)", contextLength: 262_144, supportsJSONMode: true, defaultReasoningEffort: "high",
            supportedReasoningEfforts: ["low", "high", "max"]),
    ]

    public static let kimiCodeModelIDSet: Set<String> = Set(kimiCodeModels.map { $0.id })

    public static let metaModels: [FirstPartyModelDescriptor] = [
        .init(id: "muse-wonder-1.0", name: "Muse Wonder 1.0", contextLength: 1_048_576, supportsJSONMode: true,
            defaultReasoningEffort: "high", supportedReasoningEfforts: ["low", "medium", "high", "xhigh"]),
        .init(id: "muse-spark-1.3", name: "Muse Spark 1.3", contextLength: 1_048_576, supportsJSONMode: true,
            defaultReasoningEffort: "high", supportedReasoningEfforts: ["low", "medium", "high", "xhigh"]),
        .init(id: "muse-ember-1.0", name: "Muse Ember 1.0", contextLength: 1_048_576, supportsJSONMode: true,
            defaultReasoningEffort: "high", supportedReasoningEfforts: ["low", "medium", "high", "xhigh"]),
        .init(id: "muse-spark-1.2", name: "Muse Spark 1.2", contextLength: 1_048_576, supportsJSONMode: true,
            defaultReasoningEffort: "high", supportedReasoningEfforts: ["low", "medium", "high", "xhigh"]),
        .init(id: "muse-spark-1.1", name: "Muse Spark 1.1", contextLength: 1_048_576, supportsJSONMode: true,
            defaultReasoningEffort: "high", supportedReasoningEfforts: ["low", "medium", "high", "xhigh"]),
    ]

    static let deepSeekModels: [FirstPartyModelDescriptor] = [
        .init(id: "deepseek-flash", name: "DeepSeek V4.1 Flash", contextLength: 1_048_576, supportsVision: true,
              supportsJSONMode: true, defaultReasoningEffort: "high", supportedReasoningEfforts: ["none", "low", "high", "max"],
              adaptiveThinking: false, maxOutputTokens: 393_216),
        .init(id: "deepseek-v4-pro", name: "DeepSeek V4 Pro", contextLength: 1_048_576, supportsVision: false,
              supportsJSONMode: true, defaultReasoningEffort: "high", supportedReasoningEfforts: ["none", "low", "high", "max"],
              adaptiveThinking: false, maxOutputTokens: 393_216),
    ]

    static func deepSeekModelID(_ model: String) -> String {
        let id = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return id.hasPrefix("deepseek-v4-flash") ? "deepseek-flash" : id
    }

    public static func descriptor(for modelID: String) -> FirstPartyModelDescriptor? {
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (publicOpenAIModels + anthropicModels + xAIModels + moonshotModels + kimiCodeModels + metaModels + amazonBedrockModels + deepSeekModels)
            .filter { $0.id.lowercased() == id }
            .min { $0.contextLength < $1.contextLength }
    }

    public static func descriptor(
        for modelID: String,
        providerID: String,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> FirstPartyModelDescriptor? {
        let provider = providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return FirstPartyModelDiscovery.liveDescriptor(for: modelID, route: provider, dataRoot: dataRoot)
            ?? shippedDescriptor(for: modelID, providerID: provider)
    }

    public static func listedSpelling(_ modelID: String, providerID: String, dataRoot: URL = PersistenceCore.defaultDataRoot()) -> String? {
        let provider = providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return FirstPartyModelDiscovery.liveDescriptor(for: modelID, route: provider, dataRoot: dataRoot)?.id
            ?? (provider == "deepseek" ? shippedDescriptor(for: modelID, providerID: provider)?.id : nil)
    }

    static func shippedDescriptor(for modelID: String, providerID: String) -> FirstPartyModelDescriptor? {
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lookup = providerID == "deepseek" ? deepSeekModelID(id) : id
        return models(forProviderID: providerID).first { $0.id.lowercased() == lookup }
    }

    public static func models(forProviderID providerID: String) -> [FirstPartyModelDescriptor] {
        switch providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "openai": return publicOpenAIModels
        case "codex", "openai_oauth_direct": return []
        case "anthropic", "anthropic_oauth_direct": return anthropicModels
        case "xai_oauth_direct":
            return xAIModels
        case "moonshot": return moonshotModels
        case "amazon_bedrock": return amazonBedrockModels
        case "kimi-code": return kimiCodeModels
        case "meta": return metaModels
        case "deepseek": return deepSeekModels
        default: return []
        }
    }

    public struct FirstPartyImageRoute: Sendable, Equatable {
        public let backend: String
        public let model: String
        public init(backend: String, model: String) {
            self.backend = backend
            self.model = model
        }
    }

    public static func imageRoute(forProviderID providerID: String) -> FirstPartyImageRoute? {
        switch providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "openai": return FirstPartyImageRoute(backend: "openai_api", model: "gpt-image-2")
        case "codex", "openai_oauth_direct":
            return FirstPartyImageRoute(backend: "codex", model: "gpt-image-2")
        default: return nil
        }
    }

    public static func speechModel(forProviderID providerID: String) -> String? {
        switch providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "openai": return "tts-1"
        default: return nil
        }
    }

    public static func routeCarries(_ modelID: String, providerID: String?, dataRoot: URL = PersistenceCore.defaultDataRoot()) -> Bool {
        guard let providerID else { return true }
        let catalog = models(forProviderID: providerID)
        guard hasCatalog(providerID) else { return true }
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let route = providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if FirstPartyModelDiscovery.isLiveRoute(route) {
            let list = FirstPartyModelDiscovery.currentList(route: route, dataRoot: dataRoot)
            return !list.isLive || list.row(for: route == "deepseek" ? deepSeekModelID(id) : id) != nil
        }
        return catalog.contains { $0.id.lowercased() == id }
    }

    public static func pickerRow(_ modelID: String, providerID: String, rows: [JSONValue], dataRoot: URL) -> [String: JSONValue]? {
        let route = providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let listed = FirstPartyModelDiscovery.liveDescriptor(for: modelID, route: route, dataRoot: dataRoot) { return listed.providerJSON() }
        return rows.lazy.compactMap(\.objectValue).first { $0["id"] == .string(modelID) }
    }

    public static func routeListsUnrunnable(_ modelID: String, providerID: String, dataRoot: URL = PersistenceCore.defaultDataRoot()) -> Bool {
        let route = providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard FirstPartyModelDiscovery.isLiveRoute(route) else { return false }
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return FirstPartyModelDiscovery.currentList(route: route, dataRoot: dataRoot).unrunnable
            .contains { FirstPartyModelDiscovery.sameModel($0, id) }
    }

    public static func hasCatalog(_ providerID: String) -> Bool {
        !models(forProviderID: providerID).isEmpty
            || FirstPartyModelDiscovery.isLiveRoute(providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func routeSupportedEfforts(
        _ modelID: String,
        providerID: String,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> [String]? {
        guard hasCatalog(providerID) else { return nil }
        return descriptor(for: modelID, providerID: providerID, dataRoot: dataRoot)?.supportedReasoningEfforts
    }
}

public enum FirstPartyExecutionControls {
    public static func anthropicMaxOutputTokens(
        model: String,
        requestedEffort: String?,
        explicitOverride: Int?,
        providerID: String = "anthropic",
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) throws -> Int {
        if let explicitOverride {
            return max(1, explicitOverride)
        }
        guard let descriptor = FirstPartyModelCatalog.descriptor(for: model, providerID: providerID, dataRoot: dataRoot) else {
            throw LLMError.providerError(message: "Output budget for \(model) on \(providerID) is unknown. Refresh Providers and select a catalog model.")
        }
        let requested = requestedEffort?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let requested, !descriptor.supportedReasoningEfforts.contains(requested) {
            throw LLMError.providerError(message: "Think level '\(requested)' is unsupported for \(model). Choose a supported level in Providers.")
        }
        let effort = requested ?? descriptor.defaultReasoningEffort
        let budget: Int
        switch effort {
        case "default":
            return descriptor.maxOutputTokens ?? 8_192
        case "xhigh", "max":
            budget = 65_536
        case "high":
            budget = descriptor.supportedReasoningEfforts.contains("xhigh")
                || descriptor.supportedReasoningEfforts.contains("max")
                ? 65_536
                : 32_768
        case "medium":
            budget = 32_768
        case "low":
            budget = 16_384
        default:
            budget = 8_192
        }
        return min(budget, descriptor.maxOutputTokens ?? budget)
    }

    public static func anthropicEmptyStreamError(
        providerID: String,
        stopReason: String?,
        expectedOutput: String
    ) -> any Error {
        anthropicEmptyStreamError(providerID: providerID, stopReason: stopReason,
            boundary: LLMToolBoundaryReason(stopReason: stopReason), expectedOutput: expectedOutput)
    }

    static func anthropicEmptyStreamError(
        providerID: String, stopReason: String?, boundary: LLMToolBoundaryReason?, expectedOutput: String
    ) -> any Error {
        switch boundary {
        case .outputLimit: return LLMError.outputLengthLimit(partial: "")
        case .refusal:
            return LLMError.providerError(message:
                "\(providerID): model declined to answer (stop_reason=refusal)")
        default:
            return ProviderFailure.Diagnostic(cause: .emptyCompletion, detail:
                "\(providerID): stream completed with no \(expectedOutput) "
                + "(stop_reason=\(stopReason ?? "absent"))")
        }
    }

    public static func anthropicEffort(
        model: String, requested: String?, providerID: String = "anthropic", dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) throws -> String? {
        guard let requested else { return nil }
        guard let descriptor = FirstPartyModelCatalog.descriptor(for: model, providerID: providerID, dataRoot: dataRoot) else {
            throw LLMError.providerError(message: "Think controls for \(model) are unknown. Choose a catalog model in Providers.")
        }
        let normalized = requested.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard descriptor.supportedReasoningEfforts.contains(normalized) else {
            throw LLMError.providerError(message: "Think level '\(requested)' is unsupported for \(model). Choose a supported level in Providers.")
        }
        return normalized == "none" || normalized == "default" ? nil : normalized
    }

    public static func applyAnthropicControls(
        to body: inout [String: Any], model: String, call: LLMCall,
        providerID: String = "anthropic", dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) throws {
        if FirstPartyModelCatalog.descriptor(for: model, providerID: providerID, dataRoot: dataRoot)?.adaptiveThinking == true {
            body["thinking"] = ["type": "adaptive", "display": "summarized"]
        }
        guard let effort = try anthropicEffort(model: model, requested: call.admission?.reasoningEffort,
                                               providerID: providerID, dataRoot: dataRoot) else {
            return
        }
        var outputConfig = body["output_config"] as? [String: Any] ?? [:]
        outputConfig["effort"] = effort
        body["output_config"] = outputConfig
    }

    public static func xAIReasoningEffort(model: String, requested: String?, dataRoot: URL = PersistenceCore.defaultDataRoot()) throws -> String? {
        guard let requested else { return nil }
        guard let descriptor = FirstPartyModelCatalog.descriptor(for: model, providerID: "xai_oauth_direct", dataRoot: dataRoot) else {
            throw LLMError.providerError(message: "xAI Think controls for \(model) are unknown. Choose a catalog model in Providers.")
        }
        let normalized = requested.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard descriptor.supportedReasoningEfforts.contains(normalized) else {
            throw LLMError.providerError(message: "Think level '\(requested)' is unsupported for \(model) on xAI. Choose a supported level in Providers.")
        }
        guard normalized != "default", descriptor.supportedReasoningEfforts.count > 1 else { return nil }
        return normalized
    }

    public static func applyXAIControls(
        to body: inout [String: Any], model: String, call: LLMCall, dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) throws {
        if let effort = try xAIReasoningEffort(model: model, requested: call.admission?.reasoningEffort, dataRoot: dataRoot) {
            body["reasoning_effort"] = effort
        }
        let tier = call.admission?.serviceTier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let tier, tier != "default" {
            guard tier == "priority",
                  FirstPartyModelCatalog.descriptor(for: model, providerID: "xai_oauth_direct", dataRoot: dataRoot)?.supportsFast == true else {
                throw LLMError.providerError(message: "Service tier '\(tier)' is unsupported for \(model) on xAI. Choose a supported tier in Providers.")
            }
            body["service_tier"] = "priority"
        }
    }
}
