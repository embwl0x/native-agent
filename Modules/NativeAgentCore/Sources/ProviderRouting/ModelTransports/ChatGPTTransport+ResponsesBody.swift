import Foundation
import NativeAgentShared
import os
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ChatGPTTransport+ResponsesBody.swift` | ChatGPTTransport Responses wire body, structured input roles and native tool encoding |
extension ChatGPTTransport {
    static let midConversationSystemRole = "developer"

    static func responsesRole(_ role: LLMMessage.Role) -> String {
        switch role {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return midConversationSystemRole
        }
    }
    static func responsesTextType(_ role: LLMMessage.Role) -> String {
        role == .assistant ? "output_text" : "input_text"
    }
    static func buildResponsesBodyFromMessages(
        model: String,
        messages: [LLMMessage],
        system: String?,
        tools: [LLMToolSchema]?,
        transport: OpenAIExecutionControls.Transport = .chatGPTOAuth,
        supportedEfforts: [String]? = nil, ultraEffort: String? = nil,
        supportsFast: Bool? = nil, call: LLMCall
    ) throws -> [String: Any] {
        var input = messages
        var instructions = system
        if transport == .chatGPTOAuth, tools?.isEmpty == false, let system, let segments = call.systemSegments,
           segments.reassembles(into: system), !segments.stable.isEmpty, !segments.dynamic.isEmpty {
            instructions = segments.dynamic
            if let user = call.currentUserIndex, messages.indices.contains(user), messages[user].role == .user,
               call.developerAfterUser || messages[(user + 1)...].contains(where: { message in
                   message.content.contains { if case .toolResult = $0 { return true }; return false }
               }) {
                input.insert(.system(segments.dynamic), at: user + 1)
                instructions = "Follow the developer messages."
            }
            input.insert(.system(segments.stable), at: 0)
        }
        var inputItems: [[String: Any]] = []
        var sent = ReasoningTally()
        for m in input {
            let hasImage = m.content.contains { if case .image = $0 { return true }; return false }
            var content: [WireBody.Block] = []
            var thoughts: [(thought: LLMReasoning, item: [String: Any])] = []
            func flushThoughts() {
                for held in thoughts {
                    inputItems.append(held.item)
                    sent.add(held.thought)
                }
                thoughts.removeAll()
            }
            func flushContent() {
                guard !content.isEmpty else { return }
                flushThoughts()
                inputItems.append([
                    "type": "message",
                    "role": Self.responsesRole(m.role),
                    "content": content,
                ])
                content.removeAll()
            }
            for block in m.content {
                switch block {
                case .text(let t):
                    content.append(try WireBody.Block(["type": Self.responsesTextType(m.role), "text": t]))
                    if !hasImage { flushContent() }
                case .toolUse(let id, let name, let inputJSON):
                    flushContent()
                    flushThoughts()
                    let argsStr = try checkedProviderJSONText(inputJSON, owner: "Recorded tool call \(name) (\(id))")
                    inputItems.append([
                        "type": "function_call",
                        "name": name,
                        "arguments": argsStr,
                        "call_id": id,
                    ])
                case .toolResult(let toolUseId, let content, let isError):
                    flushContent()
                    inputItems.append([
                        "type": "function_call_output",
                        "call_id": toolUseId,
                        "output": providerToolResultContent(content, isError: isError),
                    ])
                case .image(let mediaType, let base64, _, _):
                    content.append(try WireBody.Block(image: .responses, media: mediaType, base64: base64, call: call,
                        object: ["type": "input_image", "image_url": "data:\(mediaType);base64,\(base64)"]))
                case .reasoning(let thought):
                    flushContent()
                    guard thought.provider == transport.route, thought.model == model,
                          let item = try JSONSerialization.jsonObject(with: thought.item) as? [String: Any] else { continue }
                    thoughts.append((thought, item))
                }
            }
            flushContent()
        }
        LLMCallTraceRecorder.recordReasoningSent(sent)
        var body: [String: Any] = [
            "model": model,
            "store": false,
            "stream": true,
            "input": inputItems,
            "tool_choice": "auto",
            "parallel_tool_calls": true,
        ]
        if let instructions, !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["instructions"] = instructions
        }
        try OpenAIExecutionControls.applyResponsesControls(
            to: &body,
            model: model,
            transport: transport,
            supportedEfforts: supportedEfforts, ultraEffort: ultraEffort,
            supportsFast: supportsFast, call: call
        )
        if supportedEfforts?.isEmpty == false, (body["reasoning"] as? [String: Any])?["effort"] as? String != "none" {
            body["include"] = ["reasoning.encrypted_content"]
        }
        OpenAIExecutionControls.applyPromptCacheKey(to: &body, call: call, includesConversationScope: true)
        if let tools, !tools.isEmpty {
            var toolList: [[String: Any]] = []
            for t in tools {
                var entry: [String: Any] = [
                    "type": "function",
                    "name": t.name,
                    "description": t.description,
                ]
                if transport == .publicAPI { entry["strict"] = false }
                entry["parameters"] = try t.checkedParameters().foundationObject
                toolList.append(entry)
            }
            body["tools"] = toolList
        }
        return body
    }
}
