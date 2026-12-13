import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `AmazonBedrockTransport.swift` | `AmazonBedrockTransport`: bearer-key Chat Completions and native streamed tools for Amazon Ergo |

final class AmazonBedrockTransport: HTTPProviderProfile {
    static let toolWire = ProviderToolWire.native
    static let carriesImages = false

    private static let providerID = "amazon_bedrock"
    private static let label = "Amazon Bedrock"
    let providerId = AmazonBedrockTransport.providerID
    let session = ProviderHTTP.session
    let telemetry: LLMCallTraceRecorder
    private let credentialRoot: URL

    private static let endpoint = URL(string: "https://bedrock-runtime.us-west-2.amazonaws.com/openai/v1/chat/completions")

    init(dataRootOverride: URL?, telemetryDataRootOverride: URL?) {
        credentialRoot = dataRootOverride ?? PersistenceCore.defaultDataRoot()
        telemetry = LLMCallTraceRecorder(dataRootOverride: telemetryDataRootOverride ?? dataRootOverride)
    }

    var transport: any LLMTransport {
        HTTPStreamTransport(profile: self, prepare: prepare)
    }

    func requestOutputTokens(model: String, call: LLMCall) throws -> Int { 0 }

    private func prepare(_ input: ProviderStreamInput) async throws -> ChatCompletionsWire {
        let model = input.model
        let call = input.call
        guard let descriptor = FirstPartyModelCatalog.shippedDescriptor(for: model, providerID: providerId) else {
            throw LLMError.modelUnavailable(provider: providerId, model: model)
        }
        guard let key = try LLMCredentialResolver.checkedAPIKey(providerConfigFile: "\(providerId).json", dataRoot: credentialRoot) else {
            throw LLMError.notConfigured(provider: providerId)
        }
        let effort = try ProviderRouter.normalizeReasoningEffortStatic(
            call.admission?.reasoningEffort ?? descriptor.defaultReasoningEffort,
            model: model, providerID: providerId, supportedReasoningEfforts: descriptor.supportedReasoningEfforts
        )
        var body: [String: Any] = [
            "model": descriptor.id,
            "messages": try OpenAITransport.chatMessages(messages: input.messages, system: input.system),
            "reasoning_effort": effort,
            "stream_options": ["include_usage": true],
        ]
        try OpenAITransport.applyTools(to: &body, tools: input.tools)
        let request = try Self.request(key: key, body: body, streaming: true)
        return ChatCompletionsWire(request: request, label: Self.label, model: descriptor.id, profile: self, call: call)
    }

    static func validateProbeResponse(_ body: Data) async throws {
        let iterator = Mutex(body.makeIterator())
        let bytes = AsyncStream<UInt8>(unfolding: { iterator.withLock { $0.next() } })
        var decoder = ChatCompletionsStreamDecoder(providerLabel: label)
        try await decoder.requireCompleteResponse(SSEEventStream(bytes, lifetime: ProviderRequestLifetime()), providerID: providerID)
    }

    static func request(key: String, body: [String: Any], streaming: Bool) throws -> URLRequest {
        guard let endpoint else { throw URLError(.badURL) }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if streaming {
            applyStreamingLLMHeaders(to: &request)
        } else {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var payload = body
        payload["stream"] = streaming
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return request
    }
}
