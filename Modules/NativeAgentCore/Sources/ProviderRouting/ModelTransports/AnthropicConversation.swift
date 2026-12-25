import Foundation
import NativeAgentCore
// Blueprint: | `AnthropicConversation.swift` | Claude messages on the wire: each thought in its place while everything before it is unchanged, and the digest the next thought is bound to |

struct AnthropicConversation {
    let messages: [[String: Any]]
    let sources: [Int]
    let thread: ReasoningThread

    private enum Piece {
        case content(WireBody.Block)
        case thought(LLMReasoning, item: [String: Any], agrees: Bool)
    }

    init(_ conversation: [LLMMessage], system: [[String: Any]], tools: [[String: Any]] = [], model: String, provider: String?, call: LLMCall) throws {
        var thread = try ReasoningThread(opening: [
            "system": system.compactMap { $0["text"] as? String },
            "tools": tools.map { $0.filter { $0.key != "cache_control" } },
        ])
        var rows: [(source: Int, role: String, pieces: [Piece])] = []
        for (index, message) in conversation.enumerated() {
            let role = AnthropicOAuthTransport.wireRole(message.role)
            var pieces: [Piece] = []
            for block in message.content {
                switch block {
                case .text(let text) where text.isEmpty: continue
                case .reasoning(let thought):
                    guard let item = try JSONSerialization.jsonObject(with: thought.item) as? [String: Any] else { continue }
                    pieces.append(.thought(thought, item: item, agrees: thought.provider == provider && thought.model == model
                        && thought.prefix == thread.digest))
                default:
                    let wire: WireBody.Block
                    if case .image(let media, let base64, _, _) = block {
                        wire = try WireBody.Block(image: .anthropic, media: media, base64: base64, call: call,
                            object: AnthropicTransport.anthropicBlock(block))
                    } else { wire = try WireBody.Block(AnthropicTransport.anthropicBlock(block)) }
                    try thread.add(wire.bytes, role: role)
                    pieces.append(.content(wire))
                }
            }
            while case .thought? = pieces.last { pieces.removeLast() }
            if !pieces.isEmpty { rows.append((index, role, pieces)) }
        }
        var run = ReasoningRun()
        var messages: [[String: Any]] = []
        for row in rows.reversed() {
            var blocks: [WireBody.Block] = []
            for piece in row.pieces.reversed() {
                switch piece {
                case .content(let block): blocks.append(block)
                case .thought(let thought, let item, let agrees): if run.admits(thought, agrees: agrees) { blocks.append(try WireBody.Block(item)) }
                }
            }
            messages.append(["role": row.role, "content": Array(blocks.reversed())])
        }
        self.messages = messages.reversed()
        self.sources = rows.map(\.source)
        self.thread = thread
        LLMCallTraceRecorder.recordReasoningSent(run.sent)
    }
}
