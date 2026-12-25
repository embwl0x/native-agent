import Foundation
import NativeAgentShared
// Blueprint: | `AgentConversationSentRow.swift` | The place and whole-text digest of the row one send wrote, which its reply is matched to. |

public struct AgentConversationSentRow: Codable, Sendable, Equatable {
    public let digest: String
    public let place: Int?

    package init(text: String, place: Int? = nil) {
        digest = Self.digest(of: text)
        self.place = place
    }

    package static func digest(of text: String) -> String { SHA256Hex.of(utf8: TextNormalization.collapseWhitespace(text)) }

    package func wrote(_ text: String) -> Bool { digest == Self.digest(of: text) }

    package static func position(of sent: Self?, prompt: String?, in rows: [String]) -> Int? {
        if let sent {
            guard let place = sent.place, place > 0, place <= rows.count, sent.wrote(rows[place - 1]) else { return nil }
            return place - 1
        }
        guard let sent = prompt.map({ Self(text: $0) }) else { return nil }
        let same = rows.indices.filter { sent.wrote(rows[$0]) }
        return same.count == 1 ? same.first : nil
    }
}

extension AgentConversationExchange {
    var wholePrompt: String? { promptTruncated ? nil : prompt }

    func wrote(_ replayed: String, at place: Int?, earlier: [Self]) -> Bool {
        if let sentRow { return place != nil && sentRow.place == place && sentRow.wrote(replayed) }
        guard let mine = promptDigest, mine == AgentConversationSentRow.digest(of: replayed) else { return false }
        return !earlier.contains { $0.id != id && ($0.sentRow?.digest ?? $0.promptDigest) == mine }
    }
}
