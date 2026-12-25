import Foundation
import NativeAgentCore
// Blueprint: | `RoundThoughts.swift` | The thoughts, words and calls of one model reply in the order they arrived, and the message that says them back |

struct RoundThoughts: Sendable {
    private enum Part: Sendable {
        case thought(LLMReasoning)
        case words(through: Int)
        case call(String)

        var isThought: Bool {
            if case .thought = self { true } else { false }
        }
    }

    var spoken = ""
    private var arrived: [Part] = []

    var opening: RoundThoughts {
        var kept = self
        kept.arrived = Array(arrived.prefix(while: \.isThought))
        return kept
    }

    mutating func observe(_ event: LLMMessageStreamEvent, said: Int) {
        switch event {
        case .reasoning(let thought): arrived.append(.thought(thought))
        case .toolCall(let call): arrived.append(.call(call.id))
        case .textDelta(let delta) where !delta.isEmpty:
            if case .words? = arrived.last { arrived.removeLast() }
            arrived.append(.words(through: said + delta.utf8.count))
        default: break
        }
    }

    func message(_ text: String, uses: [(id: String, block: LLMContentBlock)] = []) -> [LLMContentBlock] {
        func words(_ said: String) -> [LLMContentBlock] {
            said.contains { !$0.isWhitespace } ? [.text(said)] : []
        }
        let later = arrived.drop(while: \.isThought)
        guard later.contains(where: \.isThought) else {
            let first = arrived.prefix(while: \.isThought).compactMap { part -> LLMContentBlock? in
                if case .thought(let thought) = part { .reasoning(thought) } else { nil }
            }
            return first + words(text) + uses.map(\.block)
        }
        let said = Array((uses.isEmpty && spoken.hasPrefix(text) ? text : spoken).utf8)
        var left = uses
        var blocks: [LLMContentBlock] = []
        var waiting: [LLMContentBlock] = []
        var start = 0
        for part in arrived {
            switch part {
            case .thought(let thought): waiting.append(.reasoning(thought))
            case .words(let through):
                let end = min(through, said.count)
                guard end > start else { continue }
                let slice = words(String(decoding: said[start..<end], as: UTF8.self))
                start = end
                guard !slice.isEmpty else { continue }
                blocks += waiting + slice
                waiting = []
            case .call(let id):
                if let at = left.firstIndex(where: { $0.id == id }) { blocks += waiting + [left.remove(at: at).block] }
                waiting = []
            }
        }
        return blocks + left.map(\.block)
    }
}
