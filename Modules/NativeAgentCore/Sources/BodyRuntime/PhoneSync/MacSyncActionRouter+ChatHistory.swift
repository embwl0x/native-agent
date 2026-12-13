import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `MacSyncActionRouter+ChatHistory.swift` | `MacSyncActionRouter`, `chatHistoryPage`; Generation-bound history. |

extension MacSyncActionRouter {
    static let historyPageByteBudget = 256 * 1024

    func chatHistoryPage(_ action: InboxAction) async throws -> [String: String] {
        let payload = action.payload
        guard let session = NativeAgentChatSessionID.normalizedPathComponent(payload["sessionId"]) else {
            return ["status": "error", "ok": "false", "message": "Name the chat session."]
        }
        let owner = try sync.owner
        let limit = min(max(Int(payload["limit"] ?? "") ?? 80, 1), 80)
        let (page, revision) = try await owner.mobileChatMessages(sessionId: session, limit: limit,
            beforeID: payload["beforeId"], throughID: payload["throughId"])
        guard let current = try await owner.transcripts.phoneTranscriptRevisions(for: [session])[session], current == revision else {
            throw DeviceSyncError.underlying(message: "This chat changed while its history was being read. Refresh it.")
        }
        if let error = page.readError { return ["status": "error", "ok": "false", "message": error] }
        func response(_ rows: [ChatMessageRecord], start: Int) throws -> [String: String] {
            let data = try TurnSummaryComputer.makeEncoder().encode(rows)
            var result = ["status": "ok", "ok": "true", "messages": String(decoding: data, as: UTF8.self),
                          "hasOlder": String(start > 0 || page.hasOlder == true)]
            result["transcriptGeneration"] = page.transcriptGeneration.map(String.init)
            return result
        }
        if page.messages.isEmpty { return try response([], start: 0) }
        let secret = try sync.engine.pairingSecret()
        func fits(_ response: [String: String]) throws -> Bool {
            let body = try sync.engine.actionResponse(response, for: action, secret: secret)
            let message = try sync.bridge.cloudKitActionResponseMessage(body, correlationID: action.msgId, secret: secret)
            do {
                return try NAChatMessageCodec.recordValueBytes(NAChatMessageCodec.encode(message)) <= Self.historyPageByteBudget
            } catch DeviceSyncError.payloadTooLarge { return false }
        }
        var start = page.messages.count
        var rows: [ChatMessageRecord] = []
        while start > 0 {
            var row = page.messages[start - 1]
            var candidate = try response([row] + rows, start: start - 1)
            if try !fits(candidate) {
                let oversized = candidate
                row.omitAttachmentPreviews()
                for index in rows.indices { rows[index].omitAttachmentPreviews() }
                candidate = try response([row] + rows, start: start - 1)
                if try candidate == oversized || !fits(candidate) {
                    guard rows.isEmpty else { break }
                    var content = row.content
                    repeat {
                        guard !content.isEmpty else {
                            throw DeviceSyncError.payloadTooLarge(actualBytes: try JSONEncoder().encode(candidate).count,
                                maximumBytes: Self.historyPageByteBudget)
                        }
                        content = String(content.prefix(content.count / 2))
                        row.setExcerpt(content, extent: .historyExcerpt)
                        candidate = try response([row], start: start - 1)
                    } while try !fits(candidate)
                }
            }
            rows.insert(row, at: 0)
            start -= 1
        }
        return try response(rows, start: start)
    }
}
