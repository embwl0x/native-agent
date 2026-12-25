import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `AgentConversationExchange+Words.swift` | Where an exchange's words are: in its own row while it is open, then in the transcript row it names, once that row is seen to say the same; words no transcript has stay in the row |

extension AgentConversationExchange {
    public struct Said: Codable, Sendable, Equatable {
        public let session: String
        public let row: String
        let digest: String

        static func replyDigest(_ text: String) -> String { "utf8:" + SHA256Hex.of(utf8: text) }
    }

    enum Words: String, Codable, Sendable { case look, stay }

    public var replied: Bool { reply != nil || replyRow != nil }

    var promptDigest: String? { promptRow?.digest ?? wholePrompt.map(AgentConversationSentRow.digest(of:)) }

    var wordsMayLeave: Bool {
        words != .stay && (prompt != nil || reply != nil) && settledAt != nil && !["sending", "waiting"].contains(phase)
            && !AgentConversationStore.retainsHeldDelivery(status) && !AgentConversationRecord.approvalWaits(status)
    }

    mutating func take(reply text: String?, truncated: Bool = false) {
        if let text, let replyRow, truncated || replyRow.digest == Said.replyDigest(text) { return }
        if reply != text { words = nil }
        (reply, replyRow, replyTruncated) = (text, nil, text != nil && truncated)
    }

    func replyLine(in lines: [ContactThread.Line]) -> ContactThread.Line? {
        guard let reply, !replyTruncated else { return nil }
        let body = ReplyText(reply)
        return lines.last { !$0.mine && $0.answers == id && $0.speech == body }
            ?? lines.first { !$0.mine && $0.answers == nil && $0.at >= sentAt && $0.speech == body }
    }

    func isMissingItsReply(in lines: [ContactThread.Line]) -> Bool {
        words == nil && reply != nil && !replyTruncated && replyLine(in: lines) == nil && !lines.contains { $0.answers == id }
    }

    mutating func name(in lines: [ContactThread.Line]) {
        if let prompt, let line = lines.last(where: { $0.mine && $0.sendID == id }), let session = line.session,
           promptTruncated ? line.text.hasPrefix(prompt) : line.text == prompt {
            promptRow = Said(session: session, row: line.id, digest: AgentConversationSentRow.digest(of: line.text))
            (self.prompt, promptTruncated) = (nil, false)
        }
        if let said = reply, let line = replyLine(in: lines), let session = line.session {
            replyRow = Said(session: session, row: line.id, digest: Said.replyDigest(said))
            (reply, replyTruncated) = (nil, false)
        }
        words = prompt == nil && reply == nil ? nil : .stay
    }
}
