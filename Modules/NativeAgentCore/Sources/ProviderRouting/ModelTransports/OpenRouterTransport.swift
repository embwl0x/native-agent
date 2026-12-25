import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OpenRouterTransport.swift` | `OpenRouterTransport`: gateway-owned model transport |

public final class OpenRouterTransport: ChatReasoningProfile {
    public static let toolWire = ProviderToolWire.native
    public func requestOutputTokens(model: String, call: LLMCall) throws -> Int { 0 }

    public let providerId: String = "openrouter"
    let session = ProviderHTTP.session
    private let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")
    var address: URL? { endpoint }
    private let dataRootOverride: URL?
    public let telemetry: LLMCallTraceRecorder
    let reasoningMode = ChatCompletionsStreamDecoder.ReasoningMode.details

    func connectionError(_ error: Error, request: URLRequest) -> LLMError {
        .underlying(message: "connection refused: \(request.url?.host ?? "openrouter")")
    }

    public init(dataRootOverride: URL? = nil) {
        self.dataRootOverride = dataRootOverride
        self.telemetry = LLMCallTraceRecorder(dataRootOverride: dataRootOverride)
    }

    private static func applyReasoningControls(to body: inout [String: Any], row: ProviderModelInfo, call: LLMCall) throws {
        let model = row.id
        if row.supported_reasoning_efforts == [],
           call.admission?.reasoningEffort == nil || call.admission?.reasoningEffort == "" || call.admission?.reasoningEffort == "default" { return }
        guard let requested = call.admission?.reasoningEffort ?? row.default_reasoning_effort else {
            throw ProviderRoutingError.configurationFailed(
                "OpenRouter's default Think control for \(model) is unknown. Refresh its model catalog in Providers.")
        }
        let effort = try ProviderRouter.normalizeReasoningEffortStatic(
            requested, model: model, providerID: "openrouter",
            supportedReasoningEfforts: row.supported_reasoning_efforts)
        guard effort != "default" else { return }
        body["reasoning"] = effort == "none" ? ["enabled": false] : ["effort": effort]
    }

    var transport: any LLMTransport {
        HTTPStreamTransport(profile: self, prepare: prepare, diagnostic: { status, _, input in
            if status == 404, input.tools?.isEmpty != false {
                throw LLMError.modelUnavailable(provider: "openrouter", model: input.model)
            }
        })
    }

    private func prepare(_ input: ProviderStreamInput) async throws -> ChatCompletionsWire {
        let model = input.model
        let tools = input.tools
        let call = input.call
        guard let endpoint else { throw URLError(.badURL) }
        let root = dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let current = try OpenRouterModelCatalog.cache.boundRead(dataRoot: root)
        guard let key = current.credential, !key.isEmpty else { throw LLMError.notConfigured(provider: providerId) }
        guard let row = current.catalog?.models.first(where: { $0.id == model }) else {
            if current.catalog?.isComplete == true { throw LLMError.modelUnavailable(provider: providerId, model: model) }
            throw ProviderRoutingError.configurationFailed(current.refreshFailure
                ?? "OpenRouter has no current controls for \(model). Refresh its model catalog in Providers.")
        }
        if !row.supports_tools && tools?.isEmpty == false {
            throw ProviderRoutingError.configurationFailed("OpenRouter no longer lists native tools for \(model). Refresh Models.")
        }
        if !row.supports_vision, input.messages.contains(where: { message in
            message.content.contains { if case .image = $0 { true } else { false } }
        }) {
            throw ProviderRoutingError.configurationFailed("OpenRouter no longer lists picture input for \(model). Refresh Models.")
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        applyStreamingLLMHeaders(to: &req)
        var body: [String: Any] = [
            "model": model,
            "stream": true,
            "stream_options": ["include_usage": true],
        ]
        try Self.applyReasoningControls(to: &body, row: row, call: call)
        try OpenAITransport.applyTools(to: &body, tools: tools)
        var provider: [String: Any] = [:]
        if body["tools"] != nil {
            body.removeValue(forKey: "parallel_tool_calls")
            body.removeValue(forKey: "tool_choice")
            provider["require_parameters"] = true
        }
        if model.hasPrefix("amazon/") {
            provider["order"] = ["amazon-bedrock"]
            provider["allow_fallbacks"] = false
        }
        if !provider.isEmpty { body["provider"] = provider }
        let replay = try await ChatReasoningReplay(self, body: &body, input: input)
        req.httpBody = try WireBody.encode(body)
        return ChatCompletionsWire(request: req, label: "OpenRouter", model: model, profile: self, call: call, reasoning: replay)
    }

}
