import MacNerves
import SenseCore
import MindCore
import DeskCore
import Foundation
import CryptoKit
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationContinuation+BotResults.swift` | Completed helper runs, their conversation deliveries and own-page settlement. |

extension AgentConversationContinuation {
    func handleBotRun(_ row: AgentConversationRecord) async throws -> Bool {
        guard NativeAgentChatSessionID.normalizedPathComponent(row.scopeSessionID) != nil,
              let input = row.readInput, let agent = input["agent"]?.nonblankString, agent.hasPrefix("bot:"),
              let botID = UUID(uuidString: String(agent.dropFirst(4))),
              row.agent == "bot-run:" + botID.uuidString,
              let request = input["message_id"]?.nonblankString, let requestID = UUID(uuidString: request) else {
            try attention(row, "This requested check has lost its exact return reference. No run was repeated.")
            return false
        }
        // Helper-session results already belong there; running an agent turn inside that session would corrupt speaker identity.
        let askedByItself = row.scopeSessionID.lowercased() == "bot-" + botID.uuidString.lowercased()
        if row.deliveryState == "delivering", let receipt = row.receipt {
            if askedByItself { try await finishBotRunOnOwnPage(row, botID: botID, requestID: requestID, receipt: receipt) }
            else { try await deliver(row, receipt: receipt, bot: (botID, row.name)) }
            return true
        }
        let shelf = ShelfStore(dataRoot: dataRoot)
        func exactEntry() throws -> ShelfEntry? {
            do {
                let found = try shelf.entry(requestID)
                guard found.botId == botID else { throw StandingBotsError.corruptStore("bot result identity mismatch") }
                return found
            } catch StandingBotsError.notFound(let missing) where missing == requestID { return nil }
        }
        var entry = try exactEntry()
        if entry == nil {
            switch try BotRunQueue(dataRoot: dataRoot).presence(bot: botID, requestID: requestID) {
            case .queued, .running: return false
            case .absent:
                // Completion may have landed between the first shelf read and the queue/claim check. Reread after proving no live writer.
                entry = try exactEntry()
            }
        }
        // Only the queue owner's positive refusal proves no turn executed. Missing queue/shelf evidence cannot manufacture an interrupted run.
        if entry == nil {
            if let detail = try BotRunQueue(dataRoot: dataRoot).refusal(bot: botID, requestID: requestID) {
                let receipt: JSONValue = .object(["agent": .string(agent), "message_id": .string(requestID.uuidString),
                    "status": .string("refused"), "effects": .string("none"), "completed": .bool(false), "detail": .string(detail)])
                _ = try store.update(id: row.id, operationID: row.operationID) { $0.receipt = receipt }
                if askedByItself { try await finishBotRunOnOwnPage(row, botID: botID, requestID: requestID, receipt: receipt) }
                else { try await deliver(row, receipt: receipt, bot: (botID, row.name)) }
                return true
            }
            try attention(row, """
                This requested check has no queue, claim, result or refusal evidence. Its outcome is unavailable; repair the exact request evidence \
                before deciding what happened. No run was repeated.
                """)
            return true
        }
        var fields: [String: JSONValue] = ["agent": .string(agent), "message_id": .string(requestID.uuidString)]
        fields["read_with"] = .object(["action": .string("bot.reply"),
            "args": .object(["id": .string(requestID.uuidString), "bot_id": .string(botID.uuidString)])])
        guard let entry else { throw StandingBotsError.corruptStore("requested result was not saved") }
        fields["status"] = .string(entry.runtimeStatus.rawValue)
        fields["reply"] = .string(String(entry.actualReply.prefix(16000)))
        fields["reply_truncated"] = .bool(entry.actualReply.count > 16000)
        if let detail = entry.statusDetail { fields["detail"] = .string(detail) }
        if let approvalID = entry.approvalID { fields["approval_id"] = .string(approvalID) }
        fields["completed"] = .bool(entry.runtimeStatus == .completed)
        let artifacts = entry.artifacts ?? []
        let shown: [JSONValue] = artifacts.prefix(8).compactMap { artifact in
            guard artifact.name.utf8.count <= 512, artifact.path.utf8.count <= 2048 else { return nil }
            var reference: [String: JSONValue] = ["name": .string(artifact.name), "path": .string(artifact.path)]
            if let type = artifact.type, type.utf8.count <= 128 { reference["type"] = .string(type) }
            if let mime = artifact.mime, mime.utf8.count <= 256 { reference["mime"] = .string(mime) }
            if let size = artifact.byteSize { reference["byte_size"] = .int(Int64(size)) }
            return .object(reference)
        }
        if !shown.isEmpty { fields["artifacts"] = .array(shown) }
        if artifacts.count > shown.count { fields["artifacts_truncated"] = .int(Int64(artifacts.count - shown.count)) }
        // Preserve useful exact references even for unusually large Unicode replies; the complete answer remains with the shelf owner.
        if (try? JSONEncoder().encode(JSONValue.object(fields)).count) ?? Int.max > 90 * 1024 {
            if let reply = fields["reply"]?.nonblankString { fields["reply"] = .string(String(reply.prefix(4000))) }
            fields["reply_truncated"] = .bool(true)
        }
        let receipt = AgentConversationStore.cacheReceipt(.object(fields))
        _ = try store.update(id: row.id, operationID: row.operationID) { $0.receipt = receipt }
        if askedByItself { try await finishBotRunOnOwnPage(row, botID: botID, requestID: requestID, receipt: receipt) }
        else { try await deliver(row, receipt: receipt, bot: (botID, row.name)) }
        return true
    }

    /// Only refusals need a native receipt row; execution already wrote its reply. Deduplicate resumed writes by operation identity before settling delivery.
    private func finishBotRunOnOwnPage(_ row: AgentConversationRecord, botID: UUID, requestID: UUID,
                                     receipt: JSONValue) async throws {
        if case .object(let fields) = receipt, fields["status"] == .string("refused") {
            guard let detail = try BotRunQueue(dataRoot: dataRoot).refusal(bot: botID, requestID: requestID) else {
                throw StandingBotsError.corruptStore("Exact helper refusal unavailable: \(requestID)")
            }
            let name = row.name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let turn = TurnRequest(message: detail, sessionID: row.scopeSessionID, surface: row.sourceSurface,
                envelope: .native("bot.receipt"), pinnedRunID: "requested-result:agent-conversation:" + row.operationID).turn(dataRoot: dataRoot)
            try await engine.resolve().chatClient(profile: .bridge).appendAnswerForAskingChat(sessionID: row.scopeSessionID,
                text: name + ": refused · " + detail, attachments: [], surface: row.sourceSurface,
                deliveryID: "requested-result:agent-conversation:" + row.operationID, mechanicalRow: .botReceipt, turn: turn)
        }
        try await finish(row, delivered: true, runID: nil, sessionID: row.scopeSessionID)
    }

    func deliverBotResult(_ row: AgentConversationRecord, receipt: JSONValue,
                                  bot: (id: UUID, name: String)) async throws {
        guard case .object(let fields) = receipt,
              let request = fields["message_id"]?.nonblankString, let requestID = UUID(uuidString: request) else {
            throw StandingBotsError.invalidValue("The requested result has no exact shelf entry.")
        }
        let status: String
        let refusal = try BotRunQueue(dataRoot: dataRoot).refusal(bot: bot.id, requestID: requestID)
        if refusal != nil { status = "refused" }
        else {
            let entry = try ShelfStore(dataRoot: dataRoot).entry(requestID)
            guard entry.botId == bot.id else { throw StandingBotsError.corruptStore("bot result identity mismatch") }
            status = entry.runtimeStatus.rawValue
        }
        let name = bot.name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let read: JSONValue = .object(["action": .string("bot.reply"), "args": .object([
            "id": .string(requestID.uuidString), "bot_id": .string(bot.id.uuidString)])])
        let detail: String
        if let refusal { detail = refusal }
        else { detail = try read.serialize(pretty: false) }
        let line = name + ": " + status + " · " + detail
        let deliveryID = "agent-conversation:" + row.operationID
        let digest = try await lifecycle.cachedRequestDigest(deliveryId: deliveryID)
            ?? SHA256.hash(data: try JSONEncoder().encode(receipt)).map { String(format: "%02x", $0) }.joined()
        let route = AgentBridgeCompletionRoute(asking: row, turnSessionId: row.scopeSessionID)
        let answered = try await answer(deliveryID, digest: digest, session: row.scopeSessionID,
            route: route, principal: row.agent, start: {
                _ = try store.update(id: row.id, operationID: row.operationID) {
                    $0.deliveryState = "delivering"; $0.receipt = receipt
                }
            }) { runID, _ in
                let turn = TurnRequest(message: line, sessionID: row.scopeSessionID, surface: row.sourceSurface,
                    envelope: .native("bot.receipt"), pinnedRunID: runID).turn(dataRoot: dataRoot)
                // The peer's asking-chat writer is idempotent by delivery ID. The result-delivery identity also lets the router attach its notification intent
                // to this actual row without a model turn.
                try await engine.resolve().chatClient(profile: .bridge).appendAnswerForAskingChat(sessionID: row.scopeSessionID,
                    text: line, attachments: [], surface: row.sourceSurface, deliveryID: "requested-result:" + deliveryID,
                    mechanicalRow: .botReceipt, turn: turn)
                AgentConversationStore.returnNews(row, scope: row.scopeSessionID, once: "reply:" + row.operationID,
                    words: line, dataRoot: dataRoot)
                return .ran((ChatResponse(runId: runID, model: "native", output: line,
                    sessionId: row.scopeSessionID, providerCallCount: 0), turn))
            }
        let result: AgentBridgeCompletionDelivery?
        switch answered {
        case .delivered(let delivery, _), .settled(let delivery?): result = delivery
        case .settled(nil), .held:
            try attention(row, """
                Result delivery is already claimed or has an unknown outcome. Its saved result remains available; no helper run or delivery turn \
                was repeated.
                """, receipt: receipt)
            return
        }
        if let result, ["completed", "sent_unconfirmed"].contains(result.status) {
            try await finish(row, delivered: true, runID: nil, sessionID: row.scopeSessionID,
                             sentUnconfirmed: result.status == "sent_unconfirmed")
        } else {
            _ = try store.update(id: row.id, operationID: row.operationID) {
                $0.phase = "waiting"; $0.deliveryState = "delivering"; $0.automaticRead = true
                $0.nextReadAt = nil
            }
        }
    }

}
