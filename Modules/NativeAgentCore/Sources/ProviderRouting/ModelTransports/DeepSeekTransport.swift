import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `DeepSeekTransport.swift` | DeepSeek API-key Chat Completions, model-bound thinking, required assistant reasoning fields and HTTP diagnostics |

public final class DeepSeekTransport: ChatReasoningProfile {
    public static let toolWire = ProviderToolWire.native
    public let providerId = "deepseek"
    let session = ProviderHTTP.session
    public let telemetry: LLMCallTraceRecorder
    let reasoningMode = ChatCompletionsStreamDecoder.ReasoningMode.content
    let owesReasoningOnEveryAssistantRow = true
    private let credentialRoot: URL
    private static let endpoint = URL(string: "https://api.deepseek.com/chat/completions")
    var address: URL? { Self.endpoint }

    public init(dataRootOverride: URL? = nil, telemetryDataRootOverride: URL? = nil) {
        credentialRoot = dataRootOverride ?? PersistenceCore.defaultDataRoot()
        telemetry = LLMCallTraceRecorder(dataRootOverride: telemetryDataRootOverride ?? dataRootOverride)
    }

    var transport: any LLMTransport {
        HTTPStreamTransport(profile: self, prepare: prepare)
    }

    static func mappedEffort(_ effort: String) -> String {
        switch effort.lowercased() {
        case "minimal": "low"
        case "medium", "xhigh": "high"
        case "ultra": "max"
        default: effort.lowercased()
        }
    }

    private func descriptor(_ model: String) throws -> FirstPartyModelDescriptor {
        guard let row = FirstPartyModelCatalog.descriptor(for: model, providerID: providerId, dataRoot: credentialRoot) else {
            throw LLMError.modelUnavailable(provider: providerId, model: model)
        }
        return row
    }

    private func effort(_ row: FirstPartyModelDescriptor, call: LLMCall) throws -> String {
        let effort = Self.mappedEffort(call.admission?.reasoningEffort ?? row.defaultReasoningEffort)
        if effort == "default" || effort.isEmpty { return row.defaultReasoningEffort }
        guard row.supportedReasoningEfforts.contains(effort) else {
            throw ProviderFailure.Diagnostic(cause: .requestRejected(),
                detail: "DeepSeek does not offer Think level '\(effort)' for \(row.name).")
        }
        return effort
    }

    private func outputTokens(_ row: FirstPartyModelDescriptor, effort: String) -> Int {
        let budget = effort == "none" ? 8_192 : (effort == "max" ? 131_072 : 65_536)
        let requested = min(budget, row.maxOutputTokens ?? budget)
        return requested < row.contextLength ? requested : 0
    }

    public func requestOutputTokens(model: String, call: LLMCall) throws -> Int {
        let row = try descriptor(model)
        return outputTokens(row, effort: try effort(row, call: call))
    }

    private func prepare(_ input: ProviderStreamInput) async throws -> ChatCompletionsWire {
        guard let endpoint = Self.endpoint else { throw URLError(.badURL) }
        guard let key = try LLMCredentialResolver.checkedAPIKey(providerConfigFile: "deepseek.json", dataRoot: credentialRoot), !key.isEmpty else {
            throw LLMError.notConfigured(provider: providerId)
        }
        let row = try descriptor(input.model)
        let effort = try effort(row, call: input.call)
        var body: [String: Any] = [
            "model": row.id, "stream": true,
            "thinking": ["type": effort == "none" ? "disabled" : "enabled"],
        ]
        let allowance = outputTokens(row, effort: effort)
        if allowance > 0 { body["max_tokens"] = allowance }
        if effort != "none", effort != "default" { body["reasoning_effort"] = effort }
        try OpenAITransport.applyTools(to: &body, tools: input.tools)
        body["parallel_tool_calls"] = nil
        let replay = try await ChatReasoningReplay(self, body: &body, input: input)
        guard let messages = body["messages"] as? [[String: Any]] else {
            throw ProviderFailure.Diagnostic(cause: .requestRejected(), detail: "DeepSeek request messages could not be encoded.")
        }
        let sentToolCallIDs = try Self.checkedToolCallIDs(messages)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        applyStreamingLLMHeaders(to: &request)
        request.httpBody = try WireBody.encode(body)
        return ChatCompletionsWire(request: request, label: "DeepSeek", model: row.id, profile: self, call: input.call,
            reasoning: replay, sentToolCallIDs: sentToolCallIDs, authorize: { [self] in
                try ProviderRouter.requireUnrejectedAPIKey(key, providerID: providerId, dataRoot: credentialRoot)
            })
    }

    private static func checkedToolCallIDs(_ messages: [[String: Any]]) throws -> Set<String> {
        var seen: Set<String> = []
        var pending: Set<String> = []
        for row in messages {
            if row["role"] as? String == "tool" {
                guard let id = row["tool_call_id"] as? String, pending.remove(id) != nil else {
                    throw ProviderFailure.Diagnostic(cause: .requestRejected(), detail: "DeepSeek request has an unmatched or duplicate tool result.")
                }
            } else {
                guard pending.isEmpty else {
                    throw ProviderFailure.Diagnostic(cause: .requestRejected(), detail: "DeepSeek request needs one result for each tool call before the next message.")
                }
                for call in row["tool_calls"] as? [[String: Any]] ?? [] {
                    guard let id = call["id"] as? String, seen.insert(id).inserted else {
                        throw ProviderFailure.Diagnostic(cause: .requestRejected(), detail: "DeepSeek request has an invalid or duplicate tool call ID.")
                    }
                    pending.insert(id)
                }
            }
        }
        guard pending.isEmpty else {
            throw ProviderFailure.Diagnostic(cause: .requestRejected(), detail: "DeepSeek request is missing a tool result.")
        }
        return seen
    }
}
