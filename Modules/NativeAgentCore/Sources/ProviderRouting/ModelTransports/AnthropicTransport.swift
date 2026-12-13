import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AnthropicTransport.swift` | `AnthropicTransport`: shared Messages transport |

public final class AnthropicTransport: HTTPProviderProfile {
    public static let toolWire = ProviderToolWire.native
    public let providerId: String
    let session = ProviderHTTP.session
    let endpoint: URL?
    private let credentialConfigFile: String
    private let dataRootOverride: URL?
    let maxTokensOverride: Int?
    let firstPartyAnthropicToolContract: Bool
    public let telemetry: LLMCallTraceRecorder
    let thinkingLedger = ToolCallReplayLedger<AnthropicThinkingRecord>()

    var replaysThinking: Bool { firstPartyAnthropicToolContract || providerId == "meta" }

    var credentialRoot: URL {
        dataRootOverride ?? PersistenceCore.defaultDataRoot()
    }

    func request(body: [String: Any]) throws -> URLRequest {
        guard let key = try LLMCredentialResolver.checkedAPIKey(
            providerConfigFile: credentialConfigFile,
            dataRoot: credentialRoot
        ), !key.isEmpty else {
            throw LLMError.notConfigured(provider: providerId)
        }
        guard let endpoint else {
            throw LLMError.providerError(message: "\(providerId) response endpoint is invalid; correct its provider configuration.")
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        if firstPartyAnthropicToolContract {
            req.setValue(key, forHTTPHeaderField: "x-api-key")
        } else {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return req
    }

    func connectionError(_ error: Error, request: URLRequest) -> LLMError {
        .underlying(message: "\(providerId) connection failed: \(ProviderFailure.diagnosticDescription(error))")
    }

    public init(
        endpoint: URL? = URL(string: "https://api.anthropic.com/v1/messages"),
        maxTokens: Int? = nil,
        dataRootOverride: URL? = nil,
        telemetryDataRootOverride: URL? = nil,
        providerId: String = "anthropic",
        credentialConfigFile: String = "anthropic.json",
        firstPartyAnthropicToolContract: Bool = true
    ) {
        self.endpoint = endpoint
        self.maxTokensOverride = maxTokens
        self.dataRootOverride = dataRootOverride
        self.providerId = providerId
        self.credentialConfigFile = credentialConfigFile
        self.firstPartyAnthropicToolContract = firstPartyAnthropicToolContract
        self.telemetry = LLMCallTraceRecorder(
            dataRootOverride: telemetryDataRootOverride ?? dataRootOverride
        )
    }

    public func requestOutputTokens(model: String, call: LLMCall) throws -> Int {
        return try FirstPartyExecutionControls.anthropicMaxOutputTokens(
            model: model,
            requestedEffort: call.admission?.reasoningEffort,
            explicitOverride: maxTokensOverride, providerID: providerId, dataRoot: credentialRoot
        )
    }

    public static func kimiCode(
        maxTokens: Int = 32_768,
        dataRootOverride: URL? = nil,
        telemetryDataRootOverride: URL? = nil
    ) -> AnthropicTransport {
        AnthropicTransport(
            endpoint: URL(string: "https://api.kimi.com/coding/v1/messages"),
            maxTokens: maxTokens,
            dataRootOverride: dataRootOverride,
            telemetryDataRootOverride: telemetryDataRootOverride,
            providerId: "kimi-code",
            credentialConfigFile: "kimi-code.json",
            firstPartyAnthropicToolContract: false
        )
    }

    static func makeSystemBlocks(
        _ system: String?,
        segments: SystemPromptSegments?,
        cacheEligible: Bool,
        cacheControl: [String: Any] = AnthropicOAuthTransport.ephemeralCacheControl
    ) -> [[String: Any]]? {
        guard let sys = system, !sys.isEmpty else { return nil }
        if let seg = segments,
           !seg.stable.isEmpty, !seg.dynamic.isEmpty,
           seg.reassembles(into: sys)
        {
            let layout = seg.textBlockLayout
            return layout.texts.enumerated().map { index, text in
                var block: [String: Any] = ["type": "text", "text": text]
                if index == layout.lastStableIndex { block["cache_control"] = cacheControl }
                return block
            }
        }
        if cacheEligible {
            return [[
                "type": "text",
                "text": sys,
                "cache_control": cacheControl,
            ]]
        }
        return [[
            "type": "text",
            "text": sys,
        ]]
    }


    var systemCacheControl: [String: Any] {
        providerId == "meta" ? ["type": "ephemeral", "ttl": "5m"] : AnthropicOAuthTransport.ephemeralCacheControl
    }

    func applyThinkingControls(to body: inout [String: Any], model: String, call: LLMCall) throws {
        guard providerId == "kimi-code" || providerId == "meta",
              let requested = call.admission?.reasoningEffort else { return }
        let effort = requested.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let row = FirstPartyModelCatalog.descriptor(for: model, providerID: providerId, dataRoot: credentialRoot),
              row.supportedReasoningEfforts.contains(effort) else {
            throw LLMError.providerError(message: "Think level '\(requested)' is unsupported for \(model) on \(providerId). Choose a supported level in Providers.")
        }
        guard effort != "default" else { return }
        if providerId == "meta" {
            body["thinking"] = ["type": "adaptive"]
            body["output_config"] = ["effort": effort]
        } else {
            body["reasoning_effort"] = effort
        }
    }

}
