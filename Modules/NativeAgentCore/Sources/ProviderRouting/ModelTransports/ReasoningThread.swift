import CryptoKit
import Foundation
import NativeAgentCore
// Blueprint: | `ReasoningThread.swift` | Running digest of everything a request says before a thought, computed the same way when a thought is received and when it is sent back |

struct ReasoningThread: Sendable {
    private(set) var digest = Data()
    private var role: String?

    init(opening: [String: Any]) throws {
        try extend(opening)
    }

    mutating func add(_ block: [String: Any], role: String) throws {
        try add(JSONSerialization.data(withJSONObject: block, options: [.sortedKeys]), role: role)
    }

    mutating func add(_ bytes: Data, role: String) throws {
        if role != self.role {
            self.role = role
            try extend(["role": role])
        }
        extend(bytes)
    }

    private mutating func extend(_ part: [String: Any]) throws {
        extend(try JSONSerialization.data(withJSONObject: part, options: [.sortedKeys]))
    }

    private mutating func extend(_ bytes: Data) {
        var hash = SHA256()
        hash.update(data: digest)
        hash.update(data: bytes)
        digest = Data(hash.finalize())
    }
}

struct ReasoningTally: Sendable {
    private(set) var count = 0
    private(set) var characters = 0

    init(in messages: [LLMMessage] = []) {
        for message in messages {
            for case .reasoning(let thought) in message.content { add(thought) }
        }
    }

    mutating func add(_ thought: LLMReasoning) {
        count += 1
        characters += thought.item.count
    }
}

struct ReasoningRun {
    private var broken = false
    private(set) var sent = ReasoningTally()

    mutating func admits(_ thought: LLMReasoning, agrees: Bool) -> Bool {
        if !agrees { broken = true }
        if !broken { sent.add(thought) }
        return !broken
    }
}
