import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `GoogleTransport.swift` | `GoogleTransport`: Gemini API-key Chat Completions with tool-call signatures carried across tool loops |

public final class GoogleTransport: ChatReasoningProfile {
    public static let toolWire = ProviderToolWire.native
    public func requestOutputTokens(model: String, call: LLMCall) throws -> Int {
        FirstPartyExecutionControls.budgetedOutputTokens(model: model, providerID: providerId, call: call, dataRoot: credentialRoot) ?? 0
    }

    public let providerId = "google"

    public static let defaultEndpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")

    let session = ProviderHTTP.session
    private let dataRootOverride: URL?
    public let telemetry: LLMCallTraceRecorder
    let reasoningLedger = ToolCallReplayLedger<JSONValue>()
    let reasoningMode = ChatCompletionsStreamDecoder.ReasoningMode.callExtra
    let extendsWholeRequest = true

    private var credentialRoot: URL { dataRootOverride ?? PersistenceCore.defaultDataRoot() }

    public init(dataRootOverride: URL? = nil, telemetryDataRootOverride: URL? = nil) {
        self.dataRootOverride = dataRootOverride
        self.telemetry = LLMCallTraceRecorder(dataRootOverride: telemetryDataRootOverride ?? dataRootOverride)
    }

    var transport: any LLMTransport {
        HTTPStreamTransport(profile: self, prepare: prepare)
    }

    private func prepare(_ input: ProviderStreamInput) async throws -> ChatCompletionsWire {
        guard let endpoint = Self.defaultEndpoint else { throw URLError(.badURL) }
        guard let key = try LLMCredentialResolver.checkedAPIKey(providerConfigFile: "google.json", dataRoot: credentialRoot), !key.isEmpty else {
            throw LLMError.notConfigured(provider: providerId)
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        applyStreamingLLMHeaders(to: &request)
        var body: [String: Any] = ["model": input.model, "stream": true, "stream_options": ["include_usage": true]]
        try OpenAITransport.applyTools(to: &body, tools: input.tools)
        body["parallel_tool_calls"] = nil
        if let effort = input.call.admission?.reasoningEffort?.lowercased(), effort != "default" { body["reasoning_effort"] = effort }
        if let allowance = FirstPartyExecutionControls.budgetedOutputTokens(
            model: input.model, providerID: providerId, call: input.call, dataRoot: credentialRoot) {
            body["max_tokens"] = allowance
        }
        let replay = try await ChatReasoningReplay(self, body: &body, input: input)
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return ChatCompletionsWire(request: request, label: "Google", model: input.model, profile: self, call: input.call, reasoning: replay)
    }
}
