import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OpenAITransport.swift` | `OpenAITransport`: checked API transport and message encoding |

public final class OpenAITransport: HTTPProviderProfile, LLMTransport {
    public static let toolWire = ProviderToolWire.native
    public func requestOutputTokens(model: String, call: LLMCall) throws -> Int { 0 }

    public let providerId: String
    private let providerLabel: String

    let session = ProviderHTTP.session
    private let endpoint: Result<URL, Error>
    var address: URL? { try? endpoint.get() }
    public var requiresNetworkPath: Bool { ProviderWire.requiresNetworkPath(address) }
    public func openConnection() async { await connect() }
    private let apiKeyOverride: String?
    private let dataRootOverride: URL?
    public let telemetry: LLMCallTraceRecorder

    private var credentialRoot: URL {
        dataRootOverride ?? PersistenceCore.defaultDataRoot()
    }

    public static var defaultEndpoint: URL {
        get throws {
            guard let raw = ProcessInfo.processInfo.environment["NATIVE_AGENT_OPENAI_LOOPBACK_ENDPOINT"] else {
                guard let url = URL(string: "https://api.openai.com/v1/chat/completions") else { throw URLError(.badURL) }
                return url
            }
            guard let url = URL(string: raw),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  ["127.0.0.1", "localhost", "[::1]"].contains(url.host?.lowercased() ?? ""),
                  url.user == nil, url.password == nil, url.fragment == nil,
                  url.port.map({ (1...65535).contains($0) }) != false else {
                throw ProviderFailure.Diagnostic(cause: .routingUnavailable,
                    detail: """
                        Invalid NATIVE_AGENT_OPENAI_LOOPBACK_ENDPOINT: supply an absolute HTTP(S) loopback URL without credentials or fragment, or remove \
                        the override. No request was sent.
                        """)
            }
            return url
        }
    }

    func connectionError(_ error: Error, request: URLRequest) -> LLMError {
        .underlying(message: "connection refused: \(request.url?.host ?? "openai")")
    }

    public init(
        endpoint: URL? = nil,
        apiKeyOverride: String? = nil,
        dataRootOverride: URL? = nil,
        telemetryDataRootOverride: URL? = nil,
        providerId: String = "openai",
        providerLabel: String = "OpenAI"
    ) {
        self.providerId = providerId
        self.providerLabel = providerLabel
        self.endpoint = Result { try endpoint ?? Self.defaultEndpoint }
        self.apiKeyOverride = apiKeyOverride
        self.dataRootOverride = dataRootOverride
        self.telemetry = LLMCallTraceRecorder(
            dataRootOverride: telemetryDataRootOverride ?? dataRootOverride
        )
    }


    public func streamMessages(
        messages: [LLMMessage],
        system: String?,
        model: String,
        tools: [LLMToolSchema]?, call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error> {
        if providerId == "openai", OpenAIExecutionControls.usesResponses(model: model, dataRoot: credentialRoot) {
            return responsesTransport.streamMessages(messages: messages, system: system, model: model, tools: tools, call: call)
        }
        return chatTransport.streamMessages(messages: messages, system: system, model: model, tools: tools, call: call)
    }

    private var chatTransport: any LLMTransport {
        HTTPStreamTransport(profile: self, prepare: prepare)
    }

    private func prepare(_ input: ProviderStreamInput) async throws -> ChatCompletionsWire {
        let messages = input.messages
        let system = input.system
        let model = input.model
        let tools = input.tools
        let call = input.call
        let endpoint = try endpoint.get()
        guard let key = try apiKeyOverride
                ?? LLMCredentialResolver.checkedAPIKey(
                    providerConfigFile: "openai.json",
                    dataRoot: credentialRoot),
              !key.isEmpty else {
            throw LLMError.notConfigured(provider: "openai")
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        applyStreamingLLMHeaders(to: &req)
        var body: [String: Any] = [
            "model": model,
            "messages": try Self.chatMessages(messages: messages, system: system),
            "stream": true,
            "stream_options": ["include_usage": true],
        ]
        try Self.applyTools(to: &body, tools: tools)
        if providerId == "openai" {
            try OpenAIExecutionControls.applyChatCompletionsControls(to: &body, model: model, call: call, dataRoot: credentialRoot)
        }
        req.httpBody = try WireBody.encode(body)
        return ChatCompletionsWire(request: req, label: providerLabel, model: model, profile: self, call: call)
    }


    private func responsesRequest(
        messages: [LLMMessage], system: String?, model: String, tools: [LLMToolSchema]?, call: LLMCall
    ) throws -> URLRequest {
        let endpoint = try endpoint.get()
        guard let key = try apiKeyOverride
                ?? LLMCredentialResolver.checkedAPIKey(
                    providerConfigFile: "openai.json", dataRoot: credentialRoot),
              !key.isEmpty else {
            throw LLMError.notConfigured(provider: "openai")
        }
        let responsesEndpoint = endpoint.lastPathComponent == "completions"
            && endpoint.deletingLastPathComponent().lastPathComponent == "chat"
            ? endpoint.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("responses")
            : endpoint
        var req = URLRequest(url: responsesEndpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        applyStreamingLLMHeaders(to: &req)
        let row = FirstPartyModelCatalog.descriptor(for: model, providerID: "openai", dataRoot: credentialRoot)
        var body = try ChatGPTTransport.buildResponsesBodyFromMessages(
            model: model, messages: messages, system: system, tools: tools, transport: .publicAPI,
            supportedEfforts: row?.supportedReasoningEfforts ?? [], supportsFast: row?.supportsFast ?? false, call: call
        )
        body["prompt_cache_options"] = ["ttl": "30m"]
        req.httpBody = try WireBody.encode(body)
        return req
    }

    private var responsesTransport: any LLMTransport {
        HTTPStreamTransport(profile: self, prepare: { [self] input in
            let request = try responsesRequest(messages: input.messages, system: input.system, model: input.model, tools: input.tools, call: input.call)
            return ResponsesWire(request: request, model: input.model, profile: self, call: input.call, label: "openai", errorPrefix: "openai")
        })
    }


    static func applyTools(to body: inout [String: Any], tools: [LLMToolSchema]?) throws {
        guard let tools, !tools.isEmpty else { return }
        body["tools"] = try tools.map { schema -> [String: Any] in
            let parameters = try checkedProviderJSONObject(schema.parametersJSON, owner: "Tool schema \(schema.name)")
            let function: [String: Any] = ["name": schema.name, "description": schema.description, "parameters": parameters]
            return ["type": "function", "function": function]
        }
        body["tool_choice"] = "auto"
        body["parallel_tool_calls"] = true
    }

    static func chatMessages(messages: [LLMMessage], system: String?) throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        if let system, !system.isEmpty {
            out.append(["role": "system", "content": system])
        }
        for message in messages {
            out.append(contentsOf: try chatCompletionsMessages(from: message))
        }
        return out
    }


}
