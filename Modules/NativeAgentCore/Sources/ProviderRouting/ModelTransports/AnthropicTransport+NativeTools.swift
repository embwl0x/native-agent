import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AnthropicTransport+NativeTools.swift` | Anthropic native tool schemas, request encoding and stream preparation |

extension AnthropicTransport {
    static func nativeToolsArray(
        _ tools: [LLMToolSchema],
        strict: Bool,
        cacheBreakpoint: Bool
    ) throws -> [[String: Any]] {
        var out: [[String: Any]] = try tools.map { schema in
            var inputSchema = try checkedProviderJSONObject(schema.parametersJSON, owner: "Tool schema \(schema.name)")
            var tool: [String: Any] = [
                "name": schema.name,
                "description": schema.description,
            ]
            if strict, schemaIsRecursivelyClosed(inputSchema) {
                if inputSchema["required"] == nil {
                    inputSchema["required"] = [String]()
                }
                tool["strict"] = true
            }
            tool["input_schema"] = inputSchema
            return tool
        }
        if cacheBreakpoint, var last = out.popLast() {
            last["cache_control"] = AnthropicOAuthTransport.ephemeralCacheControl
            out.append(last)
        }
        return out
    }

    static func schemaIsRecursivelyClosed(_ node: Any) -> Bool {
        if let list = node as? [Any] {
            return list.allSatisfy { schemaIsRecursivelyClosed($0) }
        }
        guard let obj = node as? [String: Any] else {
            return true
        }
        let declaresObject = (obj["type"] as? String) == "object"
            || ((obj["type"] as? [Any])?.contains { ($0 as? String) == "object" } ?? false)
        if declaresObject || obj["properties"] is [String: Any] {
            guard (obj["additionalProperties"] as? Bool) == false else { return false }
        }
        for key in ["properties", "$defs", "definitions"] {
            guard let map = obj[key] as? [String: Any] else { continue }
            for (_, sub) in map where !schemaIsRecursivelyClosed(sub) { return false }
        }
        for key in ["items", "anyOf", "oneOf", "allOf"] {
            guard let sub = obj[key] else { continue }
            if !schemaIsRecursivelyClosed(sub) { return false }
        }
        return true
    }

    static func anthropicBlock(_ block: LLMContentBlock) throws -> [String: Any] {
        switch block {
        case .text(let text): return ["type": "text", "text": text]
        case .image(let mediaType, let base64, _, _):
            return ["type": "image", "source": ["type": "base64", "media_type": mediaType, "data": base64]]
        case .toolUse(let id, let name, let inputJSON):
            let input = try checkedProviderJSONObject(inputJSON, owner: "Recorded tool call \(name) (\(id))")
            return ["type": "tool_use", "id": id, "name": name, "input": input]
        case .toolResult(let id, let content, let isError):
            var result: [String: Any] = ["type": "tool_result", "tool_use_id": id,
                "content": providerToolResultContent(content, isError: isError)]
            if isError { result["is_error"] = true }
            return result
        case .reasoning:
            throw LLMError.providerError(message: "A thought is encoded only as part of its conversation.")
        }
    }

    func makeNativeToolsBody(
        messages: [LLMMessage],
        system: String?,
        model: String,
        tools: [LLMToolSchema],
        call: LLMCall
    ) throws -> (body: [String: Any], thread: ReasoningThread) {
        let wireTools = tools.isEmpty ? [] : try Self.nativeToolsArray(
            tools,
            strict: firstPartyAnthropicToolContract,
            cacheBreakpoint: firstPartyAnthropicToolContract
        )
        let systemBlocks: [[String: Any]]?
        if firstPartyAnthropicToolContract, call.memoryPolicyScope != nil {
            let segments = AnthropicOAuthTransport.validatedSystemSegments(system, segments: call.systemSegments)
            systemBlocks = try AnthropicOAuthTransport.memorySystemBlocks(segments)
        } else {
            systemBlocks = Self.makeSystemBlocks(system, segments: call.memoryPolicyScope == nil ? call.systemSegments : nil,
                cacheEligible: call.session != nil, cacheControl: systemCacheControl)
        }
        let conversation = try AnthropicConversation(messages, system: systemBlocks ?? [], tools: wireTools,
            model: model, provider: replaysThinking ? providerId : nil, call: call)
        lazy var descriptor = FirstPartyModelCatalog.descriptor(for: model, providerID: providerId, dataRoot: credentialRoot)
        let maxTokens = try maxTokensOverride ?? FirstPartyExecutionControls.maxOutputTokens(model: model, providerID: providerId, descriptor: descriptor)
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "messages": conversation.messages,
        ]
        body["stream"] = true
        if !wireTools.isEmpty { body["tools"] = wireTools }
        if let systemBlocks { body["system"] = systemBlocks }
        if firstPartyAnthropicToolContract {
            AnthropicOAuthTransport.cacheConversationPrefix(&body, sourceMessages: messages,
                wireSourceIndices: conversation.sources,
                usesPrefixShape: system.map { call.systemSegments?.reassembles(into: $0) == true } ?? false, call: call)
            try FirstPartyExecutionControls.applyAnthropicControls(to: &body, model: model, call: call, descriptor: descriptor)
        }
        try applyThinkingControls(to: &body, model: model, call: call, descriptor: descriptor)
        return (body, conversation.thread)
    }


    var transport: any LLMTransport {
        HTTPStreamTransport(profile: self, prepare: prepare)
    }

    private func prepare(_ input: ProviderStreamInput) async throws -> AnthropicMessagesWire {
        let messages = input.messages
        let system = input.system
        let model = input.model
        let tools = input.tools
        let call = input.call
        let (made, thread) = try makeNativeToolsBody(
            messages: messages, system: system, model: model, tools: tools ?? [], call: call
        )
        var body = made
        if firstPartyAnthropicToolContract { try AnthropicOAuthTransport.markStandingMemories(&body, call: call) }
        var req = try self.request(body: body)
        req.setValue("text/event-stream", forHTTPHeaderField: "accept")

        return AnthropicMessagesWire(request: req, profile: self, model: model, call: call,
            payload: .native, thread: replaysThinking ? thread : nil,
            cacheMarkers: AnthropicOAuthTransport.cacheMarkers(in: body))
    }
}
