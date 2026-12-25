import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TranscriptsFacade+Sittings.swift` | The sittings of a conversation, split where the page draws a time after an hour of quiet and read from what is held of each row: the first message with words in it, the user's first words, or the first said when they said none, and the rows whose pictures were made in it, the only ones opened |

public struct TranscriptSitting: Sendable {
    public var id: String
    public var row: Int
    public var began: Date
    public var words: String
    public var isUsers: Bool
    public var pictured: [ChatMessage] = []
}

extension TranscriptsFacade {
    @concurrent public nonisolated func sittings(of session: String) async throws -> [TranscriptSitting] {
        guard let id = NativeAgentChatSessionID.normalizedPathComponent(session) else { throw CocoaError(.fileReadInvalidFileName) }
        let rows = try await checkedTranscript(id, cached: true).messages
        var sittings: [TranscriptSitting] = [], last: Date?, open = false
        for (place, row) in rows.enumerated() where !row.row.line.isWorkCopy && (row.role != "system" || !row.content.hasPrefix("[tool:")) {
            if let now = row.recordedDate {
                if let last, now.timeIntervalSince(last) > TranscriptGrouping.quietGap { open = false }
                last = now
            }
            if !open || sittings.last?.isUsers == false, let said = Self.said(in: row) {
                if open, said.isUsers {
                    (sittings[sittings.count - 1].words, sittings[sittings.count - 1].isUsers) = (said.words, true)
                } else if !open, let message = row.savedMessageID, let last {
                    sittings.append(.init(id: message, row: place, began: last, words: said.words, isUsers: said.isUsers))
                    open = true
                }
            }
            guard open, row.role != "user", row.row.hasAttachments || row.row.hasShown else { continue }
            let saved = try row.extras
            if let message = try? Self.shown(row, from: saved, in: id) { sittings[sittings.count - 1].pictured.append(message) }
        }
        return sittings
    }

    private nonisolated static func said(in row: HistoryChatMessage) -> (words: String, isUsers: Bool)? {
        var said = row.content, isUsers = false
        if row.role == "user" {
            let metadata = try? JSONValue.object(row.facts).decoded(as: ChatMessageMetadata.self)
            let message = ChatMessage(role: row.role, content: WordlessMessage.spoken(row.content, attached: row.row.hasAttachments),
                                      createdAt: row.timestamp, source: row.row.savedSource, metadata: metadata)
            let face = TranscriptRowFace.read(message)
            said = face.words ?? message.content
            isUsers = metadata != nil && face.seat == .right && face.tag?.automated != true
        } else if row.role != "assistant" { return nil }
        let words = PartFace.oneLine(ChatShellConversationRow.plainText(TranscriptGrouping.readableText(said)), limit: TalkSitting.wordLimit)
        return words.isEmpty ? nil : (words, isUsers)
    }
}
