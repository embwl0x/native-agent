import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatCompletionsMessageEncoding.swift` | Encode Chat Completions message roles, blocks and tool calls |

func chatCompletionsMessages(from message: LLMMessage) throws -> [[String: Any]] {
    let role = message.role.rawValue
    var textParts: [String] = []
    var contentParts: [[String: Any]] = []
    var toolCalls: [[String: Any]] = []
    var toolResults: [[String: Any]] = []
    for block in message.content {
        switch block {
        case .text(let text):
            textParts.append(text)
            contentParts.append(["type": "text", "text": text])
        case .image(let mediaType, let base64, _, _):
            contentParts.append([
                "type": "image_url",
                "image_url": ["url": "data:\(mediaType);base64,\(base64)"],
            ])
        case .toolUse(let id, let name, let inputJSON):
            toolCalls.append([
                "id": id,
                "type": "function",
                "function": [
                    "name": name,
                    "arguments": try checkedProviderJSONText(inputJSON, owner: "Recorded tool call \(name) (\(id))"),
                ],
            ])
        case .toolResult(let toolUseID, let content, let isError):
            toolResults.append(["role": "tool", "tool_call_id": toolUseID,
                "content": providerToolResultContent(content, isError: isError)])
        case .reasoning: break
        }
    }
    var output: [[String: Any]] = []
    if !toolCalls.isEmpty {
        let assistant: [String: Any] = [
            "role": "assistant",
            "content": textParts.isEmpty ? NSNull() : textParts.joined(separator: "\n"),
            "tool_calls": toolCalls,
        ]
        output.append(assistant)
    }
    output.append(contentsOf: toolResults)
    if toolCalls.isEmpty, !contentParts.isEmpty {
        let hasImage = message.content.contains { if case .image = $0 { return true }; return false }
        output.append([
            "role": role,
            "content": hasImage ? contentParts : textParts.joined(separator: "\n"),
        ])
    }
    return output
}
