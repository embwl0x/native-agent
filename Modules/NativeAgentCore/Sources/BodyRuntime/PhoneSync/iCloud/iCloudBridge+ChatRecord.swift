import Foundation
import GRDB
import NativeAgentShared
import PersistenceCore
// Blueprint: | `iCloudBridge+ChatRecord.swift` | `ChatRecord`: how one message between the agent and the phone stands, kept in `Asked`; what it says goes when its time is over, and its signed digest stays, so a repeat is still known for what it is |

extension iCloudBridge {
    struct ChatRecord: Codable, Sendable {
        var id: String?
        var direction: String
        var action: String
        var state: String
        var createdAt: String?
        var updatedAt: String?
        var attempts: Int?
        var lastError: String?
        var response: [String: String]?
        var msgId: String
        var actionDigest: String?
        var assistantSessionId: String?
        var resendRunId: String?
        var resendSessionId: String?
        var targetSourceKey: String?
        var stopRequestedSessionId: String?
        var joinedRunId: String?
        var replyPublicationId: String?
        var outboundMessage: BridgeMessage?
        var wordsAreGone: Bool?
        var hasAdmission: Bool { id != nil && createdAt != nil && updatedAt != nil && attempts != nil }
    }

    private struct Words: Codable {
        let text: String
        let handed: String?
        let attachments: [MultimodalAttachment]?
    }

    nonisolated static func chatKey(_ messageID: String) -> String { MacSyncSnapshotIntegrity.digest(Data(messageID.utf8)) }

    nonisolated static func holdingChat<Value: Sendable>(_ messageID: String, dataRoot: URL,
                                                         _ body: @Sendable () async throws -> Value) async throws -> Value {
        try await Asked.at(dataRoot).holding(.chat, chatKey(messageID), body)
    }

    nonisolated static func savedChat(_ messageID: String, dataRoot: URL) throws -> ChatRecord? {
        try Asked.at(dataRoot).row(.chat, chatKey(messageID)).map(chatRecord)
    }

    nonisolated static func readChat(_ messageID: String, dataRoot: URL) throws -> ChatRecord {
        guard let record = try savedChat(messageID, dataRoot: dataRoot) else { throw CocoaError(.fileReadNoSuchFile) }
        return record
    }

    nonisolated static func writeChat(_ record: ChatRecord, dataRoot: URL) throws {
        try Asked.at(dataRoot).save(.chat, kept(record))
    }

    nonisolated static func publications(correlationID: String, dataRoot: URL) throws -> [ChatRecord] {
        try Asked.at(dataRoot).rows([.chat], where: "json_extract(facts, '$.outboundMessage.correlationID') = ?", [correlationID])
            .map { try chatRecord($0.row) }
    }

    nonisolated static func owedPublications(dataRoot: URL) throws -> [BridgeMessage] {
        try Asked.at(dataRoot).rows([.chat], where: "open").compactMap { try chatRecord($0.row).outboundMessage }
    }

    nonisolated static func earlierChat(_ name: String, _ bytes: Data) throws -> Asked.Kept {
        var record = try JSONDecoder().decode(ChatRecord.self, from: bytes)
        guard !record.msgId.isEmpty, !record.state.isEmpty, chatKey(record.msgId) == name, record.action == "chat",
              ["ios_to_mac", "mac_to_ios"].contains(record.direction), record.outboundMessage.map({ $0.id == record.msgId }) ?? true,
              record.state != "publication_owed" || record.outboundMessage != nil && record.direction == "mac_to_ios" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let message = record.outboundMessage { record.actionDigest = try bodyDigest(message) }
        return try kept(record)
    }

    nonisolated static func bodyDigest(_ message: BridgeMessage) throws -> String {
        MacSyncSnapshotIntegrity.digest(try message.canonicalBodyForSigning())
    }

    nonisolated private static func chatRecord(_ row: Asked.Kept) throws -> ChatRecord {
        var record: ChatRecord = try Asked.value(row.facts)
        if row.answerIsGone { record.wordsAreGone = true }
        else if let answer = row.answer, let message = record.outboundMessage {
            record.outboundMessage = saying(try Asked.value(answer), message)
        }
        return record
    }

    nonisolated private static func kept(_ record: ChatRecord) throws -> Asked.Kept {
        var facts = record, answer = record.wordsAreGone == true ? "" : nil
        if let message = record.outboundMessage, !message.text.isEmpty || message.handed != nil || message.attachments != nil {
            answer = try Asked.text(Words(text: message.text, handed: message.handed, attachments: message.attachments))
            facts.outboundMessage = saying(Words(text: "", handed: nil, attachments: nil), message)
        }
        return Asked.Kept(key: chatKey(record.msgId), digest: record.actionDigest, state: record.state,
                          at: (record.updatedAt ?? record.createdAt).flatMap(NativeTimestampFormat.parseISO8601FractionalFirst) ?? Date(),
                          open: record.direction == "mac_to_ios" && record.state != "completed" && record.outboundMessage != nil,
                          ages: record.state == "completed", facts: try Asked.text(facts), answer: answer)
    }

    nonisolated private static func saying(_ words: Words, _ message: BridgeMessage) -> BridgeMessage {
        var made = BridgeMessage.make(id: message.id, sender: message.sender, text: words.text, handed: words.handed,
            sessionID: message.sessionID, correlationID: message.correlationID, metadata: message.metadata,
            attachments: words.attachments, timestamp: message.timestamp)
        made.signature = message.signature
        return made
    }
}
