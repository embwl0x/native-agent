import MacNerves
import SenseCore
import MindCore
import DeskCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationContinuation+BotResults.swift` | Validate a requested helper run and its delivered result against the same address for conversation, attention and workspace |

extension AgentConversationRecord {
    var requestedCheck: (bot: UUID, run: UUID)? {
        guard agent.hasPrefix("bot-run:"), let owner = readInput?["agent"]?.stringValue, owner.hasPrefix("bot:"),
              let bot = UUID(uuidString: String(owner.dropFirst(4))), agent == "bot-run:" + bot.uuidString,
              let request = readInput?["message_id"]?.stringValue, let run = UUID(uuidString: request) else { return nil }
        return (bot, run)
    }

    var receivedCheck: (bot: UUID, run: UUID)? {
        guard let check = requestedCheck else { return nil }
        let saved = sendEvidence
        guard saved["agent"] == readInput?["agent"], saved["message_id"] == readInput?["message_id"] else { return nil }
        return check
    }

    var completedCheck: (bot: UUID, run: UUID)? {
        guard phase == "ready", deliveryState == "delivered", sendEvidence["status"] == .string("completed"),
              sendEvidence["completed"] == .bool(true) else { return nil }
        return receivedCheck
    }
}

extension AgentConversationContinuation {
    func handleBotRun(_ row: AgentConversationRecord) async throws -> Bool {
        guard NativeAgentChatSessionID.normalizedPathComponent(row.scopeSessionID) != nil,
              let (botID, requestID) = row.requestedCheck else {
            try attention(row, "This requested check has lost its exact return reference. No run was repeated.")
            return false
        }
        let agent = "bot:" + botID.uuidString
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
                entry = try exactEntry()
            }
        }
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
        let reply = entry.actualReply, excerpt = reply.prefix(16_000)
        fields["reply"] = .string(String(excerpt))
        fields["reply_truncated"] = .bool(excerpt.endIndex != reply.endIndex)
        if let detail = entry.statusDetail { fields["detail"] = .string(detail) }
        if let approvalID = entry.approvalID { fields["approval_id"] = .string(approvalID) }
        fields["completed"] = .bool(entry.runtimeStatus == .completed)
        fields["coverage"] = try entry.coverage.map { .object(try $0.fields()) }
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
        let receipt = JSONValue.object(fields)
        _ = try store.update(id: row.id, operationID: row.operationID) { $0.receipt = receipt }
        if askedByItself { try await finishBotRunOnOwnPage(row, botID: botID, requestID: requestID, receipt: receipt) }
        else { try await deliver(row, receipt: receipt, bot: (botID, row.name)) }
        return true
    }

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
        var reason = ""
        let refusal = try BotRunQueue(dataRoot: dataRoot).refusal(bot: bot.id, requestID: requestID)
        if refusal != nil { status = "refused" }
        else {
            let entry = try ShelfStore(dataRoot: dataRoot).entry(requestID)
            guard entry.botId == bot.id else { throw StandingBotsError.corruptStore("bot result identity mismatch") }
            status = entry.runtimeStatus.rawValue + (entry.coverageWords.map { " · " + $0 } ?? "")
            reason = entry.coverageReason.map { " · " + $0 } ?? ""
        }
        let name = bot.name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let read: JSONValue = .object(["action": .string("bot.reply"), "args": .object([
            "id": .string(requestID.uuidString), "bot_id": .string(bot.id.uuidString)])])
        let detail: String
        if let refusal { detail = refusal }
        else { detail = try read.serialize(pretty: false) }
        let line = name + ": " + status + " · " + detail + reason
        let deliveryID = "agent-conversation:" + row.operationID
        let digest = try await lifecycle.cachedRequestDigest(deliveryId: deliveryID)
            ?? SHA256Hex.of(try JSONEncoder().encode(receipt))
        let route = AgentBridgeCompletionRoute(asking: row, turnSessionId: row.scopeSessionID)
        let answered = try await answer(deliveryID, digest: digest, session: row.scopeSessionID,
            route: route, principal: row.agent, start: {
                _ = try store.update(id: row.id, operationID: row.operationID) {
                    $0.deliveryState = "delivering"; $0.receipt = receipt; $0.nextReadAt = nil
                }
            }) { runID, _ in
                let turn = TurnRequest(message: line, sessionID: row.scopeSessionID, surface: row.sourceSurface,
                    envelope: .native("bot.receipt"), pinnedRunID: runID).turn(dataRoot: dataRoot)
                try await engine.resolve().chatClient(profile: .bridge).appendAnswerForAskingChat(sessionID: row.scopeSessionID,
                    text: line, attachments: [], surface: row.sourceSurface, deliveryID: "requested-result:" + deliveryID,
                    mechanicalRow: .botReceipt, turn: turn)
                AgentConversationStore.returnNews(row, scope: row.scopeSessionID, once: "reply:" + row.operationID, answering: row.operationID,
                    words: line, dataRoot: dataRoot)
                return .ran((ChatResponse(runId: runID, model: "native", output: line,
                    sessionId: row.scopeSessionID, providerCallCount: 0), turn))
            }
        let result: AgentBridgeCompletionDelivery
        switch answered {
        case .delivered(let delivery, _), .settled(let delivery?): result = delivery
        case .settled(nil), .held:
            try attention(row, """
                Result delivery is already claimed or has an unknown outcome. Its saved result remains available; no helper run or delivery turn \
                was repeated.
                """, receipt: receipt)
            return
        }
        if result.status == "owed" {
            if row.nextReadAt != nil {
                _ = try store.update(id: row.id, operationID: row.operationID, touch: false) {
                    if $0.deliveryState == "delivering" { $0.nextReadAt = nil }
                }
            }
            return
        }
        try await finish(row, delivered: ["completed", "sent_unconfirmed"].contains(result.status),
                         runID: nil, sessionID: row.scopeSessionID, sentUnconfirmed: result.status == "sent_unconfirmed")
    }
}
