import CryptoKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AnthropicTransport+NativeTools.swift` | Anthropic native tool schemas, request encoding and replay-bound stream preparation |

extension AnthropicTransport {
    /// Strict validation requires every object in the authored schema to close itself; forcing closure would reject valid extras. A last-tool cache marker
    /// covers the full tools prefix and leaves room within the four-marker request budget.
    static func nativeToolsArray(
        _ tools: [LLMToolSchema],
        strict: Bool,
        cacheBreakpoint: Bool
    ) throws -> [[String: Any]] {
        var out: [[String: Any]] = try tools.map { schema in
            _ = try schema.checkedParameters()
            var inputSchema = try checkedProviderJSONObject(schema.parametersJSON, owner: "Tool schema \(schema.name)")
            var tool: [String: Any] = [
                "name": schema.name,
                "description": schema.description,
            ]
            if strict, schemaIsRecursivelyClosed(inputSchema) {
                // Closed schemas need a required list even when empty, or the provider rejects the request.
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

    /// JSON Schema objects are open by default, including nodes with properties but no type. Every reachable object must explicitly close itself before
    /// strict can be claimed; one open node omits strict for the whole tool.
    static func schemaIsRecursivelyClosed(_ node: Any) -> Bool {
        if let list = node as? [Any] {
            return list.allSatisfy { schemaIsRecursivelyClosed($0) }
        }
        guard let obj = node as? [String: Any] else {
            // Scalar leaves carry no object schema to close.
            return true
        }
        let declaresObject = (obj["type"] as? String) == "object"
            || ((obj["type"] as? [Any])?.contains { ($0 as? String) == "object" } ?? false)
        if declaresObject || obj["properties"] is [String: Any] {
            guard (obj["additionalProperties"] as? Bool) == false else { return false }
        }
        // Map values are schemas; keys are declaration names.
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
        }
    }

    /// The API rejects empty content arrays.
    static func nativeAnthropicMessages(_ messages: [LLMMessage]) throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        for m in messages {
            var blocks: [[String: Any]] = []
            for block in m.content {
                // Native messages omit empty text while retaining replay order.
                if case .text(let text) = block, text.isEmpty { continue }
                blocks.append(try Self.anthropicBlock(block))
            }
            guard !blocks.isEmpty else { continue }
            // Mid-conversation system roles stay system on the native wire.
            let entry: [String: Any] = [
                "role": AnthropicOAuthTransport.wireRole(m.role),
                "content": blocks,
            ]
            out.append(entry)
        }
        return out
    }

    /// Omit tool_choice: auto is the default and forced tools are rejected by thinking-required models. Prompt guidance cannot alter schema authority.
    /// Signed thinking replays before its assistant message's text and calls, and only while the model, system, tools and every earlier message are the
    /// ones that produced it; seen anywhere else it is forgotten, so a block once left out never returns.
    func makeNativeToolsBody(
        messages: [LLMMessage],
        system: String?,
        model: String,
        tools: [LLMToolSchema],
        call: LLMCall
    ) async throws -> (body: [String: Any], conversation: Data) {
        // Omit empty tool declarations because their presence can select tool mode; native call/result encoding still applies.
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
        // Cache markers are outside what thinking is bound to.
        var conversation = SHA256()
        conversation.update(data: try JSONSerialization.data(withJSONObject: [
            "model": model,
            "system": (systemBlocks ?? []).compactMap { $0["text"] as? String },
            "tools": wireTools.map { $0.filter { $0.key != "cache_control" } },
        ] as [String: Any], options: [.sortedKeys]))
        var encoded: [(Int, [String: Any])] = []
        var forgotten = 0
        for (index, message) in messages.enumerated() {
            guard var wire = try Self.nativeAnthropicMessages([message]).first else { continue }
            let plain = try JSONSerialization.data(withJSONObject: wire, options: [.sortedKeys])
            let ids = message.role == .assistant && replaysThinking ? message.content.compactMap { block -> String? in
                if case .toolUse(let id, _, _) = block { return id }
                return nil
            } : []
            if let record = await thinkingLedger.payload(forAny: ids) {
                if Data(conversation.finalize()) == record.conversation {
                    wire["content"] = record.blocks.map(\.wireBlock) + (wire["content"] as? [[String: Any]] ?? [])
                } else {
                    await thinkingLedger.forget(callIDs: ids)
                    forgotten += 1
                }
            }
            conversation.update(data: plain)
            encoded.append((index, wire))
        }
        if forgotten > 0 {
            nativeLog("%@", "\(providerId) thinking: \(forgotten) recorded round(s) left behind; the conversation before them changed (\(model))")
        }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": try requestOutputTokens(model: model, call: call),
            "messages": encoded.map { $0.1 },
        ]
        body["stream"] = true
        if !wireTools.isEmpty { body["tools"] = wireTools }
        if let systemBlocks { body["system"] = systemBlocks }
        if firstPartyAnthropicToolContract {
            AnthropicOAuthTransport.cacheConversationPrefix(&body, sourceMessages: messages,
                wireSourceIndices: encoded.map { $0.0 },
                usesPrefixShape: system.map { call.systemSegments?.reassembles(into: $0) == true } ?? false, call: call)
            try FirstPartyExecutionControls.applyAnthropicControls(to: &body, model: model, call: call, providerID: providerId, dataRoot: credentialRoot)
        }
        try applyThinkingControls(to: &body, model: model, call: call)
        return (body, Data(conversation.finalize()))
    }


    static func nativeToolCalls(_ content: [[String: Any]]) throws -> [LLMStreamToolCall] {
        try content.filter { ($0["type"] as? String) == "tool_use" }.map { block in
            guard let id = block["id"] as? String,
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let name = block["name"] as? String,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let input = block["input"] as? [String: Any] else {
                throw LLMError.failure(.malformedResponse)
            }
            let data = try JSONSerialization.data(withJSONObject: input)
            return LLMStreamToolCall(id: id, name: name, inputJSON: data)
        }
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
        let (made, conversation) = try await makeNativeToolsBody(
            messages: messages, system: system, model: model, tools: tools ?? [], call: call
        )
        var body = made
        if firstPartyAnthropicToolContract { AnthropicOAuthTransport.markStandingMemories(&body, call: call) }
        var req = try self.request(body: body)
        req.setValue("text/event-stream", forHTTPHeaderField: "accept")

        return AnthropicMessagesWire(request: req, profile: self, model: model, call: call,
            payload: .native(conversation: conversation, ledger: replaysThinking ? thinkingLedger : nil),
            cacheMarkers: AnthropicOAuthTransport.cacheMarkers(in: body))
    }
}
