import Foundation
import NativeAgentCore
// Blueprint: | `ProviderRegistry.swift` | Built-in provider connectability, transport profiles and root-bound adapter construction |

public struct ProviderRegistry: Sendable {
    let transports: [String: any LLMTransport]

    struct Roots: Sendable {
        let data: URL
        let credentials: URL?
        let telemetry: URL?
    }

    struct ProviderProfile: Sendable {
        let id: String
        let capabilities: any ProviderTransportCapabilities.Type
        let toolWire: ProviderToolWire
        let make: @Sendable (Roots) -> any LLMTransport

        init(_ id: String, _ capabilities: any ProviderTransportCapabilities.Type, toolWire: ProviderToolWire? = nil,
             make: @escaping @Sendable (Roots) -> any LLMTransport) {
            self.id = id
            self.capabilities = capabilities
            self.toolWire = toolWire ?? capabilities.toolWire
            self.make = make
        }
    }

    static let profiles = [
        ProviderProfile("anthropic", AnthropicTransport.self, toolWire: .nativeAnthropic) {
            AnthropicTransport(dataRootOverride: $0.credentials, telemetryDataRootOverride: $0.telemetry).transport
        },
        ProviderProfile("anthropic_oauth_direct", AnthropicOAuthTransport.self) {
            AnthropicOAuthTransport(authPathOverride: $0.credentials?.appendingPathComponent("providers/anthropic_oauth_direct.json"),
                telemetryDataRootOverride: $0.telemetry).transport
        },
        ProviderProfile("openai", OpenAITransport.self) {
            OpenAITransport(dataRootOverride: $0.credentials, telemetryDataRootOverride: $0.telemetry)
        },
        ProviderProfile("openai_oauth_direct", ChatGPTTransport.self) {
            ChatGPTTransport(dataRootOverride: $0.credentials ?? $0.data, telemetryDataRootOverride: $0.telemetry).transport
        },
        ProviderProfile("codex", CodexProcess.self) { root in
            CodexProcess(dataRootOverride: root.credentials ?? root.data)
        },
        ProviderProfile("xai_oauth_direct", XAIOAuthTransport.self) {
            XAIOAuthTransport(tokenPathOverride: $0.credentials.map { XAIOAuthTransport.tokenPath(dataRoot: $0) },
                telemetryDataRootOverride: $0.telemetry).transport
        },
        ProviderProfile("moonshot", MoonshotTransport.self) {
            MoonshotTransport(dataRootOverride: $0.credentials, telemetryDataRootOverride: $0.telemetry).transport
        },
        ProviderProfile("kimi-code", AnthropicTransport.self) {
            AnthropicTransport.kimiCode(dataRootOverride: $0.credentials, telemetryDataRootOverride: $0.telemetry).transport
        },
        ProviderProfile("meta", AnthropicTransport.self) {
            AnthropicTransport(endpoint: URL(string: "https://api.meta.ai/v1/messages"), dataRootOverride: $0.credentials,
                telemetryDataRootOverride: $0.telemetry, providerId: "meta", credentialConfigFile: "meta.json",
                firstPartyAnthropicToolContract: false).transport
        },
        ProviderProfile("google", GoogleTransport.self) {
            GoogleTransport(dataRootOverride: $0.credentials, telemetryDataRootOverride: $0.telemetry).transport
        },
        ProviderProfile("deepseek", DeepSeekTransport.self) {
            DeepSeekTransport(dataRootOverride: $0.credentials, telemetryDataRootOverride: $0.telemetry).transport
        },
        ProviderProfile("openrouter", OpenRouterTransport.self) {
            OpenRouterTransport(dataRootOverride: $0.credentials).transport
        },
        ProviderProfile("amazon_bedrock", AmazonBedrockTransport.self) {
            AmazonBedrockTransport(dataRootOverride: $0.credentials, telemetryDataRootOverride: $0.telemetry).transport
        },
    ]
    static let connectableProviderIds = profiles.map(\.id)

    public init(dataRoot: URL, credentials: URL?, telemetry: URL?) {
        let roots = Roots(data: dataRoot, credentials: credentials, telemetry: telemetry)
        transports = Dictionary(uniqueKeysWithValues: Self.profiles.map { ($0.id, $0.make(roots)) })
    }
}
